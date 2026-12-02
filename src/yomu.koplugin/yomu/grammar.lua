--[[--
What Yomu knows about Japanese grammar, as plain tables: what each particle
does, what each conjugation ending adds, the little verbs that follow a
て-form or a verb stem, and the short explanations shown for them.

The analysis (yomu/analysis.lua) reads these tables; nothing here depends on a
dictionary, so all of it works even without JMdict installed.

@module yomu.grammar
]]

local Grammar = {}

----------------------------------------------------------------------------
-- Conjugation steps
----------------------------------------------------------------------------

--[[
A step is one thing an ending adds to a verb or adjective. `label` is shown in
lists (食べていた ← 食べる · ている · past), `note` when the reader asks about it,
`flags` drive the English gloss (yomu/english.lua).
]]
Grammar.STEPS = {
    past = { label = "past", note = "た / だ: it happened, or it is done.", flags = { past = true } },
    negative = { label = "negative", note = "ない (written style: ぬ, ず; casual: ん): not.", flags = { neg = true } },
    polite = { label = "polite", note = "ます / です: polite style. The meaning is the same as the plain form.", flags = { polite = true } },
    te = { label = "て-form", note = "Links to what follows: \"and\", \"and then\", \"because\"; on its own at the end, a request.", flags = { te = true } },
    te_iru = { label = "ている", gloss = "ongoing / state", note = "ている: is …-ing right now, or is in the state that results (結婚している = is married). Often shortened to てる.", flags = { progressive = true } },
    te_aru = { label = "てある", gloss = "has been done", note = "てある: someone did it on purpose and the result is still there (窓が開けてある = the window has been opened).", flags = { state = true } },
    te_shimau = { label = "てしまう", gloss = "completely / regrettably", note = "てしまう: done completely, or it happened and that is a pity. Casual: ちゃう / じゃう.", flags = { completed = true } },
    te_oku = { label = "ておく", gloss = "in advance", note = "ておく: do it now so that it is ready for later, or leave it as it is. Casual: とく.", flags = { in_advance = true } },
    te_miru = { label = "てみる", gloss = "try and see", note = "てみる: do it to see what happens.", flags = { try = true } },
    te_kuru = { label = "てくる", gloss = "toward now / here", note = "てくる: the action comes toward the speaker, or has been going on up to now (増えてきた = has been increasing).", flags = { coming = true } },
    te_iku = { label = "ていく", gloss = "onward / away", note = "ていく: the action moves away, or goes on from now (増えていく = will keep increasing).", flags = { going = true } },
    te_kureru = { label = "てくれる", gloss = "does it for me", note = "てくれる: someone does it for the speaker (or their side). Honorific: てくださる.", flags = { for_me = true } },
    te_morau = { label = "てもらう", gloss = "have it done", note = "てもらう: get someone to do it for you. Humble: ていただく.", flags = { receive = true } },
    te_ageru = { label = "てあげる", gloss = "do it for someone", note = "てあげる: do it for someone else. Blunt: てやる.", flags = { for_other = true } },
    te_hoshii = { label = "てほしい", gloss = "want someone to", note = "てほしい: the speaker wants someone else to do it.", flags = { want_other = true } },
    te_kudasai = { label = "てください", gloss = "please", note = "てください: a polite request.", flags = { please = true } },
    te_miseru = { label = "てみせる", gloss = "show by doing", note = "てみせる: do it to show someone (or to prove one can).", flags = {} },
    tai = { label = "たい", gloss = "want to", note = "たい: the speaker wants to do it. It conjugates like an い-adjective (たくない, たかった).", flags = { desire = true } },
    volitional = { label = "volitional", gloss = "let's / I'll", note = "(よ)う / ましょう: \"let's …\" or \"I will …\"; with と思う, an intention; with とする, an attempt.", flags = { volitional = true } },
    imperative = { label = "imperative", gloss = "do it!", note = "A blunt command.", flags = { imperative = true } },
    nasai = { label = "なさい", gloss = "do it (firm)", note = "なさい: a firm instruction, as from a parent or teacher.", flags = { imperative = true } },
    conditional = { label = "ば", gloss = "if", note = "ば: if. What comes after is the result when the condition holds.", flags = { conditional = true } },
    tara = { label = "たら", gloss = "if / when", note = "たら: if / when it has happened, then … Also for what one found on doing something.", flags = { conditional = true } },
    tari = { label = "たり", gloss = "things like", note = "たり … たりする: doing things like … and …; or doing it on and off.", flags = { such_as = true } },
    passive = { label = "passive", gloss = "is done (by に)", note = "れる / られる: it is done to the subject; the doer takes に. Also used as a polite form, and for things one suffers from.", flags = { passive = true } },
    potential = { label = "potential", gloss = "can", note = "The える form: can do it. What can be done usually takes が.", flags = { potential = true } },
    passive_potential = { label = "られる", gloss = "can / is done", note = "られる after a る-verb is either potential (can) or passive (is done); the sentence decides. A に-doer points to the passive.", flags = { passive_or_potential = true } },
    causative = { label = "causative", gloss = "make / let", note = "せる / させる: make or let someone do it; that person takes に or を.", flags = { causative = true } },
    sou = { label = "そう", gloss = "looks like", note = "stem + そう: it looks as if it will … / looks … (after the plain form, そうだ means \"I hear that\").", flags = { seems = true } },
    sugiru = { label = "すぎる", gloss = "too much", note = "stem + すぎる: too much, too ….", flags = { too_much = true } },
    hajimeru = { label = "始める", gloss = "begin to", note = "stem + 始める: begin to.", flags = { begin = true } },
    dasu = { label = "出す", gloss = "start (suddenly)", note = "stem + 出す: start to, suddenly or without meaning to.", flags = { begin = true } },
    tsuzukeru = { label = "続ける", gloss = "keep …-ing", note = "stem + 続ける: keep on doing.", flags = { continue = true } },
    owaru = { label = "終わる", gloss = "finish", note = "stem + 終わる / 終える: finish doing.", flags = { finish = true } },
    au = { label = "合う", gloss = "each other", note = "stem + 合う: do it to or with each other.", flags = {} },
    naosu = { label = "直す", gloss = "again, properly", note = "stem + 直す: do it over again.", flags = {} },
    kiru = { label = "きる", gloss = "completely", note = "stem + きる: do it to the end; きれない: cannot finish …-ing.", flags = {} },
    kakeru = { label = "かける", gloss = "half-done / about to", note = "stem + かける: be about to, or have started and not finished.", flags = {} },
    komu = { label = "込む", gloss = "into / deeply", note = "stem + 込む: into something, or thoroughly.", flags = {} },
    yasui = { label = "やすい", gloss = "easy to", note = "stem + やすい: easy to do, apt to.", flags = { easy = true } },
    nikui = { label = "にくい", gloss = "hard to", note = "stem + にくい / づらい / がたい: hard to do.", flags = { hard = true } },
    garu = { label = "がる", gloss = "shows signs of", note = "がる: someone else shows that they feel it (ほしがる = seems to want).", flags = {} },
    zu = { label = "ず", gloss = "without / not", note = "ず(に): without doing; in writing, simply \"not\".", flags = { without = true } },
    stem = { label = "stem", gloss = "and …", note = "The stem on its own links clauses in writing, like the て-form: \"…, and\".", flags = { te = true } },
    adverbial = { label = "く-form", gloss = "adverb", note = "い → く turns the adjective into an adverb (速く = quickly), also before なる (become) and ない.", flags = { adverb = true } },
    sa = { label = "さ", gloss = "-ness", note = "い → さ makes a noun of the quality (大きさ = size).", flags = { noun = true } },
    nakya = { label = "なきゃ", gloss = "must", note = "なきゃ / なくちゃ: short for なければ (ならない) / なくては (いけない): must.", flags = { must = true } },
    chau = { label = "ちゃう", gloss = "= てしまう", note = "ちゃう / じゃう: casual てしまう: done completely, or regrettably.", flags = { completed = true } },
    teru = { label = "てる", gloss = "= ている", note = "てる / でる: casual ている: is …-ing, or is in that state.", flags = { progressive = true } },
    toku = { label = "とく", gloss = "= ておく", note = "とく / どく: casual ておく: do it in advance.", flags = { in_advance = true } },
    mai = { label = "まい", gloss = "won't / probably not", note = "まい: a negative intention or guess (written style).", flags = { neg = true } },
    beki = { label = "べき", gloss = "should", note = "べき: should, ought to.", flags = {} },
    guess = { label = "ろう", gloss = "probably", note = "(だ)ろう / たろう: the speaker's guess: probably, I suppose.", flags = { guess = true } },
}
for id, step in pairs(Grammar.STEPS) do step.id = id end

