--[[--
Yomu (読む) — read real Japanese books, one sentence at a time.

A line under the text shows the sentence you are on. One button goes on to the
next sentence; the other asks for help with this one. Help comes as cards on
the page — first only the words you do not know yet and a translation, then
the sentence phrase by phrase — and it gets shorter as you read, because Yomu
notices which words you no longer ask about. At the end of a chapter it shows
how the chapter went and what comes next.

How the pieces fit:

    yomu/tokenizer.lua   morphological analysis (kuromoji + IPADIC, in Lua)
    yomu/lexicon.lua     the reader's StarDict dictionaries, read directly
    yomu/analysis.lua    sentence → dictionary words, conjugation, names
    yomu/structure.lua   phrases with glosses, grammar points, furigana
    yomu/knowledge.lua   which words the reader knows; the reading log
    yomu/page.lua        the sentences of the page and where they are
    yomu/cards.lua       the cards (one file each in cards/)
    yomu/ui/*            drawing: the sheet, the marks on the page, full-screen pages
    yomu/input.lua       two buttons, presses and double presses
    yomu/menu.lua        the settings menu

The cards are painted by the reader view itself (ReaderView view module), not
shown as windows: reading never loses the input focus.

@module koplugin.yomu
]]

local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local time = require("ui/time")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local Analysis = require("yomu/analysis")
local Cards = require("yomu/cards")
local Chapters = require("yomu/chapters")
local D = require("yomu/ui/draw")
local Grammar = require("yomu/grammar")
local Input = require("yomu/input")
local Knowledge = require("yomu/knowledge")
local Lexicon = require("yomu/lexicon")
local Menu = require("yomu/menu")
local Moments = require("yomu/ui/moments")
local Overlay = require("yomu/ui/overlay")
local Page = require("yomu/page")
local Screens = require("yomu/ui/screens")
local Sheet = require("yomu/ui/sheet")
local Structure = require("yomu/structure")
local Text = require("yomu/text")
local Tokenizer = require("yomu/tokenizer")
local Translate = require("yomu/translate")

-- Card files are read now, while the plugin folder is on package.path.
Cards.load()

local SETTINGS_VERSION = 20

local DEFAULTS = {
    version = SETTINGS_VERSION,
    auto_enable = true,          -- sentence mode for Japanese books
    level = false,               -- false: not asked yet; 0: no level; 5 (N5) … 1 (N1)
    -- buttons
    keys_fwd = { "RPgFwd", "LPgFwd" },
    keys_back = { "RPgBack", "LPgBack" },
    layout = "quick",            -- quick | classic | custom
    fwd_short = "next", fwd_double = "none", back_short = "explain", back_double = "prev", -- for "custom"
    double_press = 0.35,         -- seconds a second press may follow in
    -- touch
    tap = Device:hasKeys() and "explain" or "move",  -- explain | move | off
    -- cards
    card_order = {},             -- the reader's order of card ids (others follow)
    card_state = {},             -- id -> true / false, overriding a card's default
    keep_open = false,           -- keep the card open when moving to another sentence
    font_size = 18,
    sheet_height = 46,           -- at most this much of the screen, in %
    sheet_position = "auto",     -- auto | bottom | top
    show_known = true,           -- Glance: the known words in a small line
    words_particles = true,      -- Words: list the particles too
    -- on the page
    highlight = "underline",     -- underline | marker | corners | none
    furigana = "help",           -- help (while a card is open) | unknown | always | off
    furigana_exact = false,      -- exactly as japaneseFuriganaGenerator: no dictionary corrections
    -- translation
    translation = "on",          -- on | off
    prefetch = true,             -- fetch the next sentences ahead while online
    -- progress
    chapter_card = true,
    welcome_card = true,
    footer = true,               -- today's sentences in the status bar
    daily_goal = 0,              -- sentences a day; 0: none
    tour_done = false,
    roles = {},                  -- dictionary name -> role, overriding the guess
}

-- What a button press can do.
local ACTIONS = {
    { id = "next", text = _("Next sentence") },
    { id = "prev", text = _("Previous sentence") },
    { id = "explain", text = _("Explain: open the first card, then the next; close after the last") },
    { id = "explain_back", text = _("The card before (opens the first card when none is open)") },
    { id = "close", text = _("Close the card") },
    { id = "next_page", text = _("Next page") },
    { id = "prev_page", text = _("Previous page") },
    { id = "none", text = _("Nothing") },
}

local LAYOUTS = {
    quick = { fwd_short = "next", fwd_double = "none", back_short = "explain", back_double = "prev" },
    classic = { fwd_short = "next", fwd_double = "explain", back_short = "prev", back_double = "explain_back" },
}

-- The engine is shared by all books opened in this session.
local Shared = {}

local Yomu = WidgetContainer:extend{
    name = "yomu",
    is_doc_only = true,
}

Yomu.ACTIONS = ACTIONS
Yomu.LAYOUTS = LAYOUTS
Yomu.DEFAULTS = DEFAULTS

----------------------------------------------------------------------------
-- Settings
----------------------------------------------------------------------------

function Yomu:readSettings()
    local s = G_reader_settings:readSetting("yomu") or {}
    for k, v in pairs(DEFAULTS) do
        if s[k] == nil then
            s[k] = type(v) == "table" and util.tableDeepCopy(v) or v
        end
    end
    s.version = SETTINGS_VERSION
    self.settings = s
end

function Yomu:saveSettings()
    G_reader_settings:saveSetting("yomu", self.settings)
end

--- The actions of a button: press, double press.
function Yomu:buttonActions(which)
    local map = LAYOUTS[self.settings.layout] or self.settings
    return map[which .. "_short"] or "none", map[which .. "_double"] or "none"
end

----------------------------------------------------------------------------
-- Start and end
----------------------------------------------------------------------------

function Yomu:init()
    self:readSettings()
    self:onDispatcherRegisterActions()
    if not self.ui or not self.ui.document then return end
    self.ui.menu:registerToMainMenu(self)
    self.cur = 1
    self.dirty_rects = {}
    self.help = {}          -- sentence id -> { shown = keys the cards listed }
    self.read_marks = {}    -- sentence id -> true: counted in the log
    self.overlay = {
        paintTo = function(_, bb, x, y) self:paintOverlay(bb, x, y) end,
    }
    self.input = Input.new{
        window = self.settings.double_press,
        run = function(action) self:runAction(action) end,
        -- a card that was asked for and has not appeared yet is not wanted any more
        -- once the other button is pressed
        drop = function(action) return action == "explain" or action == "explain_back" end,
        settle = function() self:commitRead() end,
    }
    self.footer_content = function() return self:footerText() end
end

function Yomu:onDispatcherRegisterActions()
    local function reg(id, event, title, sep)
        Dispatcher:registerAction(id, { category = "none", event = event, title = title, reader = true, separator = sep })
    end
    reg("yomu_toggle", "YomuToggle", _("Yomu: sentence mode on/off"))
    reg("yomu_next", "YomuNext", _("Yomu: next sentence"))
    reg("yomu_prev", "YomuPrev", _("Yomu: previous sentence"))
    reg("yomu_explain", "YomuExplain", _("Yomu: explain this sentence (next card)"))
    reg("yomu_explain_back", "YomuExplainBack", _("Yomu: the card before"))
    reg("yomu_close", "YomuClose", _("Yomu: close the card"))
    reg("yomu_reading", "YomuReading", _("Yomu: my reading"), true)
    for _i, def in ipairs(Cards.list or {}) do
        Dispatcher:registerAction("yomu_card_" .. def.id, { category = "none", event = "YomuShowCard", arg = def.id,
            title = T(_("Yomu: %1 card"), def.title), reader = true })
    end
end

function Yomu:isSupported()
    return self.ui and self.ui.rolling and not self.ui.paging and self.ui.document
        and self.ui.document.getNextVisibleChar ~= nil
end

function Yomu:onReaderReady()
    if not self:isSupported() then return end
    -- Keys and gestures must reach Yomu before the module that turns pages:
    -- right after ReaderView (which stays first: it is what ReaderUI paints).
    for i, m in ipairs(self.ui) do
        if m == self then
            table.remove(self.ui, i)
            table.insert(self.ui, (self.ui[1] == self.view) and 2 or 1, self)
            break
        end
    end
    self.view:registerViewModule("yomu", self.overlay)
    local saved = self.ui.doc_settings:readSetting("yomu_active")
    if saved ~= nil then
        self.active = saved
    elseif self.settings.auto_enable then
        self.active = self:looksJapanese()
    end
    if self.active then
        -- after the first page is on the screen
        UIManager:nextTick(function() self:start() end)
    end
end

function Yomu:looksJapanese()
    local lang = self.ui.doc_props and self.ui.doc_props.language
    if type(lang) == "string" and (lang:lower():find("^ja") or lang:lower():find("^jpn")) then return true end
    -- many Japanese books carry no language tag, or a wrong one: look at the text
    local ok, page = pcall(Page.build, self.ui.document, { no_extend = true })
    if not ok or not page then return false end
    local kana = 0
    for _i, c in ipairs(page.chars) do
        local ct = Text.charType(c.c)
        if ct == "hira" or ct == "kata" then
            kana = kana + 1
            if kana >= 20 then return true end
        end
    end
    return false
end

-- Bring everything up for an active book: engine, cursor, the first card.
function Yomu:start()
    if not self.active or self.started then return end
    if not self:ensureEngine(true) then
        self.active = false
        return
    end
    self.started = true
    self.pending_cursor = self.ui.doc_settings:readSetting("yomu_cursor")
    if self.settings.footer and self.view.footer and self.view.footer.addAdditionalFooterContent then
        self.view.footer:addAdditionalFooterContent(self.footer_content)
        self.footer_added = true
    end
    self.arrived = time.now()
    if not self.settings.tour_done then
        self:showMoment("tour")
    elseif self.settings.welcome_card then
        -- coming back to a book after a while (not: opening a new one)
        local last = self.ui.doc_settings:readSetting("yomu_last_read")
        if last and os.time() - last > 2 * 3600 then self:showMoment("welcome") end
    end
    self:refresh()
    self:schedulePrefetch()
    if self.settings.level == false and self.settings.tour_done then
        UIManager:scheduleIn(0.5, function() Menu.askLevel(self) end)
    end
end

function Yomu:setActive(active)
    if active and not self:isSupported() then
        UIManager:show(InfoMessage:new{ text = _("Yomu reads books with flowing text, not pages that are pictures (scanned books, comics).") })
        return
    end
    self.input:cancel()
    self:commitRead()
    self.active = active
    self.ui.doc_settings:saveSetting("yomu_active", active)
    self:hideCard()
    self.moment = self:freeSheet(self.moment)
    if active then
        self.page = nil
        self:start()
    end
    Notification:notify(active and _("Sentence mode on") or _("Sentence mode off"))
    self:refresh(true)
end

function Yomu:saveState()
    if not self.ui or not self.ui.doc_settings then return end
    if self.active and self.started then
        local s = self.page and self.page.sentences[self.cur]
        if s then self.ui.doc_settings:saveSetting("yomu_cursor", s.pos0) end
        self.ui.doc_settings:saveSetting("yomu_last_read", os.time())
    end
    if Shared.knowledge then Shared.knowledge:flush() end
end

function Yomu:onSaveSettings()
    self:commitRead()
    self:saveState()
end

function Yomu:onSuspend()
    self:commitRead()
    self:saveState()
end

function Yomu:onCloseDocument()
    if self.input then self.input:cancel() end
    self:commitRead()
    self:saveState()
    if self.footer_added and self.view and self.view.footer then
        self.view.footer:removeAdditionalFooterContent(self.footer_content)
        self.footer_added = false
    end
    self.sheet = self:freeSheet(self.sheet)
    self.moment = self:freeSheet(self.moment)
    self.page = nil
end

----------------------------------------------------------------------------
-- The engine: tokenizer, dictionaries, the reader's words
----------------------------------------------------------------------------

function Yomu:dictDirs()
    local base = (self.ui and self.ui.dictionary and self.ui.dictionary.data_dir)
        or (DataStorage:getDataDir() .. "/data/dict")
    return { base, base .. "_ext" }
end

function Yomu:findDictionaries()
    return Lexicon.discover(self:dictDirs(), self.settings.roles)
end

function Yomu:getKnowledge()
    if not Shared.knowledge then
        local ok, k = pcall(Knowledge.open, DataStorage:getSettingsDir() .. "/yomu.sqlite3",
            { level = self.settings.level or 0 })
        if not ok then
            logger.warn("yomu: cannot open the reading log:", k)
            ok, k = pcall(Knowledge.open, ":memory:", { level = self.settings.level or 0 })
            if not ok then return nil end
        end
        Shared.knowledge = k
        Translate.store = {
            get = function(text, lang) return k:translation(text, lang) end,
            put = function(text, lang, result) k:saveTranslation(text, lang, result) end,
        }
    end
    return Shared.knowledge
end

local function knowledgeItem(w)
    return { key = w.key, form = w.dict_form or w.surface, reading = w.reading, gloss = w.gloss, jlpt = w.jlpt }
end

--[[
Make sure the tokenizer, the dictionaries and the reader's words are there.
With `announce`, a message is shown while something slow happens (the first
start indexes the StarDict files).
Returns false when not even the tokenizer is available.
]]
function Yomu:ensureEngine(announce)
    local msg
    local function busy(text)
        if announce and not msg then
            msg = InfoMessage:new{ text = text, dismissable = false }
            UIManager:show(msg)
            UIManager:forceRePaint()
        end
    end
    if not Shared.tokenizer then
        local tk, err = Tokenizer.open()
        if not tk then
            if msg then UIManager:close(msg) end
            logger.warn("yomu: no tokenizer:", err)
            UIManager:show(InfoMessage:new{ text = T(_("Yomu cannot start: its word data is missing or damaged.\n\n%1\n\nBuild data/ipadic.dat with scripts/build-ipadic.js and copy it into the folder yomu.koplugin/data (see README.md)."), tostring(err)) })
            return false
        end
        Shared.tokenizer = tk
    end
    local found = self:findDictionaries()
    local sig = Lexicon.signature(found)
    if not Shared.lexicon or Shared.signature ~= sig then
        local with_role = 0
        for _i, sd in ipairs(found) do
            if sd.role ~= "off" then with_role = with_role + 1 end
        end
        if with_role > 0 then busy(_("Reading the dictionaries…")) end
        if Shared.lexicon then Shared.lexicon:close() end
        local lex, failed = Lexicon.new(found)
        for _i, f in ipairs(failed) do logger.warn("yomu: cannot use dictionary", f.name, f.error) end
        Shared.lexicon, Shared.signature = lex, sig
        Shared.analyzer = Analysis.new(Shared.tokenizer, lex)
        Shared.dict_problems = failed
    end
    self.analyzer = Shared.analyzer
    self.lexicon = Shared.lexicon
    self:getKnowledge()
    if msg then UIManager:close(msg) end
    return true
end

--- The dictionaries changed (roles, files): read them again.
function Yomu:reloadDictionaries()
    Shared.signature = nil
    self.analysis_cache = nil
    self:ensureEngine(true)
    self:invalidate()
end

function Yomu:hasMeanings()
    return self.lexicon ~= nil and self.lexicon:has("vocab")
end

----------------------------------------------------------------------------
-- The page and the sentence
----------------------------------------------------------------------------

function Yomu:pageKey()
    local doc = self.ui.document
    return table.concat({ doc:getXPointer() or "", doc:getCurrentPos() or 0, doc:getPageCount() or 0,
        Screen:getWidth(), Screen:getHeight() }, "|")
end

function Yomu:getPage()
    local key = self:pageKey()
    if self.page and self.page.key == key then return self.page end
    local opts
    if self.view.view_mode == "scroll" then
        -- continuous view: what is on the screen, not a page of the book
        local res = self.ui.document:getTextFromPositions({ x = 0, y = 0 },
            { x = Screen:getWidth(), y = Screen:getHeight() }, true)
        if res and res.pos0 and res.pos1 then opts = { pos0 = res.pos0, pos1 = res.pos1, scroll = true } end
    end
    local ok, page = pcall(Page.build, self.ui.document, opts)
    if not ok then
        logger.warn("yomu: cannot read the page:", page)
        page = nil
    end
    page = page or { chars = {}, ruby = {}, sentences = {} }
    page.key = key
    page.number = self.ui.document:getCurrentPage()
    self.page = page
    local n = #page.sentences
    local want = self.pending_cursor
    self.pending_cursor = nil
    if want == "last" then
        self.cur = math.max(n, 1)
    elseif type(want) == "string" and want ~= "first" then
        -- an xpointer: the sentence that starts there, or the last one before it
        self.cur = 1
        local doc = self.ui.document
        for i, s in ipairs(page.sentences) do
            if s.pos0 == want then
                self.cur = i
                break
            end
            local okc, cmp = pcall(doc.compareXPointers, doc, s.pos0, want)
            if okc and cmp and cmp >= 0 then self.cur = i end -- s starts at or before it
        end
    else
        self.cur = 1
    end
    self.sheet = self:freeSheet(self.sheet)
    self.sheet_key = nil
    self.furigana_layout = nil
    self.chapter = nil
    self.arrived = time.now()
    if self.card_index then
        -- a card is for the sentence it was opened on
        if self.settings.keep_open then
            self:markHelped()
        else
            self.card_index, self.card_override = nil, nil
        end
    end
    if Shared.knowledge then Shared.knowledge:flush() end
    self:schedulePrefetch()
    return page
end

function Yomu:currentSentence()
    local page = self:getPage()
    return page.sentences[self.cur], page
end

-- A name for a sentence that stays the same while the book is laid out the same way.
local function sid(s)
    return s.pos0
end

--- The analysis of a sentence of the page (cached), or nil.
function Yomu:analysisOf(s)
    if not s or not self.analyzer then return nil end
    if s.analysis ~= nil then return s.analysis or nil end
    self.analysis_cache = self.analysis_cache or {}
    local ruby_sig = {}
    for _i, r in ipairs(s.ruby or {}) do ruby_sig[#ruby_sig + 1] = r.start .. ":" .. r.rt end
    local key = s.full_text .. "\0" .. table.concat(ruby_sig, ",")
    local a = self.analysis_cache[key]
    if not a then
        local ok, res = pcall(self.analyzer.analyze, self.analyzer, s.full_text, s.ruby)
        if not ok then
            logger.warn("yomu: cannot analyse the sentence:", res)
            res = false
        end
        a = res
        self.analysis_cache_n = (self.analysis_cache_n or 0) + 1
        if self.analysis_cache_n > 150 then self.analysis_cache, self.analysis_cache_n = {}, 1 end
        self.analysis_cache[key] = a
    end
    s.analysis = a
    return a or nil
end

function Yomu:chapterInfo()
    if self.chapter == nil then
        self.chapter = Chapters.at(self.ui, self.ui.document:getCurrentPage()) or false
    end
    return self.chapter or nil
end

function Yomu:bookId()
    if self.book_id == nil then self.book_id = Chapters.bookId(self.ui) or false end
    return self.book_id or nil
end

-- Analyse (and translate) the next sentences while the reader reads this one.
function Yomu:schedulePrefetch()
    if self.prefetch_scheduled then return end
    self.prefetch_scheduled = true
    UIManager:scheduleIn(0.25, function()
        self.prefetch_scheduled = false
        if not self.active or not self.page or not self.analyzer then return end
        local page = self.page
        local doc = self.ui.document
        for k = self.cur, math.min(self.cur + 2, #page.sentences) do
            local s = page.sentences[k]
            self:analysisOf(s)
            pcall(Page.sentenceLines, doc, page, s)
            -- translations ahead only while the reader is using the cards: a
            -- book read without help is not sent anywhere
            if self.settings.translation ~= "off" and self.settings.prefetch and (self.since_help or 99) < 8
                    and Translate:isOnline()
                    and not Translate:get(s.full_text) and not Translate:hasFailed(s.full_text) then
                Translate:fetch(s.full_text, function() self:translationArrived(s.full_text) end)
            end
        end
    end)
end

----------------------------------------------------------------------------
-- Translation
----------------------------------------------------------------------------

function Yomu:translationArrived(text)
    local s = self.active and self.page and self.page.sentences[self.cur]
    if s and s.full_text == text and self.card_index then
        self.sheet_key = nil
        self:refresh()
    end
end

--- The translation of a text and its state: "ok", "pending", "offline", "off", "failed".
function Yomu:translationStatus(text)
    if self.settings.translation == "off" then return nil, "off" end
    local tr = Translate:get(text)
    if tr then return tr, "ok" end
    if Translate:isPending(text) then return nil, "pending" end
    if not Translate:isOnline() then return nil, "offline" end
    return nil, "failed"
end

--- Fetch the translation of the current sentence (asking for the network with `ask_wifi`).
function Yomu:fetchTranslation(ask_wifi)
    if self.settings.translation == "off" then return end
    local s = self.page and self.page.sentences[self.cur]
    if not s then return end
    local text = s.full_text
    if Translate:get(text) or Translate:isPending(text) then return end
    local function go()
        Translate:fetch(text, function() self:translationArrived(text) end)
        self.sheet_key = nil
        self:refresh()
    end
    if Translate:isOnline() then
        if ask_wifi or not Translate:hasFailed(text) then go() end
    elseif ask_wifi then
        require("ui/network/manager"):runWhenOnline(go)
    end
end

----------------------------------------------------------------------------
-- The reading log
----------------------------------------------------------------------------

-- The reader leaves sentence s by going on: note it; it is written by commitRead.
function Yomu:noteRead(s)
    self:commitRead()
    if not s or s.cut_after then return end   -- it goes on on the next page: counted there
    local id = sid(s)
    if self.read_marks[id] then return end
    local seconds = math.min(90, math.max(0, time.to_s(time.now() - (self.arrived or time.now()))))
    self.pending_read = { s = s, id = id, seconds = seconds, page = self.page }
end

function Yomu:commitRead()
    local p = self.pending_read
    if not p then return end
    self.pending_read = nil
    local k = Shared.knowledge
    if not k then return end
    local s = p.s
    self.read_marks[p.id] = true
    local help = self.help[p.id]
    local helped = help ~= nil
    self.since_help = helped and 0 or ((self.since_help or 99) + 1)
    local a = self:analysisOf(s)
    local result = { new = 0, stuck = {} }
    if a then
        local items = {}
        for _i, w in ipairs(a.words) do
            if w.content and w.key then
                items[#items + 1] = { key = w.key, form = w.dict_form or w.surface, reading = w.reading, gloss = w.gloss,
                    jlpt = w.jlpt }
            end
        end
        if self.lexicon then
            for _i, g in ipairs(Structure.grammar(a, self.lexicon)) do
                if not g.basic then items[#items + 1] = { key = g.id, form = g.text, gloss = g.title } end
            end
        end
        result = k:sentenceRead(items, helped, help and help.shown)
    end
    local ch = self:chapterInfo()
    k:log({ book = self:bookId(), book_title = Chapters.bookTitle(self.ui), chapter = ch and ch.index,
        chapter_title = ch and ch.title }, {
        sentences = 1, helped = helped and 1 or 0, chars = Text.len(s.full_text),
        seconds = math.floor(p.seconds + 0.5), new_words = result.new, stuck = #result.stuck,
    })
    if #result.stuck > 0 then
        self.stuck_in_chapter = self.stuck_in_chapter or {}
        for _i, row in ipairs(result.stuck) do
            self.stuck_in_chapter[#self.stuck_in_chapter + 1] = row.form or row.key
        end
    end
    self.knowledge_rev = (self.knowledge_rev or 0) + 1
end

--- Something about the reader's words changed: the cards must be built again.
function Yomu:knowledgeChanged()
    self.knowledge_rev = (self.knowledge_rev or 0) + 1
    self.sheet_key = nil
    self.furigana_layout = nil
    self:refresh()
end

function Yomu:footerText()
    if not self.active or not Shared.knowledge then return nil end
    local today = Shared.knowledge:day()
    local goal = self.settings.daily_goal or 0
    if goal > 0 then
        return T("文 %1/%2%3", today.sentences, goal, today.sentences >= goal and " ✓" or "")
    end
    if today.sentences == 0 then return nil end
    return T("文 %1", today.sentences)
end

----------------------------------------------------------------------------
-- Moving
----------------------------------------------------------------------------

function Yomu:turnPage(dir, cursor)
    self.pending_cursor = cursor
    self.ui:handleEvent(Event:new("GotoViewRel", dir))
end

-- Arrive at sentence `index` of the page.
function Yomu:moveTo(index)
    self.cur = index
    self.arrived = time.now()
    self.furigana_layout = nil
    self.sheet_key = nil
    if not self.settings.keep_open then
        self.card_index = nil
        self.sheet = self:freeSheet(self.sheet)
    elseif self.card_index then
        self:markHelped()
    end
    self:refresh()
    self:schedulePrefetch()
end

-- Is the reader on the last sentence of a chapter worth a card?
function Yomu:atChapterEnd()
    if not self.settings.chapter_card then return nil end
    local ch = self:chapterInfo()
    if not ch or not ch.is_last_page then return nil end
    if self.chapter_shown == ch.index then return nil end
    local k = Shared.knowledge
    local log = k and self:bookId() and k:chapter(self:bookId(), ch.index)
    -- a chapter of a few sentences ends without ceremony
    if not log or log.sentences < 25 then return nil end
    return ch
end

--- Next sentence (at the end of the page: the next page).
function Yomu:nextSentence()
    if not self.active then return self:turnPage(1) end
    local page = self:getPage()
    local s = page.sentences[self.cur]
    if self.cur < #page.sentences then
        self:noteRead(s)
        self:moveTo(self.cur + 1)
        return
    end
    self:noteRead(s)
    self:commitRead()
    local ch = self:atChapterEnd()
    if ch then
        self:showMoment("chapter", ch)
        return
    end
    if ch == nil and self:chapterInfo() and self:chapterInfo().is_last_page then
        -- finished without a card: still note it
        local c = self:chapterInfo()
        if Shared.knowledge and self:bookId() then Shared.knowledge:chapterDone(self:bookId(), c.index, c.title) end
        self.stuck_in_chapter = nil
    end
    self:turnPage(1, "first")
end

--- Previous sentence (at the start of the page: the page before, at its end).
function Yomu:prevSentence()
    if not self.active then return self:turnPage(-1) end
    self:commitRead()
    self:getPage()
    if self.cur > 1 then
        self:moveTo(self.cur - 1)
        return
    end
    self:turnPage(-1, "last")
end

----------------------------------------------------------------------------
-- Cards
----------------------------------------------------------------------------

function Yomu:freeSheet(sheet)
    if sheet then sheet:free() end
    return nil
end

-- The reader asked for help on the current sentence.
function Yomu:markHelped()
    local s = self.page and self.page.sentences[self.cur]
    if s then
        local id = sid(s)
        self.help[id] = self.help[id] or { shown = {} }
        self.since_help = 0
    end
end

function Yomu:showCard(index)
    local cards = Cards.enabled(self.settings)
    local def = cards[index]
    if not def then return end
    self.card_index = index
    self.card_override = nil
    self.sheet_scroll = 0
    self.sheet_key = nil
    self:markHelped()
    if def.wants_translation then self:fetchTranslation(false) end
    self:refresh()
end

--- Show a card by its id, whether or not it is in the cycle.
function Yomu:showCardById(id)
    local def = Cards.get(id)
    if not def or not self.active then return end
    for i, d in ipairs(Cards.enabled(self.settings)) do
        if d.id == id then return self:showCard(i) end
    end
    self.card_index = 1
    self.card_override = def
    self.sheet_scroll = 0
    self.sheet_key = nil
    self:markHelped()
    if def.wants_translation then self:fetchTranslation(false) end
    self:refresh()
end

function Yomu:hideCard()
    if not self.card_index then return end
    self.card_index = nil
    self.card_override = nil
    self.sheet = self:freeSheet(self.sheet)
    self.sheet_key = nil
    self.furigana_layout = nil
    self:refresh()
end

--[[--
Explain the current sentence: open the first card, or go to the next one (dir
> 0) or the one before (dir < 0); past the ends, close.
]]
function Yomu:explain(dir)
    if not self.active then return end
    if self.moment then
        self:dismissMoment()
        return
    end
    local cards = Cards.enabled(self.settings)
    if #cards == 0 then
        Notification:notify(_("No cards are switched on (menu: Yomu → Cards)"))
        return
    end
    if not self:currentSentence() then return end
    local index
    if not self.card_index then
        index = 1
    elseif self.card_override then
        index = dir > 0 and 1 or 0
    else
        index = self.card_index + dir
    end
    if index < 1 or index > #cards then self:hideCard() else self:showCard(index) end
end

function Yomu:currentCard()
    if not self.card_index then return nil end
    if self.card_override then return self.card_override end
    return Cards.enabled(self.settings)[self.card_index]
end

-- What a card gets to work with.
function Yomu:cardContext(s, width)
    local a = self:analysisOf(s)
    local id = sid(s)
    local help = self.help[id]
    if not help then
        help = { shown = {} }
        self.help[id] = help
    end
    local lexicon = self.lexicon
    local text = s.full_text
    local ctx = {
        yomu = self, settings = self.settings, sentence = s, text = text, analysis = a,
        width = width, size = self.settings.font_size,
        D = D, Text = Text, rows = Cards.Rows, Structure = Structure, Grammar = Grammar,
        knowledge = Shared.knowledge, lexicon = lexicon, has_meanings = self:hasMeanings(),
        shown = help.shown,
    }
    if a then
        Structure.glossPhrasesWithGrammar(a, lexicon)
        ctx.phrases = Structure.phrases(a)
        ctx.points = Structure.grammar(a, lexicon)
    else
        ctx.phrases, ctx.points = {}, {}
    end
    function ctx.translation() return self:translationStatus(text) end
    function ctx.gloss(w, max_chars, senses) return w.entry and Lexicon.gloss(w.entry, max_chars, senses) or w.gloss end
    function ctx.stepNote(step) return self:stepNote(step) end
    function ctx.kanjiMeaning(c)
        if not lexicon or not lexicon:has("kanji") then return nil end
        local hits = lexicon:entries("kanji", c)
        return hits[1] and Lexicon.gloss(hits[1].entry, 48, 3) or nil
    end
    return ctx
end

--- What a conjugation step means: in the words of the reader's grammar dictionary if it has it.
function Yomu:stepNote(step)
    local items = Structure.lookupPattern(self.lexicon, step.label)
    if items and items[1] then
        local title = Structure.pointTitle(step.label, items[1])
        if title and title ~= "" then return title end
    end
    return step.note
end

function Yomu:buildSheet(s, def)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local width = sw - 2 * D.px(14)
    local rows, status
    if not self.analyzer or not self:analysisOf(s) then
        rows = { Cards.Rows.note({ width = width, size = self.settings.font_size },
            _("This sentence could not be analysed.")) }
    else
        local ctx = self:cardContext(s, width)
        local ok, res, st = pcall(def.rows, ctx)
        if ok and type(res) == "table" then
            rows, status = res, st
        else
            logger.warn("yomu: card failed", def.id, res)
            rows = { Cards.Rows.note(ctx, T(_("This card could not be shown: %1"), tostring(res))) }
        end
    end
    local tabs = {}
    local enabled = Cards.enabled(self.settings)
    local in_cycle = false
    for _i, d in ipairs(enabled) do
        if d.id == def.id then in_cycle = true end
    end
    if not in_cycle then tabs[1] = { id = def.id, title = def.title, current = true } end
    for _i, d in ipairs(enabled) do
        tabs[#tabs + 1] = { id = d.id, title = d.title, current = d.id == def.id }
    end
    return Sheet.new{
        width = sw, max_height = math.floor(sh * self.settings.sheet_height / 100),
        font_size = self.settings.font_size, tabs = tabs, status = status, rows = rows,
        scroll = self.sheet_scroll or 0,
    }
end

----------------------------------------------------------------------------
-- Moments: the end of a chapter, coming back, the first start
----------------------------------------------------------------------------

function Yomu:showMoment(kind, ch)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local o = { width = sw - 2 * D.px(14), size = self.settings.font_size }
    local k = Shared.knowledge
    local book = self:bookId()
    local rows, title
    local fwd = _("forward")
    if kind == "chapter" and k then
        k:flush()
        local log = book and k:chapter(book, ch.index) or {}
        local before
        if book then
            -- the nearest chapter before this one with a log
            for _i, c in ipairs(k:chapters(book)) do
                if c.idx < ch.index and c.sentences >= 20 then before = c end
            end
        end
        local chars_per_page = (log.chars or 0) > 0 and ch.pages > 0 and (log.chars / ch.pages) or nil
        rows = Moments.chapter(o, {
            title = ch.title, log = log, before = before, stuck_words = self.stuck_in_chapter,
            pace = k:pace(), streak = k:streak(), recent_days = k:recentDays(14),
            next = ch.next and { title = ch.next.title, pages = ch.next.pages,
                chars = chars_per_page and ch.next.pages * chars_per_page or nil } or nil,
            finished_book = ch.is_last_chapter, forward = fwd,
        })
        title = ch.is_last_chapter and _("The end") or _("Chapter finished")
        self.chapter_shown = ch.index
        if book then k:chapterDone(book, ch.index, ch.title) end
        self.stuck_in_chapter = nil
    elseif kind == "welcome" and k then
        local c = self:chapterInfo()
        local page = self:getPage()
        local chars_left
        if c and #page.chars > 0 then chars_left = (c.pages_left + 0.5) * #page.chars end
        rows = Moments.welcome(o, {
            book_title = Chapters.bookTitle(self.ui), chapter = c, chars_left = chars_left, pace = k:pace(),
            streak = k:streak(), recent_days = k:recentDays(14), today = k:day(), goal = self.settings.daily_goal,
        })
        title = _("Welcome back")
    elseif kind == "tour" then
        rows = Moments.tour(o, {
            forward = fwd, back = _("back"), layout = self.settings.layout, has_keys = Device:hasKeys(),
            tap = self.settings.tap,
        })
        title = "Yomu 読む"
    end
    if not rows then return end
    self.sheet = self:freeSheet(self.sheet)
    self.card_index = nil
    self.moment = self:freeSheet(self.moment)
    self.moment = Sheet.new{
        width = sw, max_height = math.floor(sh * 0.62), font_size = self.settings.font_size,
        title = title, rows = rows,
    }
    self.moment.kind = kind
    self.moment.chapter = ch
    self:refresh()
end

--- Close the moment card. With `go_on`, do what the forward button promises there.
function Yomu:dismissMoment(go_on)
    local m = self.moment
    if not m then return end
    self.moment = self:freeSheet(m)
    if m.kind == "tour" then
        self.settings.tour_done = true
        self:saveSettings()
        if self.settings.level == false then
            UIManager:scheduleIn(0.2, function() Menu.askLevel(self) end)
        end
    end
    self:refresh()
    if m.kind == "chapter" and go_on and not (m.chapter and m.chapter.is_last_chapter) then
        self:turnPage(1, "first")
    end
end

----------------------------------------------------------------------------
-- Actions
----------------------------------------------------------------------------

function Yomu:runAction(action)
    if self.moment then
        -- any button closes the card that is in the way; forward goes on
        self:dismissMoment(action == "next" or action == "next_page")
        return
    end
    if action == "next" then
        self:nextSentence()
    elseif action == "prev" then
        self:prevSentence()
    elseif action == "explain" then
        self:explain(1)
    elseif action == "explain_back" then
        self:explain(-1)
    elseif action == "close" then
        self:hideCard()
    elseif action == "next_page" then
        self:commitRead()
        self:turnPage(1)
    elseif action == "prev_page" then
        self:commitRead()
        self:turnPage(-1)
    end
end

function Yomu:onYomuToggle() self:setActive(not self.active) return true end
function Yomu:onYomuNext() if self.active then self.input:flush() self:runAction("next") self:commitRead() end return true end
function Yomu:onYomuPrev() if self.active then self.input:flush() self:runAction("prev") end return true end
function Yomu:onYomuExplain() if self.active then self.input:flush() self:runAction("explain") end return true end
function Yomu:onYomuExplainBack() if self.active then self.input:flush() self:runAction("explain_back") end return true end
function Yomu:onYomuClose() self:hideCard() return true end
function Yomu:onYomuReading() Screens.reading(self) return true end
function Yomu:onYomuShowCard(id) self:showCardById(id) return true end

----------------------------------------------------------------------------
-- Buttons
----------------------------------------------------------------------------

function Yomu:matchKey(key)
    for _i, k in ipairs(self.settings.keys_fwd) do
        if key:match({ k }) then return "fwd" end
    end
    for _i, k in ipairs(self.settings.keys_back) do
        if key:match({ k }) then return "back" end
    end
end

function Yomu:onKeyPress(key)
    if not self.active or not self.started or not self:isSupported() then return end
    local which = self:matchKey(key)
    if not which then return end
    if self.key_down == which then return true end
    self.key_down = which
    local short, double = self:buttonActions(which)
    local now = time.now()
    if self.moment then
        -- a card that is in the way goes at once, whichever button is pressed;
        -- forward also does what it promises there (reads on)
        self.input:cancel()
        self:dismissMoment(short == "next" or short == "next_page")
        -- the second press of a double press is not a new request
        self.swallow = { button = which, till = now + time.s(self.settings.double_press) }
        return true
    end
    if self.swallow then
        local sw = self.swallow
        self.swallow = nil
        if sw.button == which and now <= sw.till then return true end
    end
    self.input.window = self.settings.double_press
    self.input:press(which, short, double)
    return true
end

function Yomu:onKeyRepeat(key)
    if not self.active or not self.started then return end
    if self:matchKey(key) then return true end
end

function Yomu:onKeyRelease(key)
    if not self.key_down then return end
    if self:matchKey(key) == self.key_down then
        self.key_down = nil
        return true
    end
end

----------------------------------------------------------------------------
-- Painting
----------------------------------------------------------------------------

--- Ask for the screen to be updated where Yomu's marks changed (`all`: everywhere).
function Yomu:refresh(all)
    if not (self.ui and self.view and self.view.dialog) then return end
    if all then
        self.dirty_rects = {}
        UIManager:setDirty(self.view.dialog, "ui")
        return
    end
    -- the region is worked out after painting: what was marked before, and what is marked now
    local before = self.painted or {}
    UIManager:setDirty(self.view.dialog, function()
        local region
        for _i, list in ipairs({ before, self.painted or {}, self.dirty_rects }) do
            for _i, r in ipairs(list) do
                region = region and region:combine(r) or r:copy()
            end
        end
        self.dirty_rects = {}
        return "ui", region
    end)
end

function Yomu:invalidate()
    self.page = nil
    self.sheet = self:freeSheet(self.sheet)
    self.sheet_key = nil
    self.furigana_layout = nil
    self:refresh(true)
end

-- Which furigana to draw over the current sentence right now: pieces, or nil.
function Yomu:pageFurigana(s)
    local mode = self.settings.furigana
    if mode == "off" then return nil end
    if mode == "help" and not self.card_index then return nil end
    local a = self:analysisOf(s)
    if not a then return nil end
    local pieces = Structure.furigana(a, { correct = not self.settings.furigana_exact, lexicon = self.lexicon })
    if mode ~= "unknown" or self.card_index then return pieces end
    -- only over words the reader does not know yet
    local k = Shared.knowledge
    local wanted = {}
    for _i, w in ipairs(a.words) do
        if w.content and k and not k:isKnown(w) then
            for c = w.start, w.start + w.len - 1 do wanted[c] = true end
        end
    end
    local out = {}
    for _i, p in ipairs(pieces) do
        if p.rt then
            for c = p.first, p.last do
                if wanted[c] then
                    out[#out + 1] = p
                    break
                end
            end
        end
    end
    return out
end

function Yomu:paintOverlay(bb, x, y)
    if not self.active or not self.started then return end
    local painted = {}
    local ok, err = pcall(function()
        local s, page = self:currentSentence()
        local doc = self.ui.document
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local lines, vertical
        if s then
            lines, vertical = Page.sentenceLines(doc, page, s)
            Overlay.paintSentence(bb, lines, vertical, self.settings.highlight)
            local region = Overlay.region(lines, vertical)
            if region then painted[#painted + 1] = region end
            local key = table.concat({ self.cur, self.settings.furigana, tostring(self.card_index ~= nil),
                self.knowledge_rev or 0 }, "|")
            if not self.furigana_layout or self.furigana_layout.key ~= key then
                local pieces = self:pageFurigana(s)
                self.furigana_layout = pieces and Overlay.furiganaLayout(doc, page, s, pieces) or { items = {} }
                self.furigana_layout.key = key
            end
            Overlay.paintFurigana(bb, self.furigana_layout)
        end
        local footer_h = 0
        if self.view.footer_visible and self.view.footer then
            local okf, h = pcall(self.view.footer.getHeight, self.view.footer)
            if okf and h then footer_h = h end
        end
        local sheet
        if self.moment then
            sheet = self.moment
        elseif self.card_index and s then
            local def = self:currentCard()
            if def then
                local key = table.concat({ self.cur, page.key, def.id, self.knowledge_rev or 0,
                    tostring(Translate:get(s.full_text) ~= nil), tostring(Translate:isPending(s.full_text)),
                    self.settings_rev or 0 }, "|")
                if not self.sheet or self.sheet_key ~= key then
                    local scroll = (self.sheet and self.sheet_card == def.id and self.sheet_sentence == self.cur)
                        and self.sheet.offset or (self.sheet_scroll or 0)
                    self.sheet = self:freeSheet(self.sheet)
                    self.sheet_scroll = scroll
                    self.sheet = self:buildSheet(s, def)
                    self.sheet_key, self.sheet_card, self.sheet_sentence = key, def.id, self.cur
                end
                sheet = self.sheet
            end
        end
        if sheet then
            -- away from the sentence: below it if there is room, else above
            local at_top = false
            local place = self.moment and "auto" or self.settings.sheet_position
            local bounds = lines and Overlay.region(lines, vertical)
            if place == "top" then
                at_top = true
            elseif place == "auto" and bounds then
                local below = sh - footer_h - (bounds.y + bounds.h)
                local above = bounds.y
                if below < sheet.height and above > below then at_top = true end
            end
            sheet.at_top = at_top
            local sy = at_top and 0 or (sh - footer_h - sheet.height)
            sheet:paint(bb, x, y + sy)
            painted[#painted + 1] = Geom:new{ x = 0, y = sy, w = sw, h = sheet.height }
        end
    end)
    if not ok then logger.warn("yomu: painting failed:", err) end
    for _i, r in ipairs(self.painted or {}) do self.dirty_rects[#self.dirty_rects + 1] = r end
    self.painted = painted
end

----------------------------------------------------------------------------
-- Touch
----------------------------------------------------------------------------

function Yomu:lookupWord(word)
    if word and self.ui.dictionary then
        self.ui.dictionary:onLookupWord(word, true)
    end
end

-- The reader looks a word up: they did not know it.
function Yomu:openWord(w)
    local word = (w.entry and (w.kanji_form or w.entry.heads[1])) or w.dict_form or w.lemma or w.surface
    if w.kind == "name" or w.suru then word = w.kind == "name" and w.surface or (w.entry and w.entry.heads[1]) or w.lemma end
    local k = Shared.knowledge
    if k and w.key and w.content then
        k:lookedUp(knowledgeItem(w))
        self.knowledge_rev = (self.knowledge_rev or 0) + 1
    end
    self:lookupWord(word)
end

function Yomu:toggleKnown(w)
    local k = Shared.knowledge
    if not (k and w.key and w.content) then return end
    local known = k:isKnown(w)
    k:setKnown(knowledgeItem(w), not known)
    Notification:notify(known and T(_("%1: I'll show it again"), w.dict_form or w.surface)
        or T(_("%1: known"), w.dict_form or w.surface))
    self:knowledgeChanged()
end

function Yomu:onCardAction(action, held)
    local kind = action.kind
    if kind == "tab" then
        if self.moment then return end
        self:showCardById(action.id)
    elseif kind == "close" then
        if self.moment then self:dismissMoment() else self:hideCard() end
    elseif kind == "word" then
        if held then self:toggleKnown(action.word) else self:openWord(action.word) end
    elseif kind == "phrase" then
        Menu.showPhrase(self, action.phrase)
    elseif kind == "grammar" then
        Menu.showGrammar(self, action.point)
    elseif kind == "steps" then
        Menu.showSteps(self, action.word)
    elseif kind == "kanji" then
        self:lookupWord(action.char)
    elseif kind == "translate" then
        self:fetchTranslation(true)
    elseif kind == "text" then
        Menu.showText(action.title, action.text)
    end
end

function Yomu:onGesture(ges)
    if not self.active or not self.started then return end
    local kind = ges.ges
    local sheet = self.moment or (self.card_index and self.sheet)
    local hit = sheet and sheet:hit(ges.pos)
    if self.moment then
        if kind == "tap" then
            -- without buttons, the right side of the screen is "forward": it reads on
            local go_on = self.settings.tap == "move" and not (hit and hit.kind == "close")
                and ges.pos.x >= Screen:getWidth() / 4
            self:dismissMoment(go_on)
            return true
        end
        return hit ~= nil or nil
    end
    if hit then
        if kind == "tap" then
            self:onCardAction(hit, false)
        elseif kind == "hold" then
            self:onCardAction(hit, true)
        elseif kind == "swipe" then
            if ges.direction == "north" or ges.direction == "south" then
                if sheet:scroll(ges.direction == "north" and 1 or -1) then
                    self.sheet_scroll = sheet.offset
                    self:refresh()
                elseif ges.direction == "south" and sheet.offset == 0 and not sheet.at_top then
                    self:hideCard()   -- pushed down off the screen
                end
            elseif ges.direction == "west" then
                self:explain(1)
            elseif ges.direction == "east" then
                self:explain(-1)
            end
        end
        return true   -- nothing on the card reaches the page under it
    end
    if kind ~= "tap" or self.settings.tap == "off" then return end
    -- a tap on the page; the top and bottom strips stay KOReader's (menus)
    local sh = Screen:getHeight()
    if ges.pos.y < sh / 8 or ges.pos.y > sh * 7 / 8 then return end
    -- and so does a tap on a link (a footnote, the table of contents)
    -- (the engine answers with an empty string where there is none)
    local okl, link = pcall(self.ui.document.getLinkFromPosition, self.ui.document, ges.pos)
    if okl and type(link) == "string" and link ~= "" then return end
    local page = self:getPage()
    local index = Page.sentenceAt(self.ui.document, page, ges.pos.x, ges.pos.y, D.px(4))
    self.input:flush()
    if index == self.cur then
        self:explain(1)
        return true
    end
    if self.settings.tap == "move" then
        -- no buttons: the sides of the screen are the buttons
        if self.card_index then
            self:hideCard()
        elseif ges.pos.x < Screen:getWidth() / 4 then
            self:runAction("prev")
        else
            self:runAction("next")
            self:commitRead()
        end
        return true
    end
    if index then
        -- go there: what lies between was read without help
        if index > self.cur then
            for i = self.cur, index - 1 do
                self:noteRead(page.sentences[i])
                if self.pending_read then self.pending_read.seconds = 0 end
            end
            self:commitRead()
        end
        self:moveTo(index)
        self:explain(1)
        return true
    end
    if self.card_index then
        self:hideCard()
        return true
    end
end

----------------------------------------------------------------------------
-- Events from the reader
----------------------------------------------------------------------------

function Yomu:onUpdateToc()
    self.chapter = nil
end

function Yomu:onDocumentRerendered()
    self.chapter = nil
    self.page = nil
end

function Yomu:onSetDimensions()
    self.sheet = self:freeSheet(self.sheet)
    self.sheet_key = nil
    if self.moment then self.moment = self:freeSheet(self.moment) end
end

function Yomu:addToMainMenu(menu_items)
    menu_items.yomu = {
        text = _("Yomu: read Japanese"),
        sorting_hint = "search",
        sub_item_table_func = function() return Menu.build(self) end,
    }
end

Yomu.Shared = Shared

return Yomu
