--[[--
The sentence as a reader takes it in: phrase by phrase.

From the words of yomu/analysis.lua this module makes

  * phrases (文節): a content word with the particles and endings after it,
    each with a short English gloss and the job it does in the sentence
    (先生の言葉を → "the teacher's words · object"),
  * grammar points: the patterns of the reader's grammar and expression
    dictionaries found in the sentence (てしまう, ように, かもしれない),
  * furigana for the whole sentence: the book's own where it prints some,
    the tokenizer's (as japaneseFuriganaGenerator shows them) elsewhere.

All of it reads in Japanese order. Nothing here tries to be a translation.

@module yomu.structure
]]

local En = require("yomu/english")
local Grammar = require("yomu/grammar")
local Lexicon = require("yomu/lexicon")
local Text = require("yomu/text")
local Tokenizer = require("yomu/tokenizer")

local Structure = {}

local norm = Tokenizer.normalizeReading

local NOUNISH = { noun = true, name = true, pronoun = true, numeral = true, suffix = true, counter = true,
    adj_na = true }

----------------------------------------------------------------------------
-- Phrases
----------------------------------------------------------------------------

-- May word w continue the phrase whose last content word is prev?
local function joins(prev, w)
    if prev.kind == "other" or w.kind == "other" then return false end
    if w.formal then return false end
    if prev.cls == "prefix" then return true end
    if w.cls == "suffix" or w.cls == "counter" then return NOUNISH[prev.cls] or prev.kind == "number" end
    if prev.cls == "prenoun" then return NOUNISH[w.cls] or w.kind == "number" end
    local pn = (prev.cls == "noun" or prev.cls == "name" or prev.cls == "numeral" or prev.cls == "suffix"
        or prev.cls == "counter") and not prev.formal
    local wn = w.cls == "noun" or w.cls == "name" or w.cls == "numeral"
    return pn and wn
end

local function hasAny(text, set)
    for c in text:gmatch(Text.CHAR) do
        if set[c] then return true end
    end
    return false
end

local function onlyOpeners(text)
    for c in text:gmatch(Text.CHAR) do
        if not Text.OPENERS[c] and Text.charType(c) ~= "space" then return false end
    end
    return true
end

local CLOSING_STEPS = { te = "and", stem = "and", conditional = "if", tara = "if / when", tari = "such as",
    zu = "without", nakya = "must" }

