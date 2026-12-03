local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local function optionalRequire(mod_name)
    local ok, mod = pcall(require, mod_name)
    if ok then
        return mod
    end
    return nil
end

local ConfirmBox = optionalRequire("ui/widget/confirmbox")
local NetworkMgr = optionalRequire("ui/network/manager")
local ffiutil = optionalRequire("ffi/util")
local json = optionalRequire("json")
local lfs = optionalRequire("libs/libkoreader-lfs") or optionalRequire("lfs")
local logger = optionalRequire("logger") or {
    dbg = function() end,
    info = function() end,
    warn = function() end,
    err = function() end,
}
local time = optionalRequire("ui/time")

local PLUGIN_DIR = debug.getinfo(1, "S").source:match("@?(.*/)") or "./"

local function loadLocalModule(mod_name)
    local ok, mod = pcall(require, mod_name)
    if ok and mod then
        return mod
    end
    return dofile(PLUGIN_DIR .. mod_name .. ".lua")
end

local AnswerCardWidget = loadLocalModule("answer_card_widget")
local QuoteManager = loadLocalModule("quote_manager")
local Updater = loadLocalModule("updater")

local SETTING_FULL_REFRESH = "bookofanswers_full_refresh"
local SETTING_CARD_STYLE = "bookofanswers_card_style"

local UPDATE_CHECK_TIMEOUT = 20
local UPDATE_DOWNLOAD_TIMEOUT = 120
local UPDATE_MAX_RESPONSE_SIZE = 256 * 1024
local POLL_INTERVAL = 0.125

local VALID_CARD_STYLES = {
    calendar = true,
    dark = true,
}

local active_worker = nil
local update_staging_id = 0

local function workerNow()
    if time and time.to_s and time.boottime_or_monotonic then
        return time.to_s(time.boottime_or_monotonic())
    end
    return os.time()
end

local function networkIsConnected()
    if NetworkMgr and NetworkMgr.isConnected then
        local ok, connected = pcall(NetworkMgr.isConnected, NetworkMgr)
        if ok then
            return connected == true
        end
    end
    return false
end

local function pluginPath(self)
    local path = type(self.path) == "string" and self.path ~= "" and self.path
        or PLUGIN_DIR:gsub("/$", "")
    return path:gsub("/+$", "")
end

local function createUpdateStage(self)
    if not lfs or not lfs.mkdir then
        return nil
    end
    local prefix = pluginPath(self) .. "/.bookofanswers-update-" .. os.time() .. "-"
    for _ = 1, 32 do
        update_staging_id = update_staging_id + 1
        local path = prefix .. update_staging_id
        if lfs.mkdir(path) then
            return path
        end
        if not lfs.symlinkattributes(path, "mode") then
            return nil
        end
    end
    return nil
end

local function runUpdateWorker(self, timeout, task, callback)
    if active_worker then
        callback(nil, "busy")
        return
    end
    if not ffiutil or not ffiutil.runInSubProcess then
        callback(nil, "not_started")
        return
    end

    local called, pid, read_fd = pcall(ffiutil.runInSubProcess, function(_, child_write_fd)
        local ok, result, err = pcall(task)
        if not ok then
            logger.warn("BookOfAnswers: update worker failed", tostring(result))
            result, err = nil, "network_error"
        elseif not result then
            logger.warn("BookOfAnswers: update request failed", tostring(err or "network_error"))
        end
        if type(result) ~= "string" then
            result = "ERR\n" .. tostring(err or "network_error"):gsub("[^%w_]", "_")
        end
        ffiutil.writeToFD(child_write_fd, result, true)
    end, true)

    if not called or not pid then
        logger.warn("BookOfAnswers: cannot start update worker", tostring(read_fd or pid))
        callback(nil, "not_started")
        return
    end

    local worker = { deadline = workerNow() + timeout }
    active_worker = worker
    if UIManager.preventStandby then
        UIManager:preventStandby()
    end

    local function poll()
        if active_worker ~= worker then
            return
        end
        if not ffiutil.isSubProcessDone(pid) then
            worker.timed_out = worker.timed_out or workerNow() >= worker.deadline
            if worker.cancelled or worker.timed_out then
                ffiutil.terminateSubProcess(pid)
            end
            UIManager:scheduleIn(POLL_INTERVAL, poll)
            return
        end

        active_worker = nil
        if UIManager.allowStandby then
            UIManager:allowStandby()
        end
        if worker.cancelled then
            callback(nil, "cancelled")
            return
        end

        local read_ok, response = pcall(ffiutil.readAllFromFD, read_fd)
        local err = read_ok and type(response) == "string" and response:match("^ERR\n([%w_]+)$")
        if worker.timed_out then
            callback(nil, "timeout")
        elseif not read_ok or type(response) ~= "string" then
            callback(nil, "network_error")
        elseif err then
            callback(nil, err)
        else
            callback(response)
        end
    end

    worker.cancel = function()
        if worker.cancelled then
            return
        end
        worker.cancelled = true
        if UIManager.unschedule then
            UIManager:unschedule(poll)
        end
        poll()
    end

    UIManager:scheduleIn(POLL_INTERVAL, poll)
