--[[--
The cards: what Yomu can show about a sentence.

Every card is one Lua file returning a table. Cards are read from

  * the `cards/` folder of the plugin (the built-in ones), and
  * `koreader/yomu_cards/` in KOReader's data folder, for your own
    (a file there with the id of a built-in card replaces it).

The reader chooses in the menu which cards the help goes through, and in which
order (Cards → Arrange cards).

A card file returns

    {
        id = "glance",                  -- unique; used in the settings
        title = _("Glance"),            -- on the tab and in the menu
        order = 10,                     -- default position
        enabled = true,                 -- in the cycle by default?
        help = _("What it shows"),      -- menu help text
        wants_translation = true,       -- fetch the translation when this card is shown
        rows = function(ctx) return { block, block, … }, status end,
    }

`rows` builds the content from drawing blocks (yomu/ui/draw.lua, as ctx.D).
A block may carry `rule_above = true`, and an `action` that says what a tap on
it does:

    { kind = "word", word = w }         dictionary entry (long press: I know this word)
    { kind = "phrase", phrase = p }     the words of a phrase
    { kind = "grammar", point = g }     the grammar explanation
    { kind = "steps", word = w }        how a conjugated word is built, step by step
    { kind = "kanji", char = "箱" }     dictionary entry of a kanji
    { kind = "translate" }              fetch the translation (asks for the network)
    { kind = "text", title = …, text = … }   show a text

`status` is a short text for the right side of the header.

The context `ctx` has

    ctx.text        the sentence                ctx.sentence   the page's record of it
    ctx.analysis    words (ctx.analysis.words); see yomu/analysis.lua
    ctx.phrases     phrases with glosses and roles; see yomu/structure.lua
    ctx.points      grammar points
    ctx.width       width for rows, in pixels   ctx.size       base font size
    ctx.D           the drawing blocks          ctx.settings   Yomu's settings
    ctx.knowledge   the reader's words (yomu/knowledge.lua): ctx.knowledge:status(word)
    ctx.lexicon     the dictionaries (may be nil)
    ctx.translation()   → text or nil, status ("ok", "pending", "offline", "off", "failed")
    ctx.rows        ready-made rows shared by the built-in cards (see below)

@module yomu.cards
]]

local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local D = require("yomu/ui/draw")
local Structure = require("yomu/structure")
local Text = require("yomu/text")
local _ = require("gettext")

local Cards = {}

local function pluginDir()
    local src = debug.getinfo(1, "S").source:gsub("^@", "")
    return (src:match("^(.*)/yomu/[^/]*$")) or "."
end

function Cards.dirs()
    return { pluginDir() .. "/cards", DataStorage:getDataDir() .. "/yomu_cards" }
end

