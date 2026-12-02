--[[--
The dictionaries Yomu reads meanings from, and what it knows about a word.

A Lexicon is a set of StarDict dictionaries, each with a role:

  * vocab   – words (JMdict), required for meanings,
  * names   – people, places, other names (JMnedict),
  * kanji   – single kanji (KANJIDIC2),
  * grammar – grammar points, looked up by the pattern as written (ている),
  * expr    – set expressions (keigo and the like), looked up the same way.

Entries are parsed from the dictionary's HTML into
{ word, heads = spellings, readings, senses = { { pos, gloss, tags } }, … }.
Two optional tables, built with the scripts in scripts/, add what the StarDict
files lack:
`data/jmdict-pos.dat` (the part of speech of every sense, for JMdict builds
without the POS lines) and `data/word-levels.dat` (how common a word is, and
its JLPT level).

@module yomu.lexicon
]]

local bit = require("bit")
local ffi = require("ffi")
local StarDict = require("yomu/stardict")
local Text = require("yomu/text")

local Lexicon = {}
Lexicon.__index = Lexicon

Lexicon.ROLES = { "vocab", "names", "kanji", "grammar", "expr" }

local CACHE_LIMIT = 20000

local function pluginDir()
    local src = debug.getinfo(1, "S").source:gsub("^@", "")
    return (src:match("^(.*)/yomu/[^/]*$")) or "."
end
local PLUGIN_DIR = pluginDir()

----------------------------------------------------------------------------
-- HTML
----------------------------------------------------------------------------

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local ENTITIES = { lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " ", amp = "&" }
local function unescape(s)
    s = s:gsub("&#x(%x+);", function(h) return Text.encode(tonumber(h, 16)) end)
    s = s:gsub("&#(%d+);", function(d) return Text.encode(tonumber(d)) end)
    s = s:gsub("&(%a+);", function(n) return ENTITIES[n] end)
    return s
end

--- Text of an HTML fragment: tags removed, entities decoded, spaces collapsed.
local function cleanText(s)
    if s:find("<", 1, true) then s = s:gsub("<[^>]*>", "") end
    if s:find("&", 1, true) then s = unescape(s) end
    if s:find("%s") then s = trim(s:gsub("%s+", " ")) end
    return s
end
Lexicon.cleanText = cleanText

