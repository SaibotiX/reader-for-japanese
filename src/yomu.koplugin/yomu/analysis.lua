--[[--
From a sentence to the words a reader would look up.

The tokenizer cuts a sentence into morphemes (答え / て / い / た). This module
puts them back together the way a learner thinks of them:

  * a conjugated word is one word with its dictionary form and the steps that
    lead from it (答えていた ← 答える · ている · past),
  * what the dictionary lists as one entry is one word (手に入れる, 百円玉,
    あっという間に), wherever the tokenizer cut it,
  * every word gets the dictionary entry that fits its part of speech, its
    reading (the book's own furigana first) and how common the word is,
  * names come from the name dictionaries, numbers are read as numbers.

    local analyzer = Analysis.new(tokenizer, lexicon)   -- lexicon may be nil: no meanings
    local a = analyzer:analyze("太郎は答えていた。", ruby)
    for _, w in ipairs(a.words) do print(w.surface, w.dict_form, w.reading, w.gloss) end

`ruby` is the book's furigana for the sentence: { { start, len, rt }, … } with
`start` and `len` in characters.

A word is {
  kind      "word" | "name" | "number" | "particle" | "aux" | "punct" | "other",
  cls       noun, verb, adj_i, adj_na, adverb, pronoun, prenoun, conjunction,
            interjection, prefix, suffix, counter, numeral, name, particle,
            copula, aux, symbol, unknown,
  first, last   token range        start, len   character range
  surface   as written             lemma       dictionary form as the book writes it
  dict_form the dictionary's spelling          reading  of the dictionary form
  surface_reading  reading of the word as written (nil when unknown)
  entry     dictionary entry       alternatives  other entries that fit as well
  gloss     meanings for lists     short       the first meaning
  steps     conjugation steps (Grammar.STEPS entries), in order
  token_readings  for a number with its counter: the reading of each token as
            read together (三 + 百: さん, びゃく)
  form      flags for the English gloss (yomu/english.lua)
  content   true for words a reader may need to look up
  key       identity of the word for the reader's word list
  rank, jlpt  how common it is (1 … 60, 99 not common), JLPT level (5 … 1, 0)
}

See yomu/structure.lua for phrases, grammar points and furigana.

@module yomu.analysis
]]

local Grammar = require("yomu/grammar")
local Lexicon = require("yomu/lexicon")
local Text = require("yomu/text")
local Tokenizer = require("yomu/tokenizer")

local Analysis = {}
Analysis.__index = Analysis

local MAX_SPAN = 6         -- tokens in one dictionary entry
local MAX_NAME_SPAN = 3
local GLOSS_CHARS = 56

local norm = Tokenizer.normalizeReading

----------------------------------------------------------------------------
-- Tokens
----------------------------------------------------------------------------

--- Coarse word class of a token.
local function tokenClass(t)
    local p, p1 = t.pos, t.pos1
    if p == "名詞" then
        if p1 == "固有名詞" then return "name" end
        if p1 == "代名詞" then return "pronoun" end
        if p1 == "数" then return "numeral" end
        if p1 == "接尾" then return t.pos2 == "助数詞" and "counter" or "suffix" end
        if p1 == "形容動詞語幹" then return "adj_na" end
        if p1 == "非自立" or p1 == "特殊" then return "formal_noun" end
        return "noun"
    elseif p == "動詞" then return "verb"
    elseif p == "形容詞" then return "adj_i"
    elseif p == "副詞" then return "adverb"
    elseif p == "連体詞" then return "prenoun"
    elseif p == "接続詞" then return "conjunction"
    elseif p == "感動詞" or p == "フィラー" then return "interjection"
    elseif p == "助詞" then return "particle"
    elseif p == "助動詞" then return "aux"
    elseif p == "接頭詞" then return "prefix"
    elseif p == "記号" then return "symbol"
    end
    return "other"
end
Analysis.tokenClass = tokenClass

local function isPunct(t)
    if t.is_punct ~= nil then return t.is_punct end
    local punct = true
    for c in t.surface:gmatch(Text.CHAR) do
        local ct = Text.charType(c)
        if ct ~= "punct" and ct ~= "space" then
            punct = false
            break
        end
    end
    t.is_punct = punct
    return punct
end

local NOUNISH = { noun = true, name = true, pronoun = true, numeral = true, suffix = true, counter = true,
    adj_na = true, formal_noun = true }

-- Words every sentence is made of: an all-kana stretch of these is grammar,
-- never a hidden noun (い + て is not 射手).
local SOLID_VERBS = {}
for _, v in ipairs({ "する", "いる", "ある", "なる", "いう", "ゆう", "いく", "ゆく", "くる", "みる", "やる", "できる",
        "わかる", "おく", "しまう", "くれる", "あげる", "もらう", "おもう", "しれる", "いける", "くださる", "なさる",
        "おる", "ござる", "いたす", "まいる", "いただく", "おっしゃる", "いらっしゃる", "すぎる", "ちゃう", "じゃう",
        "てる", "とく" }) do
    SOLID_VERBS[v] = true
end
local function isSolid(t)
    local c = tokenClass(t)
    if c == "particle" or c == "aux" or c == "symbol" or c == "prenoun" or c == "conjunction" then return true end
    if c == "formal_noun" or c == "pronoun" then return true end
    if c == "verb" then return t.pos1 ~= "自立" or SOLID_VERBS[t.base] == true end
    if c == "adj_i" then return t.pos1 ~= "自立" or t.base == "ない" or t.base == "いい" or t.base == "よい" end
    return false
end

local GODAN_ROW = { ["カ"] = "ku", ["ガ"] = "gu", ["サ"] = "su", ["タ"] = "tsu", ["ナ"] = "nu", ["バ"] = "bu",
    ["マ"] = "mu", ["ラ"] = "ru", ["ワ"] = "u" }

-- The conjugation class of a token in JMdict's terms: "v1", "v5" (+ row), "vs", "vk".
local function conjOf(t)
    local ct = t.ctype
    if not ct then return nil end
    if ct:find("^一段") then return "v1" end
    if ct:find("^五段") then return "v5", GODAN_ROW[ct:match("^五段・(.-)行") or ""] end
    if ct:find("^サ変") then return "vs" end
    if ct:find("^カ変") then return "vk" end
    return nil
end

----------------------------------------------------------------------------

--- An analyzer over a tokenizer and (optionally) the dictionaries.
function Analysis.new(tokenizer, lexicon)
    return setmetatable({ tokenizer = tokenizer, lexicon = lexicon, base_readings = {} }, Analysis)
end

function Analysis:hasMeanings()
    return self.lexicon ~= nil and self.lexicon:has("vocab")
end

----------------------------------------------------------------------------
-- Readings
----------------------------------------------------------------------------

--[[
The reading of characters first..last when the book's furigana cover every
kanji in that stretch (kana read as themselves); nil otherwise.
]]
local function bookReading(ctx, first, last)
    local group = ctx.group
    if not group then return nil end
    local parts, any = {}, false
    local k = first
    while k <= last do
        local g = group[k]
        if g then
            if g.first < first or g.last > last then return nil end
            parts[#parts + 1] = g.rt
            any = true
            k = g.last + 1
        else
            local c = ctx.chars[k]
            local ct = Text.charType(c)
            if ct == "hira" or ct == "kata" then
                parts[#parts + 1] = Text.toHiragana(c)
            else
                return nil
            end
            k = k + 1
        end
    end
    if not any then return nil end
    return table.concat(parts)
end

-- The reading of a token as written: the book's, else the tokenizer's.
local function tokenReading(ctx, t)
    if t.final_reading == nil then
        t.final_reading = bookReading(ctx, t.start, t.start + t.len - 1) or t.reading or false
        t.from_book = t.final_reading and t.final_reading ~= t.reading and ctx.group ~= nil
    end
    return t.final_reading or nil
end

-- The reading of tokens i..j as written, or nil if a part of it is unknown.
local function spanReading(ctx, i, j)
    local toks = ctx.tokens
    local whole = bookReading(ctx, toks[i].start, toks[j].start + toks[j].len - 1)
    if whole then return whole end
    local parts = {}
    for k = i, j do
        local r = tokenReading(ctx, toks[k])
        if not r then
            if Text.isAllKana(toks[k].surface) then r = Text.toHiragana(toks[k].surface) else return nil end
        end
        parts[#parts + 1] = r
    end
    return table.concat(parts)
end

--[[
The readings of tokens i..j when they are a number with what follows it (a
counter, usually), read together: いち + ほん is いっぽん. One reading per
token, or nil when the tokens are not that, a reading is unknown, the book
prints its own, or nothing changes.
]]
local function numberReadings(ctx, i, j)
    local toks = ctx.tokens
    if j <= i or toks[i].pos1 ~= "数" then return nil end
    if bookReading(ctx, toks[i].start, toks[j].start + toks[j].len - 1) then return nil end
    local parts = {}
    for k = i, j do
        local r = tokenReading(ctx, toks[k])
        if not r then return nil end
        parts[#parts + 1] = { surface = toks[k].surface, reading = Text.toHiragana(r), fixed = toks[k].from_book or false }
    end
    local readings, changed = Grammar.numberReadings(parts)
    if readings and changed then return readings end
    return nil
end

--[[
The reading of the dictionary form of a token (書い → かく, 来 → くる). The
stem keeps the reading it has in the text, so the book's furigana carry over
to the dictionary form (開い with ひら printed above it → ひらく).
]]
function Analysis:baseReading(ctx, t)
    if t.base_reading ~= nil then return t.base_reading or nil end
    local result
    local reading = tokenReading(ctx, t)
    if t.base == t.surface then
        result = reading
    elseif Text.isAllKana(t.base) then
        result = Text.toHiragana(t.base)
    else
        local sc, bc = Text.chars(t.surface), Text.chars(t.base)
        local k = 0
        while k < #sc and k < #bc and sc[k + 1] == bc[k + 1] do k = k + 1 end
        local tail_s = Text.toHiragana(table.concat(sc, "", k + 1))
        local tail_b = Text.toHiragana(table.concat(bc, "", k + 1))
        local candidate
        if reading and (tail_s == "" or (Text.isAllKana(tail_s) and reading:sub(-#tail_s) == tail_s)) then
            candidate = reading:sub(1, #reading - #tail_s) .. tail_b
        end
        -- the tokenizer's own entries for the dictionary form know irregular
        -- stems (来 is こ, き or く)
        local first
        for _, e in ipairs(self.tokenizer:exact(t.base)) do
            if e.ctype == t.ctype and e.cform == "基本形" then
                if e.reading == candidate then
                    first = candidate
                    break
                end
                first = first or e.reading
            end
        end
        if t.from_book and candidate then
            result = candidate -- the book knows better than the dictionary
        else
            result = first or candidate
        end
    end
    t.base_reading = result or false
    return result
end

----------------------------------------------------------------------------
-- Choosing a dictionary entry
----------------------------------------------------------------------------

--[[
The dictionary entry meant by the most common words written in kana. JMdict's
frequency marks cannot tell: for いる they favour 要る (to need) over 居る (to
be), for なる 生る (to bear fruit) over 成る (to become).
]]
local PREFERRED = {
    ["する"] = "為る", ["いる"] = "居る", ["ある"] = "有る", ["なる"] = "成る", ["くる"] = "来る",
    ["いく"] = "行く", ["ゆく"] = "行く", ["いう"] = "言う", ["こと"] = "事", ["もの"] = "物", ["とき"] = "時",
    ["ところ"] = "所", ["ため"] = "為", ["よう"] = "様", ["はず"] = "筈", ["わけ"] = "訳", ["ほう"] = "方",
    ["いけない"] = "行けない", ["いい"] = "良い", ["よい"] = "良い", ["できる"] = "出来る", ["みる"] = "見る",
    ["くれる"] = "呉れる", ["もらう"] = "貰う", ["あげる"] = "上げる", ["おく"] = "置く", ["しまう"] = "仕舞う",
    ["ください"] = "下さい", ["くださる"] = "下さる", ["いただく"] = "頂く", ["まま"] = "儘", ["ほど"] = "程",
    ["ただ"] = "只", ["また"] = "又", ["まだ"] = "未だ", ["やはり"] = "矢張り", ["やっぱり"] = "矢っ張り",
    ["うち"] = "内", ["あと"] = "後", ["みんな"] = "皆", ["だれ"] = "誰", ["なに"] = "何", ["なん"] = "何",
    ["どこ"] = "何処", ["いつ"] = "何時", ["これ"] = "此れ", ["それ"] = "其れ", ["あれ"] = "彼", ["ここ"] = "此処",
    ["そこ"] = "其処", ["あそこ"] = "彼処", ["ちょっと"] = "一寸", ["すぐ"] = "直ぐ", ["とても"] = "迚も",
    ["おもう"] = "思う", ["わかる"] = "分かる", ["ほんとう"] = "本当", ["ほんと"] = "本当", ["たくさん"] = "沢山",
    ["みな"] = "皆", ["きみ"] = "君", ["おれ"] = "俺", ["わたし"] = "私", ["あなた"] = "貴方", ["かれ"] = "彼",
    ["ひと"] = "人", ["とこ"] = "所", ["もと"] = "元", ["つもり"] = "積もり", ["ほか"] = "他", ["やる"] = "遣る",
    ["つく"] = "付く", ["つける"] = "付ける", ["とる"] = "取る", ["でる"] = "出る", ["だす"] = "出す",
    ["かける"] = "掛ける", ["かかる"] = "掛かる", ["はいる"] = "入る", ["いれる"] = "入れる", ["きく"] = "聞く",
    ["もつ"] = "持つ", ["しる"] = "知る", ["あう"] = "会う", ["かえる"] = "帰る", ["すむ"] = "住む",
    ["たつ"] = "立つ", ["よる"] = "寄る", ["とまる"] = "止まる", ["やめる"] = "止める", ["かわる"] = "変わる",
    ["なか"] = "中", ["うえ"] = "上", ["した"] = "下", ["まえ"] = "前", ["いま"] = "今", ["こえ"] = "声",
    ["かお"] = "顔", ["め"] = "目", ["て"] = "手", ["き"] = "気", ["ひ"] = "日", ["こ"] = "子",
}
Analysis.PREFERRED = PREFERRED

local function hasHead(e, head)
    for _, h in ipairs(e.heads) do
        if h == head then return true end
    end
    return false
end

local function hasReading(e, reading)
    local want = norm(reading)
    for _, r in ipairs(e.readings) do
        if norm(r) == want then return r end
    end
    return nil
end

-- How well an entry's part of speech fits the class the text asks for.
local function classFit(want, e)
    local c = e.classes
    local wc = want.class
    if wc == "verb" then
        if c.verb then
            local s = 30
            if want.conj and e.conj then
                if e.conj[want.conj] then
                    s = s + 10
                    if want.row and e.godan then s = s + (e.godan[want.row] and 5 or -10) end
                else
                    s = s - 12
                end
            end
            return s
        end
        if c.expression then return 5 end
        if want.suru and c.noun then return e.suru_noun and 38 or 20 end
        return -30
    elseif wc == "adj_i" then
        if c.adj_i or c.adj_i_like then return 40 end
        if c.expression then return 5 end
        return -30
    elseif wc == "noun" or wc == "formal_noun" then
        if c.noun then return 40 end
        if c.pronoun or c.adj_na or c.suffix or c.counter or c.numeral then return 30 end
        if c.adverb then return 15 end
        if c.expression then return 10 end
        if c.verb or c.adj_i then return -25 end
        return 0
    elseif wc == "adj_na" then
        if c.adj_na then return 40 end
        if c.noun then return 30 end
        if c.adverb then return 15 end
        return -20
    elseif wc == "pronoun" then
        if c.pronoun then return 40 end
        if c.noun then return 25 end
        return -10
    elseif wc == "suffix" or wc == "counter" then
        if c.suffix or c.counter then return 40 end
        if c.noun then return 20 end
        return -10
    elseif wc == "prefix" then
        if c.prefix then return 40 end
        if c.noun or c.adj_na then return 10 end
        return -10
    elseif wc == "adverb" then
        if c.adverb then return 40 end
        if c.noun or c.adj_na then return 20 end
        if c.expression or c.conjunction or c.interjection then return 10 end
        return -20
    elseif wc == "prenoun" then
        if c.prenoun then return 40 end
        if c.adj_na or c.noun or c.expression then return 15 end
        return -10
    elseif wc == "conjunction" then
        if c.conjunction then return 40 end
        if c.adverb or c.expression then return 20 end
        return -10
    elseif wc == "interjection" then
        if c.interjection then return 40 end
        if c.expression or c.adverb then return 15 end
        return -5
    elseif wc == "particle" then
        if c.particle then return 40 end
        if c.conjunction then return 15 end
        return -20
    elseif wc == "aux" then
        if c.aux or c.copula then return 40 end
        if c.verb or c.adj_i or c.suffix then return 15 end
        return -10
    end
    return c.expression and 10 or 0
end

-- The dictionary class that names the senses to show for a word class.
local SENSE_CLASS = { verb = "verb", adj_i = "adj_i", adj_na = "adj_na", noun = "noun", formal_noun = "noun",
    adverb = "adverb", pronoun = "pronoun", prenoun = "prenoun", conjunction = "conjunction",
    interjection = "interjection", suffix = "suffix", counter = "counter", prefix = "prefix", particle = "particle",
    aux = "aux", numeral = "numeral" }

--[[
Score an entry for a word.
want = { class, conj, row, suru, kana (the text is in kana), written, reading,
         kanji_hint (the spelling the tokenizer thinks of) }
]]
function Analysis:scoreEntry(e, cand, want)
    local s = classFit(want, e)
    local reading_in_use
    if want.kana then
        reading_in_use = hasReading(e, want.written) or e.readings[1]
        if e.kana_only then s = s + 14
        elseif e.usually_kana then s = s + 12 end
        if not cand.syn then s = s + 10 end -- spelled exactly like the entry (loanwords in katakana)
        if want.kanji_hint and hasHead(e, want.kanji_hint) then s = s + 10 end
        local preferred = PREFERRED[want.written]
        if preferred and hasHead(e, preferred) then s = s + 30 end
    else
        if want.reading then
            reading_in_use = hasReading(e, want.reading)
            if reading_in_use then s = s + 25
            elseif #e.readings > 0 then s = s - 8 end
        end
        if not cand.syn then s = s + 6 end
    end
    -- A word of the JLPT lists is an everyday word whatever its frequency in
    -- newspapers (and JMdict's frequency of a kana word is not reliable:
    -- 生る "to bear fruit" outranks 成る "to become").
    local rank, jlpt = self.lexicon:wordLevel(e, reading_in_use)
    s = s + (60 - math.min(rank, 60)) * 0.3
    if jlpt > 0 then s = s + 4 + jlpt * 6 end
    if e.rare then s = s - 20 end
    if e.marked then s = s - 15 end
    return s - 0.01 * (cand.order or 0), reading_in_use, rank, jlpt
end

--[[
The best vocabulary entry among those found for `terms` (spellings or
readings). Returns { entry, reading, rank, jlpt, score, alternatives } or nil.
`accept(e, cand)` may reject candidates.
]]
function Analysis:chooseEntry(terms, want, accept)
    if not self:hasMeanings() then return nil end
    local best
    local scored, seen = {}, {}
    for _, term in ipairs(terms) do
        for _, cand in ipairs(self.lexicon:entries("vocab", term)) do
            local e = cand.entry
            -- StarDict lists readings and further spellings alike as synonyms:
            -- `syn` is true only when the term is a reading of the entry
            cand = { entry = e, order = cand.order, syn = cand.syn and not hasHead(e, term) }
            if not seen[e] and (not accept or accept(e, cand)) then
                seen[e] = true
                local score, reading, rank, jlpt = self:scoreEntry(e, cand, want)
                local item = { entry = e, reading = reading, rank = rank, jlpt = jlpt, score = score }
                scored[#scored + 1] = item
                if not best or score > best.score then best = item end
            end
        end
    end
    if not best then return nil end
    -- other entries that fit about as well (homophones written in kana)
    local alternatives = {}
    table.sort(scored, function(a, b) return a.score > b.score end)
    for _, item in ipairs(scored) do
        if item ~= best and item.score >= best.score - 8 and #alternatives < 2 then
            alternatives[#alternatives + 1] = item.entry
        end
    end
    best.alternatives = #alternatives > 0 and alternatives or nil
    return best
end

-- Fill a word from a chosen entry.
local function applyEntry(w, pick, class)
    local e = pick.entry
    w.entry = e
    w.alternatives = pick.alternatives
    w.rank, w.jlpt = pick.rank or 99, pick.jlpt or 0
    w.reading = pick.reading or e.readings[1]
    -- the spelling to show: kana for words normally written in kana (それ, not 其れ)
    if e.kana_only or e.usually_kana_first then
        w.dict_form = w.reading or e.readings[1] or e.word
        w.kanji_form = e.heads[1]
    else
        w.dict_form = e.heads[1] or e.readings[1] or e.word
    end
    local sc = SENSE_CLASS[class or w.cls]
    w.gloss = Lexicon.gloss(e, GLOSS_CHARS, 3, sc)
    w.short = Lexicon.firstGloss(e, sc)
    w.brief = Lexicon.briefGloss(e, sc)
    w.key = (e.heads[1] or "") .. "/" .. (w.reading or e.readings[1] or e.word)
end

----------------------------------------------------------------------------
-- Words made of several tokens
----------------------------------------------------------------------------

-- Do the kanji of `text` all appear, in order, in one spelling of the entry?
local function kanjiFit(text, e)
    local kanji = {}
    for c in text:gmatch(Text.CHAR) do
        if Text.isKanji(c) then kanji[#kanji + 1] = c end
    end
    if #kanji == 0 then return true end
    for _, head in ipairs(e.heads) do
        local pos, ok = 1, true
        for _, k in ipairs(kanji) do
            local at = head:find(k, pos, true)
            if not at then
                ok = false
                break
            end
            pos = at + #k
        end
        if ok then return true end
    end
    return false
end

local QUESTION_WORDS = Text.set("何誰") -- plus the kana ones below
local QUESTION_KANA = { ["なに"] = true, ["なん"] = true, ["だれ"] = true, ["どこ"] = true, ["いつ"] = true,
    ["どれ"] = true, ["どちら"] = true, ["どっち"] = true, ["なぜ"] = true, ["いくら"] = true, ["いくつ"] = true,
    ["どう"] = true }
local ADVERB_PARTICLES = { ["に"] = true, ["と"] = true, ["も"] = true, ["で"] = true }

-- May tokens i..j be one dictionary word, going by their classes alone?
local function spanShape(toks, i, j)
    local first, last = toks[i], toks[j]
    local fc, lc = tokenClass(first), tokenClass(last)
    if fc == "particle" or fc == "aux" or fc == "symbol" then return false end
    if fc == "numeral" then
        -- a word made with a number (一度, 百円玉) takes the whole number and
        -- something after it, never a part of 四十二
        local k = i
        while toks[k + 1] and tokenClass(toks[k + 1]) == "numeral" do k = k + 1 end
        if j <= k then return false end
    end
    if lc == "symbol" then return false end
    if lc == "aux" then
        -- only a negation fixed in the expression (間違いなし, 仕方がない)
        if last.ctype ~= "特殊・ナイ" then return false end
        return "negative"
    end
    if lc == "particle" and Text.hasKanji(last.surface) then return true end
    if lc == "particle" then
        -- 何か, 誰も; 本当に, 一緒に: adverbs and the like
        if j ~= i + 1 then return false end
        if QUESTION_WORDS[first.surface] or QUESTION_KANA[first.surface] then
            return (last.surface == "か" or last.surface == "も" or last.surface == "でも") and "adverb" or false
        end
        if (fc == "noun" or fc == "adj_na" or fc == "adverb") and ADVERB_PARTICLES[last.surface] then
            return "adverb"
        end
        return false
    end
    return true
end

--[[
The dictionary word that tokens i..j make up, if any:
{ entry, …, class, last_base } (see chooseEntry).
]]
function Analysis:lookupSpan(ctx, i, j, shape)
    local toks = ctx.tokens
    local last = toks[j]
    local lc = tokenClass(last)
    local head = {}
    for k = i, j - 1 do head[#head + 1] = toks[k].surface end
    head = table.concat(head)
    local written = head .. last.surface
    local written_base = head .. last.base
    local kana = Text.isAllKana(written)
    local all_solid = true
    for k = i, j do
        if not isSolid(toks[k]) then
            all_solid = false
            break
        end
    end
    local want = { written = Text.toHiragana(written_base), kana = kana }
    if shape == "adverb" then
        want.class = "adverb"
    elseif lc == "verb" then
        want.class = "verb"
        want.conj, want.row = conjOf(last)
    elseif lc == "adj_i" or shape == "negative" then
        want.class = "adj_i"
    else
        want.class = "noun"
    end
    local inflects = want.class == "verb" or want.class == "adj_i"
    local function accept(e, cand)
        local c = e.classes
        -- an inflecting end needs an inflecting entry, and the other way round
        if inflects then
            if not (c.verb or c.adj_i or c.adj_i_like or c.expression or c.aux) then return false end
        elseif shape == "adverb" then
            if not (c.adverb or c.conjunction or c.expression or c.pronoun or c.noun) then return false end
        elseif (c.verb or c.adj_i) and not (c.noun or c.adj_na or c.adverb or c.expression or c.pronoun
                or c.suffix or c.counter or c.conjunction or c.interjection or c.prenoun) then
            return false
        end
        if kana then
            -- kana text read as a word: only everyday words (anything, if it
            -- is long enough not to be a coincidence), and never a stretch of
            -- plain grammar
            local rank = self.lexicon:wordLevel(e, hasReading(e, want.written))
            local everyday = e.kana_only or e.usually_kana or rank < 99 or Text.len(written) >= 5
            if not everyday then return false end
            if all_solid and not (e.functional or c.expression or c.conjunction or c.adverb) then return false end
            if shape == "adverb" and not (c.adverb or c.conjunction or c.expression) then return false end
            return true
        end
        if cand.syn then return false end -- text with kanji must match a spelling
        if shape == "adverb" then
            -- 本当に: only when the dictionary has it as a word of its own
            return (c.adverb or c.conjunction or c.expression) and true or false
        end
        return true
    end
    local terms = { written_base }
    if written ~= written_base and not inflects then terms[2] = written end
    if want.class == "noun" and written ~= written_base then terms = { written, written_base } end
    if kana then
        local h = Text.toHiragana(written_base)
        if h ~= written_base then terms[#terms + 1] = h end
    end
    local pick = self:chooseEntry(terms, want, accept)
    if not pick and inflects and written ~= written_base then
        -- an expression the dictionary lists in this very form (すみません)
        pick = self:chooseEntry({ written }, { class = "expression", written = Text.toHiragana(written), kana = kana },
            function(e, cand)
                local c = e.classes
                if not (c.expression or c.interjection or c.adverb or c.conjunction or c.aux or c.copula) then return false end
                if c.verb or c.adj_i then return false end
                return kana or not cand.syn
            end)
        if pick then
            pick.class, pick.fixed = "expression", true
            return pick
        end
    end
    if not pick and lc == "verb" and last.cform == "連用形" and shape == true then
        -- a noun made from a verb stem (大いそぎ = 大急ぎ, 立ち読み)
        local reading = spanReading(ctx, i, j)
        local noun = { class = "noun", written = Text.toHiragana(written), kana = kana, reading = reading }
        pick = self:chooseEntry({ written }, noun, function(e, cand)
            local c = e.classes
            if not (c.noun or c.adj_na) then return false end
            return kana and (e.usually_kana or self.lexicon:wordLevel(e) < 99) or (not kana and not cand.syn)
        end)
        if not pick and not kana and reading then
            pick = self:chooseEntry({ reading }, noun, function(e, cand)
                local c = e.classes
                return (c.noun or c.adj_na) and cand.syn and hasReading(e, reading) and kanjiFit(written, e)
                    and Text.hasKanji(table.concat(e.heads)) or false
            end)
        end
        if pick then
            pick.class, pick.fixed = "noun", true
            return pick
        end
    end
    if not pick and not kana then
        -- mixed spelling (大いそぎ for 大急ぎ, 型ぬき for 型抜き): by reading
        local head_reading = i < j and spanReading(ctx, i, j - 1) or ""
        local last_reading = self:baseReading(ctx, last)
        if head_reading and last_reading then
            local reading = head_reading .. last_reading
            want.reading = reading
            pick = self:chooseEntry({ reading }, want, function(e, cand)
                if not cand.syn and not e.kana_only then return false end
                local c = e.classes
                if inflects and not (c.verb or c.adj_i or c.adj_i_like or c.expression) then return false end
                if not inflects and (c.verb or c.adj_i) and not (c.noun or c.adj_na or c.adverb or c.expression) then
                    return false
                end
                if not hasReading(e, reading) then return false end
                return kanjiFit(written_base, e) and Text.hasKanji(table.concat(e.heads))
            end)
        end
    end
    if not pick then return nil end
    pick.class = want.class
    return pick
end

-- The longest dictionary word starting at token i (two tokens or more), as a word.
function Analysis:compoundAt(ctx, i)
    if not self:hasMeanings() then return nil end
    local toks = ctx.tokens
    local n = #toks
    local maxj = i
    while maxj < n and maxj - i + 1 < MAX_SPAN and not isPunct(toks[maxj + 1]) do maxj = maxj + 1 end
    for j = maxj, i + 1, -1 do
        local shape = spanShape(toks, i, j)
        if shape then
            local pick = self:lookupSpan(ctx, i, j, shape)
            if pick then
                local w = self:newWord(ctx, i, j, "word", pick.class)
                local last = toks[j]
                local head = {}
                for k = i, j - 1 do head[#head + 1] = toks[k].surface end
                w.lemma = table.concat(head) .. (pick.fixed and last.surface or last.base)
                applyEntry(w, pick, pick.class)
                w.content = not pick.entry.functional
                w.compound = true
                -- 三階【さんがい】: the reading a number has there, part by part
                -- (not for 二十歳【はたち】, which the dictionary reads its own way)
                local together = numberReadings(ctx, i, j)
                if together and table.concat(together) == w.reading then w.token_readings = together end
                w.fixed = pick.fixed -- no endings to attach: the form is part of the entry
                if pick.class == "expression" then w.cls = "expression" end
                return w
            end
        end
    end
    return nil
end

----------------------------------------------------------------------------
-- Names and numbers
----------------------------------------------------------------------------

local NAME_KIND = {
    { "surname", "family name" }, { "given name", "given name" }, { "forename", "given name" },
    { "Place", "place" }, { "station", "station" }, { "Company", "company" }, { "Organization", "organization" },
    { "Product", "product" }, { "Work of", "title" }, { "person", "person" },
}
local function nameKind(e)
    local t = e.name_type or (e.senses[1] and e.senses[1].pos[1]) or ""
    for _, k in ipairs(NAME_KIND) do
        if t:find(k[1]) then return k[2] end
    end
    return "name"
end

-- A name entry for a spelling: the one read as `reading` if there is one.
function Analysis:chooseName(surface, reading, prefer)
    local lex = self.lexicon
    if not lex or not lex:has("names") then return nil end
    local cands = lex:entries("names", surface)
    if #cands == 0 then return nil end
    local best, best_score
    for _, cand in ipairs(cands) do
        local e = cand.entry
        local s = -0.01 * cand.order
        if reading and hasReading(e, reading) then s = s + 50 end
        if not cand.syn then s = s + 5 end
        local kind = nameKind(e)
        if prefer == "人名" and (kind == "given name" or kind == "family name" or kind == "person") then s = s + 10 end
        if prefer == "地域" and (kind == "place" or kind == "station") then s = s + 10 end
        if prefer == "組織" and (kind == "company" or kind == "organization") then s = s + 10 end
        if not best or s > best_score then best, best_score = e, s end
    end
    return best, best_score >= 40
end

local function applyName(w, e, reading)
    w.entry = e
    w.dict_form = w.surface
    w.reading = (reading and hasReading(e, reading)) or e.readings[1] or reading
    local name = Lexicon.firstGloss(e) or w.surface
    w.short = name
    w.gloss = name .. " (" .. nameKind(e) .. ")"
    w.key = "N/" .. w.surface
end

-- A name starting at token i, as a word (may span several tokens: 山田 + 太郎).
function Analysis:nameAt(ctx, i)
    local toks = ctx.tokens
    local t = toks[i]
    local lex = self.lexicon
    local is_name = tokenClass(t) == "name"
    if not (lex and lex:has("names")) then
        if is_name then
            local w = self:newWord(ctx, i, i, "name", "name")
            w.lemma, w.dict_form, w.reading = t.surface, t.surface, tokenReading(ctx, t)
            w.gloss, w.short, w.key = "(name)", "(name)", "N/" .. t.surface
            w.content = true
            return w
        end
        return nil
    end
    local function nameable(x)
        if isPunct(x) or not x.surface:find("[\228-\233]") then return false end -- needs kanji
        local c = tokenClass(x)
        return (c == "name" or c == "noun" or c == "suffix" or c == "prefix" or not x.known)
            and Text.isAllKanji(x.surface)
    end
    -- several tokens: only with evidence (the book's reading, or all of them names)
    if nameable(t) then
        local maxj = i
        while maxj < #toks and maxj - i + 1 < MAX_NAME_SPAN and nameable(toks[maxj + 1]) do maxj = maxj + 1 end
        for j = maxj, i + 1, -1 do
            local surface = {}
            local all_names = true
            for k = i, j do
                surface[#surface + 1] = toks[k].surface
                if tokenClass(toks[k]) ~= "name" then all_names = false end
            end
            surface = table.concat(surface)
            local book = bookReading(ctx, toks[i].start, toks[j].start + toks[j].len - 1)
            if book or all_names then
                local e, read_match = self:chooseName(surface, book or spanReading(ctx, i, j), t.pos2)
                if e and (read_match or (all_names and not book)) then
                    local w = self:newWord(ctx, i, j, "name", "name")
                    w.lemma = surface
                    applyName(w, e, book or spanReading(ctx, i, j))
                    w.content = true
                    return w
                end
            end
        end
    end
    if not is_name then return nil end
    -- one token the tokenizer calls a name: a common word of that spelling
    -- (昭和, 東京) is in the vocabulary, a person is in the name dictionary
    local reading = tokenReading(ctx, t)
    local w = self:newWord(ctx, i, i, "name", "name")
    w.lemma = t.surface
    w.content = true
    local vocab = self:chooseEntry({ t.surface }, { class = "noun", reading = reading, written = t.surface },
        function(e, cand) return not cand.syn end)
    local e = self:chooseName(t.surface, reading, t.pos2)
    if vocab and (t.pos2 ~= "人名" or not e) and (vocab.rank < 99 or not e) then
        w.kind, w.cls = "word", "noun"
        applyEntry(w, vocab, "noun")
    elseif e then
        applyName(w, e, reading)
    else
        w.dict_form, w.reading = t.surface, reading
        w.gloss, w.short, w.key = "(name)", "(name)", "N/" .. t.surface
    end
    return w
end

-- A number (with its counter) starting at token i, as a word.
function Analysis:numberAt(ctx, i)
    local toks = ctx.tokens
    if tokenClass(toks[i]) ~= "numeral" then return nil end
    local j = i
    while j < #toks and tokenClass(toks[j + 1]) == "numeral" do j = j + 1 end
    local digits = {}
    for k = i, j do digits[#digits + 1] = toks[k].surface end
    local value = Grammar.parseNumber(table.concat(digits))
    local counter = toks[j + 1]
    local counter_gloss
    if counter and (tokenClass(counter) == "counter" or tokenClass(counter) == "suffix") then
        local pick = self:chooseEntry({ counter.surface }, { class = "counter", written = counter.surface,
            kana = Text.isAllKana(counter.surface), reading = tokenReading(ctx, counter) })
        counter_gloss = pick and Lexicon.firstGloss(pick.entry, "counter") or nil
        if counter_gloss then
            counter_gloss = counter_gloss:gsub("^counter for ", ""):gsub("%s*%b()", "")
        end
        j = j + 1
    else
        counter = nil
    end
    local w = self:newWord(ctx, i, j, "number", "numeral")
    w.lemma, w.dict_form = w.surface, w.surface
    w.reading = spanReading(ctx, i, j)
    local together = numberReadings(ctx, i, j)
    if together then
        w.reading = table.concat(together)
        w.token_readings = together
    end
    w.surface_reading = w.reading
    w.value = value
    local num = value and string.format("%d", value) or table.concat(digits)
    if counter then
        w.counter = counter.surface
        w.short = num .. (counter_gloss and (" " .. counter_gloss) or "")
        w.gloss = num .. " + " .. counter.surface .. (counter_gloss and (": " .. counter_gloss) or " (counter)")
    else
        w.short, w.gloss = num, num
    end
    w.key = "#/" .. w.surface
    w.content = false
    return w
end

----------------------------------------------------------------------------
-- Single tokens
----------------------------------------------------------------------------

function Analysis:newWord(ctx, first, last, kind, cls)
    local toks = ctx.tokens
    local a, b = toks[first], toks[last]
    local surface = {}
    for k = first, last do surface[#surface + 1] = toks[k].surface end
    return {
        kind = kind, cls = cls, first = first, last = last, head_last = last,
        start = a.start, len = b.start + b.len - a.start,
        surface = table.concat(surface),
        rank = 99, jlpt = 0,
    }
end

-- 読める → 読む: the godan verb a potential form belongs to.
local POTENTIAL = { ["える"] = "う", ["ける"] = "く", ["げる"] = "ぐ", ["せる"] = "す", ["てる"] = "つ", ["ねる"] = "ぬ",
    ["べる"] = "ぶ", ["める"] = "む", ["れる"] = "る" }
local POTENTIAL_ROW = { ["う"] = "u", ["く"] = "ku", ["ぐ"] = "gu", ["す"] = "su", ["つ"] = "tsu", ["ぬ"] = "nu",
    ["ぶ"] = "bu", ["む"] = "mu", ["る"] = "ru" }

-- The vocabulary entry for one content token.
function Analysis:lookupToken(ctx, t, class)
    local kana = Text.isAllKana(t.base)
    local want = {
        class = class, written = Text.toHiragana(t.base), kana = kana,
        reading = not kana and self:baseReading(ctx, t) or nil,
        kanji_hint = t.kanji,
    }
    if class == "verb" then want.conj, want.row = conjOf(t) end
    local terms = { t.base }
    if kana then
        local h = Text.toHiragana(t.base)
        if h ~= t.base then terms[#terms + 1] = h end
    end
    local function accept(e, cand)
        -- text with kanji matches a spelling; kana text may match a reading
        if not kana and cand.syn then return false end
        return true
    end
    local pick = self:chooseEntry(terms, want, accept)
    if not pick and not kana and want.reading then
        -- a spelling the dictionary does not list (向う for 向かう): by its reading
        pick = self:chooseEntry({ want.reading }, want, function(e, cand)
            return cand.syn and hasReading(e, want.reading) and Text.hasKanji(table.concat(e.heads))
                and kanjiFit(t.base, e) or false
        end)
    end
    if not pick and class == "adverb" and t.len >= 3 then
        -- 漠然と, 軽々と: the dictionary lists the word without its と / に
        local tail = t.base:sub(-3)
        if tail == "と" or tail == "に" then
            local stem = t.base:sub(1, -4)
            local stem_kana = Text.isAllKana(stem)
            local w2 = { class = "adverb", written = Text.toHiragana(stem), kana = stem_kana,
                reading = want.reading and want.reading:sub(1, -4) or nil }
            pick = self:chooseEntry({ stem }, w2, function(_e, cand) return stem_kana or not cand.syn end)
        end
    end
    local potential = false
    if class == "verb" and t.ctype and t.ctype:find("^一段") and (not pick or not pick.entry.classes.verb) then
        -- a potential form the dictionary does not list: 動ける → 動く
        local chars = Text.chars(t.base)
        local n = #chars
        local ending = n >= 2 and POTENTIAL[chars[n - 1] .. chars[n]]
        if ending then
            local godan = table.concat(chars, "", 1, n - 2) .. ending
            local w2 = { class = "verb", conj = "v5", row = POTENTIAL_ROW[ending], written = Text.toHiragana(godan),
                kana = Text.isAllKana(godan) }
            if not w2.kana and want.reading then
                local rc = Text.chars(want.reading)
                w2.reading = table.concat(rc, "", 1, #rc - 2) .. ending
            end
            local p2 = self:chooseEntry({ godan }, w2, function(e, cand)
                return e.classes.verb and e.conj and e.conj.v5 and (w2.kana or not cand.syn) or false
            end)
            if p2 then
                pick, potential = p2, true
                pick.lemma = godan
            end
        end
    end
    return pick, potential
end

local STUTTER_AFTER = Text.set("、…‥ー-―")

-- A stammered start (い、いくら): one or two kana, a pause, and the same kana again.
local function isStutter(ctx, i)
    local toks = ctx.tokens
    local t, p, nxt = toks[i], toks[i + 1], toks[i + 2]
    if not (p and nxt) or t.len > 2 or not Text.isAllKana(t.surface) then return false end
    if not STUTTER_AFTER[Text.chars(p.surface)[1] or ""] then return false end
    return nxt.surface:sub(1, #t.surface) == t.surface and nxt.len > t.len
end

-- What follows a name.
local NAME_SUFFIXES = {
    ["さん"] = "-san (Mr / Ms)", ["ちゃん"] = "-chan (fond, for children and friends)",
    ["くん"] = "-kun (boys, juniors)", ["君"] = "-kun (boys, juniors)",
    ["さま"] = "-sama (very polite)", ["様"] = "-sama (very polite)", ["氏"] = "Mr / Ms (formal)",
    ["たち"] = "(plural: … and the others)", ["達"] = "(plural: … and the others)", ["ら"] = "(plural)",
    ["殿"] = "-dono (formal, old)", ["先生"] = "teacher, doctor (as a title)", ["先輩"] = "senior (as a title)",
}

-- One token as a word.
function Analysis:singleAt(ctx, i, prev)
    local toks = ctx.tokens
    local t = toks[i]
    local class = tokenClass(t)
    local reading = tokenReading(ctx, t)
    if class == "aux" and t.ctype == "特殊・ダ" and t.cform == "体言接続" then
        -- な between a な-adjective and its noun
        local w = self:newWord(ctx, i, i, "particle", "particle")
        w.lemma, w.dict_form = "な", "な"
        w.particle = { gloss = "joins a な-adjective (or の / よう / みたい) to the noun it describes", role = "describes →" }
        w.gloss, w.short = w.particle.gloss, w.particle.role
        w.attributive = true
        w.key = "P/な"
        return w
    end
    if class == "suffix" and NAME_SUFFIXES[t.surface] and prev and (prev.kind == "name" or prev.cls == "pronoun"
            or prev.cls == "noun") then
        local w = self:newWord(ctx, i, i, "word", "suffix")
        w.lemma, w.dict_form, w.reading = t.surface, t.surface, reading
        w.gloss = NAME_SUFFIXES[t.surface]
        w.short = w.gloss:match("^(.-)%s*%(") or w.gloss
        if w.short == "" then w.short = w.gloss end
        w.key = "S/" .. t.surface
        w.content = false
        return w
    end
    if class == "particle" then
        local w = self:newWord(ctx, i, i, "particle", "particle")
        local info = Grammar.particle(t.surface, t.pos1, t.pos2)
        if t.surface == "と" and prev and prev.cls == "adverb" then
            info = Grammar.PARTICLES["と/副詞化"] -- にこりと, ゆっくりと
        elseif t.surface == "で" and t.pos1 == "接続助詞" and prev and prev.kind ~= "particle"
                and prev.cls ~= "verb" and prev.cls ~= "adj_i" then
            info = Grammar.PARTICLES["で/格助詞"] -- after a noun the tokenizer took for a verb
        end
        w.lemma, w.dict_form = t.surface, t.surface
        w.particle = info
        w.gloss = info and info.gloss or nil
        w.short = info and info.role or nil
        if not w.gloss then
            local pick = self:chooseEntry({ t.surface }, { class = "particle", written = t.surface, kana = true })
            if pick then
                w.entry = pick.entry
                w.gloss = Lexicon.gloss(pick.entry, GLOSS_CHARS, 2, "particle")
                w.short = Lexicon.firstGloss(pick.entry, "particle")
            end
        end
        w.key = "P/" .. t.surface
        return w
    end
    if class == "symbol" or class == "other" then
        local w = self:newWord(ctx, i, i, "other", "symbol")
        w.lemma = t.surface
        return w
    end
    if isStutter(ctx, i) then
        local w = self:newWord(ctx, i, i, "other", "interjection")
        w.lemma, w.stutter = t.surface, true
        w.gloss, w.short = "(stammering)", "…"
        return w
    end
    if class == "formal_noun" and (t.surface == "の" or t.surface == "ん") then
        -- の / ん before だ / です, or at the end: the speaker explains, or asks
        local nxt = toks[i + 1]
        local explaining = not nxt or isPunct(nxt) or (nxt.pos == "助動詞" and (nxt.ctype == "特殊・ダ"
            or nxt.ctype == "特殊・デス") and nxt.cform ~= "体言接続")
            or (nxt.pos == "助詞" and (nxt.pos1 == "終助詞" or nxt.surface == "か" or nxt.surface == "ね" or nxt.surface == "よ"))
        if explaining then
            local w = self:newWord(ctx, i, i, "particle", "particle")
            w.lemma, w.dict_form = t.surface, t.surface
            w.particle = { gloss = "の / ん (+ だ / です): explains, or asks for an explanation: \"it is that …\"",
                role = "(explaining)" }
            w.gloss, w.short = w.particle.gloss, w.particle.role
            w.explaining = true
            w.key = "P/のだ"
            return w
        end
    end
    if class == "formal_noun" then
        local w = self:newWord(ctx, i, i, "word", "noun")
        w.lemma, w.dict_form, w.reading = t.surface, t.surface, reading
        w.formal = true
        local g = Grammar.FORMAL_NOUNS[t.surface]
        if g then
            w.gloss, w.short = g, (g:match("^[^;,]+") or g)
        else
            local pick = self:lookupToken(ctx, t, "noun")
            if pick then applyEntry(w, pick, "noun") end
        end
        w.key = w.key or ("F/" .. t.surface)
        w.content = false
        return w
    end
    if class == "aux" then
        local w = self:newWord(ctx, i, i, "aux", "aux")
        w.lemma, w.dict_form = t.base, t.base
        local pick = self:chooseEntry({ t.base }, { class = "aux", written = t.base, kana = true })
        if pick then
            w.entry = pick.entry
            w.gloss = Lexicon.gloss(pick.entry, GLOSS_CHARS, 2, "aux")
            w.short = Lexicon.firstGloss(pick.entry, "aux")
        end
        w.key = "A/" .. t.base
        return w
    end
    -- a content word
    local cls = class
    if not t.known then
        -- not in the tokenizer's dictionary: a loanword, a name, a sound
        cls = "noun"
    end
    local w = self:newWord(ctx, i, i, "word", cls)
    w.lemma = t.base
    w.surface_reading = reading
    w.content = true
    local pick, potential = self:lookupToken(ctx, t, cls)
    if not pick and not t.known and Text.isAllKatakana(t.surface) then
        local e = self:chooseName(t.surface, nil, nil)
        if e then
            w.kind, w.cls = "name", "name"
            applyName(w, e, nil)
            return w
        end
    end
    if not pick and t.len >= 2 and (t.surface:sub(1, 3) == "お" or t.surface:sub(1, 3) == "ご"
            or t.surface:sub(1, 3) == "御") then
        -- お待ち, ご案内: the word without its polite prefix
        local rest = t.base:sub(4)
        local rest_reading = self:baseReading(ctx, t)
        rest_reading = rest_reading and rest_reading:sub(4) or nil
        local kana = Text.isAllKana(rest)
        pick = self:chooseEntry({ rest }, { class = "noun", written = Text.toHiragana(rest), kana = kana,
            reading = not kana and rest_reading or nil }, function(_e, cand) return kana or not cand.syn end)
        if pick then w.honorific = true end
    end
    if not pick and not t.known and Text.isAllKana(t.surface) then
        w.dict_form, w.reading = t.surface, Text.toHiragana(t.surface)
        w.key = t.surface .. "/"
        if Text.isAllKatakana(t.surface) then
            w.gloss, w.short = "(a name or a foreign word)", "(name?)"
        else
            w.gloss, w.short = "(not in the dictionary: often a sound or manner word)", "(sound?)"
        end
        w.unknown = true
        return w
    end
    if pick then
        applyEntry(w, pick, cls)
        if pick.lemma then w.lemma = pick.lemma end
        if potential then w.potential = true end
        if pick.entry.functional and cls ~= "verb" and cls ~= "adj_i" then w.content = false end
        if w.honorific then
            w.gloss = w.gloss .. " (polite お / ご)"
        end
    else
        w.dict_form = t.base
        w.reading = self:baseReading(ctx, t)
        w.key = t.base .. "/" .. (w.reading or "")
        if t.len == 1 and Text.isKanji(t.surface) and self.lexicon and self.lexicon:has("kanji") then
            local hits = self.lexicon:entries("kanji", t.surface)
            if hits[1] then
                w.entry = hits[1].entry
                w.gloss = Lexicon.gloss(hits[1].entry, GLOSS_CHARS, 2)
                w.short = Lexicon.firstGloss(hits[1].entry)
                w.kanji_entry = true
            end
        end
    end
    return w
end

----------------------------------------------------------------------------
-- Conjugation
----------------------------------------------------------------------------

local STEPS = Grammar.STEPS

local function addStep(w, id, tok)
    local step = STEPS[id]
    if not step then return end
    w.steps = w.steps or {}
    w.steps[#w.steps + 1] = step
    w.form = w.form or {}
    for k, v in pairs(step.flags) do w.form[k] = v end
    if tok then w.step_tokens = w.step_tokens or {} w.step_tokens[#w.steps] = tok end
end

local function takesTe(t)
    local cf = t.cform or ""
    return cf == "連用タ接続" or cf == "連用形" or cf == "連用テ接続"
end

--[[
Attach the endings after the head of a word (tokens after w.head_last) and
describe them: 食べ + させ + られ + なかっ + た → causative, passive, negative,
past. Extends w.last / w.surface.
]]
function Analysis:attachChain(ctx, w)
    local toks = ctx.tokens
    local k = w.head_last
    local cur = toks[k]
    local cc = tokenClass(cur)
    if w.fixed then return end
    local inflecting = cc == "verb" or cc == "adj_i" or (cc == "aux" and cur.ctype == "特殊・ナイ")
    -- 満足 + そう: looks satisfied
    if not inflecting and (cc == "adj_na" or cc == "noun") and toks[k + 1] and toks[k + 1].surface == "そう"
            and toks[k + 1].pos1 == "接尾" and toks[k + 1].pos2 == "助動詞語幹" then
        addStep(w, "sou", toks[k + 1])
        k = k + 1
        local b = toks[k]
        w.last, w.len = k, b.start + b.len - w.start
        w.surface = w.surface .. b.surface
        return
    end
    -- 勉強 + する: one verb
    if not inflecting and (cc == "noun" or cc == "adj_na") and toks[k + 1] then
        local nxt = toks[k + 1]
        local is_suru_noun = cur.pos1 == "サ変接続" or (w.entry and w.entry.suru_noun)
        if nxt.pos == "動詞" and nxt.pos1 == "自立" and nxt.ctype and nxt.ctype:find("^サ変") and nxt.base == "する"
                and is_suru_noun and w.kind == "word" then
            k = k + 1
            cur = nxt
            w.suru = true
            w.noun_cls = w.cls
            w.cls = "verb"
            w.lemma = w.lemma .. "する"
            if w.dict_form then w.dict_form = w.dict_form .. "する" end
            if w.reading then w.reading = w.reading .. "する" end
            inflecting = true
        end
    end
    if not inflecting then return end
    if w.potential then addStep(w, "potential") end
    while true do
        local nxt = toks[k + 1]
        if not nxt or isPunct(nxt) then break end
        local np, np1, nb = nxt.pos, nxt.pos1, nxt.base
        if np == "動詞" and np1 == "接尾" then
            if nb == "れる" then
                addStep(w, "passive", nxt)
            elseif nb == "られる" then
                local ct = cur.ctype or ""
                if ct:find("^一段") or ct:find("^カ変") then
                    addStep(w, w.form and w.form.causative and "passive" or "passive_potential", nxt)
                else
                    addStep(w, "passive", nxt)
                end
            elseif nb == "せる" or nb == "させる" then
                addStep(w, "causative", nxt)
            elseif nb == "がる" then
                addStep(w, "garu", nxt)
            else
                break
            end
            k, cur = k + 1, nxt
        elseif np == "助動詞" then
            local ct = nxt.ctype or ""
            if ct == "特殊・タ" then
                if nxt.cform == "仮定形" then
                    addStep(w, "tara", nxt)
                    k = k + 1
                    break
                end
                addStep(w, "past", nxt)
            elseif ct == "特殊・ナイ" then
                if (nxt.cform or ""):find("^仮定縮約") then
                    addStep(w, "nakya", nxt)
                    k = k + 1
                    break
                end
                addStep(w, "negative", nxt)
            elseif ct == "特殊・ヌ" or nb == "ん" or nb == "ぬ" then
                if nxt.surface == "ず" then
                    addStep(w, "zu", nxt)
                else
                    addStep(w, "negative", nxt)
                end
            elseif ct == "特殊・マス" then
                addStep(w, "polite", nxt)
            elseif ct == "特殊・タイ" then
                addStep(w, "tai", nxt)
            elseif (nb == "う" or nb == "よう") and (cur.cform == "未然ウ接続" or cur.ctype == "特殊・マス") then
                addStep(w, "volitional", nxt)
            elseif nb == "う" and cur.ctype == "特殊・タ" then
                addStep(w, "guess", nxt) -- 切れてしまったろう
            elseif nb == "まい" then
                addStep(w, "mai", nxt)
            elseif ct == "特殊・デス" and (tokenClass(cur) == "adj_i" or cur.ctype == "特殊・ナイ"
                    or cur.ctype == "特殊・タイ" or cur.ctype == "特殊・タ") then
                addStep(w, "polite", nxt)
            else
                break
            end
            k, cur = k + 1, nxt
        elseif np == "助詞" and np1 == "接続助詞" and (nxt.surface == "て" or nxt.surface == "で") and takesTe(cur) then
            local aux = toks[k + 2]
            local id = aux and (aux.pos == "動詞" or aux.pos == "形容詞") and aux.pos1 == "非自立" and Grammar.TE_AUX[aux.base]
            if id then
                if aux.base == "くださる" and (aux.cform or ""):find("^命令") then id = "te_kudasai" end
                addStep(w, id, aux)
                k, cur = k + 2, aux
            else
                addStep(w, "te", nxt)
                k = k + 1
                break
            end
        elseif np == "助詞" and np1 == "接続助詞" and nxt.surface == "ば" and cur.cform == "仮定形" then
            addStep(w, "conditional", nxt)
            k = k + 1
            break
        elseif np == "助詞" and np1 == "並立助詞" and (nxt.surface == "たり" or nxt.surface == "だり") then
            addStep(w, "tari", nxt)
            k = k + 1
            break
        elseif (np == "動詞" or np == "形容詞") and np1 == "非自立" and Grammar.STEM_AUX[nb]
                and (cur.cform == "連用形" or cur.cform == "連用タ接続" or cur.cform == "ガル接続") then
            addStep(w, Grammar.STEM_AUX[nb], nxt)
            k, cur = k + 1, nxt
        elseif np == "動詞" and np1 == "非自立" and nb == "なさる" and (nxt.cform or ""):find("^命令") then
            addStep(w, "nasai", nxt)
            k, cur = k + 1, nxt
        elseif np == "名詞" and np1 == "接尾" and nxt.pos2 == "助動詞語幹" and nxt.surface == "そう" then
            addStep(w, "sou", nxt)
            k = k + 1
            break
        elseif np == "名詞" and np1 == "接尾" and nxt.surface == "さ" and tokenClass(cur) == "adj_i" then
            addStep(w, "sa", nxt)
            k = k + 1
            break
        else
            break
        end
    end
    -- what the last form says by itself
    local cf = cur.cform or ""
    local last_step = w.steps and w.steps[#w.steps]
    local closed = last_step and (last_step.id == "te" or last_step.id == "conditional" or last_step.id == "tara"
        or last_step.id == "tari" or last_step.id == "sou" or last_step.id == "sa" or last_step.id == "nakya"
        or last_step.id == "zu")
    if not closed then
        if cf:find("^命令") then
            if not (last_step and (last_step.id == "te_kudasai" or last_step.id == "nasai")) then
                addStep(w, "imperative")
            end
        elseif cf:find("^仮定縮約") then
            addStep(w, "conditional")
        elseif tokenClass(cur) == "adj_i" and cf == "連用テ接続" and cur.pos1 == "自立" and cur.ctype ~= "特殊・ナイ" then
            addStep(w, "adverbial")
        elseif tokenClass(cur) == "verb" and cf == "連用形" then
            addStep(w, "stem")
        end
    end
    if k > w.last then
        local b = toks[k]
        w.last = k
        w.len = b.start + b.len - w.start
        local surface = {}
        for x = w.first, k do surface[#surface + 1] = toks[x].surface end
        w.surface = table.concat(surface)
    end
end

--[[
The copula in its forms (だった, でした, だろう, じゃない, ではありません, である)
starting at token i, as one word; nil when token i is not a copula.
]]
function Analysis:copulaAt(ctx, i, prev)
    local toks = ctx.tokens
    local t = toks[i]
    local k
    local form = {}
    local function neg(from)
        -- ない / ありません after で(は) / じゃ
        local a = toks[from]
        if not a then return nil end
        if a.base == "ない" and (a.pos == "形容詞" or a.pos == "助動詞") then
            form.neg = true
            return from
        end
        if a.base == "ある" and toks[from + 1] and toks[from + 1].ctype == "特殊・マス" and toks[from + 2]
                and (toks[from + 2].base == "ん" or toks[from + 2].base == "ぬ") then
            form.neg, form.polite = true, true
            return from + 2
        end
        return nil
    end
    local is_da = t.pos == "助動詞" and (t.ctype == "特殊・ダ" or t.ctype == "特殊・デス")
    if is_da then
        if t.cform == "体言接続" then return nil end -- な before a noun
        k = i
        if t.ctype == "特殊・デス" then form.polite = true end
        if t.surface == "で" then
            -- で + ある / は + ない / ござる
            local nxt = toks[i + 1]
            local skip = (nxt and nxt.pos == "助詞" and (nxt.surface == "は" or nxt.surface == "も")) and 1 or 0
            local a = toks[i + 1 + skip]
            if a and (a.base == "ある" or a.base == "ござる") and a.pos ~= "名詞" and skip == 0 then
                k = i + 1
                if a.base == "ござる" then
                    form.polite = true
                    -- ござん + す: ございます in an old-fashioned way of speaking
                    if a.surface == "ござん" and toks[k + 1] and toks[k + 1].surface == "す" then k = k + 1 end
                end
            else
                local e = neg(i + 1 + skip)
                if e then k = e else return nil end
            end
        elseif t.cform == "仮定形" then
            form.conditional = true
        end
    elseif (t.surface == "じゃ" or t.surface == "で") and t.pos == "助詞" and prev and NOUNISH[prev.cls] then
        local nxt = toks[i + 1]
        local skip = (t.surface == "で" and nxt and nxt.pos == "助詞" and (nxt.surface == "は" or nxt.surface == "も")) and 1 or 0
        if t.surface == "で" and skip == 0 then return nil end
        local e = neg(i + 1 + skip)
        if not e then return nil end
        k = e
    else
        return nil
    end
    -- endings: た, う, ます, です
    while true do
        local nxt = toks[k + 1]
        if not nxt or nxt.pos ~= "助動詞" then break end
        if nxt.ctype == "特殊・タ" then
            if nxt.cform == "仮定形" then form.conditional = true else form.past = true end
        elseif nxt.base == "う" then
            form.guess = true
        elseif nxt.ctype == "特殊・マス" then
            form.polite = true
        elseif nxt.ctype == "特殊・デス" and (form.neg or form.past) then
            form.polite = true
        elseif nxt.ctype == "特殊・ナイ" and toks[k].base == "ある" then
            form.neg = true
        elseif (nxt.base == "ん" or nxt.base == "ぬ") and toks[k].ctype == "特殊・マス" then
            form.neg = true
        else
            break
        end
        k = k + 1
    end
    local w = self:newWord(ctx, i, k, "aux", "copula")
    w.lemma, w.dict_form = "だ", "だ"
    w.form = form
    w.copula = true
    local parts = {}
    if form.neg then parts[#parts + 1] = "is not" else parts[#parts + 1] = "is" end
    if form.past then parts[1] = form.neg and "was not" or "was" end
    if form.guess then parts[1] = "probably " .. parts[1] end
    if form.conditional then parts[1] = "if it " .. parts[1] end
    if form.polite then parts[#parts + 1] = "(polite)" end
    w.short = parts[1]
    w.gloss = "to be: " .. table.concat(parts, " ")
    w.key = "A/だ"
    return w
end

----------------------------------------------------------------------------
-- The sentence
----------------------------------------------------------------------------

-- The book's furigana as groups per character: group[k] = { first, last, rt }.
local function rubyGroups(ruby, n)
    if not ruby or #ruby == 0 then return nil end
    local group, any = {}, false
    for _, r in ipairs(ruby) do
        local first, last = r.start, r.start + r.len - 1
        local rt = r.rt and norm(r.rt) or ""
        -- readings are compared without regard to small kana; keep the printed one for display
        if first >= 1 and last <= n and last >= first and rt ~= "" then
            local g = { first = first, last = last, rt = Text.toHiragana((r.rt:gsub("%s", ""))), shown = r.rt }
            for k = first, last do group[k] = g end
            any = true
        end
    end
    return any and group or nil
end

--[[--
Analyse a sentence.
@param text the sentence
@param ruby the book's furigana in it: { { start, len, rt }, … } (characters), or nil
@return { text, chars, tokens, plain_tokens, words, ruby }; plain_tokens is the
        tokenization kuromoji gives (for furigana exactly as the generator's)
        when it differs from `tokens`, else nil
]]
function Analysis:analyze(text, ruby)
    local tk = self.tokenizer
    local tokens, chars, used_kana = tk:tokenize(text, { kana = true, ruby = ruby })
    local ctx = { text = text, chars = chars, tokens = tokens, group = rubyGroups(ruby, #chars) }
    local words = {}
    local n = #tokens
    local i = 1
    while i <= n do
        local t = tokens[i]
        local w
        if isPunct(t) then
            local j = i
            while j < n and isPunct(tokens[j + 1]) do j = j + 1 end
            w = self:newWord(ctx, i, j, "punct", "symbol")
        else
            local prev = words[#words]
            w = self:copulaAt(ctx, i, prev)
            if not w then
                w = self:compoundAt(ctx, i)
                local name = self:nameAt(ctx, i)
                if name and (not w or name.last > w.last or (name.last == w.last and name.kind == "name"
                        and tokenClass(t) == "name" and w.rank >= 99)) then
                    w = name
                end
                local polite = not w and tokenClass(t) == "prefix" and (t.surface == "お" or t.surface == "ご"
                    or t.surface == "御") and tokens[i + 1] and not isPunct(tokens[i + 1])
                    and tokenClass(tokens[i + 1]) ~= "particle" and tokenClass(tokens[i + 1]) ~= "aux"
                if polite then
                    -- お + 持ち, ご + 案内: the word itself, said politely
                    w = self:compoundAt(ctx, i + 1) or self:numberAt(ctx, i + 1) or self:singleAt(ctx, i + 1, prev)
                    w.first, w.start = i, t.start
                    w.len = w.len + t.len
                    w.surface = t.surface .. w.surface
                    w.surface_reading = nil     -- worked out below, with the prefix
                    w.honorific = true
                    if w.gloss then w.gloss = w.gloss .. " (polite " .. t.surface .. ")" end
                end
                w = w or self:numberAt(ctx, i) or self:singleAt(ctx, i, prev)
                if w.kind == "word" then self:attachChain(ctx, w) end
            end
        end
        w.index = #words + 1
        words[#words + 1] = w
        i = w.last + 1
    end
    -- readings of the words as written
    for _, w in ipairs(words) do
        if w.kind ~= "punct" then
            if w.surface_reading == nil then
                w.surface_reading = spanReading(ctx, w.first, w.last)
            elseif w.last > w.head_last then
                -- it is the reading of the head: the endings follow (笑っ + た)
                local tail = spanReading(ctx, w.head_last + 1, w.last)
                w.surface_reading = tail and (w.surface_reading .. tail) or nil
            end
        end
    end
    local result = { text = text, chars = chars, tokens = tokens, words = words, ruby = ruby, group = ctx.group }
    if used_kana or ctx.group then
        -- what kuromoji alone makes of it, for furigana exactly like the generator's
        result.plain_tokens = tk:tokenize(text)
    end
    return result
end

Analysis.isPunct = isPunct
Analysis.isSolid = isSolid
Analysis.bookReading = bookReading
Analysis.NOUNISH = NOUNISH

return Analysis
