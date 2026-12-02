--[[--
Full-screen pages: the reading log and the word lists.

A page is a title bar over rows of drawing blocks (yomu/ui/draw.lua), turned
with the page buttons or a swipe.

@module yomu.ui.screens
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local Input = Device.input
local Screen = Device.screen
local D = require("yomu/ui/draw")
local Knowledge = require("yomu/knowledge")
local Moments = require("yomu/ui/moments")
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template

local Screens = {}

----------------------------------------------------------------------------
-- A page of blocks
----------------------------------------------------------------------------

local BlockPage = InputContainer:extend{
    title = "",
    build = nil,      -- function(width, size) return rows end
    on_action = nil,  -- function(action, held) return true to rebuild
    font_size = 18,
}

function BlockPage:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.covers_fullscreen = true
    self.title_bar = TitleBar:new{
        width = sw,
        fullscreen = true,
        title = self.title,
        with_bottom_line = true,
        close_callback = function() self:onClose() end,
        show_parent = self,
    }
    self.pad_x = D.px(18)
    self.top = self.title_bar:getHeight() + D.px(10)
    self.view_h = sh - self.top - D.px(34)
    self.page = 1
    if Device:hasKeys() then
        self.key_events.Close = { { Input.group.Back } }
        self.key_events.NextPage = { { Input.group.PgFwd } }
        self.key_events.PrevPage = { { Input.group.PgBack } }
    end
    if Device:isTouchDevice() then
        self.ges_events.Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } }
        self.ges_events.Tap = { GestureRange:new{ ges = "tap", range = self.dimen } }
        self.ges_events.Hold = { GestureRange:new{ ges = "hold", range = self.dimen } }
    end
    self:layout()
end

