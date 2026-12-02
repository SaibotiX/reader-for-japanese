--[[--
Moments: the cards that are not about a sentence.

  * the end of a chapter: what you just read, how it went, and what comes next,
  * coming back to a book: where you are and how far the chapter's end is,
  * the first start: what the buttons do.

Each builder returns the rows for a sheet (yomu/ui/sheet.lua).

@module yomu.ui.moments
]]

local D = require("yomu/ui/draw")
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template

local Moments = {}

local function minutes(seconds)
    return math.max(1, math.floor(seconds / 60 + 0.5))
end

--- "about 12 min" for a number of characters at the reader's pace (nil without a pace).
function Moments.estimate(chars, pace)
    if not pace or pace <= 0 or not chars or chars <= 0 then return nil end
    local min = math.max(1, math.floor(chars / pace + 0.5))
    if min >= 90 then
        return T(_("about %1 h"), string.format("%.1f", min / 60))
    end
    return T(_("about %1 min"), min)
end

local function percent(part, whole)
    if not whole or whole <= 0 then return nil end
    return math.floor(100 * part / whole + 0.5)
end

-- The last days as dots, with a line about the run of days.
local function streakRow(o, data)
    local days = {}
    for i, d in ipairs(data.recent_days or {}) do days[i] = d.sentences > 0 end
    local text
    if (data.streak or 0) >= 2 then
        text = T(_("Day %1 in a row"), data.streak)
    elseif (data.streak or 0) == 1 then
        text = _("Read today")
    else
        text = _("A new start")
    end
    local dots = D.dots(days, D.px(9), D.px(5))
    return D.row{ dots, D.text{ text = text, size = o.size - 3, lang = "en" }, gap = D.px(12) }
end

