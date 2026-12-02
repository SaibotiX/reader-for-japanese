--[[--
A little English for the phrase glosses: turning a dictionary meaning into a
verb phrase ("to look at, to gaze at" → "look at" → "was looking at").
The aim is a gloss a reader understands at a glance, not good English.

@module yomu.english
]]

local En = {}

-- base = { past, past participle }
local IRREGULAR = {
    be = { "was", "been" }, arise = { "arose", "arisen" }, awake = { "awoke", "awoken" },
    bear = { "bore", "borne" }, beat = { "beat", "beaten" }, become = { "became", "become" },
    begin = { "began", "begun" }, bend = { "bent", "bent" }, bet = { "bet", "bet" }, bind = { "bound", "bound" },
    bite = { "bit", "bitten" }, bleed = { "bled", "bled" }, blow = { "blew", "blown" }, ["break"] = { "broke", "broken" },
    breed = { "bred", "bred" }, bring = { "brought", "brought" }, build = { "built", "built" },
    burn = { "burnt", "burnt" }, burst = { "burst", "burst" }, buy = { "bought", "bought" },
    catch = { "caught", "caught" }, choose = { "chose", "chosen" }, cling = { "clung", "clung" },
    come = { "came", "come" }, cost = { "cost", "cost" }, creep = { "crept", "crept" }, cut = { "cut", "cut" },
    deal = { "dealt", "dealt" }, dig = { "dug", "dug" }, ["do"] = { "did", "done" }, draw = { "drew", "drawn" },
    dream = { "dreamt", "dreamt" }, drink = { "drank", "drunk" }, drive = { "drove", "driven" },
    eat = { "ate", "eaten" }, fall = { "fell", "fallen" }, feed = { "fed", "fed" }, feel = { "felt", "felt" },
    fight = { "fought", "fought" }, find = { "found", "found" }, flee = { "fled", "fled" }, fly = { "flew", "flown" },
    forbid = { "forbade", "forbidden" }, forget = { "forgot", "forgotten" }, forgive = { "forgave", "forgiven" },
    freeze = { "froze", "frozen" }, get = { "got", "gotten" }, give = { "gave", "given" }, go = { "went", "gone" },
    grind = { "ground", "ground" }, grow = { "grew", "grown" }, hang = { "hung", "hung" }, have = { "had", "had" },
    hear = { "heard", "heard" }, hide = { "hid", "hidden" }, hit = { "hit", "hit" }, hold = { "held", "held" },
    hurt = { "hurt", "hurt" }, keep = { "kept", "kept" }, kneel = { "knelt", "knelt" }, know = { "knew", "known" },
    lay = { "laid", "laid" }, lead = { "led", "led" }, lean = { "leant", "leant" }, leap = { "leapt", "leapt" },
    learn = { "learnt", "learnt" }, leave = { "left", "left" }, lend = { "lent", "lent" }, let = { "let", "let" },
    lie = { "lay", "lain" }, light = { "lit", "lit" }, lose = { "lost", "lost" }, make = { "made", "made" },
    mean = { "meant", "meant" }, meet = { "met", "met" }, overcome = { "overcame", "overcome" },
    pay = { "paid", "paid" }, put = { "put", "put" }, quit = { "quit", "quit" }, read = { "read", "read" },
    ride = { "rode", "ridden" }, ring = { "rang", "rung" }, rise = { "rose", "risen" }, run = { "ran", "run" },
    say = { "said", "said" }, see = { "saw", "seen" }, seek = { "sought", "sought" }, sell = { "sold", "sold" },
    send = { "sent", "sent" }, set = { "set", "set" }, shake = { "shook", "shaken" }, shine = { "shone", "shone" },
    shoot = { "shot", "shot" }, show = { "showed", "shown" }, shrink = { "shrank", "shrunk" },
    shut = { "shut", "shut" }, sing = { "sang", "sung" }, sink = { "sank", "sunk" }, sit = { "sat", "sat" },
    sleep = { "slept", "slept" }, slide = { "slid", "slid" }, speak = { "spoke", "spoken" },
    spend = { "spent", "spent" }, spill = { "spilt", "spilt" }, spin = { "spun", "spun" }, spit = { "spat", "spat" },
    split = { "split", "split" }, spread = { "spread", "spread" }, spring = { "sprang", "sprung" },
    stand = { "stood", "stood" }, steal = { "stole", "stolen" }, stick = { "stuck", "stuck" },
    sting = { "stung", "stung" }, stink = { "stank", "stunk" }, strike = { "struck", "struck" },
    swear = { "swore", "sworn" }, sweep = { "swept", "swept" }, swim = { "swam", "swum" },
    swing = { "swung", "swung" }, take = { "took", "taken" }, teach = { "taught", "taught" },
    tear = { "tore", "torn" }, tell = { "told", "told" }, think = { "thought", "thought" },
    throw = { "threw", "thrown" }, understand = { "understood", "understood" }, wake = { "woke", "woken" },
    wear = { "wore", "worn" }, weep = { "wept", "wept" }, win = { "won", "won" }, wind = { "wound", "wound" },
    withdraw = { "withdrew", "withdrawn" }, write = { "wrote", "written" },
}

local VOWEL = { a = true, e = true, i = true, o = true, u = true }

-- Short words ending consonant-vowel-consonant double the last letter (stop → stopped).
local function doublesFinal(v)
    if #v > 4 or #v < 3 then return false end
    local a, b, c = v:sub(-3, -3), v:sub(-2, -2), v:sub(-1)
    return not VOWEL[a] and VOWEL[b] and not VOWEL[c] and not c:find("[wxy]")
