local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
if not ok_lfs then
    ok_lfs, lfs = pcall(require, "lfs")
    if not ok_lfs then
        lfs = nil
    end
end

local ok_ds, DataStorage = pcall(require, "datastorage")
if not ok_ds then
    DataStorage = nil
end

local ok_docsettings, DocSettings = pcall(require, "docsettings")
if not ok_docsettings then
    DocSettings = nil
end

local ok_logger, logger = pcall(require, "logger")
if not ok_logger then
    logger = {
        dbg = function() end,
        info = function() end,
        warn = function() end,
        err = function() end,
    }
end

local PLUGIN_DIR = debug.getinfo(1, "S").source:match("@?(.*/)") or "./"

local SETTING_MODE = "bookofanswers_mode"
local SETTING_DECK_STATE = "bookofanswers_deck_state"

local VALID_MODES = {
    mixed = true,
    classic = true,
    highlights = true,
    rock = true,
}

local MIN_HIGHLIGHT_CHARS = 4
local MAX_HIGHLIGHT_CHARS = 140
local MAX_SCAN_DEPTH = 10
local MAX_DIRS_VISITED = 4000

local SKIP_ROOT_DIRS = {
    ["/proc"] = true,
    ["/sys"] = true,
    ["/dev"] = true,
    ["/etc"] = true,
    ["/usr"] = true,
    ["/lib"] = true,
    ["/bin"] = true,
    ["/sbin"] = true,
    ["/var"] = true,
    ["/tmp"] = true,
    ["/run"] = true,
}

local CUSTOM_QUOTES_TEMPLATE = table.concat({
    "# 《答案之书》自定义扩展语录",
    "# 每行一条语录，以 # 或 // 开头的行为注释，空行会被自动忽略。",
    "# 支持以下格式：",
    "#   1. 纯文本单行：慢慢来，比较快。",
    "#   2. 中英双语（以 | 分隔）：慢慢来，比较快。 | Going slowly is the faster way.",
    "#   3. 指定出处（可选第三段）：慢慢来，比较快。 | Going slowly is the faster way. | 随笔",
    "#",
    "# 在下方添加属于你自己的句子：",
    "",
}, "\n")

local EMERGENCY_FALLBACK_ANSWERS = {
    { zh = "答案不在这一页，继续往前翻。", en = "The answer is not on this page; keep turning.", source = "答案之书", kind = "classic" },
    { zh = "不必急着在今晚做决定。", en = "There is no need to decide tonight.", source = "答案之书", kind = "classic" },
    { zh = "风向正在改变，再等一等。", en = "The wind is shifting; wait a little longer.", source = "答案之书", kind = "classic" },
}

local random_seeded = false
local function ensureRandomSeed()
    if random_seeded then
        return
    end
    random_seeded = true
    local seed = os.time()
    local addr = tonumber(tostring({}):match("0x(%x+)"), 16) or 0
    math.randomseed(seed + addr)
    math.random()
    math.random()
end