local function loadDir(dir, list, by_id)
    if lfs.attributes(dir, "mode") ~= "directory" then return end
    local files = {}
    for f in lfs.dir(dir) do
        if f:match("%.lua$") and not f:match("^%.") then files[#files + 1] = f end
    end
    table.sort(files)
    for _i, f in ipairs(files) do
        local path = dir .. "/" .. f
        local chunk, err = loadfile(path)
        local ok, def = false, err
        if chunk then ok, def = pcall(chunk) end
        if ok and type(def) == "table" and type(def.id) == "string" and type(def.rows) == "function" then
            def.title = def.title or def.id
            def.order = def.order or 100
            def.file = path
            if by_id[def.id] then
                for i, d in ipairs(list) do
                    if d.id == def.id then
                        table.remove(list, i)
                        break
                    end
                end
            end
            by_id[def.id] = def
            list[#list + 1] = def
        else
            logger.warn("yomu: cannot load card", path, def)
        end
    end
end

--- (Re)read all card files. Returns the list in default order.
function Cards.load()
    local list, by_id = {}, {}
    for _i, dir in ipairs(Cards.dirs()) do loadDir(dir, list, by_id) end
    table.sort(list, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.id < b.id
    end)
    Cards.list, Cards.by_id = list, by_id
    return list
end

function Cards.get(id)
    if not Cards.by_id then Cards.load() end
    return Cards.by_id[id]
end

--- All cards in the reader's order: settings.card_order first, then the others by default order.
function Cards.ordered(settings)
    if not Cards.list then Cards.load() end
    local out, seen = {}, {}
    for _i, id in ipairs(settings.card_order or {}) do
        local def = Cards.by_id[id]
        if def and not seen[id] then
            out[#out + 1] = def
            seen[id] = true
        end
    end
    for _i, def in ipairs(Cards.list) do
        if not seen[def.id] then out[#out + 1] = def end
    end
    return out
end

function Cards.isEnabled(settings, def)
    local state = settings.card_state and settings.card_state[def.id]
    if state ~= nil then return state end
    return def.enabled ~= false
end

--- The cards the help goes through, in order.
function Cards.enabled(settings)
    local out = {}
    for _i, def in ipairs(Cards.ordered(settings)) do
        if Cards.isEnabled(settings, def) then out[#out + 1] = def end
    end
    return out
end

----------------------------------------------------------------------------
-- Rows shared by the cards
----------------------------------------------------------------------------

local Rows = {}
Cards.Rows = Rows

--- The words of a sentence a card lists: content words, each once, in order.
function Rows.contentWords(ctx)
    local out, seen = {}, {}
    for _i, w in ipairs(ctx.analysis.words) do
        if w.content and w.key and not seen[w.key] then
            seen[w.key] = true
            out[#out + 1] = w
        end
    end
    return out
end

-- "打ちかえす → 打ち返す【うちかえす】" for a word (rich text).
function Rows.wordHead(w)
    local form = w.dict_form or w.lemma or w.surface
    local parts = {}
    if w.surface ~= form and not (w.honorific and w.surface:sub(4) == form) then
        parts[#parts + 1] = w.surface .. " → "
    end
    parts[#parts + 1] = D.bold(form)
    if w.reading and w.reading ~= form and Text.hasKanji(form) then
        parts[#parts + 1] = "【" .. w.reading .. "】"
    elseif w.kanji_form and w.kanji_form ~= form then
        parts[#parts + 1] = "【" .. w.kanji_form .. "】"
    end
    return table.concat(parts)
end

--[[--
One word as a row: head, meaning, conjugation, and a marker at the right
("new", "3×" for the times it was met, a JLPT level).
@param opts { size, long (more of the meaning), level (show the JLPT level), status (false: no marker) }
]]
function Rows.word(ctx, w, opts)
    opts = opts or {}
    local size = opts.size or ctx.size
    local status, row = "known", nil
    if opts.status ~= false then status, row = ctx.knowledge:status(w) end
    local pills = {}
    if opts.level and (w.jlpt or 0) > 0 then
        pills[#pills + 1] = D.pill{ text = "N" .. w.jlpt, size = size - 7, color = D.GRAY, lang = "en" }
    end
    if w.kind == "name" then
        pills[#pills + 1] = D.pill{ text = _("name"), size = size - 7, color = D.GRAY, lang = "en" }
    end
    if opts.status ~= false then
        if status == "new" then
            pills[#pills + 1] = D.pill{ text = _("new"), size = size - 7, inverted = true, lang = "en" }
        elseif status == "learning" and row and row.seen > 0 then
            pills[#pills + 1] = D.pill{ text = row.seen + 1 .. "×", size = size - 7, lang = "en" }
        elseif status == "known" and opts.mark_known then
            pills[#pills + 1] = D.pill{ text = "✓", size = size - 7, color = D.GRAY }
        end
    end
    pills.gap = D.px(5)
    local marker = #pills > 0 and D.row(pills) or nil
    local text_w = ctx.width - (marker and (marker.w + D.px(10)) or 0)
    local text = Rows.wordHead(w)
    local gloss = opts.long and w.entry and ctx.gloss(w, 110, 4) or w.gloss
    if gloss then text = text .. "  " .. gloss end
    local steps = Structure.stepsText(w)
    if steps then text = text .. "  ‹" .. steps .. "›" end
    local body = D.text{ text = text, size = size, rich = true, width = text_w }
    local block
    if marker then
        block = D.row{ body, marker, width = ctx.width, spread = true, valign = "top" }
    else
        block = body
    end
    block.action = { kind = "word", word = w }
    return block
end

--- The translation as a row (nil when there is nothing to show).
function Rows.translation(ctx, opts)
    opts = opts or {}
    local tr, status = ctx.translation()
    if tr then
        local b = D.text{ text = "≫ " .. tr, size = opts.size or ctx.size, width = ctx.width, lang = "en" }
        b.action = { kind = "text", title = _("Translation"), text = ctx.text .. "\n\n" .. tr }
        return b
    end
    local msg
    if status == "pending" then
        msg = _("≫ translating…")
    elseif status == "offline" and opts.offer then
        msg = _("≫ translation needs a network connection · tap to connect")
    elseif status == "failed" and opts.offer then
        msg = _("≫ no translation · tap to try again")
    end
    if not msg then return nil end
    local b = D.text{ text = msg, size = (opts.size or ctx.size) - 3, color = D.GRAY, width = ctx.width, lang = "en" }
    if status ~= "pending" then b.action = { kind = "translate" } end
    return b
end

--- A grammar point as a row: "◆ ように  like, as if, the way".
function Rows.point(ctx, g, opts)
    opts = opts or {}
    local b = D.text{ text = "◆ " .. D.bold(g.text) .. "  " .. g.title, size = opts.size or (ctx.size - 3), rich = true,
        width = ctx.width }
    b.action = { kind = "grammar", point = g }
    return b
end

--- The grammar points worth a line: not the bare particles, and not those the reader knows.
function Rows.notablePoints(ctx, include_known)
    local out = {}
    for _i, g in ipairs(ctx.points) do
        if not g.basic and (include_known or not ctx.knowledge:isKnown({ key = g.id })) then out[#out + 1] = g end
    end
    return out
end

--- How a conjugated word is built, as a row: "答えていた = 答える + ている + past".
function Rows.conjugation(ctx, w, opts)
    opts = opts or {}
    local parts = { D.bold(w.surface), " = ", w.dict_form or w.lemma }
    for _i, s in ipairs(w.steps) do
        parts[#parts + 1] = " + " .. s.label .. (s.gloss and (" (" .. s.gloss .. ")") or "")
    end
    local b = D.text{ text = table.concat(parts), size = opts.size or (ctx.size - 3), rich = true, width = ctx.width }
    b.action = { kind = "steps", word = w }
    return b
end

--- A line of small gray text.
function Rows.note(ctx, text, opts)
    opts = opts or {}
    return D.text{ text = text, size = opts.size or (ctx.size - 4), color = D.GRAY, width = ctx.width, lang = opts.lang or "en",
        rich = opts.rich }
end

return Cards
