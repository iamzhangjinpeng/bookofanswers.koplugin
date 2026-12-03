-- Online release updater for bookofanswers.koplugin.
-- Design inspired by yiyan.koplugin: manual check, verified TLS, Release Asset API,
-- SHA-256 verification, allowlisted archive extraction, atomic backup & rollback.

local Updater = {
    VERSION = "1.1.1",
    PLUGIN_DIR_NAME = "bookofanswers.koplugin",
    REPO = "iamzhangjinpeng/bookofanswers.koplugin",
    RELEASE_API = "https://api.github.com/repos/iamzhangjinpeng/bookofanswers.koplugin/releases/latest",
    RELEASE_ASSET_API_BASE = "https://api.github.com/repos/iamzhangjinpeng/bookofanswers.koplugin/releases/assets/",
    MAX_PACKAGE_SIZE = 2 * 1024 * 1024,
}

-- Managed core plugin files required in every release archive.
-- Additional managed data modules matching data/[A-Za-z0-9_-]+.lua are also
-- permitted automatically so future releases can split quote/lyrics datasets
-- cleanly. User-authored .txt files (custom_quotes.txt, rock_lyrics.txt) are
-- never overwritten during online updates.
Updater.FILES = {
    "main.lua",
    "quote_manager.lua",
    "answer_card_widget.lua",
    "updater.lua",
    "_meta.lua",
    "data/default_answers.lua",
}

-- Optional template files permitted in release archives (for fresh manual installs).
-- During online update, these are only copied if the target file does not yet exist.
Updater.OPTIONAL_SEED_FILES = {
    "data/custom_quotes.txt",
    "data/rock_lyrics.txt",
}

-- Install dependencies before main.lua, which loads them on startup.
Updater.INSTALL_ORDER = {
    "data/default_answers.lua",
    "quote_manager.lua",
    "answer_card_widget.lua",
    "updater.lua",
    "main.lua",
    "_meta.lua",
}

Updater.LUA_FILES = {
    "data/default_answers.lua",
    "quote_manager.lua",
    "answer_card_widget.lua",
    "updater.lua",
    "main.lua",
    "_meta.lua",
}

local function parseVersion(version)
    if type(version) ~= "string" or #version > 32 then
        return nil
    end
    version = version:gsub("^v", "")
    local major, minor, patch = version:match("^(%d+)%.(%d+)%.(%d+)$")
    major, minor, patch = tonumber(major), tonumber(minor), tonumber(patch)
    if not major or not minor or not patch
        or major > 1000000 or minor > 1000000 or patch > 1000000
    then
        return nil
    end
    return { major, minor, patch }
end

function Updater.isNewer(candidate, installed)
    local left, right = parseVersion(candidate), parseVersion(installed)
    if not left or not right then
        return false
    end
    for i = 1, 3 do
        if left[i] ~= right[i] then
            return left[i] > right[i]
        end
    end
    return false
end

function Updater.releaseToInstall(release, installed_version)
    if type(release) ~= "table" or release.draft or release.prerelease then
        return nil, "invalid_release"
    end
    local tag = release.tag_name
    local version = type(tag) == "string" and tag:match("^v(%d+%.%d+%.%d+)$")
    if not version or not parseVersion(version) then
        return nil, "invalid_version"
    end
    if not Updater.isNewer(version, installed_version) then
        return nil, "up_to_date"
    end

    local expected_name = Updater.PLUGIN_DIR_NAME .. "-v" .. version .. "-install.zip"
    local assets = release.assets
    if type(assets) ~= "table" or type(assets[1]) ~= "table" then
        return nil, "missing_asset"
    end

    for _, asset in ipairs(assets) do
        if type(asset) == "table" and asset.name == expected_name then
            local size = tonumber(asset.size)
            if not size or size % 1 ~= 0 or size <= 0 or size > Updater.MAX_PACKAGE_SIZE then
                return nil, "invalid_asset_size"
            end
            local id = asset.id
            if type(id) ~= "number" or id % 1 ~= 0 or id <= 0 or id >= 2 ^ 53 then
                return nil, "invalid_asset_id"
            end
            local asset_id = string.format("%.0f", id)
            local asset_url = Updater.RELEASE_ASSET_API_BASE .. asset_id
            if asset.url ~= asset_url then
                return nil, "missing_asset"
            end
            local digest = type(asset.digest) == "string" and asset.digest:match("^sha256:(%x+)$")
            if not digest or #digest ~= 64 then
                return nil, "invalid_asset_digest"
            end
            if asset.state ~= "uploaded" then
                return nil, "missing_asset"
            end
            return {
                version = version,
                tag = tag,
                name = expected_name,
                url = asset_url,
                size = size,
                id = asset_id,
                digest = digest:lower(),
            }
        end
    end

    return nil, "missing_asset"