-- The English of a phrase's content words: "Taro-san", "that book", "pencil case".
local function nounGloss(ch)
    local parts = {}
    for _, w in ipairs(ch.content) do
        local g
        if w.kind == "name" then
            g = w.short
        elseif w.kind == "number" then
            g = w.short
        elseif w.cls == "suffix" and w.short and w.short:sub(1, 1) == "-" then
            -- -san, -chan: stick to the name
            if #parts > 0 then
                parts[#parts] = parts[#parts] .. w.short
                g = nil
            else
                g = w.short
            end
        elseif w.cls == "suffix" and w.gloss and w.gloss:sub(1, 1) == "(" then
            g = nil -- (plural)
        elseif w.explaining then
            g = nil
        else
            g = En.clean(w.short) or w.short
        end
        if g and g ~= "" and parts[#parts] ~= g then parts[#parts + 1] = g end
    end
    return table.concat(parts, " ")
end

-- The English of a predicate: "was answering", "isn't red", "looks satisfied".
local function predicateGloss(ch, attributive)
    local w = ch.head
    local form = w.form or {}
    if w.cls == "verb" or w.cls == "expression" and w.entry and w.entry.classes.verb then
        local base
        if w.suru then
            -- a noun + する: the dictionary gives the noun ("research"), not a verb
            local noun = En.clean(w.short) or w.short
            if not noun then return nil end
            if form.passive then
                local f2 = {}
                for k, v in pairs(form) do f2[k] = v end
                f2.passive = nil
                return En.verbPhrase("be", f2) .. " subject to " .. noun
            end
            base = "do " .. noun
        else
            base = En.clean(w.short, true) or w.short
        end
        if not base then return nil end
        return En.verbPhrase(base, form)
    elseif w.cls == "adj_i" then
        local adj = En.clean(w.short) or w.short
        if not adj then return nil end
        if form.adverb then return adj .. " (-ly)" end
        if form.noun then return adj .. " (-ness)" end
        if form.te then return adj .. (form.neg and " (not), and" or ", and") end
        if attributive and not form.past and not form.conditional then
            return (form.neg and "not " or "") .. adj
        end
        return En.copulaPhrase(adj, form)
    end
    return nil
end

--[[--
The phrases of an analysed sentence. Each one is {
  words     its words, in order      content   the content words among them
  head      the word that carries it tail      particles and auxiliaries after it
  first, last   word indices         start, len   characters
  text      as written, without the punctuation around it
  open, close   punctuation before / after it
  kind      "noun" | "verb" | "adjective" | "adverb" | "link" | "other"
  gloss     short English (nil without a dictionary)
  role      what it does: "topic", "object", "because", "describes →", … (may be nil)
  reading   the phrase in kana, when known
  comma, final   it ends with a comma / the sentence ends after it
}
]]
function Structure.phrases(a)
    if a.phrases then return a.phrases end
    local list = {}
    local cur
    local pending_open = ""
    local function start(w)
        cur = { words = {}, content = {}, tail = {}, first = w.index, start = w.start, open = pending_open }
        pending_open = ""
        list[#list + 1] = cur
        return cur
    end
    for _, w in ipairs(a.words) do
        if w.kind == "punct" then
            if (not cur or cur.closed) and onlyOpeners(w.surface) then
                pending_open = pending_open .. w.surface
            elseif cur then
                -- trailing opening brackets belong to what follows: 「…」と、「…
                local close, open = w.surface, ""
                local chars = Text.chars(w.surface)
                local k = #chars
                while k >= 1 and (Text.OPENERS[chars[k]] or Text.charType(chars[k]) == "space") do k = k - 1 end
                if k < #chars then
                    close, open = table.concat(chars, "", 1, k), table.concat(chars, "", k + 1)
                end
                cur.close = (cur.close or "") .. close
                cur.closed = true
                if hasAny(close, Text.COMMAS) then cur.comma = true end
                if hasAny(close, Text.TERMINATORS) then cur.final = true end
                if hasAny(close, Text.CLOSERS) then cur.quoted_end = true end
                pending_open = pending_open .. open
            else
                pending_open = pending_open .. w.surface
            end
        elseif w.kind == "particle" or w.kind == "aux" then
            if cur and cur.closed and cur.quoted_end and not cur.comma and pending_open == "" then
                -- 「…」と: the particle belongs to the quotation
                cur.closed = false
                cur.reopened = true
                cur.close = nil
            end
            if not cur or cur.closed then start(w) end
            cur.words[#cur.words + 1] = w
            cur.tail[#cur.tail + 1] = w
            cur.last = w.index
        else
            local prev = cur and cur.content[#cur.content]
            if cur and not cur.closed and #cur.tail == 0 and prev and joins(prev, w) then
                cur.words[#cur.words + 1] = w
                cur.content[#cur.content + 1] = w
                if not (w.cls == "suffix" or w.cls == "counter") then cur.head = w end
            else
                start(w)
                cur.words[1] = w
                cur.content[1] = w
                cur.head = w
            end
            cur.last = w.index
        end
    end
    for i, ch in ipairs(list) do
        local lastw = a.words[ch.last]
        ch.index = i
        ch.len = lastw.start + lastw.len - ch.start
        ch.text = table.concat(a.chars, "", ch.start, ch.start + ch.len - 1)
        local readings = {}
        for _, w in ipairs(ch.words) do
            local r = w.surface_reading or (Text.isAllKana(w.surface) and Text.toHiragana(w.surface))
            if not r then
                readings = nil
                break
            end
            readings[#readings + 1] = r
        end
        ch.reading = readings and table.concat(readings) or nil
        local head = ch.head
        if not head then
            ch.kind = "link"
        elseif head.cls == "verb" then
            ch.kind = "verb"
        elseif head.cls == "adj_i" then
            ch.kind = "adjective"
        elseif NOUNISH[head.cls] or head.kind == "number" or head.kind == "name" or head.formal then
            ch.kind = "noun"
        elseif head.cls == "adverb" then
            ch.kind = "adverb"
        else
            ch.kind = "other"
        end
    end
    -- roles and glosses need the neighbours
    for i, ch in ipairs(list) do
        local nxt = list[i + 1]
        local head = ch.head
        local roles = {}
        local copula
        local function add(r)
            if r and r ~= "" and roles[#roles] ~= r and #roles < 2 then roles[#roles + 1] = r end
        end
        local predicate = ch.kind == "verb" or ch.kind == "adjective"
        local steps = head and head.steps
        local last_step = steps and steps[#steps]
        if last_step and CLOSING_STEPS[last_step.id] and #ch.tail == 0 then
            add(CLOSING_STEPS[last_step.id])
            if last_step.id == "te" or last_step.id == "stem" then ch.linking = true end
        end
        for k, p in ipairs(ch.tail) do
            if p.copula then
                copula = p
            elseif p.kind == "particle" then
                local info = p.particle
                local role = info and info.role
                if p.surface == "な" and predicate and k == #ch.tail and head.steps == nil and (ch.final or not nxt) then
                    role = Grammar.PROHIBITION.role
                elseif p.surface == "と" and ch.reopened then
                    role = "quote"
                elseif p.surface == "と" and predicate and nxt and nxt.head then
                    -- と after a clause: a quotation before a verb of saying or thinking
                    local h = nxt.head
                    if Grammar.QUOTE_VERBS[h.lemma or ""] or Grammar.QUOTE_VERBS[h.dict_form or ""] then role = "quote" end
                elseif p.surface == "に" and info and info.role == "to / at" and nxt then
                    -- に before a passive is the doer; before なる, what something becomes
                    local h = nxt.head
                    if h and h.form and h.form.passive then role = "by"
                    elseif h and (h.lemma == "なる" or h.dict_form == "なる") then role = "(becomes)" end
                end
                add(role)
            end
        end
        ch.copula = copula
        -- a clause or adjective right before a noun describes that noun
        if predicate and #ch.tail == 0 and not ch.closed and nxt and nxt.kind == "noun" and #roles == 0
                and not (head.form and (head.form.polite or head.form.volitional or head.form.imperative)) then
            add("describes →")
            ch.attributive = true
        end
        ch.role = #roles > 0 and table.concat(roles, " · ") or nil
        -- gloss
        local gloss
        if head and head.stutter then
            gloss = "…"
        elseif predicate then
            gloss = predicateGloss(ch, ch.attributive)
        elseif ch.kind == "noun" then
            gloss = nounGloss(ch)
            if gloss == "" then gloss = nil end
            if head.steps and head.steps[1] and head.steps[1].id == "sou" and gloss then gloss = gloss .. " (looks so)" end
            if copula and gloss then gloss = En.copulaPhrase(gloss, copula.form or {}) end
        elseif head then
            gloss = head.short and (En.clean(head.short) or head.short) or nil
        elseif copula then
            gloss = copula.short
            for _, p in ipairs(ch.tail) do
                if p.explaining then gloss = "it " .. gloss .. " that …" end
            end
        end
        ch.gloss = gloss
    end
    a.phrases = list
    return list
end

--[[--
Phrases made only of grammar (ように, みたいな, とたん) say little by their words:
give them the title of the grammar point that covers them.
]]
function Structure.glossPhrasesWithGrammar(a, lexicon)
    if a.phrases_glossed then return end
    a.phrases_glossed = true
    local points = Structure.grammar(a, lexicon)
    if #points == 0 then return end
    for _, ch in ipairs(Structure.phrases(a)) do
        local head = ch.head
        if not head or head.formal or head.content == false then
            local first, last = a.words[ch.first].first, a.words[ch.last].last
            for _, g in ipairs(points) do
                if g.first == first and g.last <= last and g.title ~= "" and g.last >= (head and head.head_last or first) then
                    ch.gloss = g.title
                    ch.from_grammar = g
                    if g.last == last then ch.role = nil end -- the title says it all
                    break
                end
            end
        end
    end
end

----------------------------------------------------------------------------
-- Grammar points from the reader's dictionaries
----------------------------------------------------------------------------

local MAX_POINT_TOKENS = 9
local MAX_POINT_CHARS = 16

-- Formal nouns too general to be a grammar point on their own (the patterns
-- built on them — ことがある, ものだ, ようになる — are found as longer matches).
local GENERIC = Text.set("の ん") -- single characters; the words follow
for _, w in ipairs({ "もの", "こと", "よう", "ほう", "うち", "なか", "うえ", "まえ", "あと", "した", "とき", "ところ",
        "物", "事", "様", "方", "内", "中", "上", "前", "後", "下", "時", "所" }) do
    GENERIC[w] = true
end

-- The title of a grammar entry without the leading 「pattern」, which repeats the match.
local function pointTitle(matched, item)
    local title = item.title or ""
    local OPEN = { ["「"] = "」", ["『"] = "』" }
    while true do
        title = title:gsub("^%s+", ""):gsub("^/%s*", "")
        local closer = OPEN[title:sub(1, 3)]
        if not closer then break end
        local e = title:find(closer, 4, true)
        if not e then break end
        title = title:sub(e + #closer)
    end
    title = title:gsub("^%s+", "")
    if title == "" or title:find(matched, 1, true) == 1 then
        title = item.meaning or title
    end
    return title
end
Structure.pointTitle = pointTitle

-- The entries of a grammar dictionary hit, as { title, meaning, extra, dict_name }.
local function pointItems(hits)
    local items, seen = {}, {}
    table.sort(hits, function(x, y)
        if x.syn ~= y.syn then return not x.syn end
        return x.order < y.order
    end)
    for _, hit in ipairs(hits) do
        local id = hit.sd.id .. hit.index
        if not seen[id] then
            seen[id] = true
            local word = hit.sd:entryInfo(hit.index)
            local divs = Lexicon.divTexts(hit.sd:definition(hit.index))
            items[#items + 1] = { word = word, title = divs[1], meaning = divs[2], extra = { unpack(divs, 3) },
                dict_name = hit.sd.name }
        end
    end
    return items
end

--[[--
What the reader's grammar dictionaries say about a pattern (てしまう, ように):
the items of its entries, or nil. Used for the notes of conjugation steps.
]]
function Structure.lookupPattern(lexicon, pattern)
    if not lexicon then return nil end
    for _, role in ipairs({ "grammar", "expr" }) do
        if lexicon:has(role) then
            local hits = lexicon:lookup(role, pattern)
            if #hits > 0 then
                local copy = {}
                for k, h in ipairs(hits) do copy[k] = h end
                return pointItems(copy)
            end
        end
    end
    return nil
end

--[[--
Grammar points: the patterns of the reader's grammar and expression
dictionaries in the sentence, in order. Each is { first, last (tokens), start,
len (characters), text (the pattern as the dictionary names it), role
("grammar" | "expr"), title (one line), id, items = { { title, meaning,
extra = {…}, dict_name } } }. Empty without such dictionaries.

A pattern is something between or after words (ないといけない, とたん, ように,
って). What happens inside one conjugated word (食べていた) is not listed here:
the word's own steps say it (see Grammar.STEPS).
]]
function Structure.grammar(a, lexicon)
    if a.grammar then return a.grammar end
    a.grammar = {}
    if not lexicon then return a.grammar end
    local roles = {}
    if lexicon:has("grammar") then roles[#roles + 1] = "grammar" end
    if lexicon:has("expr") then roles[#roles + 1] = "expr" end
    if #roles == 0 then return a.grammar end
    local Analysis = require("yomu/analysis")
    local toks = a.tokens
    local n = #toks
    local word_of = {}
    for _, w in ipairs(a.words) do
        for k = w.first, w.last do word_of[k] = w end
    end
    local function functionWord(w)
        return w.kind == "particle" or w.kind == "aux" or w.formal or w.cls == "conjunction" or w.fixed
            or (w.kind == "word" and w.content == false and w.cls ~= "suffix")
    end
    local found = {}
    -- A pattern may start at a token, or at the ending of a conjugated word (高|かっ + た).
    local function tryFrom(i, inner_prefix)
        local w1 = word_of[i]
        if not w1 or w1.kind == "punct" then return end
        local at_word_start = i == w1.first and not inner_prefix
        local parts, readings = {}, {}
        local chars = 0
        for j = i, math.min(n, i + MAX_POINT_TOKENS - 1) do
            local t = toks[j]
            if Analysis.isPunct(t) then break end
            local surface = t.surface
            local reading = t.final_reading or t.reading or surface
            if j == i and inner_prefix then
                surface = surface:sub(#inner_prefix + 1)
                reading = surface
            end
            chars = chars + Text.len(surface)
            if chars > MAX_POINT_CHARS then break end
            local head = table.concat(parts)
            local head_reading = table.concat(readings)
            parts[#parts + 1] = surface
            readings[#readings + 1] = reading
            local w2 = word_of[j]
            local at_word_end = j == w2.last or j == w2.head_last
            if chars >= 2 and at_word_end and not (inner_prefix and j == i) then
                -- candidates: as written, with the last word in its dictionary form, and in kana
                local keys = { head .. surface }
                if t.base ~= t.surface then keys[#keys + 1] = head .. t.base end
                local kana = Text.toHiragana(head_reading .. reading)
                if kana ~= keys[1] then keys[#keys + 1] = kana end
                local one_word = w1 == w2
                local whole_word = one_word and at_word_start and (j == w2.last or j == w2.head_last)
                for _, role in ipairs(roles) do
                    local ok
                    if one_word then
                        if not whole_word then
                            ok = false -- part of one conjugated word: its steps explain it
                        elseif role == "grammar" then
                            ok = functionWord(w1) and not GENERIC[w1.surface]
                        else
                            ok = (w1.cls == "verb" or w1.cls == "expression" or w1.cls == "interjection") and chars >= 3
                        end
                    elseif role == "grammar" then
                        -- across words: from the ending of a word or from a function word
                        ok = not at_word_start or functionWord(w1) or w1.honorific
                    else
                        ok = true
                    end
                    if ok then
                        for _, key in ipairs(keys) do
                            local hits = lexicon:lookup(role, key)
                            if #hits > 0 then
                                local copy = {}
                                for k, h in ipairs(hits) do copy[k] = h end
                                found[#found + 1] = { first = i, last = j, chars = chars, key = key, role = role,
                                    hits = copy }
                                break
                            end
                        end
                    end
                end
            end
        end
    end
    for i, t in ipairs(toks) do
        if not Analysis.isPunct(t) then
            tryFrom(i)
            local cls = Analysis.tokenClass(t)
            if (cls == "verb" or cls == "adj_i") and t.base ~= t.surface then
                local sc, bc = Text.chars(t.surface), Text.chars(t.base)
                local k = 0
                while k < #sc and k < #bc and sc[k + 1] == bc[k + 1] do k = k + 1 end
                if k > 0 and k < #sc then tryFrom(i, table.concat(sc, "", 1, k)) end
            end
        end
    end
    -- the longest first; nothing that overlaps a kept one
    table.sort(found, function(x, y)
        if x.chars ~= y.chars then return x.chars > y.chars end
        if x.first ~= y.first then return x.first < y.first end
        return (x.role == "grammar" and 1 or 2) < (y.role == "grammar" and 1 or 2)
    end)
    local kept = {}
    for _, g in ipairs(found) do
        local overlap = false
        for _, k in ipairs(kept) do
            if g.first <= k.last and k.first <= g.last then
                overlap = true
                break
            end
        end
        if not overlap then kept[#kept + 1] = g end
    end
    table.sort(kept, function(x, y) return x.first < y.first end)
    local out, seen = {}, {}
    for _, g in ipairs(kept) do
        g.items = pointItems(g.hits)
        g.hits = nil
        g.start = toks[g.first].start
        g.len = toks[g.last].start + toks[g.last].len - g.start
        g.text = g.items[1] and g.items[1].word or g.key
        g.title = g.items[1] and pointTitle(g.text, g.items[1]) or ""
        g.id = "G/" .. g.text
        -- one particle on its own (から, には): the phrase's role says it already
        local w = word_of[g.first]
        g.basic = g.first == g.last and w.kind == "particle" and not w.explaining
        if not seen[g.id] then
            seen[g.id] = true
            out[#out + 1] = g
        end
    end
    a.grammar = out
    return out
end

----------------------------------------------------------------------------
-- Furigana
----------------------------------------------------------------------------

--[[--
Split the reading of a word over its kanji: 打ち返す + うちかえす →
{ {text="打", rt="う"}, {text="ち"}, {text="返", rt="かえ"}, {text="す"} }.
Returns nil when the reading does not fit the kana in the word.
]]
function Structure.alignRuby(surface, reading)
    local runs = {}
    for c in surface:gmatch(Text.CHAR) do
        local kana = Text.charType(c) == "hira" or Text.charType(c) == "kata"
        local last = runs[#runs]
        if last and last.kana == kana then
            last.text = last.text .. c
        else
            runs[#runs + 1] = { text = c, kana = kana }
        end
    end
    local rc = Text.chars(reading)
    local rn = {}
    for i, c in ipairs(rc) do rn[i] = norm(c) end
    local function match(ri, pos)
        if ri > #runs then return pos > #rc and {} or nil end
        local run = runs[ri]
        if run.kana then
            local kc = Text.chars(norm(run.text))
            for k = 1, #kc do
                if rn[pos + k - 1] ~= kc[k] then return nil end
            end
            local rest = match(ri + 1, pos + #kc)
            if rest then table.insert(rest, 1, { text = run.text }) end
            return rest
        end
        -- kanji: at least one character of reading; the shortest that lets the rest fit
        local min_left = 0
        for k = ri + 1, #runs do min_left = min_left + (runs[k].kana and Text.len(runs[k].text) or 1) end
        for take = 1, #rc - pos + 1 - min_left do
            local rest = match(ri + 1, pos + take)
            if rest then
                table.insert(rest, 1, { text = run.text, rt = table.concat(rc, "", pos, pos + take - 1) })
                return rest
            end
        end
        return nil
    end
    return match(1, 1)
end

--[[--
Furigana of the sentence as pieces in order: { { first, last, text, rt }, … }
(`rt` nil for plain text; first/last are character positions).

  * Where the book prints furigana, those are used as they are.
  * Elsewhere the tokenizer's, exactly as japaneseFuriganaGenerator shows them.
  * With `correct` (default true), a word the dictionary reads differently
    from the tokenizer (大急ぎ: おおいそぎ, not だいいそぎ) takes the dictionary's reading.

`exact` = true ignores the book and the dictionary: the generator's output.
]]
function Structure.furigana(a, opts)
    opts = opts or {}
    local correct = opts.correct ~= false and not opts.exact
    local cache_key = opts.exact and "furigana_exact" or (correct and "furigana_corrected" or "furigana_plain")
    if a[cache_key] then return a[cache_key] end
    local n = #a.chars
    local piece_at = {}  -- character -> piece
    local function put(first, last, rt, source)
        -- whatever was there for these characters goes
        for k = first, last do
            local old = piece_at[k]
            if old then
                for x = old.first, old.last do piece_at[x] = nil end
            end
        end
        local piece = { first = first, last = last, rt = rt, source = source }
        for k = first, last do piece_at[k] = piece end
    end
    -- 1. the tokenizer's, as the generator shows them
    for _, t in ipairs(a.plain_tokens or a.tokens) do
        if t.ruby then
            local pos = t.start
            for _, p in ipairs(t.ruby) do
                local len = Text.len(p.text)
                if p.rt and p.rt ~= "" and len > 0 then put(pos, pos + len - 1, p.rt, "tokenizer") end
                pos = pos + len
            end
        end
    end
    if not opts.exact then
        -- 2. the dictionary's reading where it differs
        if correct then
            for _, w in ipairs(a.words) do
                if (w.kind == "word" or w.kind == "name") and w.entry and not w.steps and w.reading
                        and not w.kanji_entry and Text.hasKanji(w.surface) and w.surface == w.lemma
                        and not w.honorific then
                    local have = {}
                    local complete = true
                    for k = w.start, w.start + w.len - 1 do
                        local p = piece_at[k]
                        if p then
                            if p.first == k then have[#have + 1] = p.rt end
                            if p.first < w.start or p.last > w.start + w.len - 1 then complete = false end
                        else
                            have[#have + 1] = a.chars[k]
                        end
                    end
                    local tokenizer_reading = norm(table.concat(have))
                    local e = w.entry
                    local known_reading
                    for _, r in ipairs(e.readings) do
                        if norm(r) == tokenizer_reading then known_reading = r end
                    end
                    -- the dictionary does not know the tokenizer's reading for
                    -- this word at all, or only as an unusual one (二人: ににん)
                    local unusual = known_reading and opts.lexicon
                        and opts.lexicon:spellingRank(w.surface, known_reading) >= 99
                        and opts.lexicon:spellingRank(w.surface, w.reading) < 99
                    if complete and (not known_reading or unusual) and norm(w.reading) ~= tokenizer_reading then
                        local pieces = Structure.alignRuby(w.surface, w.reading)
                        if pieces then
                            local pos = w.start
                            for _, p in ipairs(pieces) do
                                local len = Text.len(p.text)
                                if p.rt then put(pos, pos + len - 1, p.rt, "dictionary") end
                                pos = pos + len
                            end
                        end
                    end
                end
            end
        end
        -- ... and numbers read together with their counter (一本: いっぽん)
        if correct then
            for _, w in ipairs(a.words) do
                if w.token_readings then
                    for n, reading in ipairs(w.token_readings) do
                        local t = a.tokens[w.first + n - 1]
                        if t and Text.hasKanji(t.surface) then
                            put(t.start, t.start + t.len - 1, reading, "dictionary")
                        end
                    end
                end
            end
        end
        -- 3. the book's own
        if a.group then
            local done = {}
            for k = 1, n do
                local g = a.group[k]
                if g and not done[g] then
                    done[g] = true
                    put(g.first, g.last, g.rt, "book")
                end
            end
        end
    end
    local out = {}
    local k = 1
    while k <= n do
        local p = piece_at[k]
        if p and p.first == k then
            out[#out + 1] = { first = p.first, last = p.last, text = table.concat(a.chars, "", p.first, p.last),
                rt = p.rt, source = p.source }
            k = p.last + 1
        else
            local last = out[#out]
            if last and not last.rt then
                last.last = k
                last.text = last.text .. a.chars[k]
            else
                out[#out + 1] = { first = k, last = k, text = a.chars[k] }
            end
            k = k + 1
        end
    end
    a[cache_key] = out
    return out
end

--- Furigana pieces as HTML (<ruby>昨日<rt>きのう</rt></ruby>の…).
function Structure.furiganaHtml(pieces)
    local out = {}
    for _, p in ipairs(pieces) do
        if p.rt then
            out[#out + 1] = "<ruby>" .. p.text .. "<rt>" .. p.rt .. "</rt></ruby>"
        else
            out[#out + 1] = p.text
        end
    end
    return table.concat(out)
end

--[[--
One line that says how a word is conjugated: "ている · past" (nil when it is
in its dictionary form).
]]
function Structure.stepsText(w)
    if not w.steps or #w.steps == 0 then return nil end
    local out = {}
    for _, s in ipairs(w.steps) do out[#out + 1] = s.label end
    return table.concat(out, " · ")
end

return Structure