-- Verbs after a て-form: dictionary form → step.
Grammar.TE_AUX = {
    ["いる"] = "te_iru", ["居る"] = "te_iru", ["おる"] = "te_iru", ["ある"] = "te_aru", ["有る"] = "te_aru",
    ["しまう"] = "te_shimau", ["仕舞う"] = "te_shimau", ["おく"] = "te_oku", ["置く"] = "te_oku",
    ["みる"] = "te_miru", ["見る"] = "te_miru", ["くる"] = "te_kuru", ["来る"] = "te_kuru",
    ["いく"] = "te_iku", ["ゆく"] = "te_iku", ["行く"] = "te_iku",
    ["くれる"] = "te_kureru", ["呉れる"] = "te_kureru", ["くださる"] = "te_kureru", ["下さる"] = "te_kureru",
    ["もらう"] = "te_morau", ["貰う"] = "te_morau", ["いただく"] = "te_morau", ["頂く"] = "te_morau",
    ["あげる"] = "te_ageru", ["上げる"] = "te_ageru", ["やる"] = "te_ageru", ["さしあげる"] = "te_ageru",
    ["ほしい"] = "te_hoshii", ["欲しい"] = "te_hoshii", ["みせる"] = "te_miseru", ["見せる"] = "te_miseru",
}