end

local function updateMessage(self, message)
    if self._stopped then
        return
    end
    UIManager:show(InfoMessage:new{
        text = message,
        timeout = 4,
    })
end

local function updateFailureMessage(err, checking)
    if err == "cancelled" then
        return checking and _("更新检查已取消") or _("更新已取消")
    end
    if err == "timeout" then
        return _("连接 GitHub 超时，请检查网络后重试")
    end
    if err == "http_403" or err == "http_429" then
        return _("GitHub 暂时限流，请稍后再试")
    end
    if err == "http_404" then
        return _("尚未在 GitHub 发现正式发布版本")
    end
    if err == "tls_error" or err == "tls_unavailable" or err == "tls_hostname_mismatch" then
        return _("GitHub TLS 连接失败，请检查设备系统时间和网络后重试")
    end
    if err == "redirect_error" then
        return _("GitHub 下载跳转异常，当前版本未更改")
    end
    if err == "network_error" or err == "network_unavailable" then
        return _("无法连接 GitHub，请确认网络能访问 GitHub 后重试")
    end
    if err == "response_too_large" then
        return _("GitHub 返回内容超出大小限制，当前版本未更改")
    end
    if err == "package_size_mismatch" then
        return _("安装包大小校验失败，当前版本未更改")
    end
    if err == "cannot_write_package" then
        return _("无法保存安装包，请检查插件目录空间和权限")
    end
    if err == "invalid_release" or err == "invalid_version" or err == "missing_asset"
        or err == "invalid_asset_size" or err == "invalid_asset_id" or err == "invalid_asset_digest"
    then
        return _("GitHub 发布信息或安装包无效，当前版本未更改")
    end
    if err == "package_digest_mismatch" then
        return _("安装包 SHA-256 校验失败，当前版本未更改")
    end
    if err == "package_digest_failed" then
        return _("无法校验安装包 SHA-256，当前版本未更改")
    end
    local status = type(err) == "string" and err:match("^http_(%d+)$")
    if status then
        return _("GitHub 返回 HTTP ") .. status .. (checking and "" or _("，下载未完成"))
    end
    return checking and _("检查更新失败，请确认网络能访问 GitHub 后重试")
        or _("更新下载失败，请确认网络能访问 GitHub 后重试")
end

local BookOfAnswers = WidgetContainer:extend{
    name = "bookofanswers",
    is_doc_only = false,
}

function BookOfAnswers:init()
    self.quote_manager = QuoteManager:new{
        plugin_dir = PLUGIN_DIR,
    }
    self.current_card = nil
    self._stopped = false
    self._full_refresh_fallback = true
    self._card_style_fallback = "calendar"

    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
end

function BookOfAnswers:onCloseWidget()
    self._stopped = true
    if self.current_card then
        UIManager:close(self.current_card)
        self.current_card = nil
    end
end

function BookOfAnswers:stopPlugin()
    self:onCloseWidget()
    if active_worker then
        active_worker.cancel()
    end
end