local function trim(str)
    if type(str) ~= "string" then
        return ""
    end
    str = str:gsub("\r", "")
    return (str:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function stripBom(str)
    if type(str) ~= "string" then
        return ""
    end
    if str:sub(1, 3) == "\239\187\191" then
        return str:sub(4)
    end
    return str
end

local function utf8Len(str)
    if type(str) ~= "string" then
        return 0
    end
    local _, count = str:gsub("[^\128-\191]", "")
    return count
end

local function normalizeHighlightText(text)
    if type(text) ~= "string" then
        return ""
    end
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    text = text:gsub("[ \t]+", " ")
    text = text:gsub(" *\n *", "\n")
    text = text:gsub("\n\n+", "\n")
    return trim(text)
end

local function formatBookSource(title)
    title = trim(title or "")
    title = title:gsub("^《", ""):gsub("》$", "")
    title = trim(title)
    if title == "" then
        return "读书划线"
    end
    return "《" .. title .. "》"
end

local function titleFromFilename(path)
    if type(path) ~= "string" or path == "" then
        return ""
    end
    local name = path:match("([^/\\]+)$") or path
    name = name:gsub("%.sdr$", "")
    name = name:gsub("%.[^%.]+$", "")
    return trim(name)
end

local function normalizePath(path)
    if type(path) ~= "string" then
        return nil
    end
    path = trim(path)
    if path == "" then
        return nil
    end
    if path ~= "/" then
        path = path:gsub("/+$", "")
    end
    return path
end

local function getParentDir(filepath)
    if type(filepath) ~= "string" then
        return nil
    end
    local dir = filepath:match("^(.+)/[^/]+$")
    return normalizePath(dir)
end

local function pathExists(path)
    if not path or path == "" then
        return false
    end
    if lfs then
        local ok, attr = pcall(lfs.attributes, path)
        return ok and attr ~= nil
    end
    local f = io.open(path, "r")
    if f then
        f:close()
        return true
    end
    return false
end

local function isDirectory(path)
    if not path or path == "" or not lfs then
        return false
    end
    local ok, mode = pcall(lfs.attributes, path, "mode")
    return ok and mode == "directory"
end

local function getFileMtime(path)
    if not path or not lfs then
        return nil
    end
    local ok, mtime = pcall(lfs.attributes, path, "modification")
    if ok then
        return mtime
    end
    return nil
end

local QuoteManager = {}
QuoteManager.__index = QuoteManager

function QuoteManager:new(opts)
    opts = opts or {}
    local o = setmetatable({
        plugin_dir = opts.plugin_dir or PLUGIN_DIR,
        scan_dirs = opts.scan_dirs,
        default_answers = nil,
        rock_lyrics = {},
        custom_quotes = {},
        custom_quotes_mtime = nil,
        custom_rock_lyrics = {},
        custom_rock_lyrics_mtime = nil,
        highlights = {},
        highlights_scanned = false,
        mode = nil,
        deck_queue = {},
        deck_mode = nil,
        deck_pool_size = 0,
        last_drawn_index = nil,
        used_fallback_in_highlights_mode = false,
    }, self)

    o.mode = o:loadSavedMode()
    o:loadDefaultAnswers()
    o:loadCustomQuotes(true)
    o:loadCustomRockLyrics(true)
    return o
end

function QuoteManager:loadSavedMode()
    if G_reader_settings and G_reader_settings.readSetting then
        local saved = G_reader_settings:readSetting(SETTING_MODE)
        if type(saved) == "string" and VALID_MODES[saved] then
            return saved
        end
    end
    return "mixed"
end

function QuoteManager:getMode()
    if not VALID_MODES[self.mode] then
        self.mode = "mixed"
    end
    return self.mode
end

function QuoteManager:setMode(mode)
    if not VALID_MODES[mode] then
        return false
    end
    if self.mode ~= mode then
        self.mode = mode
        if G_reader_settings and G_reader_settings.saveSetting then
            G_reader_settings:saveSetting(SETTING_MODE, mode)
            if G_reader_settings.flush then
                G_reader_settings:flush()
            end
        end
        self:resetDeck()
    end
    return true
end

function QuoteManager:resetDeck()
    self.deck_queue = {}
    self.deck_mode = nil
    self.deck_pool_size = 0
    if G_reader_settings and G_reader_settings.saveSetting then
        G_reader_settings:saveSetting(SETTING_DECK_STATE, nil)
    end
end

function QuoteManager:saveDeckState()
    if not (G_reader_settings and G_reader_settings.saveSetting) then
        return
    end
    G_reader_settings:saveSetting(SETTING_DECK_STATE, {
        mode = self.deck_mode,
        pool_size = self.deck_pool_size,
        queue = self.deck_queue,
    })
end

function QuoteManager:tryRestoreDeckState(mode, pool_size)
    if not (G_reader_settings and G_reader_settings.readSetting) then
        return false
    end
    local state = G_reader_settings:readSetting(SETTING_DECK_STATE)
    if type(state) ~= "table" then
        return false
    end
    if state.mode ~= mode or state.pool_size ~= pool_size then
        return false
    end
    if type(state.queue) ~= "table" or #state.queue == 0 then
        return false
    end

    local validated = {}
    for i = 1, #state.queue do
        local idx = state.queue[i]
        if type(idx) ~= "number" or idx < 1 or idx > pool_size or math.floor(idx) ~= idx then
            return false
        end
        validated[i] = idx
    end

    self.deck_queue = validated
    self.deck_mode = mode
    self.deck_pool_size = pool_size
    return true
end

function QuoteManager:loadDefaultAnswers()
    local filepath = self.plugin_dir .. "data/default_answers.lua"
    local ok, data = pcall(dofile, filepath)
    local results = {}
    local rock_results = {}

    if ok and type(data) == "table" then
        for _, item in ipairs(data) do
            if type(item) == "table" then
                local zh = trim(item.zh or "")
                local en = trim(item.en or "")
                if zh ~= "" or en ~= "" then
                    local kind = (item.kind == "rock") and "rock" or "classic"
                    local default_source = (kind == "rock") and "摇滚歌词" or "答案之书"
                    local entry = {
                        zh = zh ~= "" and zh or en,
                        en = (zh ~= "" and en ~= "") and en or nil,
                        source = trim(item.source or "") ~= "" and trim(item.source) or default_source,
                        kind = kind,
                    }
                    if kind == "rock" then
                        table.insert(rock_results, entry)
                    else
                        table.insert(results, entry)
                    end
                end
            end
        end
    else
        logger.warn("BookOfAnswers: failed to load default_answers.lua:", data)
    end

    if #results == 0 then
        for _, item in ipairs(EMERGENCY_FALLBACK_ANSWERS) do
            table.insert(results, {
                zh = item.zh,
                en = item.en,
                source = item.source,
                kind = "classic",
            })
        end
    end

    self.default_answers = results
    self.rock_lyrics = rock_results
    return results
end

function QuoteManager:ensureCustomQuotesFile(filepath)
    if pathExists(filepath) then
        return true
    end
    local data_dir = self.plugin_dir .. "data"
    if lfs and not isDirectory(data_dir) then
        pcall(lfs.mkdir, data_dir)
    end
    local f, err = io.open(filepath, "w")
    if not f then
        logger.warn("BookOfAnswers: unable to create custom_quotes.txt:", err)
        return false
    end
    f:write(CUSTOM_QUOTES_TEMPLATE)
    f:close()
    return true
end

function QuoteManager:loadCustomQuotes(force)
    local filepath = self.plugin_dir .. "data/custom_quotes.txt"
    self:ensureCustomQuotesFile(filepath)

    local mtime = getFileMtime(filepath)
    if not force and self.custom_quotes_mtime ~= nil and mtime ~= nil and mtime == self.custom_quotes_mtime then
        return self.custom_quotes
    end

    local results = {}
    local f = io.open(filepath, "r")
    if f then
        local line_num = 0
        for raw_line in f:lines() do
            line_num = line_num + 1
            if line_num == 1 then
                raw_line = stripBom(raw_line)
            end
            local line = trim(raw_line)
            if line ~= "" and not line:match("^#") and not line:match("^//") then
                if line:find("|", 1, true) then
                    local parts = {}
                    for part in (line .. "|"):gmatch("(.-)|") do
                        table.insert(parts, trim(part))
                    end
                    local p1 = parts[1] or ""
                    local p2 = parts[2] or ""
                    local p3 = parts[3] or ""

                    local zh = p1 ~= "" and p1 or p2
                    local en = (p1 ~= "" and p2 ~= "") and p2 or nil
                    local source = p3 ~= "" and p3 or "自定义语录"
                    if zh ~= "" then
                        table.insert(results, {
                            zh = zh,
                            en = en,
                            source = source,
                            kind = "custom",
                        })
                    end
                else
                    table.insert(results, {
                        zh = line,
                        en = nil,
                        source = "自定义语录",
                        kind = "custom",
                    })
                end
            end
        end
        f:close()
    end

    local changed = (#results ~= #self.custom_quotes)
    self.custom_quotes = results
    self.custom_quotes_mtime = mtime
    if changed and self.deck_mode ~= "highlights" and self.deck_mode ~= "rock" then
        self:resetDeck()
    end
    return results
end

-- Optional user-managed rock & folk lyrics file (data/rock_lyrics.txt)
-- Line formats:
--   1. Lyric only:             一代人终将老去，但总有人正年轻。
--   2. Lyric | Artist · Song:  一代人终将老去，但总有人正年轻。 | 刺猬 ·《火车驶向云外，梦安魂于九霄》
--   3. Lyric | Sub | Source:   我将整个盛夏都放在你掌心。 | I put my summer in your hand. | 橘子海 ·《夏日漱石》
function QuoteManager:loadCustomRockLyrics(force)
    local filepath = self.plugin_dir .. "data/rock_lyrics.txt"
    if not pathExists(filepath) then
        if #self.custom_rock_lyrics > 0 then
            self.custom_rock_lyrics = {}
            self.custom_rock_lyrics_mtime = nil
            if self.deck_mode == "rock" then
                self:resetDeck()
            end
        end
        return self.custom_rock_lyrics
    end

    local mtime = getFileMtime(filepath)
    if not force and self.custom_rock_lyrics_mtime ~= nil and mtime ~= nil and mtime == self.custom_rock_lyrics_mtime then
        return self.custom_rock_lyrics
    end

    local results = {}
    local f = io.open(filepath, "r")
    if f then
        local line_num = 0
        for raw_line in f:lines() do
            line_num = line_num + 1
            if line_num == 1 then
                raw_line = stripBom(raw_line)
            end
            local line = trim(raw_line)
            if line ~= "" and not line:match("^#") and not line:match("^//") then
                if line:find("|", 1, true) then
                    local parts = {}
                    for part in (line .. "|"):gmatch("(.-)|") do
                        table.insert(parts, trim(part))
                    end
                    local p1 = parts[1] or ""
                    local p2 = parts[2] or ""
                    local p3 = parts[3] or ""
                    if p1 ~= "" then
                        local en, source
                        if #parts >= 3 then
                            en = p2 ~= "" and p2 or nil
                            source = p3 ~= "" and p3 or "摇滚歌词"
                        else
                            en = nil
                            source = p2 ~= "" and p2 or "摇滚歌词"
                        end
                        table.insert(results, {
                            zh = p1,
                            en = en,
                            source = source,
                            kind = "rock",
                        })
                    end
                else
                    table.insert(results, {
                        zh = line,
                        en = nil,
                        source = "摇滚歌词",
                        kind = "rock",
                    })
                end
            end
        end
        f:close()
    end

    local changed = (#results ~= #self.custom_rock_lyrics)
    self.custom_rock_lyrics = results
    self.custom_rock_lyrics_mtime = mtime
    if changed and self.deck_mode == "rock" then
        self:resetDeck()
    end
    return results
end

local function isHighlightAnnotation(ann)
    if type(ann) ~= "table" or type(ann.text) ~= "string" then
        return false
    end
    if ann.drawer ~= nil or ann.pos0 ~= nil or ann.pos1 ~= nil then
        return true
    end
    -- Skip bare KOReader bookmarks (which store page/pageno without drawer or pos0/pos1)
    if ann.page ~= nil or ann.pageno ~= nil then
        return false
    end
    return true
end

local function collectHighlightEntry(results, seen, raw_text, book_title)
    local text = normalizeHighlightText(raw_text)
    if text == "" then
        return
    end
    local char_len = utf8Len(text)
    if char_len < MIN_HIGHLIGHT_CHARS or char_len > MAX_HIGHLIGHT_CHARS then
        return
    end
    if seen[text] then
        return
    end
    seen[text] = true
    table.insert(results, {
        zh = text,
        en = nil,
        source = formatBookSource(book_title),
        kind = "highlight",
    })
end

local function extractHighlightsFromTable(meta, fallback_title, results, seen)
    if type(meta) ~= "table" then
        return
    end

    local book_title = fallback_title
    if type(meta.doc_props) == "table" and type(meta.doc_props.title) == "string" and trim(meta.doc_props.title) ~= "" then
        book_title = meta.doc_props.title
    elseif type(meta.stats) == "table" and type(meta.stats.title) == "string" and trim(meta.stats.title) ~= "" then
        book_title = meta.stats.title
    end

    -- Modern KOReader format: meta.annotations = { [1] = { text = ..., drawer = ... }, ... }
    if type(meta.annotations) == "table" then
        for _, ann in ipairs(meta.annotations) do
            if isHighlightAnnotation(ann) then
                collectHighlightEntry(results, seen, ann.text, book_title)
            end
        end
    end

    -- Legacy KOReader format: meta.highlight = { [page] = { [1] = { text = ... }, ... } }
    if type(meta.highlight) == "table" then
        for _, page_or_item in pairs(meta.highlight) do
            if type(page_or_item) == "table" then
                if type(page_or_item.text) == "string" then
                    collectHighlightEntry(results, seen, page_or_item.text, book_title)
                else
                    for _, hl in pairs(page_or_item) do
                        if type(hl) == "table" and type(hl.text) == "string" then
                            collectHighlightEntry(results, seen, hl.text, book_title)
                        end
                    end
                end
            end
        end
    end
end

function QuoteManager:parseMetadataFile(filepath, fallback_title, results, seen)
    local ok, meta = pcall(dofile, filepath)
    if not ok then
        logger.warn("BookOfAnswers: skipping unreadable metadata file:", filepath, meta)
        return
    end
    if type(meta) ~= "table" then
        return
    end
    extractHighlightsFromTable(meta, fallback_title, results, seen)
end

function QuoteManager:scanSdrDirectory(sdr_dir, results, seen)
    if not lfs or not isDirectory(sdr_dir) then
        return
    end
    local fallback_title = titleFromFilename(sdr_dir)
    local ok, iter, dir_obj = pcall(lfs.dir, sdr_dir)
    if not ok then
        return
    end
    for entry in iter, dir_obj do
        if entry:match("^metadata%..+%.lua$") or entry == "metadata.lua" then
            self:parseMetadataFile(sdr_dir .. "/" .. entry, fallback_title, results, seen)
        end
    end
end

function QuoteManager:collectScanRoots(ui)
    local raw_roots = {}
    local function addRoot(path)
        local norm = normalizePath(path)
        if not norm or norm == "/" or SKIP_ROOT_DIRS[norm] then
            return
        end
        if isDirectory(norm) then
            table.insert(raw_roots, norm)
        end
    end

    if type(self.scan_dirs) == "table" then
        for _, dir in ipairs(self.scan_dirs) do
            addRoot(dir)
        end
    end

    if ui then
        if ui.document and type(ui.document.file) == "string" then
            addRoot(getParentDir(ui.document.file))
        end
        if ui.file_chooser and type(ui.file_chooser.path) == "string" then
            addRoot(ui.file_chooser.path)
        end
    end

    if G_reader_settings and G_reader_settings.readSetting then
        addRoot(G_reader_settings:readSetting("home_dir"))
        addRoot(G_reader_settings:readSetting("lastdir"))
    end

    if DataStorage and DataStorage.getFullDataDir then
        local ok, data_dir = pcall(DataStorage.getFullDataDir, DataStorage)
        if ok and type(data_dir) == "string" then
            addRoot(data_dir .. "/docsettings")
        end
    end

    if #raw_roots == 0 then
        addRoot("/mnt/us/documents")
    end

    -- Deduplicate and prune child directories already covered by a parent root
    table.sort(raw_roots, function(a, b)
        return #a < #b
    end)

    local roots = {}
    for _, candidate in ipairs(raw_roots) do
        local covered = false
        for _, existing in ipairs(roots) do
            if candidate == existing or candidate:sub(1, #existing + 1) == existing .. "/" then
                covered = true
                break
            end
        end
        if not covered then
            table.insert(roots, candidate)
        end
    end

    return roots
end

function QuoteManager:scanBookHighlights(ui, force)
    if self.highlights_scanned and not force then
        return #self.highlights
    end

    local results = {}
    local seen = {}
    local scanned_sdrs = {}

    -- 1. Extract live highlights from currently opened document (includes unsaved in-memory highlights)
    if ui then
        local current_title = ""
        if ui.doc_props and type(ui.doc_props.title) == "string" and trim(ui.doc_props.title) ~= "" then
            current_title = ui.doc_props.title
        elseif ui.document then
            if ui.document.getProps then
                local ok, props = pcall(ui.document.getProps, ui.document)
                if ok and type(props) == "table" and type(props.title) == "string" and trim(props.title) ~= "" then
                    current_title = props.title
                end
            end
            if current_title == "" and type(ui.document.file) == "string" then
                current_title = titleFromFilename(ui.document.file)
            end
        end

        if ui.annotation and type(ui.annotation.annotations) == "table" then
            extractHighlightsFromTable({ annotations = ui.annotation.annotations }, current_title, results, seen)
        end

        if ui.doc_settings and type(ui.doc_settings.data) == "table" then
            extractHighlightsFromTable(ui.doc_settings.data, current_title, results, seen)
        end

        if ui.document and type(ui.document.file) == "string" then
            local sidecar_dir
            if DocSettings and DocSettings.getSidecarDir then
                local ok, dir = pcall(DocSettings.getSidecarDir, DocSettings, ui.document.file)
                if ok and type(dir) == "string" then
                    sidecar_dir = normalizePath(dir)
                end
            end
            if not sidecar_dir then
                sidecar_dir = normalizePath(ui.document.file:gsub("%.[^%.]+$", "") .. ".sdr")
            end
            if sidecar_dir and isDirectory(sidecar_dir) then
                scanned_sdrs[sidecar_dir] = true
                self:scanSdrDirectory(sidecar_dir, results, seen)
            end
        end
    end

    -- 2. Scan library roots for .sdr/metadata.*.lua files
    if lfs then
        local roots = self:collectScanRoots(ui)
        local dirs_visited = 0

        local function walk(dir, depth)
            if depth > MAX_SCAN_DEPTH or dirs_visited >= MAX_DIRS_VISITED then
                return
            end
            dirs_visited = dirs_visited + 1

            local ok, iter, dir_obj = pcall(lfs.dir, dir)
            if not ok then
                return
            end

            for entry in iter, dir_obj do
                if entry ~= "." and entry ~= ".." then
                    local full_path = dir .. "/" .. entry
                    local ok_attr, attr = pcall(lfs.symlinkattributes, full_path)
                    if not ok_attr or not attr then
                        ok_attr, attr = pcall(lfs.attributes, full_path)
                    end
                    if ok_attr and attr and attr.mode == "directory" then
                        if entry:match("%.sdr$") then
                            if not scanned_sdrs[full_path] then
                                scanned_sdrs[full_path] = true
                                self:scanSdrDirectory(full_path, results, seen)
                            end
                        elseif not entry:match("^%.") and not SKIP_ROOT_DIRS[full_path] then
                            walk(full_path, depth + 1)
                        end
                    end
                end
            end
        end

        for _, root in ipairs(roots) do
            if root:match("%.sdr$") then
                if not scanned_sdrs[root] then
                    scanned_sdrs[root] = true
                    self:scanSdrDirectory(root, results, seen)
                end
            else
                walk(root, 0)
            end
        end
    end

    self.highlights = results
    self.highlights_scanned = true

    if self:getMode() ~= "classic" and self:getMode() ~= "rock" then
        self:resetDeck()
    end

    return #self.highlights
end

function QuoteManager:getHighlightCount()
    return #self.highlights
end

function QuoteManager:getActivePool(ui)
    local mode = self:getMode()
    self.used_fallback_in_highlights_mode = false

    local pool = {}
    local function appendList(list)
        if type(list) ~= "table" then
            return
        end
        for i = 1, #list do
            pool[#pool + 1] = list[i]
        end
    end

    if mode == "classic" then
        self:loadCustomQuotes(false)
        appendList(self.default_answers)
        appendList(self.custom_quotes)
    elseif mode == "rock" then
        self:loadCustomRockLyrics(false)
        appendList(self.rock_lyrics)
        appendList(self.custom_rock_lyrics)
    elseif mode == "highlights" then
        if not self.highlights_scanned then
            self:scanBookHighlights(ui, false)
        end
        if #self.highlights > 0 then
            appendList(self.highlights)
        else
            -- Graceful degradation: fall back to built-in classic answers
            self.used_fallback_in_highlights_mode = true
            appendList(self.default_answers)
        end
    else
        -- "mixed" (default)
        self:loadCustomQuotes(false)
        if not self.highlights_scanned then
            self:scanBookHighlights(ui, false)
        end
        appendList(self.default_answers)
        appendList(self.custom_quotes)
        appendList(self.highlights)
    end

    if #pool == 0 then
        appendList(self.default_answers)
    end

    return pool
end

function QuoteManager:buildShuffledDeck(mode, pool_size)
    ensureRandomSeed()
    local queue = {}
    for i = 1, pool_size do
        queue[i] = i
    end

    -- Fisher-Yates shuffle
    for i = pool_size, 2, -1 do
        local j = math.random(1, i)
        queue[i], queue[j] = queue[j], queue[i]
    end

    -- Avoid immediately repeating the last card of the previous round
    if pool_size > 1 and self.last_drawn_index ~= nil and queue[1] == self.last_drawn_index then
        queue[1], queue[pool_size] = queue[pool_size], queue[1]
    end

    self.deck_queue = queue
    self.deck_mode = mode
    self.deck_pool_size = pool_size
    self:saveDeckState()
end

function QuoteManager:drawNext(ui)
    local mode = self:getMode()
    local pool = self:getActivePool(ui)
    local pool_size = #pool
    if pool_size == 0 then
        return EMERGENCY_FALLBACK_ANSWERS[1]
    end

    local effective_mode = self.used_fallback_in_highlights_mode and "highlights_fallback" or mode

    if self.deck_mode ~= effective_mode or self.deck_pool_size ~= pool_size or #self.deck_queue == 0 then
        local restored = false
        if #self.deck_queue == 0 and self.deck_mode == nil then
            restored = self:tryRestoreDeckState(effective_mode, pool_size)
        end
        if not restored then
            self:buildShuffledDeck(effective_mode, pool_size)
        end
    end

    local idx = table.remove(self.deck_queue, 1)
    self.last_drawn_index = idx
    self:saveDeckState()

    local quote = pool[idx] or pool[1]
    return {
        zh = quote.zh,
        en = quote.en,
        source = quote.source or "答案之书",
        kind = quote.kind or "classic",
        fallback = self.used_fallback_in_highlights_mode,
    }
end

return QuoteManager