-- Verbs and adjectives after a verb stem (連用形): dictionary form → step.
Grammar.STEM_AUX = {
    ["すぎる"] = "sugiru", ["過ぎる"] = "sugiru", ["始める"] = "hajimeru", ["はじめる"] = "hajimeru",
    ["出す"] = "dasu", ["だす"] = "dasu", ["続ける"] = "tsuzukeru", ["つづける"] = "tsuzukeru",
    ["終わる"] = "owaru", ["おわる"] = "owaru", ["終える"] = "owaru", ["おえる"] = "owaru",
    ["合う"] = "au", ["あう"] = "au", ["直す"] = "naosu", ["なおす"] = "naosu",
    ["きる"] = "kiru", ["切る"] = "kiru", ["きれる"] = "kiru", ["切れる"] = "kiru",
    ["かける"] = "kakeru", ["掛ける"] = "kakeru", ["込む"] = "komu", ["こむ"] = "komu",
    ["やすい"] = "yasui", ["易い"] = "yasui", ["にくい"] = "nikui", ["難い"] = "nikui",
    ["づらい"] = "nikui", ["辛い"] = "nikui", ["がたい"] = "nikui",
    ["ちゃう"] = "chau", ["じゃう"] = "chau", ["ちまう"] = "chau", ["じまう"] = "chau",
    ["てる"] = "teru", ["でる"] = "teru", ["とく"] = "toku", ["どく"] = "toku",
    ["がる"] = "garu", ["たがる"] = "garu",
}

----------------------------------------------------------------------------
-- Particles
----------------------------------------------------------------------------