--[[--
The end of a chapter.
@param o { width, size }
@param data {
  title           the chapter's title (may be nil)
  log             its reading log: { sentences, helped, chars, seconds, new_words, stuck }
  before          the log of the chapter before (or nil), to compare
  stuck_words     forms of the words that stuck in this chapter
  pace            characters per minute
  streak, recent_days
  next            { title, pages, chars } (or nil at the end of the book)
  finished_book   true after the last chapter
  forward         name of the forward button, for the hint
}
]]
function Moments.chapter(o, data)
    local rows = {}
    local log = data.log or {}
    rows[#rows + 1] = D.text{ text = data.title or _("This chapter"), size = o.size + 3, bold = true, width = o.width }
    local facts = {}
    if (log.sentences or 0) > 0 then
        facts[#facts + 1] = T(N_("1 sentence", "%1 sentences", log.sentences), log.sentences)
    end
    if (log.seconds or 0) >= 60 then facts[#facts + 1] = T(_("%1 min"), minutes(log.seconds)) end
    if (log.seconds or 0) >= 120 and (log.chars or 0) > 0 then
        facts[#facts + 1] = T(_("%1 characters a minute"), math.floor(log.chars * 60 / log.seconds + 0.5))
    end
    if #facts > 0 then
        rows[#rows + 1] = D.text{ text = table.concat(facts, "  ·  "), size = o.size - 2, color = D.GRAY, width = o.width, lang = "en" }
    end
    -- how much of it went without help
    local unaided = percent((log.sentences or 0) - (log.helped or 0), log.sentences)
    if unaided then
        local label = D.text{ text = _("Read without help"), size = o.size - 2, lang = "en" }
        local value = D.text{ text = unaided .. " %", size = o.size - 2, bold = true, lang = "en" }
        local bar_w = math.max(D.px(60), o.width - label.w - value.w - D.px(28))
        local meter = D.row{ label, D.meter(math.min(bar_w, D.px(260)), D.px(10), unaided / 100), value, gap = D.px(12) }
        meter.gap_above = D.px(12)
        rows[#rows + 1] = meter
        local before = data.before and percent(data.before.sentences - data.before.helped, data.before.sentences)
        if before and data.before.sentences >= 20 then
            local diff = unaided - before
            local text
            if diff >= 3 then
                text = T(_("↑ %1 points more than in the chapter before (%2 %)"), diff, before)
            elseif diff <= -3 then
                text = T(_("The chapter before: %1 %. This one was harder — it happens."), before)
            else
                text = T(_("About the same as in the chapter before (%1 %)"), before)
            end
            rows[#rows + 1] = D.text{ text = text, size = o.size - 4, color = D.GRAY, width = o.width, lang = "en" }
        end
    end
    -- words
    local words = {}
    if (log.new_words or 0) > 0 then
        words[#words + 1] = T(N_("1 new word met", "%1 new words met", log.new_words), log.new_words)
    end
    if (log.stuck or 0) > 0 then
        words[#words + 1] = T(N_("1 word stuck", "%1 words stuck", log.stuck), log.stuck)
    end
    if #words > 0 then
        local text = table.concat(words, "  ·  ")
        local b = D.text{ text = text, size = o.size - 2, width = o.width, lang = "en" }
        b.gap_above = D.px(10)
        rows[#rows + 1] = b
        if data.stuck_words and #data.stuck_words > 0 then
            local list = {}
            for i, w in ipairs(data.stuck_words) do
                if i > 8 then break end
                list[#list + 1] = w
            end
            rows[#rows + 1] = D.text{ text = _("You now read without help: ") .. D.bold(table.concat(list, " · ")),
                size = o.size - 3, rich = true, width = o.width }
        end
    end
    local streak = streakRow(o, data)
    streak.gap_above = D.px(12)
    rows[#rows + 1] = streak
    -- what comes next
    local next_text
    if data.finished_book then
        next_text = D.bold(_("That was the last chapter. You read the whole book."))
    elseif data.next then
        local parts = { _("Next: ") .. D.bold(data.next.title or _("the next chapter")) }
        if data.next.pages then parts[#parts + 1] = T(N_("1 page", "%1 pages", data.next.pages), data.next.pages) end
        local est = Moments.estimate(data.next.chars, data.pace)
        if est then parts[#parts + 1] = est end
        next_text = table.concat(parts, "  ·  ")
    end
    if next_text then
        local b = D.text{ text = next_text, size = o.size, rich = true, width = o.width }
        b.rule_above = true
        rows[#rows + 1] = b
    end
    if not data.finished_book then
        rows[#rows + 1] = D.text{ text = T(_("→ %1 to read on"), data.forward or _("forward")), size = o.size - 4,
            color = D.GRAY, width = o.width, lang = "en" }
    end
    return rows
end

--[[--
Coming back to a book.
@param data { book_title, chapter = { title, pages_left }, chars_left, pace, streak, recent_days,
              today = { sentences }, goal, first_time }
]]
function Moments.welcome(o, data)
    local rows = {}
    if data.book_title then
        rows[#rows + 1] = D.text{ text = data.book_title, size = o.size + 1, bold = true, width = o.width }
    end
    local ch = data.chapter
    if ch then
        local parts = {}
        if ch.title then parts[#parts + 1] = D.bold(ch.title) end
        if ch.pages_left and ch.pages_left > 0 then
            parts[#parts + 1] = T(N_("1 page to the end of the chapter", "%1 pages to the end of the chapter", ch.pages_left),
                ch.pages_left)
        elseif ch.pages_left == 0 then
            parts[#parts + 1] = _("the last page of the chapter")
        end
        local est = Moments.estimate(data.chars_left, data.pace)
        if est then parts[#parts + 1] = est end
        if #parts > 0 then
            rows[#rows + 1] = D.text{ text = table.concat(parts, "  ·  "), size = o.size - 1, rich = true, width = o.width }
        end
    end
    local streak = streakRow(o, data)
    streak.gap_above = D.px(10)
    rows[#rows + 1] = streak
    if (data.goal or 0) > 0 then
        local done = data.today and data.today.sentences or 0
        local label = D.text{ text = T(_("Today: %1 of %2 sentences"), done, data.goal), size = o.size - 3, lang = "en" }
        rows[#rows + 1] = D.row{ label, D.meter(D.px(140), D.px(8), done / data.goal), gap = D.px(12) }
    end
    rows[#rows + 1] = D.text{ text = _("Press a button or tap to go on."), size = o.size - 4, color = D.GRAY,
        width = o.width, lang = "en" }
    return rows
end

--[[--
The first start: what the buttons do.
@param data { forward, back (names of the buttons), layout ("quick" | "classic" | "custom"), has_keys, tap }
]]
function Moments.tour(o, data)
    local rows = {}
    local function line(key, text)
        local k = D.pill{ text = key, size = o.size - 5, lang = "en" }
        local t = D.text{ text = text, size = o.size - 1, width = o.width - k.w - D.px(12), lang = "en" }
        return D.row{ k, t, gap = D.px(12), valign = "top" }
    end
    rows[#rows + 1] = D.text{ text = _("Read one sentence at a time."), size = o.size + 2, bold = true, width = o.width, lang = "en" }
    rows[#rows + 1] = D.text{ text = _("The line under the text shows where you are. When a sentence is clear, go on. When it is not, ask."),
        size = o.size - 1, width = o.width, lang = "en" }
    local first
    if data.has_keys then
        if data.layout == "classic" then
            first = line(data.forward, _("next sentence"))
            rows[#rows + 1] = first
            rows[#rows + 1] = line(data.forward .. " ×2", _("explain this sentence; again for more"))
            rows[#rows + 1] = line(data.back, _("one sentence back"))
        else
            first = line(data.forward, _("next sentence"))
            rows[#rows + 1] = first
            rows[#rows + 1] = line(data.back, _("explain this sentence; again for more"))
            rows[#rows + 1] = line(data.back .. " ×2", _("one sentence back"))
        end
    end
    local tap
    if data.tap == "explain" then
        tap = line(_("tap"), _("a sentence to have it explained"))
    elseif data.tap == "move" then
        tap = line(_("tap"), _("right side: next sentence, left side: back; the marked sentence: explain it"))
    end
    if tap then
        rows[#rows + 1] = tap
        first = first or tap
    end
    if first then first.gap_above = D.px(12) end
    local last = D.text{ text = _("In a card, tap a word for the dictionary, or long-press it to say \"I know this one\". Words you keep reading without help leave the cards by themselves."),
        size = o.size - 3, color = D.GRAY, width = o.width, lang = "en" }
    last.rule_above = true
    rows[#rows + 1] = last
    rows[#rows + 1] = D.text{ text = _("Everything can be changed in the menu: Search → Yomu."), size = o.size - 4, color = D.GRAY,
        width = o.width, lang = "en" }
    return rows
end

return Moments
