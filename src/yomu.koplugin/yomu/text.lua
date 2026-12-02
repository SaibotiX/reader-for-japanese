--[[--
Japanese text helpers: UTF-8 characters, scripts, kana conversion, sentence
punctuation. Everything works on UTF-8 strings or arrays of single characters.

@module yomu.text
]]

local Text = {}

local byte, char = string.byte, string.char
local floor = math.floor

-- One UTF-8 character (lead byte, then continuation bytes).
local CHAR = "[%z\1-\127\194-\244][\128-\191]*"
Text.CHAR = CHAR

--- Codepoint of the first character of a string (0 for an empty string).
function Text.codepoint(c)
    local b1, b2, b3, b4 = byte(c, 1, 4)
    if not b1 then return 0 end
    if b1 < 0x80 then return b1 end
    if b1 < 0xE0 then return (b1 - 0xC0) * 0x40 + (b2 or 0x80) - 0x80 end
    if b1 < 0xF0 then
        return ((b1 - 0xE0) * 0x40 + (b2 or 0x80) - 0x80) * 0x40 + (b3 or 0x80) - 0x80
    end
    return (((b1 - 0xF0) * 0x40 + (b2 or 0x80) - 0x80) * 0x40 + (b3 or 0x80) - 0x80) * 0x40
        + (b4 or 0x80) - 0x80
end
local codepoint = Text.codepoint