--[[
What a particle does, by its surface and the kind IPADIC gives it:
  gloss – a short meaning for word lists,
  role  – the tag of the phrase it closes (shown under the phrase),
  link  – true when it ties a clause to the next one,
  ending – true for sentence-final particles.
Keys are "surface" or "surface/kind"; the more specific one wins.
]]
Grammar.PARTICLES = {
    ["は"] = { gloss = "topic: \"as for …\"", role = "topic" },
    ["が/格助詞"] = { gloss = "marks the subject", role = "subject" },
    ["が/接続助詞"] = { gloss = "but; and (softly linking)", role = "but", link = true },
    ["が"] = { gloss = "marks the subject", role = "subject" },
    ["を"] = { gloss = "marks the object", role = "object" },
    ["に/格助詞"] = { gloss = "to, at, in, on; by (passive)", role = "to / at" },
    ["に/副詞化"] = { gloss = "makes an adverb (-ly): how something is done", role = "how" },
    ["に"] = { gloss = "to, at, in, on", role = "to / at" },
    ["へ"] = { gloss = "to, toward", role = "toward" },
    ["で/格助詞"] = { gloss = "at, in (place of action); with, by (means)", role = "at / by" },
    ["で"] = { gloss = "at, in; with, by", role = "at / by" },
    ["と/格助詞"] = { gloss = "with; and; marks a quotation", role = "with" },
    ["と/格助詞/引用"] = { gloss = "marks what is said or thought", role = "quote", link = true },
    ["と/並立助詞"] = { gloss = "and", role = "and" },
    ["と/接続助詞"] = { gloss = "when, whenever, if", role = "when / if", link = true },
    ["と/副詞化"] = { gloss = "makes an adverb: how something is done", role = "how" },
    ["と"] = { gloss = "with; and; quotation", role = "with" },
    ["から/格助詞"] = { gloss = "from", role = "from" },
    ["から/接続助詞"] = { gloss = "because", role = "because", link = true },
    ["から"] = { gloss = "from; because", role = "from" },
    ["まで"] = { gloss = "until, as far as; even", role = "until" },
    ["までに"] = { gloss = "by (a deadline)", role = "by" },
    ["より"] = { gloss = "than; from", role = "than" },
    ["の/連体化"] = { gloss = "of, 's; links two nouns", role = "of" },
    ["の/名詞"] = { gloss = "the one; turns a clause into a noun", role = "(noun)" },
    ["の/終助詞"] = { gloss = "explains or asks (soft)", role = "(explaining)", ending = true },
    ["の/格助詞"] = { gloss = "subject inside a describing clause (= が)", role = "subject" },
    ["の"] = { gloss = "of, 's", role = "of" },
    ["も"] = { gloss = "also, too; even", role = "also" },
    ["や"] = { gloss = "and (among others)", role = "and" },
    ["か/終助詞"] = { gloss = "question", role = "?", ending = true },
    ["か"] = { gloss = "question; or", role = "?" },
    ["とか"] = { gloss = "and, or (such as)", role = "such as" },
    ["など"] = { gloss = "and so on; things like", role = "etc." },
    ["なんか"] = { gloss = "things like (casual, belittling)", role = "etc." },
    ["なんて"] = { gloss = "such a thing as (surprise, scorn)", role = "such as" },
    ["だけ"] = { gloss = "only, just", role = "only" },
    ["しか"] = { gloss = "nothing but (with a negative)", role = "only" },
    ["ばかり"] = { gloss = "nothing but; just (did)", role = "just" },
    ["ばっかり"] = { gloss = "nothing but; just (did)", role = "just" },
    ["ほど"] = { gloss = "to the extent of; about", role = "extent" },
    ["くらい"] = { gloss = "about; to the extent of", role = "about" },
    ["ぐらい"] = { gloss = "about; to the extent of", role = "about" },
    ["こそ"] = { gloss = "this very one (emphasis)", role = "(emphasis)" },
    ["さえ"] = { gloss = "even", role = "even" },
    ["すら"] = { gloss = "even", role = "even" },
    ["でも/副助詞"] = { gloss = "even; or something", role = "even" },
    ["でも"] = { gloss = "even; or something", role = "even" },
    ["って"] = { gloss = "casual quotation or topic", role = "quote" },
    ["って/格助詞"] = { gloss = "casual quotation or topic", role = "quote", link = true },
    ["という"] = { gloss = "called; that says", role = "called" },
    ["っていう"] = { gloss = "called; that says (casual)", role = "called" },
    ["として"] = { gloss = "as (in the role of)", role = "as" },
    ["について"] = { gloss = "about, concerning", role = "about" },
    ["によって"] = { gloss = "by; depending on", role = "by" },
    ["により"] = { gloss = "by; depending on", role = "by" },
    ["にとって"] = { gloss = "for (from the viewpoint of)", role = "for" },
    ["に対して"] = { gloss = "toward; in contrast to", role = "toward" },
    ["にたいして"] = { gloss = "toward; in contrast to", role = "toward" },
    ["において"] = { gloss = "in, at (formal)", role = "in" },
    ["に関して"] = { gloss = "concerning", role = "about" },
    ["とともに"] = { gloss = "together with", role = "with" },
    ["をもって"] = { gloss = "by means of; as of", role = "by" },
    ["ので"] = { gloss = "because, so", role = "because", link = true },
    ["んで"] = { gloss = "because, so (casual)", role = "because", link = true },
    ["のに"] = { gloss = "although, even though", role = "although", link = true },
    ["けど"] = { gloss = "but, though", role = "but", link = true },
    ["けれど"] = { gloss = "but, though", role = "but", link = true },
    ["けれども"] = { gloss = "but, though", role = "but", link = true },
    ["けども"] = { gloss = "but, though", role = "but", link = true },
    ["ながら"] = { gloss = "while (doing)", role = "while", link = true },
    ["つつ"] = { gloss = "while (doing); even though", role = "while", link = true },
    ["し"] = { gloss = "and what is more (giving reasons)", role = "and also", link = true },
    ["ば"] = { gloss = "if", role = "if", link = true },
    ["たら"] = { gloss = "if, when", role = "if", link = true },
    ["なら"] = { gloss = "if (it is the case that)", role = "if", link = true },
    ["ても"] = { gloss = "even if", role = "even if", link = true },
    ["て"] = { gloss = "and (then)", role = "and", link = true },
    ["で/接続助詞"] = { gloss = "and (then)", role = "and", link = true },
    ["ちゃ"] = { gloss = "= ては: if (one does)", role = "if", link = true },
    ["じゃ"] = { gloss = "= では", role = "" },
    ["たり"] = { gloss = "things like …", role = "such as", link = true },
    ["だり"] = { gloss = "things like …", role = "such as", link = true },
    ["ね"] = { gloss = "isn't it? (seeking agreement)", role = "right?", ending = true },
    ["ねえ"] = { gloss = "isn't it? (seeking agreement)", role = "right?", ending = true },
    ["よ"] = { gloss = "I tell you (new information)", role = "you know", ending = true },
    ["よね"] = { gloss = "… right? (checking)", role = "right?", ending = true },
    ["な/終助詞"] = { gloss = "reflecting; after a dictionary form: don't!", role = "(feeling)", ending = true },
    ["な"] = { gloss = "reflecting; don't!", role = "(feeling)", ending = true },
    ["なあ"] = { gloss = "reflecting, wishing", role = "(feeling)", ending = true },
    ["わ"] = { gloss = "soft emphasis", role = "(soft)", ending = true },
    ["ぞ"] = { gloss = "strong emphasis", role = "(strong)", ending = true },
    ["ぜ"] = { gloss = "strong emphasis (rough)", role = "(strong)", ending = true },
    ["さ"] = { gloss = "casual emphasis", role = "(casual)", ending = true },
    ["かな"] = { gloss = "I wonder", role = "I wonder", ending = true },
    ["かしら"] = { gloss = "I wonder", role = "I wonder", ending = true },
    ["っけ"] = { gloss = "was it …? (trying to recall)", role = "was it?", ending = true },
    ["もん"] = { gloss = "because (excuse)", role = "because", ending = true },
    ["もの"] = { gloss = "because (excuse)", role = "because", ending = true },
    ["じゃん"] = { gloss = "isn't it! (casual)", role = "right?", ending = true },
    ["かも"] = { gloss = "maybe", role = "maybe", ending = true },
    ["とも"] = { gloss = "of course; both; even if", role = "indeed" },
    ["ずつ"] = { gloss = "each, at a time", role = "each" },
    ["きり"] = { gloss = "only; since", role = "only" },
    ["やら"] = { gloss = "and (what with); I wonder", role = "and" },
    ["だの"] = { gloss = "and (and the like)", role = "and" },
    ["へと"] = { gloss = "toward, into", role = "toward" },
    ["には"] = { gloss = "to, at, in (as topic)", role = "to / at · topic" },
    ["では"] = { gloss = "at, in, with (as topic)", role = "at · topic" },
    ["にも"] = { gloss = "to, at, in … too", role = "to / at · also" },
    ["でも/接続詞"] = { gloss = "but", role = "but" },
    ["とは"] = { gloss = "as for (what is called)", role = "topic" },
    ["からは"] = { gloss = "from (as topic)", role = "from · topic" },
}