end

local function hostMatches(cert, host)
    if cert and cert.checkhost then
        return cert:checkhost(host) == true
    end
    local ok, extensions = pcall(function()
        return cert and cert:extensions()
    end)
    local names = ok and extensions and extensions["2.5.29.17"]
    local wildcard = host:gsub("^[^.]+", "*", 1)
    for _, name in ipairs(names and names.dNSName or {}) do
        name = name:lower()
        if name == host or name == wildcard then
            return true
        end
    end
    return false
end

local function allowedHost(host, path, asset)
    if not asset then
        return host == "api.github.com"
            and path == "/repos/" .. Updater.REPO .. "/releases/latest"
    end
    if host == "api.github.com" then
        local repo_pattern = Updater.REPO:gsub("([%.%-])", "%%%1")
        return path:match("^/repos/" .. repo_pattern .. "/releases/assets/%d+$") ~= nil
    end
    return host == "release-assets.githubusercontent.com"
        or host == "objects.githubusercontent.com"
end

-- KOReader's default socket.http setup can inherit a proxy that LuaSec cannot
-- tunnel through. Use verified TLS directly and validate the peer for every hop.
function Updater.fetch(url, limit, asset)
    if type(url) ~= "string" or type(limit) ~= "number" or limit <= 0 then
        return nil, "invalid_request"
    end
    local http_ok, http = pcall(require, "socket.http")
    local https_ok, https = pcall(require, "ssl.https")
    if not http_ok or not http or not https_ok or not https then
        return nil, "tls_unavailable"
    end
    local socketutil_ok, socketutil = pcall(require, "socketutil")
    if not socketutil_ok or not socketutil then
        return nil, "network_unavailable"
    end
    local timeout_ok = pcall(socketutil.set_timeout, socketutil, 8, 18)
    if not timeout_ok then
        return nil, "network_unavailable"
    end
    local tls_ok, tls = pcall(https.tcp, { verify = "peer", cafile = "./data/ca-bundle.crt" })
    if not tls_ok or type(tls) ~= "function" then
        return nil, "tls_unavailable"
    end

    http.PROXY = nil
    for _ = 1, 4 do
        local host, port, path = url:match("^https://([%w%.%-]+)(:%d*)(/[^%s%c]*)$")
        if not host then
            host, path = url:match("^https://([%w%.%-]+)(/[^%s%c]*)$")
            port = nil
        end
        if port and port ~= "" and port ~= ":443" then
            return nil, "redirect_error"
        end
        if not host or not allowedHost(host:lower(), path, asset == true) then
            return nil, "redirect_error"
        end
        host = host:lower()
        local chunks, size, sink_error = {}, 0, nil
        local ok, code, headers = http.request{
            url = "https://" .. host .. ":443" .. path,
            method = "GET",
            redirect = false,
            headers = {
                ["User-Agent"] = "KOReader-" .. Updater.PLUGIN_DIR_NAME .. "/" .. Updater.VERSION,
                Accept = asset and "application/octet-stream" or "application/vnd.github+json",
                ["X-GitHub-Api-Version"] = "2022-11-28",
            },
            create = function()
                local connection = tls()
                local connect = connection.connect
                function connection:connect(peer, port)
                    local connected, err = connect(self, peer, port)
                    if not connected then
                        return nil, err
                    end
                    if peer ~= host or not hostMatches(self:getpeercertificate(), host) then
                        self:close()
                        return nil, "TLS hostname mismatch"
                    end
                    return connected
                end
                return connection
            end,
            sink = function(chunk, err)
                if err then
                    sink_error = err
                    return nil, err
                end
                if chunk then
                    size = size + #chunk
                    if size > limit then
                        sink_error = "response_too_large"
                        return nil, sink_error
                    end
                    chunks[#chunks + 1] = chunk
                end
                return 1
            end,
        }
        if not ok then
            if sink_error then
                return nil, sink_error
            end
            local transport_error = tostring(code or ""):lower()
            if transport_error:find("hostname mismatch", 1, true) then
                return nil, "tls_hostname_mismatch"
            end
            if transport_error:find("tls", 1, true) or transport_error:find("certificate", 1, true) then
                return nil, "tls_error"
            end
            if transport_error:find("timeout", 1, true) or transport_error:find("timed out", 1, true) then
                return nil, "timeout"
            end
            return nil, "network_error"
        end
        local status = tonumber(code)
        if status == 200 then
            return table.concat(chunks)
        end
        if not asset or (status ~= 301 and status ~= 302 and status ~= 303 and status ~= 307 and status ~= 308)
            or not headers or type(headers.location) ~= "string"
        then
            return nil, "http_" .. tostring(code or "error")
        end
        url = headers.location
    end
    return nil, "redirect_error"
end

local function filePath(root, relative)
    return root .. "/" .. relative
end

local function readFile(path)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local data = file:read("*a")
    file:close()
    return data
end

local function cleanupArchive(archive)
    pcall(function()
        archive:close()
    end)
end

-- Strict allowlist for additional managed Lua data modules under data/
-- (single directory level, ASCII letters/digits/underscore/hyphen only, no dotfiles or traversal).
local function isSafeDynamicDataLua(relative)
    if type(relative) ~= "string" then
        return false
    end
    return relative:match("^data/[%w_%-]+%.lua$") ~= nil
end

local function listDynamicDataLua(lfs, root_dir, exclude_set)
    local extras = {}
    local data_dir = filePath(root_dir, "data")
    if lfs.symlinkattributes(data_dir, "mode") ~= "directory" then
        return extras
    end
    local ok, iter, dir_obj = pcall(lfs.dir, data_dir)
    if not ok then
        return extras
    end
    for entry in iter, dir_obj do
        if entry ~= "." and entry ~= ".." then
            local relative = "data/" .. entry
            if isSafeDynamicDataLua(relative) and not (exclude_set and exclude_set[relative]) then
                if lfs.symlinkattributes(filePath(data_dir, entry), "mode") == "file" then
                    extras[#extras + 1] = relative
                end
            end
        end
    end
    table.sort(extras)
    return extras
end

function Updater.extractPackage(zip_path, stage_dir, expected_version)
    local lfs = require("libs/libkoreader-lfs")
    local util = require("util")
    local ok, Archiver = pcall(require, "ffi/archiver")
    if not ok or not Archiver or not Archiver.Reader then
        return false, "archive_reader_unavailable"
    end

    local reader_ok, archive = pcall(function()
        return Archiver.Reader:new()
    end)
    if not reader_ok or not archive then
        return false, "archive_reader_unavailable"
    end
    local opened_ok, opened = pcall(function()
        return archive:open(zip_path)
    end)
    if not opened_ok or not opened then
        local err = archive.err or "invalid_archive"
        cleanupArchive(archive)
        return false, err
    end

    local root_name = Updater.PLUGIN_DIR_NAME
    local root_prefix = root_name .. "/"
    local allowed_dirs = {
        [root_name] = true,
        [root_prefix] = true,
        [root_name .. "/data"] = true,
        [root_name .. "/data/"] = true,
    }
    local expected = {}
    local core_set = {}
    for _, relative in ipairs(Updater.FILES) do
        expected[root_prefix .. relative] = relative
        core_set[relative] = true
    end
    for _, relative in ipairs(Updater.OPTIONAL_SEED_FILES) do
        expected[root_prefix .. relative] = relative
    end

    local seen, extra_data_lua, total_size, extract_error = {}, {}, 0, nil
    local iterate_ok = pcall(function()
        for entry in archive:iterate() do
            local path = entry and entry.path
            if allowed_dirs[path] then
                if entry.mode == "file" then
                    extract_error = "unexpected_archive_entry"
                    break
                end
            else
                local relative = expected[path]
                local is_dynamic_lua = false
                if not relative and type(path) == "string" and path:sub(1, #root_prefix) == root_prefix then
                    local cand = path:sub(#root_prefix + 1)
                    if isSafeDynamicDataLua(cand) then
                        relative = cand
                        is_dynamic_lua = true
                    end
                end
                local size = tonumber(entry.size)
                if not relative or entry.mode ~= "file" or seen[relative]
                    or not size or size <= 0 or size > Updater.MAX_PACKAGE_SIZE
                then
                    extract_error = "unexpected_archive_entry"
                    break
                end
                total_size = total_size + size
                if total_size > Updater.MAX_PACKAGE_SIZE then
                    extract_error = "package_too_large"
                    break
                end
                local destination = filePath(stage_dir, root_prefix .. relative)
                local parent = destination:match("^(.*)/[^/]+$")
                util.makePath(parent)
                local extracted_ok, extracted = pcall(archive.extractToPath, archive, path, destination)
                if lfs.symlinkattributes(parent, "mode") ~= "directory" or not extracted_ok or not extracted then
                    extract_error = archive.err or "extract_failed"
                    break
                end
                seen[relative] = true
                if is_dynamic_lua and not core_set[relative] then
                    extra_data_lua[#extra_data_lua + 1] = relative
                end
            end
        end
    end)
    cleanupArchive(archive)
    if not iterate_ok then
        return false, "invalid_archive"
    end
    if extract_error then
        return false, extract_error
    end

    for _, relative in ipairs(Updater.INSTALL_ORDER) do
        if not seen[relative] then
            return false, "missing_package_file"
        end
    end

    local staged_root = filePath(stage_dir, root_name)
    local meta = readFile(filePath(staged_root, "_meta.lua"))
    local meta_version = meta and meta:match('[\n%s]version%s*=%s*"([^"]+)"')
    if meta_version ~= expected_version then
        return false, "version_mismatch"
    end

    local updater_src = readFile(filePath(staged_root, "updater.lua"))
    local updater_version = updater_src and updater_src:match('[\n%s]VERSION%s*=%s*"([^"]+)"')
    if updater_version ~= expected_version then
        return false, "version_mismatch"
    end

    for _, relative in ipairs(Updater.LUA_FILES) do
        local ok_load, chunk, err = pcall(loadfile, filePath(staged_root, relative))
        if not ok_load or not chunk then
            return false, err or "invalid_lua_file"
        end
    end
    for _, relative in ipairs(extra_data_lua) do
        local ok_load, chunk, err = pcall(loadfile, filePath(staged_root, relative))
        if not ok_load or not chunk then
            return false, err or "invalid_lua_file"
        end
    end

    return true
end

function Updater.install(plugin_dir, stage_dir, copy_file)
    local lfs = require("libs/libkoreader-lfs")
    local util = require("util")
    if type(copy_file) ~= "function" then
        return false, "copy_unavailable"
    end

    local staged_root = filePath(stage_dir, Updater.PLUGIN_DIR_NAME)
    local backup_root = filePath(stage_dir, "backup")
    util.makePath(backup_root .. "/data")
    if lfs.symlinkattributes(backup_root .. "/data", "mode") ~= "directory" then
        return false, "cannot_create_backup"
    end

    local target_data_dir = filePath(plugin_dir, "data")
    local data_mode = lfs.symlinkattributes(target_data_dir, "mode")
    if data_mode == nil then
        util.makePath(target_data_dir)
        data_mode = lfs.symlinkattributes(target_data_dir, "mode")
    end
    if data_mode ~= "directory" then
        return false, "unsafe_install_path"
    end

    local core_order_set = {}
    for _, relative in ipairs(Updater.INSTALL_ORDER) do
        core_order_set[relative] = true
    end
    -- Install additional data/*.lua files first, then core modules in dependency order.
    local install_list = listDynamicDataLua(lfs, staged_root, core_order_set)
    for _, relative in ipairs(Updater.INSTALL_ORDER) do
        install_list[#install_list + 1] = relative
    end

    local originals = {}
    for _, relative in ipairs(install_list) do
        local destination = filePath(plugin_dir, relative)
        local source = filePath(staged_root, relative)
        local mode = lfs.symlinkattributes(destination, "mode")
        if (mode and mode ~= "file") or lfs.symlinkattributes(source, "mode") ~= "file" then
            return false, "unsafe_install_path"
        end
        originals[relative] = mode == "file"
        if originals[relative] then
            local backup = filePath(backup_root, relative)
            local parent = backup:match("^(.*)/[^/]+$")
            util.makePath(parent)
            local called, result = pcall(copy_file, destination, backup)
            if not called or (result ~= nil and result ~= true)
                or lfs.symlinkattributes(backup, "mode") ~= "file"
                or readFile(backup) ~= readFile(destination)
            then
                return false, "cannot_backup_install"
            end
        end
    end

    local touched = {}
    local install_error
    for _, relative in ipairs(install_list) do
        local destination = filePath(plugin_dir, relative)
        local source = filePath(staged_root, relative)
        if originals[relative] and not os.remove(destination) then
            install_error = "cannot_replace_install"
            break
        end
        touched[relative] = true
        if not os.rename(source, destination) then
            install_error = "cannot_replace_install"
            break
        end
    end

    if install_error then
        local rollback_failed = false
        for i = #install_list, 1, -1 do
            local relative = install_list[i]
            if touched[relative] then
                local destination = filePath(plugin_dir, relative)
                os.remove(destination)
                if originals[relative] then
                    local backup = filePath(backup_root, relative)
                    local called, result = pcall(copy_file, backup, destination)
                    if not called or (result ~= nil and result ~= true)
                        or readFile(destination) ~= readFile(backup)
                    then
                        rollback_failed = true
                    end
                end
            end
        end
        return false, rollback_failed and "rollback_incomplete" or install_error
    end

    -- Preserve user-authored seed files (.txt): only copy if missing on disk.
    for _, relative in ipairs(Updater.OPTIONAL_SEED_FILES) do
        local source = filePath(staged_root, relative)
        local destination = filePath(plugin_dir, relative)
        if lfs.symlinkattributes(source, "mode") == "file"
            and lfs.symlinkattributes(destination, "mode") == nil
        then
            os.rename(source, destination)
        end
    end

    return true
end

function Updater.cleanup(stage_dir)
    local lfs = require("libs/libkoreader-lfs")
    local root_name = Updater.PLUGIN_DIR_NAME
    local staged_root = filePath(stage_dir, root_name)
    local backup_root = filePath(stage_dir, "backup")
    os.remove(filePath(stage_dir, "update.zip"))
    for _, relative in ipairs(Updater.FILES) do
        os.remove(filePath(staged_root, relative))
        os.remove(filePath(backup_root, relative))
    end
    for _, relative in ipairs(Updater.OPTIONAL_SEED_FILES) do
        os.remove(filePath(staged_root, relative))
        os.remove(filePath(backup_root, relative))
    end
    for _, relative in ipairs(listDynamicDataLua(lfs, staged_root, nil)) do
        os.remove(filePath(staged_root, relative))
    end
    for _, relative in ipairs(listDynamicDataLua(lfs, backup_root, nil)) do
        os.remove(filePath(backup_root, relative))
    end
    pcall(lfs.rmdir, filePath(staged_root, "data"))
    pcall(lfs.rmdir, staged_root)
    pcall(lfs.rmdir, filePath(backup_root, "data"))
    pcall(lfs.rmdir, backup_root)
    pcall(lfs.rmdir, stage_dir)
end

return Updater