function BlockPage:layout()
    for _i, r in ipairs(self.rows or {}) do r.block:free() end
    local width = self.dimen.w - 2 * self.pad_x
    local blocks = self.build(width, self.font_size)
    self.rows = {}
    -- fill pages: a row never straddles two pages
    local page, y = 1, 0
    for i, b in ipairs(blocks) do
        local gap = i > 1 and (b.gap_above or (b.rule_above and D.px(12) or D.px(7))) or 0
        local need = gap + (b.rule_above and D.px(13) or 0) + b.h
        if y > 0 and y + need > self.view_h then
            page, y, gap = page + 1, 0, 0
        end
        if y == 0 then gap = 0 end
        y = y + gap
        if b.rule_above and y > 0 then
            self.rows[#self.rows + 1] = { rule = true, page = page, y = y }
            y = y + D.px(13)
        end
        self.rows[#self.rows + 1] = { block = b, page = page, y = y }
        y = y + b.h
    end
    self.pages = page
    if self.page > self.pages then self.page = self.pages end
end

function BlockPage:paintTo(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    self.title_bar:paintTo(bb, x, y)
    local ix, iy = x + self.pad_x, y + self.top
    local width = self.dimen.w - 2 * self.pad_x
    for _i, r in ipairs(self.rows) do
        if r.page == self.page then
            if r.rule then
                bb:paintRect(ix, iy + r.y, width, D.px(1), D.LIGHT)
            else
                r.block:paint(bb, ix, iy + r.y)
            end
        elseif r.block then
            r.block.rect = nil
        end
    end
    if self.pages > 1 then
        local label = D.text{ text = T("%1 / %2", self.page, self.pages), size = 13, color = D.GRAY, lang = "en" }
        label:paint(bb, x + math.floor((self.dimen.w - label.w) / 2), y + self.dimen.h - D.px(26))
        label:free()
    end
end

function BlockPage:refresh()
    UIManager:setDirty(self, "ui")
end

function BlockPage:onNextPage()
    if self.page < self.pages then
        self.page = self.page + 1
        self:refresh()
    end
    return true
end

function BlockPage:onPrevPage()
    if self.page > 1 then
        self.page = self.page - 1
        self:refresh()
    end
    return true
end

function BlockPage:onSwipe(_arg, ges)
    if ges.direction == "west" or ges.direction == "north" then
        return self:onNextPage()
    elseif ges.direction == "east" then
        return self:onPrevPage()
    elseif ges.direction == "south" then
        if self.page > 1 then return self:onPrevPage() end
        return self:onClose()
    end
    return true
end

local function actionAt(self, pos)
    for _i, r in ipairs(self.rows) do
        if r.block and r.page == self.page then
            local found = r.block:hit(pos.x, pos.y)
            if found[1] then return found[1].action end
        end
    end
end

function BlockPage:onTap(_arg, ges)
    if ges.pos.y < self.top then return false end -- the title bar handles its own taps
    local action = actionAt(self, ges.pos)
    if action and self.on_action and self.on_action(action, false, self) then
        self:layout()
        self:refresh()
    end
    return true
end

function BlockPage:onHold(_arg, ges)
    local action = actionAt(self, ges.pos)
    if action and self.on_action and self.on_action(action, true, self) then
        self:layout()
        self:refresh()
    end
    return true
end

function BlockPage:handleEvent(event)
    -- the title bar's close button
    if self.title_bar:handleEvent(event) then return true end
    return InputContainer.handleEvent(self, event)
end

function BlockPage:onClose()
    UIManager:close(self)
    return true
end

function BlockPage:onCloseWidget()
    for _i, r in ipairs(self.rows or {}) do
        if r.block then r.block:free() end
    end
    self.rows = {}
    UIManager:setDirty(nil, "ui")
end

Screens.BlockPage = BlockPage

----------------------------------------------------------------------------
-- The reading log
----------------------------------------------------------------------------

local function pct(part, whole)
    if not whole or whole <= 0 then return nil end
    return math.floor(100 * part / whole + 0.5)
end

local function fact(size, label, value)
    return D.stack{
        D.text{ text = value, size = size + 4, bold = true, lang = "en" },
        D.text{ text = label, size = size - 5, color = D.GRAY, lang = "en" },
        gap = D.px(1),
    }
end

--[[--
"My reading": today, the run of days, the book chapter by chapter, the words.
@param yomu the plugin
]]
function Screens.reading(yomu)
    local k = yomu:getKnowledge()
    if not k then return end
    local book = yomu:bookId()
    local page
    page = BlockPage:new{
        title = _("My reading"),
        font_size = yomu.settings.font_size,
        build = function(width, size)
            local rows = {}
            local today = k:day()
            local goal = yomu.settings.daily_goal or 0
            -- today
            rows[#rows + 1] = D.text{ text = _("Today"), size = size - 3, bold = true, color = D.GRAY, lang = "en" }
            local unaided = pct(today.sentences - today.helped, today.sentences)
            local facts = {
                fact(size, _("sentences"), tostring(today.sentences)),
                fact(size, _("minutes"), tostring(math.floor(today.seconds / 60 + 0.5))),
                fact(size, _("without help"), unaided and (unaided .. " %") or "–"),
                fact(size, _("new words"), tostring(today.new_words)),
                fact(size, _("words stuck"), tostring(today.stuck)),
                gap = D.px(30),
            }
            rows[#rows + 1] = D.row(facts)
            if goal > 0 then
                local label = D.text{ text = T(_("Goal: %1 of %2 sentences"), today.sentences, goal), size = size - 3, lang = "en" }
                rows[#rows + 1] = D.row{ label, D.meter(D.px(180), D.px(9), today.sentences / goal), gap = D.px(12) }
            end
            -- the last four weeks
            local days = k:recentDays(28)
            local run, longest = k:streak()
            local dots = {}
            for i, d in ipairs(days) do dots[i] = d.sentences > 0 end
            local head = D.text{ text = _("The last four weeks"), size = size - 3, bold = true, color = D.GRAY, lang = "en" }
            head.rule_above = true
            rows[#rows + 1] = head
            local run_text
            if run >= 2 then
                run_text = T(_("Day %1 in a row · longest run: %2 days"), run, longest)
            elseif longest >= 2 then
                run_text = T(_("Longest run: %1 days"), longest)
            else
                run_text = _("Every day you read is a dot.")
            end
            local dot = math.min(D.px(11), math.floor((width - 27 * D.px(5)) / 28))
            rows[#rows + 1] = D.dots(dots, dot, D.px(5))
            rows[#rows + 1] = D.text{ text = run_text, size = size - 4, color = D.GRAY, width = width, lang = "en" }
            -- all time
            local total = k:total()
            local pace = k:pace()
            local parts = {
                T(N_("1 sentence", "%1 sentences", total.sentences), total.sentences),
                T(_("%1 h"), string.format("%.1f", total.seconds / 3600)),
                T(N_("1 day", "%1 days", total.days), total.days),
            }
            if pace then parts[#parts + 1] = T(_("%1 characters a minute lately"), math.floor(pace + 0.5)) end
            rows[#rows + 1] = D.text{ text = _("All in all: ") .. table.concat(parts, "  ·  "), size = size - 4,
                color = D.GRAY, width = width, lang = "en" }
            -- words
            local counts = k:wordCounts()
            head = D.text{ text = _("Words"), size = size - 3, bold = true, color = D.GRAY, lang = "en" }
            head.rule_above = true
            rows[#rows + 1] = head
            local function wordFact(label, value, kind)
                local b = fact(size, label, tostring(value))
                if kind and value > 0 then b.action = { kind = "list", list = kind } end
                return b
            end
            rows[#rows + 1] = D.row{
                wordFact(_("met"), counts.met),
                wordFact(_("learning ›"), counts.learning, "learning"),
                wordFact(_("stuck ›"), counts.stuck, "stuck"),
                wordFact(_("marked as known ›"), counts.marked, "marked"),
                gap = D.px(30),
            }
            rows[#rows + 1] = D.text{ text = _("A word you asked about has stuck when you have read it four times since without help."),
                size = size - 5, color = D.GRAY, width = width, lang = "en" }
            -- this book, chapter by chapter
            if book then
                local chapters = k:chapters(book)
                local log = k:book(book)
                if log and #chapters > 0 then
                    head = D.text{ text = log.title or _("This book"), size = size - 1, bold = true, width = width }
                    head.rule_above = true
                    rows[#rows + 1] = head
                    local u = pct(log.sentences - log.helped, log.sentences)
                    rows[#rows + 1] = D.text{ text = T(_("%1 sentences · %2 % without help · %3 h"), log.sentences, u or 0,
                        string.format("%.1f", log.seconds / 3600)), size = size - 4, color = D.GRAY, width = width, lang = "en" }
                    local name_w = math.floor(width * 0.42)
                    for _i, ch in ipairs(chapters) do
                        if ch.sentences >= 5 then
                            local cu = pct(ch.sentences - ch.helped, ch.sentences) or 0
                            local name = D.text{ text = (ch.done_day and "✓ " or "· ") .. (ch.title or T(_("Chapter %1"), ch.idx)),
                                size = size - 3, max_width = name_w }
                            local filler = D.space(name_w - name.w, 1)
                            rows[#rows + 1] = D.row{ name, filler, D.meter(D.px(150), D.px(8), cu / 100),
                                D.text{ text = cu .. " %", size = size - 4, lang = "en" },
                                D.text{ text = T(N_("1 sentence", "%1 sentences", ch.sentences), ch.sentences), size = size - 5,
                                    color = D.GRAY, lang = "en" },
                                gap = D.px(10) }
                        end
                    end
                    rows[#rows + 1] = D.text{ text = _("The bars show how much of each chapter you read without asking for help."),
                        size = size - 5, color = D.GRAY, width = width, lang = "en" }
                end
            end
            return rows
        end,
        on_action = function(action)
            if action.kind == "list" then
                Screens.words(yomu, action.list)
            end
            return false
        end,
    }
    UIManager:show(page)
    return page
end

local LIST_TITLES = {
    learning = _("Words I am learning"),
    stuck = _("Words that stuck"),
    marked = _("Words I marked as known"),
    recent = _("Words I met"),
}

--[[--
A list of the reader's words. Tap one for its dictionary entry; long-press to
change where it stands.
@param kind "learning" | "stuck" | "marked" | "recent"
]]
function Screens.words(yomu, kind)
    local k = yomu:getKnowledge()
    if not k then return end
    local page
    page = BlockPage:new{
        title = LIST_TITLES[kind] or LIST_TITLES.recent,
        font_size = yomu.settings.font_size,
        build = function(width, size)
            local rows = {}
            local words = k:words(kind, 400)
            if #words == 0 then
                rows[1] = D.text{ text = _("Nothing here yet."), size = size - 2, color = D.GRAY, lang = "en" }
                return rows
            end
            local hint = kind == "marked" and _("Tap a word for the dictionary. Long-press it to take the mark away.")
                or _("Tap a word for the dictionary. Long-press it to mark it as known.")
            rows[1] = D.text{ text = hint, size = size - 5, color = D.GRAY, width = width, lang = "en" }
            for _i, r in ipairs(words) do
                local head = D.bold(r.form or r.key)
                if r.reading and r.reading ~= r.form then head = head .. "【" .. r.reading .. "】" end
                local info
                if kind == "stuck" and r.stuck_day then
                    local d = Knowledge.dateOf(r.stuck_day)
                    info = string.format("%d-%02d-%02d", d.year, d.month, d.day)
                else
                    info = T(_("met %1×, asked %2×"), r.seen, r.helped)
                end
                local right = D.text{ text = info, size = size - 6, color = D.GRAY, lang = "en" }
                local body = D.text{ text = head .. "  " .. (r.gloss or ""), size = size - 2, rich = true,
                    width = width - right.w - D.px(12) }
                local row = D.row{ body, right, width = width, spread = true, valign = "top" }
                row.action = { kind = "word", row = r }
                rows[#rows + 1] = row
            end
            return rows
        end,
        on_action = function(action, held)
            if action.kind ~= "word" then return false end
            local r = action.row
            if held then
                if kind == "marked" then
                    k:resetWord(r.key)
                else
                    k:setKnown({ key = r.key, form = r.form, reading = r.reading, gloss = r.gloss, jlpt = r.jlpt }, true)
                end
                yomu:knowledgeChanged()
                return true
            end
            yomu:lookupWord(r.form or r.key)
            return false
        end,
    }
    UIManager:show(page)
    return page
end

Screens.estimate = Moments.estimate

return Screens