--- The entry for a particle token (surface, IPADIC pos1 and pos2), or nil.
function Grammar.particle(surface, pos1, pos2)
    local P = Grammar.PARTICLES
    return (pos1 and pos2 and P[surface .. "/" .. pos1 .. "/" .. pos2])
        or (pos1 and P[surface .. "/" .. pos1])
        or P[surface]
end

----------------------------------------------------------------------------
-- Words that work as grammar
----------------------------------------------------------------------------

-- Formal nouns (名詞-非自立): they need a clause or の before them.
Grammar.FORMAL_NOUNS = {
    ["こと"] = "thing, fact; turns a clause into a noun", ["事"] = "thing, fact; turns a clause into a noun",
    ["もの"] = "thing; (person)", ["物"] = "thing", ["者"] = "person",
    ["の"] = "the one; turns a clause into a noun", ["ん"] = "(explaining: のだ)",
    ["よう"] = "way, manner; like; so that", ["様"] = "way, manner; like",
    ["ため"] = "for the sake of; because of", ["為"] = "for the sake of; because of",
    ["はず"] = "should be, expected to", ["筈"] = "should be, expected to",
    ["わけ"] = "reason; that is why", ["訳"] = "reason; that is why",
    ["ところ"] = "place; moment, point", ["所"] = "place; moment, point", ["とこ"] = "place; moment",
    ["とき"] = "when, time", ["時"] = "when, time", ["うち"] = "while; among; inside", ["内"] = "while; among; inside",
    ["まま"] = "as it is, unchanged", ["儘"] = "as it is, unchanged",
    ["ほう"] = "side, direction; the … one (comparing)", ["方"] = "side, direction; way of doing",
    ["かた"] = "way of doing; person (polite)", ["つもり"] = "intention", ["積もり"] = "intention",
    ["とおり"] = "as, just like", ["通り"] = "as, just like", ["ほか"] = "other, besides", ["他"] = "other, besides",
    ["たび"] = "every time", ["度"] = "every time; degree", ["あいだ"] = "while, between", ["間"] = "while, between",
    ["あと"] = "after", ["後"] = "after", ["まえ"] = "before; front", ["前"] = "before; front",
    ["なか"] = "inside; among", ["中"] = "inside; among; in the middle of", ["うえ"] = "on top; in addition",
    ["上"] = "on top; in addition", ["した"] = "under", ["下"] = "under",
    ["みたい"] = "like, looks like", ["そう"] = "I hear that; looks like", ["くせ"] = "even though (blaming)",
    ["せい"] = "fault, because of", ["おかげ"] = "thanks to", ["かぎり"] = "as long as; limit", ["限り"] = "as long as; limit",
    ["とたん"] = "the moment that", ["途端"] = "the moment that", ["ころ"] = "around the time", ["頃"] = "around the time",
    ["がち"] = "tends to", ["ふり"] = "pretending", ["べき"] = "should", ["気"] = "feeling, mind",
    ["さま"] = "appearance, state", ["かわり"] = "instead", ["代わり"] = "instead",
}