end

function En.past(v)
    local irr = IRREGULAR[v]
    if irr then return irr[1] end
    if v:find("e$") then return v .. "d" end
    if v:find("[^aeiou]y$") then return v:sub(1, -2) .. "ied" end
    if doublesFinal(v) then return v .. v:sub(-1) .. "ed" end
    return v .. "ed"
end

function En.participle(v)
    local irr = IRREGULAR[v]
    if irr then return irr[2] end
    return En.past(v)
end

function En.ing(v)
    if v == "be" then return "being" end
    if v:find("ie$") then return v:sub(1, -3) .. "ying" end
    if v:find("[^aeio]e$") and v ~= "see" then return v:sub(1, -2) .. "ing" end
    if doublesFinal(v) then return v .. v:sub(-1) .. "ing" end
    return v .. "ing"
end

--- Apply f to the first word of a phrase ("look at" → "looked at").
function En.firstWord(phrase, f)
    local first, rest = phrase:match("^([%a']+)(.*)$")
    if not first then return phrase end
    return f(first) .. rest
end

--[[--
The short form of a dictionary meaning: its first item, without brackets,
articles and (for verbs) "to" ("to look at, to gaze at" → "look at").
]]
function En.clean(g, is_verb)
    if not g then return nil end
    g = g:gsub("%b()", ""):gsub("%b[]", "")
    g = g:match("^[^;]*") or g
    g = g:match("^[^,]*") or g
    g = g:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    if is_verb then
        g = g:gsub("^to be able to ", "can "):gsub("^to ", "")
    else
        g = g:gsub("^the ", ""):gsub("^an? ", "")
    end
    g = g:gsub("%s*%.%.%.$", ""):gsub("^%.%.%.%s*", "")
    if g == "" then return nil end
    return g
end

--[[--
An English verb phrase for a base meaning ("eat", "look at") and the form of
the Japanese verb: a table of flags
{ past, neg, polite, volitional, imperative, prohibition, conditional, te,
  progressive, completed, in_advance, try, coming, going, for_me, receive,
  for_other, want_other, please, potential, passive, passive_or_potential,
  causative, desire, seems, too_much, begin, continue, finish, easy, hard,
  without, such_as, state }.
]]
function En.verbPhrase(base, f)
    local core = base
    local can = false
    -- "can do" (from "to be able to do"): the ability is part of the meaning
    if core:sub(1, 4) == "can " then
        core, can = core:sub(5), true
    end
    if f.causative and f.passive then
        core = "be made to " .. base
    elseif f.causative then
        core = "make/let (someone) " .. base
    elseif f.passive then
        core = "be " .. En.firstWord(base, En.participle)
    elseif f.potential then
        can = true
    elseif f.passive_or_potential then
        -- the same ending for both: show the more common reading first
        can = true
    end
    if f.begin then core = "begin to " .. core end
    if f.continue then core = "keep " .. En.firstWord(core, En.ing) end
    if f.finish then core = "finish " .. En.firstWord(core, En.ing) end
    if f.too_much then core = core .. " too much" end
    if f.in_advance then core = core .. " ahead" end
    if f.try then core = "try " .. En.firstWord(core, En.ing) end
    if f.for_me then core = core .. " (for me)" end
    if f.for_other then core = core .. " (for someone)" end
    if f.receive then core = "have (someone) " .. core end
    if f.completed then core = "end up " .. En.firstWord(core, En.ing) end
    if f.state then core = "have been " .. En.firstWord(core, En.participle) end
    if f.progressive then core = "be " .. En.firstWord(core, En.ing) end
    if f.easy then core = "be easy to " .. core end
    if f.hard then core = "be hard to " .. core end
    if f.desire then
        core = "want to " .. (can and ("be able to " .. core) or core)
        can = false
    end
    if f.want_other then core = "want (someone) to " .. core end
    if f.seems then core = "look about to " .. core end

    if f.please then return (f.neg and "please don't " or "please ") .. core end
    if f.prohibition then return "don't " .. core .. "!" end
    if f.imperative then return core .. "!" end
    if f.volitional then return (f.polite and "let's " or "let's / will ") .. core end
    if f.without then return "without " .. En.firstWord(core, En.ing) end
    local out
    local first, rest = core:match("^(%S+)(.*)$")
    if can then
        if f.neg then out = (f.past and "couldn't " or "can't ") .. core
        else out = (f.past and "could " or "can ") .. core end
    elseif first == "be" then
        if f.neg then out = (f.past and "wasn't" or "isn't") .. rest
        else out = (f.past and "was" or "is") .. rest end
    elseif f.neg then
        out = (f.past and "didn't " or "don't ") .. core
    elseif f.past then
        out = En.firstWord(core, En.past)
    else
        out = core
    end
    if f.conditional then return "if " .. out end
    if f.such_as then return out .. " (and such)" end
    return out
end

--- "is red", "wasn't quiet", "if cold": an adjective or noun with the copula.
function En.copulaPhrase(complement, f)
    local out
    if f.too_much then complement = "too " .. complement end
    if f.seems then
        out = (f.past and "looked " or "looks ") .. complement
    elseif f.guess or f.volitional then
        out = "is probably " .. complement
    elseif f.neg then
        out = (f.past and "wasn't " or "isn't ") .. complement
    else
        out = (f.past and "was " or "is ") .. complement
    end
    if f.conditional then return "if " .. out end
    return out
end

return En
