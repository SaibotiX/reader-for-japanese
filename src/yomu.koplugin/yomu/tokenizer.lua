--[[--
License: this file is a port of parts of kuromoji.js (see the Third-party
section of README.md), translated to Lua and modified (own dictionary file,
kana spellings, the book's furigana). Unlike the rest of this repository it is
licensed under the Apache License 2.0, not MIT. The license, the copyright
notice and the NOTICE of kuromoji.js are in this folder:
kuromoji-LICENSE-2.0.txt, kuromoji-COPYRIGHT.txt and kuromoji-NOTICE.md.

Japanese morphological analysis: a LuaJIT port of the kuromoji tokenizer
(double-array trie lookup, unknown-word handling, Viterbi search over the
IPADIC connection costs). It finds exactly the tokens kuromoji.js finds, and
gives for each one its part of speech, conjugation, dictionary form, reading
and furigana.

The dictionary, `data/ipadic.dat`, is built by scripts/build-ipadic.js. It is
memory-mapped: opening it costs nothing, and only the parts that are used are
read from storage.

    local Tokenizer = require("yomu/tokenizer")
    local tk = Tokenizer.open()              -- nil, error when the dictionary is missing
    for _, t in ipairs(tk:tokenize("昨日の夜、夢を見た。")) do
        print(t.surface, t.pos, t.base, t.reading)
    end
    --> 昨日 名詞 昨日 きのう / の 助詞 の の / 夜 名詞 夜 よる / … / 見 動詞 見る み / た 助動詞 た た

A token is { surface, start, len, known, pos, pos1, pos2, pos3, ctype, cform,
base, reading, ruby }: `start`/`len` are in characters of the text, `reading`
is in hiragana (nil for words that are not in the dictionary) and `ruby` is a
list of { text, rt } pieces (nil when the word needs no furigana).

Two things go beyond kuromoji, and only when asked for (tokenize's options):

  * `kana = true` also offers the kana spellings of words IPADIC only has with
    kanji (あたま for 頭). Texts for children and learners write many words in kana,
    which plain IPADIC cuts into pieces (あ + たま). Such a token has
    `kana_spelling = true` and `kanji` = the usual spelling (頭).
  * `ruby = { { start, len, rt }, … }`, the book's own furigana: readings that
    contradict them cost extra, so the analysis follows the book (今日 with
    こんにち printed above it is not read きょう).

@module yomu.tokenizer
]]

local ffi = require("ffi")
local C = ffi.C
require("ffi/posix_h")

local Text = require("yomu/text")

local Tokenizer = {}
Tokenizer.__index = Tokenizer

local MAGIC = "YOMUDIC2"
local RECORD = 20   -- bytes per dictionary entry
local XRECORD = 20  -- bytes per kana spelling
local MAP_PRIVATE = 2
local MAP_FAILED = ffi.cast("void *", -1)
local huge = math.huge

local function pluginDir()
    local src = debug.getinfo(1, "S").source:gsub("^@", "")
    return (src:match("^(.*)/yomu/[^/]*$")) or "."
end
Tokenizer.plugin_dir = pluginDir()
Tokenizer.DEFAULT_PATH = Tokenizer.plugin_dir .. "/data/ipadic.dat"

local function fileSize(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    f:close()
    return size
end

local function mapFile(path)
    local size = fileSize(path)
    if not size or size == 0 then return nil end
    local fd = C.open(path, C.O_RDONLY)
    if fd >= 0 then
        local p = C.mmap(nil, size, C.PROT_READ, MAP_PRIVATE, fd, 0)
        C.close(fd)
        if p ~= nil and p ~= MAP_FAILED then
            return { ptr = ffi.cast("const uint8_t *", p), size = size, mapped = p }
        end
    end
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    -- keep the string referenced: the pointer points into it
    return { ptr = ffi.cast("const uint8_t *", data), size = #data, str = data }
end

--[[--
Where the dictionary is: data/ipadic.dat in the plugin (built with
scripts/build-ipadic.js).
@return path, or nil and an error message
]]
function Tokenizer.findDictionary()
    local path = Tokenizer.DEFAULT_PATH
    if fileSize(path) then return path end
    return nil, "missing " .. path
end

local opened = {}

--- Open the dictionary (shared per path). Returns nil, error when it is missing or not usable.
function Tokenizer.open(path)
    if not path then
        local err
        path, err = Tokenizer.findDictionary()
        if not path then return nil, err end
    end
    if opened[path] then return opened[path] end
    local m = mapFile(path)
    if not m then return nil, "cannot open " .. path end
    if m.size < 12 or ffi.string(m.ptr, 8) ~= MAGIC then
        return nil, "not a Yomu tokenizer dictionary (rebuild it with scripts/build-ipadic.js): " .. path
    end
    local u32 = ffi.cast("const uint32_t *", m.ptr + 8)
    local nsec = u32[0]
    if nsec < 11 then return nil, "incomplete tokenizer dictionary: " .. path end
    local sec = {}
    for i = 0, nsec - 1 do
        sec[i] = { off = u32[1 + 2 * i], size = u32[2 + 2 * i] }
        if sec[i].off + sec[i].size > m.size then return nil, "truncated tokenizer dictionary: " .. path end
    end
    local function ptr(i, ctype) return ffi.cast(ctype, m.ptr + sec[i].off) end
    local self = setmetatable({
        path = path,
        map = m,
        base = ptr(0, "const int32_t *"), check = ptr(1, "const int32_t *"), trie_n = sec[0].size / 4,
        tokens = ptr(2, "const uint8_t *"), token_n = sec[2].size / RECORD,
        mapidx = ptr(3, "const int32_t *"), mapidx_n = sec[3].size / 4,
        mapdata = ptr(4, "const int32_t *"),
        cc = ptr(5, "const int16_t *"),
        strings = ptr(6, "const char *"),
        charcat = ptr(7, "const uint8_t *"),
        unk = ptr(9, "const uint8_t *"),
        featoff = ptr(10, "const uint32_t *"), feat_n = sec[10].size / 4,
        classes = {},
        features = {},
        rubies = {},
        readings = {},
    }, Tokenizer)
    if nsec >= 13 then
        self.xkeys = ptr(11, "const uint32_t *")
        self.xkeys_n = sec[11].size / 12
        self.xtokens = ptr(12, "const uint8_t *")
    end
    self.cc_bwd = self.cc[1]
    local cls = ptr(8, "const uint8_t *")
    for id = 0, sec[8].size / 12 - 1 do
        local p = cls + id * 12
        self.classes[id] = {
            invoke = p[0] == 1, group = p[1] == 1,
            name = ffi.string(self.strings + ffi.cast("const uint32_t *", p + 4)[0]),
            unk = ffi.cast("const int32_t *", p + 8)[0],
        }
    end
    self.default_class = 0
    for id, c in pairs(self.classes) do
        if c.name == "DEFAULT" then self.default_class = id end
    end
    opened[path] = self
    return self
end

-- { pos, pos1, pos2, pos3, ctype, cform } of a feature id ("*" becomes nil).
function Tokenizer:feature(id)
    local f = self.features[id]
    if f then return f end
    local s = ffi.string(self.strings + self.featoff[id])
    local parts = {}
    for p in (s .. ","):gmatch("([^,]*),") do parts[#parts + 1] = p ~= "*" and p or false end
    f = { pos = parts[1] or nil, pos1 = parts[2] or nil, pos2 = parts[3] or nil, pos3 = parts[4] or nil,
          ctype = parts[5] or nil, cform = parts[6] or nil }
    self.features[id] = f
    return f
end

-- Ruby pieces of an encoded ruby string: { {text, rt}, … }.
function Tokenizer:rubyPieces(off)
    local pieces = self.rubies[off]
    if pieces then return pieces end
    pieces = {}
    local s = ffi.string(self.strings + off)
    for piece in (s .. "\31"):gmatch("(.-)\31") do
        local b, rt = piece:match("^(.-)\30(.*)$")
        if b then
            pieces[#pieces + 1] = { text = b, rt = rt }
        else
            pieces[#pieces + 1] = { text = piece }
        end
    end
    self.rubies[off] = pieces
    return pieces
end

local u8p = ffi.typeof("const uint8_t *")
local i16p = ffi.typeof("const int16_t *")
local u16p = ffi.typeof("const uint16_t *")
local u32p = ffi.typeof("const uint32_t *")

local function utf8Codes(text)
    local chars, codes, n = {}, {}, 0
    for ch in text:gmatch(Text.CHAR) do
        n = n + 1
        chars[n] = ch
        local b1, b2, b3 = ch:byte(1, 3)
        local code
        if b1 < 0x80 then code = b1
        elseif b1 < 0xE0 then code = (b1 - 0xC0) * 64 + (b2 or 0x80) - 0x80
        elseif b1 < 0xF0 then code = ((b1 - 0xE0) * 64 + (b2 or 0x80) - 0x80) * 64 + (b3 or 0x80) - 0x80
        else code = 0x10000 end -- outside UCS-2: kuromoji treats it as DEFAULT
        codes[n] = code
    end
    return chars, codes, n
end

----------------------------------------------------------------------------
-- Beyond kuromoji: kana spellings and the book's furigana
----------------------------------------------------------------------------

--[[
Extra cost of a kana spelling. A short one is easily a particle and the start
of the next word (は + な, not 花), and a rare word is hardly ever written in
kana, so both must be clearly better than what IPADIC finds on its own; an
everyday word (N5/N4) is written in kana all the time.
]]
Tokenizer.KANA_COST = {
    len = { [2] = 2600, [3] = 1300, [4] = 700 },
    long = 400,          -- five characters and more
    easy = -500,         -- JLPT N5 / N4
    medium = -300,       -- JLPT N3
    frequent = 0,        -- other JLPT words, and the 12,000 most frequent words
    common = 400,        -- other words marked as common
    rare = 2500,         -- everything else
    collides = 1200,     -- IPADIC knows another word with this kana spelling
    misaligned = 600,    -- per end that falls inside a word of the plain analysis
    unknown_run = 2500,  -- per character of an unknown run of hiragana beyond two
}

local function kanaCost(wlen, rank, jlpt, flags)
    local K = Tokenizer.KANA_COST
    local c = K.len[wlen] or K.long
    if jlpt >= 4 then c = c + K.easy
    elseif jlpt == 3 then c = c + K.medium
    elseif jlpt > 0 or (rank > 0 and rank <= 24) then c = c + K.frequent
    elseif rank > 0 then c = c + K.common
    else c = c + K.rare end
    if flags % 2 == 1 then c = c + K.collides end
    return c
end

--[[
Kana spellings only repair what plain IPADIC could not read. They may replace
words like the junk pieces of an unknown kana word (す + がた, あ + たま) but
never a run of the grammar words every sentence is made of (し + たく is not
支度, いっ + て not 一手): those are "solid".
]]
local SOLID_VERBS = {}
for _, v in ipairs({ "する", "いる", "ある", "なる", "いう", "ゆう", "いく", "ゆく", "くる", "みる", "やる", "できる",
        "わかる", "おく", "しまう", "くれる", "あげる", "もらう", "おもう", "しれる", "いける", "くださる", "なさる",
        "おる", "ござる", "いたす", "まいる", "いただく", "おっしゃる", "いらっしゃる", "すぎる", "ちゃう", "じゃう",
        "てる", "とく", "つく", "とる", "でる", "いれる", "かける", "つける", "あう", "もつ", "きく", "しる", "よる" }) do
    SOLID_VERBS[v] = true
end
local SOLID_ADJECTIVES = { ["ない"] = true, ["いい"] = true, ["よい"] = true }
local SOLID_NOUNS = { ["非自立"] = true, ["代名詞"] = true, ["数"] = true, ["接尾"] = true, ["副詞可能"] = true,
    ["特殊"] = true, ["接続詞的"] = true, ["動詞非自立的"] = true }
local SOLID_PREFIXES = { ["お"] = true, ["ご"] = true, ["御"] = true }

local function isSolid(f, surface, base)
    local pos, pos1 = f.pos, f.pos1
    if pos == "助詞" or pos == "助動詞" or pos == "記号" or pos == "連体詞" or pos == "接続詞" or pos == "副詞" then
        return true
    end
    if pos == "動詞" then return pos1 ~= "自立" or SOLID_VERBS[base] == true end
    if pos == "形容詞" then return pos1 ~= "自立" or SOLID_ADJECTIVES[base] == true end
    if pos == "名詞" then return SOLID_NOUNS[pos1] == true end
    if pos == "接頭詞" then return SOLID_PREFIXES[surface] == true end
    return false
end

-- A reading that contradicts the book's furigana / a word that cuts through
-- a group of characters the book gives one reading for.
Tokenizer.RUBY_MISMATCH = 10000
Tokenizer.RUBY_SPLIT = 8000

local SMALL_KANA = {
    ["ぁ"] = "あ", ["ぃ"] = "い", ["ぅ"] = "う", ["ぇ"] = "え", ["ぉ"] = "お", ["っ"] = "つ",
    ["ゃ"] = "や", ["ゅ"] = "ゆ", ["ょ"] = "よ", ["ゎ"] = "わ",
}

--[[--
A reading in the form readings are compared in: hiragana, small kana as
large ones (books printed in the old style write きよう for きょう), no spaces.
]]
function Tokenizer.normalizeReading(s)
    s = Text.toHiragana(s):gsub("[%s\227\128\128]", function(c) return c:find("%s") and "" or nil end)
    s = s:gsub("\227\128\128", "")
    return (s:gsub(Text.CHAR, SMALL_KANA))
end
local normalizeReading = Tokenizer.normalizeReading

-- hiragana of a kana character (for the kana spellings), or nil
local function hiraOf(ch, code)
    if code >= 0x3041 and code <= 0x3096 then return ch end
    if code == 0x30FC then return ch end -- ー
    if code >= 0x30A1 and code <= 0x30F6 then return Text.encode(code - 0x60) end
    return nil
end

--- Reading (hiragana) of a known dictionary entry.
function Tokenizer:entryReading(id, surface)
    local r = self.readings[id]
    if r then return r end
    local w = ffi.cast(u32p, self.tokens + id * RECORD + 8)
    local ruby_off, reading_off = w[0], w[2]
    if reading_off ~= 0 then
        r = ffi.string(self.strings + reading_off)
    elseif ruby_off ~= 0 then
        local parts = {}
        for k, p in ipairs(self:rubyPieces(ruby_off)) do parts[k] = p.rt or p.text end
        r = Text.toHiragana(table.concat(parts))
    else
        return Text.toHiragana(surface) -- kana words: not worth caching
    end
    self.readings[id] = r
    return r
end

--[[
The book's furigana for a text, prepared for the lattice: for each character
the group it belongs to ({ first, last, rt }), and whether a character is kana.
]]
local function prepareRuby(ruby, chars, codes, n)
    if not ruby or #ruby == 0 then return nil end
    local group = {}
    local any = false
    for _, r in ipairs(ruby) do
        local first, last = r.start, r.start + r.len - 1
        local rt = r.rt and normalizeReading(r.rt) or ""
        if first >= 1 and last <= n and last >= first and rt ~= "" and Text.isAllKana(rt:gsub("ー", "あ")) then
            local g = { first = first, last = last, rt = rt }
            for k = first, last do group[k] = g end
            any = true
        end
    end
    if not any then return nil end
    return group
end

-- 0: the reading fits the book's furigana (or nothing to compare),
-- 1: it contradicts them, 2: the word cuts through a furigana group.
local function rubyCheck(group, chars, codes, first, last, reading)
    local parts, wild, any = {}, false, false
    local k = first
    while k <= last do
        local g = group[k]
        if g then
            if g.first < first or g.last > last then return 2 end
            parts[#parts + 1] = g.rt
            any = true
            k = g.last + 1
        else
            local code = codes[k]
            if (code >= 0x3041 and code <= 0x309F) or (code >= 0x30A1 and code <= 0x30FF) then
                parts[#parts + 1] = normalizeReading(chars[k])
            elseif Text.isKanji(chars[k]) then
                parts[#parts + 1] = false -- any reading
                wild = true
            else
                return 0
            end
            k = k + 1
        end
    end
    if not any or not reading then return 0 end
    reading = normalizeReading(reading)
    if not wild then
        return table.concat(parts) == reading and 0 or 1
    end
    -- kanji without furigana in between: any non-empty reading for those
    local pat = { "^" }
    for _, p in ipairs(parts) do
        pat[#pat + 1] = p and p:gsub("%p", "%%%0") or ".+"
    end
    pat[#pat + 1] = "$"
    return reading:find(table.concat(pat)) and 0 or 1
end

--[[
Best path through chars[i..j] (one piece of text up to 、 or 。), exactly like
kuromoji's ViterbiBuilder + ViterbiSearcher. Returns the nodes of the path:
{ start (1-based in the piece), len, known, id }.

With `opts.kana`, the kana spellings of sections 11/12 are added to the
lattice (nodes with `x` = entry number); with `opts.group` (prepareRuby),
readings that contradict the book's furigana cost more.
]]
function Tokenizer:viterbi(chars, codes, i, j, opts)
    local len = j - i + 1
    local base, check, trie_n = self.base, self.check, self.trie_n
    local tokens, unk, mapidx, mapidx_n, mapdata = self.tokens, self.unk, self.mapidx, self.mapidx_n, self.mapdata
    local charcat, classes, default_class = self.charcat, self.classes, self.default_class
    local group = opts and opts.group
    local use_kana = opts and opts.kana and self.xkeys ~= nil
    local extras
    local ends = { [0] = { { start = 0, len = 0, right = 0, cost = 0, best = 0, bos = true } } }
    local eos_pos = 1
    for pos = 0, len - 1 do
        local a = i + pos
        -- every dictionary word starting here (common prefix search in the trie)
        local found = false
        local parent = 0
        for k = a, j do
            local ch = chars[k]
            local ok = true
            for b = 1, #ch do
                local child = base[parent] + ch:byte(b)
                if child < 0 or child >= trie_n or check[child] ~= parent then
                    ok = false
                    break
                end
                parent = child
            end
            if not ok then break end
            local grand = base[parent]
            if grand >= 0 and grand < trie_n and check[grand] == parent then
                local v = base[grand]
                if v <= 0 then
                    found = true
                    v = -v - 1
                    local mi = v < mapidx_n and mapidx[v] or -1
                    if mi >= 0 then
                        local wlen = k - a + 1
                        local last = pos + wlen
                        if last > eos_pos then eos_pos = last end
                        local list = ends[last]
                        if not list then
                            list = {}
                            ends[last] = list
                        end
                        -- does the book give furigana for part of this word?
                        local check_ruby = false
                        if group then
                            for q = a, k do
                                if group[q] then
                                    check_ruby = true
                                    break
                                end
                            end
                        end
                        for t = 1, mapdata[mi] do
                            local id = mapdata[mi + t]
                            local s = ffi.cast(i16p, tokens + id * RECORD)
                            local cost = s[2]
                            if check_ruby then
                                local r = rubyCheck(group, chars, codes, a, k, self:entryReading(id, ""))
                                if r == 1 then cost = cost + Tokenizer.RUBY_MISMATCH
                                elseif r == 2 then cost = cost + Tokenizer.RUBY_SPLIT end
                            end
                            list[#list + 1] = { start = pos + 1, len = wlen, left = s[0], right = s[1], cost = cost,
                                                known = true, id = id }
                        end
                    end
                end
            end
        end
        -- unknown words
        local code = codes[a]
        local cid = code > 0xFFFF and default_class or charcat[code]
        local cls = classes[cid] or classes[default_class]
        if not found or cls.invoke then
            local klen = 1
            if cls.group then
                for k = a + 1, j do
                    local c2 = codes[k]
                    if (c2 > 0xFFFF and default_class or charcat[c2]) ~= cid then break end
                    klen = klen + 1
                end
            end
            if cls.unk >= 0 then
                local last = pos + klen
                if last > eos_pos then eos_pos = last end
                local list = ends[last]
                if not list then
                    list = {}
                    ends[last] = list
                end
                local extra_cost = 0
                if group then
                    -- an unknown word may not cut through a furigana group either
                    local g1, g2 = group[a], group[a + klen - 1]
                    if (g1 and g1.first < a) or (g2 and g2.last > a + klen - 1) then extra_cost = Tokenizer.RUBY_SPLIT end
                end
                -- kuromoji takes a whole run of hiragana as one unknown word,
                -- at the price of a short one (ゆっくりあるいていたせいか is one
                -- "noun"). When repairing, every length is offered and long
                -- ones cost more, so the run ends where known words begin
                -- (ゆっくり + あるい + て + い + た + せい + か).
                local split_run = use_kana and klen > 1 and cls.name == "HIRAGANA"
                local run_cost = Tokenizer.KANA_COST.unknown_run
                if split_run and klen > 2 then extra_cost = extra_cost + run_cost * (klen - 2) end
                for t = 1, mapdata[cls.unk] do
                    local id = mapdata[cls.unk + t]
                    local s = ffi.cast(i16p, unk + id * RECORD)
                    list[#list + 1] = { start = pos + 1, len = klen, left = s[0], right = s[1], cost = s[2] + extra_cost,
                                        known = false, id = id }
                end
                if split_run then
                    extras = extras or {}
                    for short = 1, math.min(12, klen - 1) do
                        local more = short > 2 and run_cost * (short - 2) or 0
                        for t = 1, mapdata[cls.unk] do
                            local id = mapdata[cls.unk + t]
                            local s = ffi.cast(i16p, unk + id * RECORD)
                            extras[#extras + 1] = { start = pos + 1, len = short, left = s[0], right = s[1],
                                                    cost = s[2] + more, known = false, id = id, short = true }
                        end
                    end
                end
            end
        end
        -- kana spellings of words IPADIC only has with kanji
        if use_kana and opts.open[a] and hiraOf(chars[a], code) then
            local xkeys, strings, xn = self.xkeys, self.strings, self.xkeys_n
            local weak_end, starts, stops, open, garbage = opts.weak_end, opts.starts, opts.stops, opts.open, opts.garbage
            local lo, hi = 0, xn      -- the keys starting with the kana read so far
            local plen = 0            -- bytes of that prefix
            local covers_weak = false -- a weak word of the plain analysis lies inside a..k
            for k = a, j do
                local h = hiraOf(chars[k], codes[k])
                if not h then break end
                local ws = weak_end[k]  -- a weak word ends here: where did it start?
                if (ws and ws >= a) or garbage[k] then covers_weak = true end
                local hl = #h
                local hp = ffi.cast(u8p, h)
                -- first key in [lo, hi) whose bytes after the prefix are >= h
                local l, r = lo, hi
                while l < r do
                    local mid = math.floor((l + r) / 2)
                    if C.memcmp(strings + xkeys[mid * 3] + plen, hp, hl) < 0 then l = mid + 1 else r = mid end
                end
                local first = l
                -- first key whose bytes after the prefix are > h
                r = hi
                while l < r do
                    local mid = math.floor((l + r) / 2)
                    if C.memcmp(strings + xkeys[mid * 3] + plen, hp, hl) <= 0 then l = mid + 1 else r = mid end
                end
                lo, hi = first, l
                if lo >= hi then break end
                plen = plen + hl
                local wlen = k - a + 1
                -- a word (the first key of the range is the prefix itself) that
                -- takes the place of at least one weak word, is not just the
                -- word IPADIC found itself, and ends where a word may end
                if wlen >= 2 and covers_weak and strings[xkeys[lo * 3] + plen] == 0
                        and starts[a] ~= k and (stops[k] or open[k + 1]) then
                    local misaligned = (starts[a] and 0 or Tokenizer.KANA_COST.misaligned)
                        + (stops[k] and 0 or Tokenizer.KANA_COST.misaligned)
                    local x0, xc = xkeys[lo * 3 + 1], xkeys[lo * 3 + 2]
                    extras = extras or {}
                    for x = x0, x0 + xc - 1 do
                        local rec = self.xtokens + x * XRECORD
                        local s = ffi.cast(i16p, rec)
                        extras[#extras + 1] = { start = pos + 1, len = wlen, left = s[0], right = s[1],
                                                cost = s[2] + kanaCost(wlen, rec[16], rec[17], rec[18]) + misaligned,
                                                known = true, x = x }
                    end
                end
            end
        end
    end
    -- The kana spellings come after everything kuromoji knows, so that where
    -- costs are equal kuromoji's own choice stays.
    if extras then
        for _, node in ipairs(extras) do
            local last = node.start + node.len - 1
            if last > eos_pos then eos_pos = last end
            local list = ends[last]
            if not list then
                list = {}
                ends[last] = list
            end
            list[#list + 1] = node
        end
    end
    -- EOS
    eos_pos = eos_pos + 1
    local eos = { start = eos_pos, len = 0, left = 0, right = 0, cost = 0 }
    ends[eos_pos] = { eos }

    local cc, bwd = self.cc, self.cc_bwd
    for p = 1, eos_pos do
        local list = ends[p]
        if list then
            for n = 1, #list do
                local node = list[n]
                local prevs = ends[node.start - 1]
                if prevs then
                    local best, best_prev = huge, nil
                    local left, ncost = node.left, node.cost
                    for q = 1, #prevs do
                        local prev = prevs[q]
                        local c = (prev.best or huge) + cc[2 + prev.right * bwd + left] + ncost
                        if c < best then
                            best, best_prev = c, prev
                        end
                    end
                    node.prev = best_prev
                    node.best = best
                end
            end
        end
    end
    local path = {}
    local node = eos.prev
    while node and not node.bos do
        path[#path + 1] = node
        node = node.prev
        if not node then return {} end
    end
    -- reverse
    local n = #path
    for k = 1, math.floor(n / 2) do
        path[k], path[n - k + 1] = path[n - k + 1], path[k]
    end
    return path
end

--[[--
Tokenize a text like kuromoji's Tokenizer.tokenize: the text is cut after
every 、 and 。, and each piece gets its best path.
@param text UTF-8 string
@param opts nil for exactly kuromoji's result, or { kana = true, ruby = { {start, len, rt}, … } }
       (see the module description)
@return list of tokens, the character array, and true when a kana spelling was used
]]
function Tokenizer:tokenize(text, opts)
    local chars, codes, n = utf8Codes(text)
    local out = {}
    local strings, tokens = self.strings, self.tokens
    local group = opts and opts.ruby and prepareRuby(opts.ruby, chars, codes, n) or nil
    local plain_opts = group and { group = group } or nil
    local want_kana = opts and opts.kana and self.xkeys ~= nil
    local used_kana = false
    local i = 1
    while i <= n do
        local j = i
        while j < n and chars[j] ~= "、" and chars[j] ~= "。" do j = j + 1 end
        local path = self:viterbi(chars, codes, i, j, plain_opts)
        if want_kana then
            -- Where the plain analysis is made of pieces that are not solid
            -- grammar words, a kana spelling may take their place.
            --   starts[a] = b : a word of the plain analysis spans a..b
            --   stops[b]      : a word ends at b
            --   weak_end[b] = a : that word is weak (kana, not a solid grammar word)
            --   open[k]       : a kana spelling may start at k, or end just before
            --                   it: at a word boundary, or inside a weak word
            --   garbage[k]    : k lies in a run of kana IPADIC does not know at all
            local weak_end, starts, stops, open, garbage, any = {}, {}, {}, {}, {}, false
            for _, node in ipairs(path) do
                local a = i + node.start - 1
                local b = a + node.len - 1
                starts[a], stops[b] = b, true
                open[a] = true
                local kana_only = true
                for k = a, b do
                    if not hiraOf(chars[k], codes[k]) then
                        kana_only = false
                        break
                    end
                end
                if kana_only then
                    local solid
                    if node.known then
                        local rec = tokens + node.id * RECORD
                        local f = self:feature(ffi.cast(u16p, rec + 6)[0])
                        local base_off = ffi.cast(u32p, rec + 8)[1]
                        local surface = table.concat(chars, "", a, b)
                        solid = isSolid(f, surface, base_off ~= 0 and ffi.string(strings + base_off) or surface)
                    else
                        solid = false
                    end
                    if not solid then
                        weak_end[b] = a
                        for k = a, b do
                            open[k] = true
                            if not node.known then garbage[k] = true end
                        end
                        any = true
                    end
                end
            end
            open[j + 1] = true
            if any then
                local path2 = self:viterbi(chars, codes, i, j,
                    { group = group, kana = true, weak_end = weak_end, starts = starts, stops = stops, open = open,
                      garbage = garbage })
                for _, node in ipairs(path2) do
                    if node.x or node.short then
                        path, used_kana = path2, true
                        break
                    end
                end
            end
        end
        for _, node in ipairs(path) do
            local a = i + node.start - 1
            local surface = table.concat(chars, "", a, a + node.len - 1)
            local tok
            if node.x then
                -- a kana spelling
                local rec = self.xtokens + node.x * XRECORD
                local f = self:feature(ffi.cast(u16p, rec + 6)[0])
                local w = ffi.cast(u32p, rec + 8)
                local reading = Text.toHiragana(surface)
                tok = {
                    surface = surface, start = a, len = node.len, known = true, kana_spelling = true,
                    pos = f.pos, pos1 = f.pos1, pos2 = f.pos2, pos3 = f.pos3, ctype = f.ctype, cform = f.cform,
                    base = w[0] ~= 0 and ffi.string(strings + w[0]) or reading,
                    kanji = ffi.string(strings + w[1]),
                    reading = reading,
                }
            else
                local rec = (node.known and tokens or self.unk) + node.id * RECORD
                local f = self:feature(ffi.cast(u16p, rec + 6)[0])
                tok = {
                    surface = surface, start = a, len = node.len, known = node.known,
                    pos = f.pos, pos1 = f.pos1, pos2 = f.pos2, pos3 = f.pos3, ctype = f.ctype, cform = f.cform,
                    base = surface,
                }
                if node.known then
                    local w = ffi.cast(u32p, rec + 8)
                    local ruby_off, base_off = w[0], w[1]
                    if base_off ~= 0 then tok.base = ffi.string(strings + base_off) end
                    if ruby_off ~= 0 then tok.ruby = self:rubyPieces(ruby_off) end
                    tok.reading = self:entryReading(node.id, surface)
                end
            end
            out[#out + 1] = tok
        end
        i = j + 1
    end
    return out, chars, used_kana
end

--- Dictionary entries with exactly this surface: list of { pos, pos1, …, ctype, cform, base, reading }.
function Tokenizer:exact(surface)
    local base, check, trie_n = self.base, self.check, self.trie_n
    local parent = 0
    for b = 1, #surface do
        local child = base[parent] + surface:byte(b)
        if child < 0 or child >= trie_n or check[child] ~= parent then return {} end
        parent = child
    end
    local out = {}
    local grand = base[parent]
    if grand >= 0 and grand < trie_n and check[grand] == parent then
        local v = base[grand]
        if v <= 0 then
            v = -v - 1
            local mi = v < self.mapidx_n and self.mapidx[v] or -1
            if mi >= 0 then
                for t = 1, self.mapdata[mi] do
                    local id = self.mapdata[mi + t]
                    local rec = self.tokens + id * RECORD
                    local f = self:feature(ffi.cast(u16p, rec + 6)[0])
                    local base_off = ffi.cast(u32p, rec + 8)[1]
                    out[#out + 1] = {
                        pos = f.pos, pos1 = f.pos1, pos2 = f.pos2, pos3 = f.pos3, ctype = f.ctype, cform = f.cform,
                        base = base_off ~= 0 and ffi.string(self.strings + base_off) or surface,
                        reading = self:entryReading(id, surface),
                        cost = ffi.cast(i16p, rec)[2],
                    }
                end
            end
        end
    end
    return out
end

--[[--
Furigana of a text as ruby segments, like japaneseFuriganaGenerator shows
them: { {text = "昨日", rt = "きのう"}, {text = "の"}, … }. Neighbouring plain
text is merged.
@param tokens optional: the result of tokenize(text)
]]
function Tokenizer:segments(text, tokens)
    local segs = {}
    for _, tok in ipairs(tokens or self:tokenize(text)) do
        for _, p in ipairs(tok.ruby or { { text = tok.surface } }) do
            local last = segs[#segs]
            if not p.rt and last and not last.rt then
                last.text = last.text .. p.text
            elseif p.text ~= "" or p.rt then
                segs[#segs + 1] = { text = p.text, rt = p.rt }
            end
        end
    end
    return segs
end

--- Ruby segments as HTML (<ruby>昨日<rt>きのう</rt></ruby>の…), the generator's output format.
function Tokenizer.toHtml(segs)
    local out = {}
    for _, s in ipairs(segs) do
        if s.rt then
            out[#out + 1] = "<ruby>" .. s.text .. "<rt>" .. s.rt .. "</rt></ruby>"
        else
            out[#out + 1] = s.text
        end
    end
    return table.concat(out)
end

-- keep the cdata types referenced for callers that want them
Tokenizer._types = { u8p = u8p, i16p = i16p, u16p = u16p, u32p = u32p }

return Tokenizer