-- The copula in its forms: surface → flags for the English gloss.
Grammar.COPULA_BASES = { ["だ"] = true, ["です"] = true, ["じゃ"] = true, ["である"] = true, ["や"] = true }

-- Verbs of saying and thinking (a clause + と before them is a quotation).
Grammar.QUOTE_VERBS = {}
for _, v in ipairs({ "言う", "いう", "云う", "ゆう", "思う", "おもう", "考える", "かんがえる", "聞く", "きく", "訊く",
        "書く", "感じる", "答える", "こたえる", "叫ぶ", "さけぶ", "呼ぶ", "話す", "信じる", "伝える", "申す", "おっしゃる",
        "思える", "願う", "祈る", "決める", "囁く", "ささやく", "怒鳴る", "どなる", "尋ねる", "たずねる", "笑う", "わらう",
        "呟く", "つぶやく", "読む", "聞こえる", "見える", "知る", "分かる", "わかる", "気づく", "気付く", "思い出す",
        "告げる", "述べる", "頼む", "たのむ", "約束", "説明", "返事", "報告", "質問", "想像", "心配", "決心", "いえる", "言える" }) do
    Grammar.QUOTE_VERBS[v] = true
end

-- Sentence-final な after a dictionary form forbids; elsewhere it reflects.
Grammar.PROHIBITION = { surface = "な", role = "don't!", gloss = "don't! (after the dictionary form of a verb)" }