--- The text blocks (<div>s, or lines) of an entry of a plain dictionary.
local function divTexts(html)
    local t = {}
    for d in html:gmatch("<div[^>]*>(.-)</div>") do
        local s = cleanText(d)
        if s ~= "" then t[#t + 1] = s end
    end
    if #t == 0 then
        for line in (html:gsub("<br%s*/?>", "\n") .. "\n"):gmatch("(.-)\n") do
            local s = cleanText(line)
            if s ~= "" then t[#t + 1] = s end
        end
    end
    return t
end
Lexicon.divTexts = divTexts

----------------------------------------------------------------------------
-- Hashes shared by the side tables
----------------------------------------------------------------------------

--- Two 32-bit hashes (FNV-1a and djb2) of a string, as unsigned numbers.
local function hash(s)
    local h1, h2 = bit.tobit(0x811C9DC5), 5381
    for i = 1, #s do
        local b = s:byte(i)
        h1 = bit.bxor(h1, b)
        h1 = bit.tobit(bit.lshift(h1, 24) + h1 * 403) -- * 16777619
        h2 = bit.tobit(h2 * 33 + b)
    end
    return h1 % 4294967296, h2 % 4294967296
end
Lexicon.hash = hash

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

----------------------------------------------------------------------------
-- Part-of-speech table (data/jmdict-pos.dat, built by scripts/build-jmdict-pos.lua)
----------------------------------------------------------------------------

--[[
An entry is found by a hash of its spellings, readings, number of senses and
first meaning (key A), or of its spellings and readings alone (key B, stored
only where that names one entry), so the table keeps working for most entries
of a slightly newer JMdict.

Layout (little-endian uint32): "YOMUPOS1", n_names, names_len, n_patterns,
pattern_blob_len, n_records, names (joined by "\n"), pattern offsets
(n_patterns + 1), pattern blob, records (h1, h2, pattern) sorted by h1, h2.
A pattern is one byte per POS name (index + 1), with 0 between senses.
]]
local PosTable = {}
PosTable.__index = PosTable
Lexicon.PosTable = PosTable

local POS_MAGIC = "YOMUPOS1"
local POS_HEADER = #POS_MAGIC + 5 * 4
PosTable.DEFAULT_PATH = PLUGIN_DIR .. "/data/jmdict-pos.dat"

--- Lookup keys of a parsed entry: A (with the first meaning) and B (without).
function PosTable.keys(e)
    local hr = table.concat(e.heads, "|") .. "\t" .. table.concat(e.readings, "|")
    local first = e.senses[1] and e.senses[1].gloss or ""
    return hr .. "\t" .. #e.senses .. "\t" .. first, hr
end

function PosTable.open(path)
    path = path or PosTable.DEFAULT_PATH
    local data = readFile(path)
    if not data then return nil, "missing " .. path end
    if #data < POS_HEADER or data:sub(1, #POS_MAGIC) ~= POS_MAGIC then return nil, "not a part-of-speech table: " .. path end
    local base = ffi.cast("const char *", data)
    local hp = ffi.cast("const uint32_t *", base + #POS_MAGIC)
    local n_names, names_len, n_patterns, blob_len, n_records = hp[0], hp[1], hp[2], hp[3], hp[4]
    local names = {}
    for name in data:sub(POS_HEADER + 1, POS_HEADER + names_len):gmatch("[^\n]+") do names[#names + 1] = name end
    if #names ~= n_names then return nil, "damaged part-of-speech table: " .. path end
    local offs_at = POS_HEADER + names_len
    local blob_at = offs_at + (n_patterns + 1) * 4
    local rec_at = blob_at + blob_len
    rec_at = rec_at + (4 - rec_at % 4) % 4
    if rec_at + n_records * 12 ~= #data then return nil, "damaged part-of-speech table: " .. path end
    return setmetatable({
        data = data, -- keeps the pointers below alive
        names = names,
        offs = ffi.cast("const uint32_t *", base + offs_at),
        blob_at = blob_at,
        recs = ffi.cast("const uint32_t *", base + rec_at),
        n = n_records,
        decoded = {},
    }, PosTable)
end

function PosTable:pattern(pi)
    local senses = self.decoded[pi]
    if senses then return senses end
    senses = { {} }
    for i = self.blob_at + self.offs[pi] + 1, self.blob_at + self.offs[pi + 1] do
        local c = self.data:byte(i)
        if c == 0 then
            senses[#senses + 1] = {}
        else
            local s = senses[#senses]
            s[#s + 1] = self.names[c]
        end
    end
    self.decoded[pi] = senses
    return senses
end

function PosTable:find(key)
    local h1, h2 = hash(key)
    local r = self.recs
    local lo, hi = 0, self.n - 1
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local m1, m2 = r[mid * 3], r[mid * 3 + 1]
        if m1 == h1 and m2 == h2 then return self:pattern(r[mid * 3 + 2]) end
        if m1 < h1 or (m1 == h1 and m2 < h2) then lo = mid + 1 else hi = mid - 1 end
    end
end

--- POS names per sense ({ {"Ichidan verb", "Transitive verb"}, … }) of a parsed entry, or nil.
function PosTable:lookup(e)
    local a, b = PosTable.keys(e)
    return self:find(a) or self:find(b)
end

----------------------------------------------------------------------------
-- Word levels (data/word-levels.dat, built by scripts/build-word-levels.js)
----------------------------------------------------------------------------

local Levels = {}
Levels.__index = Levels
Lexicon.Levels = Levels

local LVL_MAGIC = "YOMULVL1"
Levels.DEFAULT_PATH = PLUGIN_DIR .. "/data/word-levels.dat"

function Levels.open(path)
    path = path or Levels.DEFAULT_PATH
    local data = readFile(path)
    if not data then return nil, "missing " .. path end
    if #data < 12 or data:sub(1, 8) ~= LVL_MAGIC then return nil, "not a word level table: " .. path end
    local base = ffi.cast("const char *", data)
    local n = ffi.cast("const uint32_t *", base + 8)[0]
    if 12 + n * 12 ~= #data then return nil, "damaged word level table: " .. path end
    return setmetatable({
        data = data,
        recs = ffi.cast("const uint32_t *", base + 12),
        bytes = ffi.cast("const uint8_t *", base + 12),
        n = n,
    }, Levels)
end

--- rank (1 most common … 60, 0 unknown), JLPT level (5 … 1, 0 none) for a key; nil if absent.
function Levels:get(key)
    local h1, h2 = hash(key)
    local r = self.recs
    local lo, hi = 0, self.n - 1
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local m1, m2 = r[mid * 3], r[mid * 3 + 1]
        if m1 == h1 and m2 == h2 then
            return self.bytes[mid * 12 + 8], self.bytes[mid * 12 + 9]
        end
        if m1 < h1 or (m1 == h1 and m2 < h2) then lo = mid + 1 else hi = mid - 1 end
    end
end

----------------------------------------------------------------------------
-- Entries
----------------------------------------------------------------------------

-- What a JMdict part-of-speech name means for the analysis: a list of
-- { pattern, class, … extra flags }. The first match wins.
local POS_CLASSES = {
    { "^Ichidan verb %- zuru", "verb", conj = "vz" },
    { "^Ichidan verb %- kureru", "verb", conj = "v1" },
    { "^Ichidan verb", "verb", conj = "v1" },
    { "^Godan verb", "verb", conj = "v5" },
    { "^Suru verb", "verb", conj = "vs" },
    { "^Su verb", "verb", conj = "vs" },
    { "^Kuru verb", "verb", conj = "vk" },
    { "^Nidan verb", "verb", conj = "old" },
    { "^Yodan verb", "verb", conj = "old" },
    { "^Irregular", "verb", conj = "old" },
    { "^Noun or participle which takes the aux. verb suru", "noun", suru = true },
    { "^Noun or verb acting prenominally", "prenoun" },
    { "^Nouns which may take the genitive", "noun", no_adj = true },
    { "^Noun, used as a suffix", "suffix" },
    { "^Noun, used as a prefix", "prefix" },
    { "^Noun %(temporal%)", "noun", temporal = true },
    { "^Adverbial noun", "noun", adverbial = true },
    { "^Noun", "noun" },
    { "^Pronoun", "pronoun" },
    { "^Adjective %(keiyoushi%)", "adj_i" },
    { "^Auxiliary adjective", "aux", conj = "adj_i" },
    { "^Adjectival nouns", "adj_na" },
    { "^'taru' adjective", "adj_na" },
    { "^Archaic/formal form of na%-adjective", "adj_na" },
    { "^Pre%-noun adjectival", "prenoun" },
    { "^Adverb", "adverb" },
    { "^Particle", "particle" },
    { "^Copula", "copula" },
    { "^Auxiliary verb", "aux", conj = "verb" },
    { "^Auxiliary", "aux" },
    { "^Conjunction", "conjunction" },
    { "^Interjection", "interjection" },
    { "^Expressions", "expression" },
    { "^Prefix", "prefix" },
    { "^Suffix", "suffix" },
    { "^Counter", "counter" },
    { "^Numeric", "numeral" },
    { "^Transitive verb", nil, transitive = true },
    { "^Intransitive verb", nil, intransitive = true },
    { "^Unclassified", nil },
}

local pos_info_cache = {}
--- Class and flags of a part-of-speech name: { class = "verb", conj = "v5", … } (class may be nil).
local function posInfo(pos)
    local info = pos_info_cache[pos]
    if info then return info end
    info = {}
    for _, m in ipairs(POS_CLASSES) do
        if pos:find(m[1]) then
            info = { class = m[2] }
            for k, v in pairs(m) do
                if type(k) == "string" then info[k] = v end
            end
            if info.conj == "v5" then
                info.ending = pos:match("with '(%a+)' ending")
                info.irregular = pos:find("irregular") ~= nil or pos:find("special") ~= nil
                    or pos:lower():find("iku/yuku", 1, true) ~= nil
            end
            break
        end
    end
    if info.class == nil and (pos:find("name") or pos:find("surname") or pos:find("station")
            or pos:find("^Company") or pos:find("^Organization") or pos:find("^Product")
            or pos:find("^Work of") or pos:find("person") or pos:find("^Place")
            or pos:find("^Character") or pos:find("^Deity") or pos:find("^Fiction") or pos:find("^Group")
            or pos:find("^Legend") or pos:find("^Mythology") or pos:find("^Religion") or pos:find("^Ship")
            or pos:find("^Event") or pos:find("^Creature") or pos:find("^Object") or pos:find("^Document")
            or pos:find("^Service") or pos:find("^Other")) then
        info = { class = "name", name_type = pos }
    end
    pos_info_cache[pos] = info
    return info
end
Lexicon.posInfo = posInfo

local function senseGloss(raw)
    local s = raw:gsub("<i>.-</i>", ""):gsub("<small>.-</small>", "")
    for line in (s .. "<br>"):gmatch("(.-)<br%s*/?>") do
        local l = cleanText(line)
        if l ~= "" and not l:find("^Related:") and not l:find("^Antonym:") and not l:find("^See also")
                and not l:find("^Kanji:") then
            return l
        end
    end
    return false
end

-- Senses keep their raw HTML: the meaning and the tags are only extracted when
-- they are needed (most entries looked at while analysing are never shown).
local Sense = {}
Sense.__index = function(t, k)
    if k == "gloss" then
        local g = senseGloss(rawget(t, "raw") or "")
        rawset(t, "gloss", g or nil)
        return g or nil
    elseif k == "tags" then
        local tags = {}
        for tag in (rawget(t, "raw") or ""):gmatch("<small>(.-)</small>") do
            local s = cleanText(tag)
            if s ~= "" then tags[#tags + 1] = s end
        end
        rawset(t, "tags", tags)
        return tags
    end
end

local function parseSense(s)
    local sense = setmetatable({ pos = {}, raw = s }, Sense)
    for p in s:gmatch("<i>(.-)</i>") do
        for one in cleanText(p):gmatch("[^;]+") do
            sense.pos[#sense.pos + 1] = trim(one)
        end
    end
    return sense
end

local RARE_TAGS = { ["archaic"] = true, ["obsolete term"] = true, ["obsolete"] = true, ["rare term"] = true,
    ["dated term"] = true, ["historical term"] = true, ["obscure term"] = true }
local MARKED_TAGS = { ["slang"] = true, ["internet slang"] = true, ["manga slang"] = true,
    ["vulgar expression or word"] = true, ["X-rated term"] = true, ["derogatory"] = true, ["sensitive"] = true,
    ["vulgar"] = true, ["colloquial"] = false }
local UK_TAG = "word usually written using kana alone"

--[[--
Parse a dictionary entry. Made for the JMdict / JMnedict StarDict layout
(<big>spellings</big>, readings in green, <ol><li><i>POS</i><br>meaning</li></ol>),
with a plain-text fallback for any other dictionary.
@param html the definition
@param word the index headword
@param pos_table PosTable for entries without POS lines (may be nil)
]]
function Lexicon.parseEntry(html, word, pos_table)
    local e = { heads = {}, readings = {}, senses = {}, word = word }
    local body = html:gsub("<hr>.*$", "")
    local big = body:match("^%s*<div>%s*<big>(.-)</big>")
    if big then
        for h in big:gsub("<[^>]*>", ""):gmatch("[^|]+") do
            h = trim(unescape(h))
            if h ~= "" then e.heads[#e.heads + 1] = h end
        end
    end
    local head_part = body:match("^(.-)<ol>") or body:match("^(.-)<i>")
    if not head_part then
        -- one sense and no POS line: spellings and readings end at the first
        -- <br> after the green reading(s) (and their tags, like "no kanji")
        local h = body:match('^(.-<font color="green">.-)<br>')
        if h and not h:find("<li>", 1, true) then head_part = h end
    end
    head_part = head_part or ""
    for r in head_part:gmatch('<font color="green">(.-)</font>') do
        local rr = cleanText(r)
        if rr ~= "" then e.readings[#e.readings + 1] = rr end
    end
    local ol = body:match("<ol>(.-)</ol>")
    if ol then
        for li in ol:gmatch("<li>(.-)</li>") do
            e.senses[#e.senses + 1] = parseSense(li)
        end
    elseif head_part ~= "" then
        e.senses[1] = parseSense(body:sub(#head_part + 1))
    end
    if #e.senses == 0 or not e.senses[1].gloss then
        -- another kind of dictionary: keep the text blocks that aren't just the headword
        local parts = {}
        for _, t in ipairs(divTexts(body)) do
            if t ~= word then parts[#parts + 1] = t end
        end
        e.senses = { { pos = {}, gloss = table.concat(parts, "; "), tags = {} } }
        e.generic = true
    end
    if pos_table and not e.generic then
        local any = false
        for _, sense in ipairs(e.senses) do
            if #sense.pos > 0 then
                any = true
                break
            end
        end
        local list = not any and pos_table:lookup(e)
        if list then
            for i, sense in ipairs(e.senses) do sense.pos = list[i] or list[#list] end
        end
    end
    e.kana_only = #e.heads == 0
    e.usually_kana = body:find(UK_TAG, 1, true) ~= nil -- in any sense
    -- classes
    local classes, first_class = {}, nil
    for _, sense in ipairs(e.senses) do
        local sc = {}
        for _, pos in ipairs(sense.pos) do
            local info = posInfo(pos)
            if info.class then
                sc[info.class] = true
                classes[info.class] = true
                first_class = first_class or info.class
            end
            if info.conj and info.class == "verb" then
                e.conj = e.conj or {}
                e.conj[info.conj] = true
                if info.ending then
                    e.godan = e.godan or {}
                    e.godan[info.ending] = true
                end
                if info.irregular then e.irregular = true end
            end
            if info.conj == "adj_i" then classes.adj_i_like = true end
            if info.suru then e.suru_noun = true end
            if info.temporal then e.temporal = true end
            if info.name_type then e.name_type = e.name_type or info.name_type end
        end
        sense.classes = sc
    end
    e.classes, e.first_class = classes, first_class
    -- every sense is a particle, auxiliary, copula or conjunction: a function word
    local functional = #e.senses > 0
    for _, sense in ipairs(e.senses) do
        local c = sense.classes
        if not (c.particle or c.aux or c.copula or c.conjunction) then
            functional = false
            break
        end
    end
    e.functional = functional
    for _, t in ipairs(e.senses[1].tags or {}) do
        if RARE_TAGS[t] then e.rare = true end
        if MARKED_TAGS[t] then e.marked = true end
        if t == UK_TAG then e.usually_kana_first = true end
    end
    return e
end

--[[--
Meanings of an entry as one line: the first senses, joined with "; ", up to
`max_chars`. With `class`, the senses of that word class come first.
]]
function Lexicon.gloss(e, max_chars, max_senses, class)
    max_chars = max_chars or 60
    max_senses = max_senses or 3
    local order = {}
    if class then
        for _, sense in ipairs(e.senses) do
            if sense.classes and sense.classes[class] then order[#order + 1] = sense end
        end
    end
    if #order == 0 then
        order = e.senses
    end
    local out, total = {}, 0
    for i, sense in ipairs(order) do
        if i > max_senses then break end
        local g = sense.gloss
        if g and g ~= "" then
            local l = Text.len(g)
            if #out > 0 and total + l > max_chars then break end
            out[#out + 1] = g
            total = total + l + 2
        end
    end
    return Text.truncate(table.concat(out, "; "), max_chars)
end

-- The first item of a meaning: up to the first comma or semicolon outside brackets.
local function firstItem(g)
    local depth = 0
    for i = 1, #g do
        local c = g:byte(i)
        if c == 40 or c == 91 then depth = depth + 1          -- ( [
        elseif c == 41 or c == 93 then depth = depth - 1      -- ) ]
        elseif (c == 44 or c == 59) and depth <= 0 then       -- , ;
            local first = trim(g:sub(1, i - 1))
            if first ~= "" then return first end
        end
    end
    return trim(g)
end

--[[--
The first meaning of an entry ("to write, to compose; to draw" → "to write").
With `class`, the first sense of that word class is used.
]]
function Lexicon.firstGloss(e, class)
    if not e then return nil end
    if class then
        for _, sense in ipairs(e.senses) do
            if sense.classes and sense.classes[class] and sense.gloss and sense.gloss ~= "" then
                return firstItem(sense.gloss)
            end
        end
    end
    for _, sense in ipairs(e.senses) do
        if sense.gloss and sense.gloss ~= "" then return firstItem(sense.gloss) end
    end
end

--[[--
A meaning short enough to stand under a phrase: the first item of the first
sense, and that of the second sense too when both fit in `max_chars`
(言葉 → "language; word"). The first sense alone is often not the one meant.
]]
function Lexicon.briefGloss(e, class, max_chars)
    if not e then return nil end
    max_chars = max_chars or 22
    local senses = {}
    if class then
        for _, sense in ipairs(e.senses) do
            if sense.classes and sense.classes[class] then senses[#senses + 1] = sense end
        end
    end
    if #senses == 0 then senses = e.senses end
    local first, second
    for _, sense in ipairs(senses) do
        local g = sense.gloss
        if g and g ~= "" then
            local item = firstItem(g):gsub("%s*%b()", ""):gsub("^%s+", "")
            if item ~= "" then
                if not first then
                    first = item
                elseif item ~= first then
                    second = item
                    break
                end
            end
        end
    end
    if not first then return Lexicon.firstGloss(e, class) end
    if second and #first + #second + 2 <= max_chars then return first .. "; " .. second end
    return first
end

----------------------------------------------------------------------------
-- The dictionary set
----------------------------------------------------------------------------

--- The role a dictionary probably has, from its name.
function Lexicon.guessRole(name)
    local n = name:lower()
    if n:find("jmnedict") or n:find("enamdict") or n:find("names") then return "names" end
    if n:find("kanjidic") or n:find("kanji") then return "kanji" end
    if n:find("grammar") or n:find("文法") then return "grammar" end
    if n:find("keigo") or n:find("expression") or n:find("敬語") or n:find("idiom") then return "expr" end
    if n:find("jmdict") or n:find("edict") or n:find("japanese%-english") or n:find("japanese english")
            or n:find("和英") then
        return "vocab"
    end
    return "off"
end

--[[--
The dictionaries below the given folders, each with its role:
{ sd, sd, … } with sd.role set (from `roles[name]`, else guessed).
]]
function Lexicon.discover(dirs, roles)
    local found, seen = {}, {}
    for _, dir in ipairs(dirs) do
        for _, ifo in ipairs(StarDict.findIfos(dir)) do
            local sd = StarDict.open(ifo)
            if sd and not seen[sd.name] then
                seen[sd.name] = true
                sd.role = (roles and roles[sd.name]) or Lexicon.guessRole(sd.name)
                found[#found + 1] = sd
            end
        end
    end
    table.sort(found, function(a, b) return a.name < b.name end)
    return found
end

--- A string that changes when the set of dictionaries or their roles change.
function Lexicon.signature(found)
    local sig = {}
    for _, sd in ipairs(found) do sig[#sig + 1] = sd.name .. "=" .. sd.role end
    return table.concat(sig, "|")
end

--[[--
Build a lexicon from discovered dictionaries (see Lexicon.discover): loads
those that have a role. `opts.pos_table` / `opts.levels` replace the tables
shipped with the plugin (false: none).
@return lexicon, list of { name, error } for dictionaries that could not be loaded
]]
function Lexicon.new(found, opts)
    opts = opts or {}
    local self = setmetatable({
        dicts = { vocab = {}, names = {}, kanji = {}, grammar = {}, expr = {} },
        entry_cache = {}, entry_cache_n = 0,
        lookup_cache = {}, lookup_cache_n = 0,
    }, Lexicon)
    local failed = {}
    for _, sd in ipairs(found or {}) do
        if self.dicts[sd.role] then
            local ok, loaded, err = pcall(sd.load, sd)
            if ok and loaded then
                table.insert(self.dicts[sd.role], sd)
            else
                failed[#failed + 1] = { name = sd.name, error = tostring(ok and err or loaded) }
            end
        end
    end
    if opts.pos_table ~= nil then
        self.pos_table = opts.pos_table or nil
    else
        self.pos_table = PosTable.open()
    end
    if opts.levels ~= nil then
        self.levels = opts.levels or nil
    else
        self.levels = Levels.open()
    end
    return self, failed
end

--- A lexicon over ready-made dictionary objects (tests): { vocab = { d }, names = { … }, … }.
function Lexicon.fromDicts(dicts, opts)
    opts = opts or {}
    local self = setmetatable({
        dicts = { vocab = {}, names = {}, kanji = {}, grammar = {}, expr = {} },
        entry_cache = {}, entry_cache_n = 0,
        lookup_cache = {}, lookup_cache_n = 0,
        pos_table = opts.pos_table or nil,
        levels = opts.levels or nil,
    }, Lexicon)
    for role, list in pairs(dicts) do
        for _, d in ipairs(list) do
            d.role = role
            table.insert(self.dicts[role], d)
        end
    end
    return self
end

function Lexicon:has(role)
    return #self.dicts[role] > 0
end

function Lexicon:close()
    for _, list in pairs(self.dicts) do
        for _, sd in ipairs(list) do
            if sd.close then sd:close() end
        end
    end
end

--- All entries of a role for a term (a spelling or a reading): list of { sd, index, syn, term }.
function Lexicon:lookup(role, term)
    local key = role .. "\0" .. term
    local hits = self.lookup_cache[key]
    if hits then return hits end
    hits = {}
    for _, sd in ipairs(self.dicts[role]) do
        for _, r in ipairs(sd:lookup(term)) do
            hits[#hits + 1] = { sd = sd, index = r.index, syn = r.syn, term = term, order = #hits + 1 }
        end
    end
    if self.lookup_cache_n > CACHE_LIMIT then
        self.lookup_cache, self.lookup_cache_n = {}, 0
    end
    self.lookup_cache[key] = hits
    self.lookup_cache_n = self.lookup_cache_n + 1
    return hits
end

--- The parsed entry of a hit.
function Lexicon:entry(hit)
    local sd = hit.sd
    local key = sd.id .. "\0" .. hit.index
    local e = self.entry_cache[key]
    if e then return e end
    local word = sd:entryInfo(hit.index)
    e = Lexicon.parseEntry(sd:definition(hit.index), word, sd.role == "vocab" and self.pos_table or nil)
    e.dict_name = sd.name
    e.role = sd.role
    e.id = key
    if self.entry_cache_n > CACHE_LIMIT then
        self.entry_cache, self.entry_cache_n = {}, 0
    end
    self.entry_cache[key] = e
    self.entry_cache_n = self.entry_cache_n + 1
    return e
end

--- Entries of a role for a term: list of parsed entries, each with e.via_reading set when
--- the term matched a reading (a synonym) rather than a spelling.
function Lexicon:entries(role, term)
    local out = {}
    for _, hit in ipairs(self:lookup(role, term)) do
        out[#out + 1] = { entry = self:entry(hit), syn = hit.syn, order = hit.order }
    end
    return out
end

--[[--
How common a word is and its JLPT level.
@param e a vocab entry
@param reading the reading in use (default: the first)
@return rank (1 most common … 60; 99 not marked as common), JLPT level (5 … 1, 0 none)
]]
function Lexicon:wordLevel(e, reading)
    if not self.levels or not e then return 99, 0 end
    e.level_cache = e.level_cache or {}
    reading = reading or e.readings[1] or e.word
    local c = e.level_cache[reading]
    if c then return c[1], c[2] end
    local head = e.heads[1] or ""
    local rank, jlpt = self.levels:get("=" .. head .. "\t" .. reading)
    if not rank then
        -- another reading of the same word
        for _, r in ipairs(e.readings) do
            rank, jlpt = self.levels:get("=" .. head .. "\t" .. r)
            if rank then break end
        end
    end
    rank = (rank and rank > 0) and rank or 99
    jlpt = jlpt or 0
    e.level_cache[reading] = { rank, jlpt }
    return rank, jlpt
end

--- rank of one way of writing a word (spelling + reading); 99 when that pair is not marked as common.
function Lexicon:spellingRank(spelling, reading)
    if not self.levels then return 99 end
    local rank = self.levels:get(spelling .. "\t" .. reading)
    return (rank and rank > 0) and rank or 99
end

function Lexicon:clearCaches()
    self.entry_cache, self.entry_cache_n = {}, 0
    self.lookup_cache, self.lookup_cache_n = {}, 0
end

return Lexicon
