local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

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

local SETTING_FULL_REFRESH = "bookofanswers_full_refresh"
local SETTING_CARD_STYLE = "bookofanswers_card_style"

local VALID_CARD_STYLES = {
    calendar = true,
    dark = true,
}

local BookOfAnswers = WidgetContainer:extend{
    name = "bookofanswers",
    is_doc_only = false,
}

function BookOfAnswers:init()
    self.quote_manager = QuoteManager:new{
        plugin_dir = PLUGIN_DIR,
    }
    self.current_card = nil
    self._full_refresh_fallback = true
    self._card_style_fallback = "calendar"

    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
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
        msg = _("书库划线扫描完成，暂未发现符合长度（4~140字）的读书划线，抽卡时将自动回退至经典词库。")
    end
    UIManager:show(InfoMessage:new{
        text = msg,
        timeout = 3,
    })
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
                text = _("翻开一页（抽取答案）"),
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
            },
        },
    }
end

return BookOfAnswers