function BookOfAnswers:onDispatcherRegisterActions()
    Dispatcher:registerAction("open_book_of_answers", {
        category = "none",
        event = "ShowBookOfAnswers",
        title = _("翻开《答案之书》"),
        general = true,
    })
end

function BookOfAnswers:getCardStyle()
    if G_reader_settings and G_reader_settings.readSetting then
        local saved = G_reader_settings:readSetting(SETTING_CARD_STYLE)
        if type(saved) == "string" and VALID_CARD_STYLES[saved] then
            return saved
        end
    end
    return self._card_style_fallback
end

function BookOfAnswers:setCardStyle(style)
    if not VALID_CARD_STYLES[style] then
        return false
    end
    self._card_style_fallback = style
    if G_reader_settings and G_reader_settings.saveSetting then
        G_reader_settings:saveSetting(SETTING_CARD_STYLE, style)
        if G_reader_settings.flush then
            G_reader_settings:flush()
        end
    end
    if self.current_card then
        self.current_card:setCardStyle(style)
    end
    return true
end

function BookOfAnswers:isFullRefreshEnabled()
    if G_reader_settings and G_reader_settings.isNilOrTrue then
        return G_reader_settings:isNilOrTrue(SETTING_FULL_REFRESH)
    end
    if G_reader_settings and G_reader_settings.readSetting then
        local val = G_reader_settings:readSetting(SETTING_FULL_REFRESH)
        if val ~= nil then
            return val and true or false
        end
        return true
    end
    return self._full_refresh_fallback
end

function BookOfAnswers:toggleFullRefresh()
    local next_val = not self:isFullRefreshEnabled()
    self._full_refresh_fallback = next_val
    if G_reader_settings and G_reader_settings.saveSetting then
        G_reader_settings:saveSetting(SETTING_FULL_REFRESH, next_val)
        if G_reader_settings.flush then
            G_reader_settings:flush()
        end
    end
    if self.current_card then
        self.current_card.full_refresh = next_val
    end
end

function BookOfAnswers:rescanHighlights()
    local count = self.quote_manager:scanBookHighlights(self.ui, true)
    local msg
    if count > 0 then
        msg = string.format(_("书库划线扫描完成，共收录 %d 条读书划线。"), count)
    else
        msg = _("书库划线扫描完成，暂未发现符合长度（4~140字）的读书划线；处于「仅我的读书划线」模式时将自动回退至经典词库。")
    end
    UIManager:show(InfoMessage:new{
        text = msg,
        timeout = 3,
    })
end

function BookOfAnswers:checkForUpdate()
    if self._stopped then
        return
    end
    if active_worker then
        updateMessage(self, _("在线更新任务正在进行中，请稍后再试"))
        return
    end
    if not networkIsConnected() then
        updateMessage(self, _("网络未连接，请联网后重试"))
        return
    end
    if not json or not ConfirmBox then
        updateMessage(self, _("当前环境不支持在线更新"))
        return
    end

    updateMessage(self, _("正在检查《答案之书》更新…"))
    runUpdateWorker(self, UPDATE_CHECK_TIMEOUT, function()
        local body, fetch_error = Updater.fetch(Updater.RELEASE_API, UPDATE_MAX_RESPONSE_SIZE, false)
        if not body then
            return nil, fetch_error
        end
        local decoded, release = pcall(json.decode, body)
        if not decoded then
            return nil, "invalid_release"
        end
        local update, reason = Updater.releaseToInstall(release, Updater.VERSION)
        if reason == "up_to_date" then
            return "CURRENT"
        end
        if not update then
            return nil, reason or "invalid_release"
        end
        local encoded_ok, encoded = pcall(json.encode, update)
        if not encoded_ok or type(encoded) ~= "string" then
            return nil, "invalid_release"
        end
        return "UPDATE\n" .. encoded
    end, function(result, err)
        if self._stopped then
            return
        end
        if not result then
            updateMessage(self, updateFailureMessage(err, true))
            return
        end
        if result == "CURRENT" then
            updateMessage(self, _("《答案之书》已是最新版 v") .. Updater.VERSION)
            return
        end
        local encoded = result:match("^UPDATE\n(.+)$")
        local decoded, plan = pcall(json.decode, encoded or "")
        if not decoded or type(plan) ~= "table" then
            updateMessage(self, _("GitHub 返回的更新信息无法读取"))
            return
        end
        local update = Updater.releaseToInstall({
            tag_name = plan.tag,
            assets = {
                {
                    name = plan.name,
                    url = plan.url,
                    size = plan.size,
                    id = tonumber(plan.id),
                    digest = "sha256:" .. tostring(plan.digest or ""),
                    state = "uploaded",
                },
            },
        }, Updater.VERSION)
        if not update then
            updateMessage(self, _("没有找到可用的正式安装包，请稍后再试"))
            return
        end
        UIManager:show(ConfirmBox:new{
            text = _("发现《答案之书》新版本 v") .. update.version
                .. "\n" .. _("当前版本：v") .. Updater.VERSION
                .. "\n\n" .. _("更新会保留自定义语录与本地歌词文件，安装后需要重启 KOReader。现在继续吗？"),
            ok_text = _("下载并安装"),
            cancel_text = _("稍后"),
            ok_callback = function()
                self:downloadUpdate(update)
            end,
        })
    end)