--[[--
Japanese number words to a number: "四十二" → 42, "三百" → 300, "二〇二四" → 2024.
Returns nil when the text is not a plain number.
]]
local DIGITS = { ["〇"] = 0, ["零"] = 0, ["一"] = 1, ["二"] = 2, ["三"] = 3, ["四"] = 4, ["五"] = 5, ["六"] = 6, ["七"] = 7,
    ["八"] = 8, ["九"] = 9, ["壱"] = 1, ["弐"] = 2, ["参"] = 3,
    ["０"] = 0, ["１"] = 1, ["２"] = 2, ["３"] = 3, ["４"] = 4, ["５"] = 5, ["６"] = 6, ["７"] = 7, ["８"] = 8, ["９"] = 9 }
local SMALL_UNITS = { ["十"] = 10, ["百"] = 100, ["千"] = 1000 }
local BIG_UNITS = { ["万"] = 1e4, ["億"] = 1e8, ["兆"] = 1e12 }

function Grammar.parseNumber(text)
    local total, section, digit = 0, 0, nil
    local positional, any = true, false
    local digits = {}
    for c in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        local d = DIGITS[c] or (c:match("^%d$") and tonumber(c))
        if d then
            digit = (digit or 0) * 10 + d
            digits[#digits + 1] = d
            any = true
        elseif SMALL_UNITS[c] then
            section = section + (digit or 1) * SMALL_UNITS[c]
            digit, positional, any = nil, false, true
        elseif BIG_UNITS[c] then
            total = total + (section + (digit or 0)) * BIG_UNITS[c]
            if section == 0 and digit == nil then total = total + BIG_UNITS[c] end
            section, digit, positional, any = 0, nil, false, true
        elseif c == "，" or c == "," then
            -- thousands separator
        else
            return nil
        end
    end
    if not any then return nil end
    if positional then
        local n = 0
        for _, d in ipairs(digits) do n = n * 10 + d end
        return n
    end
    return total + section + (digit or 0)
end

----------------------------------------------------------------------------
-- Numbers with counters
----------------------------------------------------------------------------

--[[
A number and its counter are read together. The tokenizer reads every part by
itself (一 + 本: いち + ほん); together they change: いっぽん, さんぼん,
ろっぴゃく, はっさい, さんがい, よじ. Only counters read the Chinese way change
like this (一組 is ひとくみ), so the rules name the counters they are for.
]]
local UTF8_CHAR = "[%z\1-\127\194-\244][\128-\191]*"
local SOKUON = { ["いち"] = "いっ", ["ろく"] = "ろっ", ["はち"] = "はっ", ["じゅう"] = "じゅっ", ["ひゃく"] = "ひゃっ" }
local H_TO_P = { ["は"] = "ぱ", ["ひ"] = "ぴ", ["ふ"] = "ぷ", ["へ"] = "ぺ", ["ほ"] = "ぽ" }
local H_TO_B = { ["は"] = "ば", ["ひ"] = "び", ["ふ"] = "ぶ", ["へ"] = "べ", ["ほ"] = "ぼ" }
local KANA_ROW = {}
for row, kana in pairs({ h = "はひふへほ", k = "かきくけこ", s = "さしすせそ", t = "たちつてと" }) do
    for c in kana:gmatch(UTF8_CHAR) do KANA_ROW[c] = row end
end
local SINO_COUNTERS = {}
for w in ("本 匹 杯 分 分間 泊 発 拍 敗 票 百 回 階 個 箇 件 軒 課 曲 級 巻 脚 機 基 期 球 か月 ヶ月 ケ月 カ月 箇月 か所 ヶ所 カ所 箇所 "
        .. "歳 才 冊 週 週間 千 足 隻 席 章 種 種類 色 社 勝 周 世 世紀 世帯 戦 頭 通 点 着 丁 滴 等 兆 体 対 棟 店"):gmatch("%S+") do
    SINO_COUNTERS[w] = true
end
-- after ん (さん, なん, せん, まん): ぱ行 for some counters, ば行 for others
local P_AFTER_N = { ["分"] = true, ["分間"] = true, ["泊"] = true, ["発"] = true, ["拍"] = true, ["敗"] = true, ["票"] = true }
local B_AFTER_N = { ["本"] = true, ["匹"] = true, ["杯"] = true, ["百"] = true }
-- after さん and なん the first kana of these is voiced: さんがい, なんげん, さんぜん, さんぞく
local VOICED_AFTER_N = { ["階"] = "が", ["軒"] = "げ", ["千"] = "ぜ", ["足"] = "ぞ" }
-- counter (with its reading) -> how the digit before it is read
local DIGIT_FORMS = {
    ["時/じ"] = { ["よん"] = "よ", ["なな"] = "しち", ["きゅう"] = "く" },
    ["時間/じかん"] = { ["よん"] = "よ", ["なな"] = "しち", ["きゅう"] = "く" },
    ["年/ねん"] = { ["よん"] = "よ" },
    ["年間/ねんかん"] = { ["よん"] = "よ" },
    ["年生/ねんせい"] = { ["よん"] = "よ" },
    ["人/にん"] = { ["よん"] = "よ" },
    ["円/えん"] = { ["よん"] = "よ" },
    ["月/がつ"] = { ["よん"] = "し", ["なな"] = "しち", ["きゅう"] = "く" },
}

--[[--
The readings of the parts of a number: its digits and units, and the counter
(if any) last.
@param parts { { surface = "三", reading = "さん", fixed = true if the book prints this reading }, … }
@return list of readings, one per part, and whether any differs from the given one;
        nil when a reading is missing
]]
function Grammar.numberReadings(parts)
    local out = {}
    for i, p in ipairs(parts) do
        if not p.reading or p.reading == "" then return nil end
        out[i] = p.reading
    end
    local changed = false
    local function set(i, reading)
        if parts[i].fixed or out[i] == reading then return end
        out[i] = reading
        changed = true
    end
    -- 一人, 二人
    if #parts == 2 and parts[2].surface == "人" and out[2] == "にん" and not parts[1].fixed and not parts[2].fixed then
        if out[1] == "いち" then return { "ひと", "り" }, true end
        if out[1] == "に" then return { "ふた", "り" }, true end
    end
    for i = 2, #parts do
        local cur = parts[i]
        local pr, cr = out[i - 1], out[i]
        local first = cr:match(UTF8_CHAR)
        local rest = cr:sub(#first + 1)
        local row = KANA_ROW[first]
        local forms = DIGIT_FORMS[cur.surface .. "/" .. cr]
        if forms and forms[pr] then
            set(i - 1, forms[pr])
        elseif SINO_COUNTERS[cur.surface] and row and not cur.fixed and not parts[i - 1].fixed then
            local after_n = pr:sub(-3) == "ん"
            local sanlike = pr == "さん" or pr == "なん"
            if row == "h" then
                if SOKUON[pr] then
                    set(i - 1, SOKUON[pr])
                    set(i, H_TO_P[first] .. rest)
                elseif after_n and P_AFTER_N[cur.surface] then
                    set(i, H_TO_P[first] .. rest)
                elseif after_n and pr ~= "よん" and B_AFTER_N[cur.surface] and (cur.surface ~= "百" or sanlike) then
                    set(i, H_TO_B[first] .. rest)
                end
            elseif row == "k" then
                if SOKUON[pr] and pr ~= "はち" then
                    set(i - 1, SOKUON[pr])
                elseif sanlike and VOICED_AFTER_N[cur.surface] then
                    set(i, VOICED_AFTER_N[cur.surface] .. rest)
                end
            elseif row == "s" or row == "t" then
                if pr == "いち" or pr == "はち" or pr == "じゅう" then
                    set(i - 1, SOKUON[pr])
                elseif sanlike and VOICED_AFTER_N[cur.surface] then
                    set(i, VOICED_AFTER_N[cur.surface] .. rest)
                end
            end
        end
    end
    return out, changed
end

return Grammar