--- UTF-8 encoding of a codepoint.
function Text.encode(cp)
    if cp < 0x80 then return char(cp) end
    if cp < 0x800 then return char(0xC0 + floor(cp / 0x40), 0x80 + cp % 0x40) end
    if cp < 0x10000 then
        return char(0xE0 + floor(cp / 0x1000), 0x80 + floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end
    return char(0xF0 + floor(cp / 0x40000), 0x80 + floor(cp / 0x1000) % 0x40,
        0x80 + floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end
local encode = Text.encode

--- Array of the characters of a string.
function Text.chars(str)
    local t, n = {}, 0
    for c in str:gmatch(CHAR) do
        n = n + 1
        t[n] = c
    end
    return t
end

--- Number of characters in a string.
function Text.len(str)
    local _, n = str:gsub(CHAR, "")
    return n
end

--- Characters i..j of a character array, as a string.
function Text.sub(chars, i, j)
    return table.concat(chars, "", i, j)
end

--- The first n characters of a string, with an ellipsis when it was longer.
function Text.truncate(str, n)
    if Text.len(str) <= n then return str end
    local chars = Text.chars(str)
    return table.concat(chars, "", 1, n) .. "…"
end

local function isHiraganaCP(cp)
    return cp >= 0x3041 and cp <= 0x309F
end
local function isKatakanaCP(cp)
    return (cp >= 0x30A1 and cp <= 0x30FA) or (cp >= 0x30FC and cp <= 0x30FF)
        or (cp >= 0x31F0 and cp <= 0x31FF) or (cp >= 0xFF66 and cp <= 0xFF9F)
end
local function isKanjiCP(cp)
    return (cp >= 0x4E00 and cp <= 0x9FFF) or (cp >= 0x3400 and cp <= 0x4DBF)
        or (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0x20000 and cp <= 0x3FFFF)
        or cp == 0x3005 or cp == 0x3006 or cp == 0x3007 -- 々 〆 〇
end
local function isAlnumCP(cp)
    return (cp >= 0x30 and cp <= 0x39) or (cp >= 0x41 and cp <= 0x5A) or (cp >= 0x61 and cp <= 0x7A)
        or (cp >= 0xFF10 and cp <= 0xFF19) or (cp >= 0xFF21 and cp <= 0xFF3A) or (cp >= 0xFF41 and cp <= 0xFF5A)
end

--- "hira", "kata", "kanji", "alnum", "space" or "punct" for one character.
function Text.charType(c)
    local cp = codepoint(c)
    if isHiraganaCP(cp) then return "hira" end
    if isKanjiCP(cp) then return "kanji" end
    if isKatakanaCP(cp) then return "kata" end
    if isAlnumCP(cp) then return "alnum" end
    if cp == 0x20 or cp == 0x3000 or cp == 0x09 or cp == 0x0A or cp == 0x0D or cp == 0xA0 then return "space" end
    return "punct"
end
local charType = Text.charType

function Text.isKanji(c)
    return isKanjiCP(codepoint(c))
end

--- Can this character be part of a word (kana, kanji, letter, digit)?
function Text.isWordChar(c)
    local t = charType(c)
    return t ~= "space" and t ~= "punct"
end

local function all(str, pred)
    if str == "" then return false end
    for c in str:gmatch(CHAR) do
        if not pred(codepoint(c)) then return false end
    end
    return true
end

function Text.hasKanji(str)
    for c in str:gmatch(CHAR) do
        if isKanjiCP(codepoint(c)) then return true end
    end
    return false
end

function Text.isAllKana(str)
    return all(str, function(cp) return isHiraganaCP(cp) or isKatakanaCP(cp) end)
end

function Text.isAllHiragana(str)
    return all(str, isHiraganaCP)
end

function Text.isAllKatakana(str)
    return all(str, isKatakanaCP)
end

function Text.isAllKanji(str)
    return all(str, isKanjiCP)
end

--- Does the string contain any Japanese script (kana or kanji)?
function Text.hasJapanese(str)
    for c in str:gmatch(CHAR) do
        local cp = codepoint(c)
        if isHiraganaCP(cp) or isKatakanaCP(cp) or isKanjiCP(cp) then return true end
    end
    return false
end

--- Katakana to hiragana (ー and everything else is left alone).
function Text.toHiragana(str)
    if not str:find("\227[\130\131]") then return str end -- no katakana block bytes
    return (str:gsub(CHAR, function(c)
        local cp = codepoint(c)
        if cp >= 0x30A1 and cp <= 0x30F6 then return encode(cp - 0x60) end
    end))
end

--- Hiragana to katakana.
function Text.toKatakana(str)
    return (str:gsub(CHAR, function(c)
        local cp = codepoint(c)
        if cp >= 0x3041 and cp <= 0x3096 then return encode(cp + 0x60) end
    end))
end

--- Number of kanji in a string.
function Text.kanjiCount(str)
    local n = 0
    for c in str:gmatch(CHAR) do
        if isKanjiCP(codepoint(c)) then n = n + 1 end
    end
    return n
end

local function set(str)
    local t = {}
    for c in str:gmatch(CHAR) do t[c] = true end
    return t
end
Text.set = set

-- Sentence punctuation.
Text.TERMINATORS = set("。．！？!?⁈｡")
-- the double exclamation mark and the exclamation question mark, by code point
Text.TERMINATORS[encode(0x203C)] = true
Text.TERMINATORS[encode(0x2049)] = true
Text.CLOSERS = set("」』）)】〕〉》”’〟］｣")
Text.OPENERS = set("「『（(【〔〈《“‘〝［｢")
Text.ELLIPSIS = set("…‥")
Text.COMMAS = set("、，,")
-- Right after a closing quote these mean the quote is part of a longer
-- sentence (「…」と言った, 「…」って, 「…」という).
Text.QUOTE_CONTINUATION = set("とってのがをにはもでなや")

--[[--
Split a paragraph into sentences. Returns a list of { first, last } character
ranges (1-based, inclusive, without surrounding spaces).

A sentence ends at 。！？ (with any closing brackets and further marks after
it), unless a closing quote is followed by a particle that continues the
sentence. Runs longer than `max_len` without such a mark are cut at a comma.
]]
function Text.splitSentences(chars, max_len)
    max_len = max_len or 400
    local TERM, CLOSE, ELL, COMMA, CONT = Text.TERMINATORS, Text.CLOSERS, Text.ELLIPSIS, Text.COMMAS,
        Text.QUOTE_CONTINUATION
    local out = {}
    local n = #chars
    local start = 1
    local function close(last)
        local i, j = start, last
        while i <= j and charType(chars[i]) == "space" do i = i + 1 end
        while j >= i and charType(chars[j]) == "space" do j = j - 1 end
        if i <= j then out[#out + 1] = { first = i, last = j } end
        start = last + 1
    end
    local k = 1
    while k <= n do
        local c = chars[k]
        if TERM[c] then
            local j = k
            while j < n and (TERM[chars[j + 1]] or CLOSE[chars[j + 1]] or ELL[chars[j + 1]]) do j = j + 1 end
            local nxt = chars[j + 1]
            if not (nxt and CLOSE[chars[j]] and CONT[nxt]) then close(j) end
            k = j + 1
        else
            if k - start + 1 >= max_len and COMMA[c] then close(k) end
            k = k + 1
        end
    end
    if start <= n then close(n) end
    return out
end

local IDEOGRAPHIC_SPACE = "\227\128\128"

--- Trim ASCII and ideographic spaces.
function Text.trim(s)
    local i, j = 1, #s
    while i <= j do
        if s:find("^%s", i) then
            i = i + 1
        elseif s:sub(i, i + 2) == IDEOGRAPHIC_SPACE then
            i = i + 3
        else
            break
        end
    end
    while j >= i do
        if s:find("^%s", j) then
            j = j - 1
        elseif j - 2 >= i and s:sub(j - 2, j) == IDEOGRAPHIC_SPACE then
            j = j - 3
        else
            break
        end
    end
    return s:sub(i, j)
end

return Text