end

function BookOfAnswers:downloadUpdate(update)
    if self._stopped then
        return
    end
    if active_worker then
        updateMessage(self, _("在线更新任务正在进行中，请稍后再试"))
        return
    end
    if not networkIsConnected() then
        updateMessage(self, _("网络未连接，请联网后重试"))
        return
    end

    local stage_dir = createUpdateStage(self)
    if not stage_dir then
        updateMessage(self, _("无法创建更新临时目录，请检查插件目录权限"))
        return
    end
    local zip_path = stage_dir .. "/update.zip"
    updateMessage(self, _("正在下载《答案之书》 v") .. update.version)

    runUpdateWorker(self, UPDATE_DOWNLOAD_TIMEOUT, function()
        local data, fetch_error = Updater.fetch(
            update.url,
            math.min(Updater.MAX_PACKAGE_SIZE, update.size),
            true
        )
        if not data then
            return nil, fetch_error
        end
        if #data ~= update.size then
            return nil, "package_size_mismatch"
        end
        local hash_ok, digest = pcall(function()
            return require("ffi/sha2").sha256(data)
        end)
        if not hash_ok or type(digest) ~= "string" then
            return nil, "package_digest_failed"
        end
        if digest:lower() ~= update.digest then
            return nil, "package_digest_mismatch"
        end
        local file = io.open(zip_path, "wb")
        if not file then
            return nil, "cannot_write_package"
        end
        local written = file:write(data)
        local close_ok = file:close()
        if not written or not close_ok then
            os.remove(zip_path)
            return nil, "cannot_write_package"
        end
        return "ok"
    end, function(result, err)
        if not result then
            Updater.cleanup(stage_dir)
            if not self._stopped then
                updateMessage(self, updateFailureMessage(err, false))
            end
            return
        end
        if self._stopped then
            Updater.cleanup(stage_dir)
            return
        end

        local extracted_call, extracted, extract_error = pcall(
            Updater.extractPackage,
            zip_path,
            stage_dir,
            update.version
        )
        if not extracted_call then
            extracted, extract_error = false, "invalid_archive"
        end
        if not extracted then
            Updater.cleanup(stage_dir)
            logger.warn("BookOfAnswers: update package validation failed", tostring(extract_error))
            updateMessage(self, _("更新包校验失败，当前版本未更改"))
            return
        end

        local install_call, installed, install_error = pcall(
            Updater.install,
            pluginPath(self),
            stage_dir,
            ffiutil and ffiutil.copyFile
        )
        if not install_call then
            logger.warn("BookOfAnswers: unexpected update installation error", tostring(installed))
            updateMessage(self, _("安装时发生意外错误，备份保留在：") .. stage_dir)
            return
        end
        if not installed then
            logger.warn("BookOfAnswers: update installation failed", tostring(install_error))
            if install_error == "rollback_incomplete" then
                updateMessage(self, _("自动回滚未完成，备份保留在：") .. stage_dir)
            else
                Updater.cleanup(stage_dir)
                updateMessage(self, _("更新安装失败，当前版本已恢复"))
            end
            return
        end

        Updater.cleanup(stage_dir)
        UIManager:show(ConfirmBox:new{
            text = _("《答案之书》已更新到 v") .. update.version .. "\n\n" .. _("重启 KOReader 后生效。现在重启吗？"),
            ok_text = _("现在重启"),
            cancel_text = _("稍后"),
            ok_callback = function()
                if UIManager.restartKOReader then
                    UIManager:restartKOReader()
                else
                    updateMessage(self, _("请完全退出并重新打开 KOReader 以启用更新"))
                end
            end,
        })
    end)
end

function BookOfAnswers:onShowBookOfAnswers()
    if self.current_card then
        self.current_card.full_refresh = self:isFullRefreshEnabled()
        self.current_card.card_style = self:getCardStyle()
        self.current_card:flipNext()
        return true
    end

    local quote = self.quote_manager:drawNext(self.ui)
    local card
    card = AnswerCardWidget:new{
        quote = quote,
        card_style = self:getCardStyle(),
        full_refresh = self:isFullRefreshEnabled(),
        onNextAnswer = function()
            return self.quote_manager:drawNext(self.ui)
        end,
        onCloseCallback = function()
            if self.current_card == card then
                self.current_card = nil
            end
        end,
    }

    self.current_card = card
    UIManager:show(card)
    return true
end

function BookOfAnswers:addToMainMenu(menu_items)
    menu_items.book_of_answers = {
        text = _("答案之书"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("翻开一页（随机抽卡）"),
                keep_menu_open = false,
                callback = function()
                    UIManager:nextTick(function()
                        self:onShowBookOfAnswers()
                    end)
                end,
            },
            {
                text = _("卡片样式"),
                sub_item_table = {
                    {
                        text = _("白底日期卡（默认）"),
                        radio = true,
                        checked_func = function()
                            return self:getCardStyle() == "calendar"
                        end,
                        callback = function()
                            self:setCardStyle("calendar")
                        end,
                    },
                    {
                        text = _("纯色深灰卡"),
                        radio = true,
                        checked_func = function()
                            return self:getCardStyle() == "dark"
                        end,
                        callback = function()
                            self:setCardStyle("dark")
                        end,
                    },
                },
            },
            {
                text = _("抽卡来源模式"),
                sub_item_table = {
                    {
                        text = _("混合模式"),
                        radio = true,
                        checked_func = function()
                            return self.quote_manager:getMode() == "mixed"
                        end,
                        callback = function()
                            self.quote_manager:setMode("mixed")
                        end,
                    },
                    {
                        text = _("仅经典答案"),
                        radio = true,
                        checked_func = function()
                            return self.quote_manager:getMode() == "classic"
                        end,
                        callback = function()
                            self.quote_manager:setMode("classic")
                        end,
                    },
                    {
                        text = _("仅我的读书划线"),
                        radio = true,
                        checked_func = function()
                            return self.quote_manager:getMode() == "highlights"
                        end,
                        callback = function()
                            self.quote_manager:setMode("highlights")
                        end,
                    },
                    {
                        text = _("摇滚歌词"),
                        radio = true,
                        checked_func = function()
                            return self.quote_manager:getMode() == "rock"
                        end,
                        callback = function()
                            self.quote_manager:setMode("rock")
                        end,
                    },
                },
            },
            {
                text = _("重新扫描书库划线"),
                keep_menu_open = true,
                callback = function()
                    self:rescanHighlights()
                end,
            },
            {
                text = _("开启翻页全刷仪式感"),
                checked_func = function()
                    return self:isFullRefreshEnabled()
                end,
                callback = function()
                    self:toggleFullRefresh()
                end,
                separator = true,
            },
            {
                text_func = function()
                    return string.format(_("检查在线更新（v%s）"), Updater.VERSION)
                end,
                callback = function()
                    self:checkForUpdate()
                end,
            },
        },
    }
end

return BookOfAnswers
