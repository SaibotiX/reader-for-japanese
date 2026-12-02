--[[--
The sheet: the strip across the page that Yomu's cards appear on.

It spans the width of the screen at its bottom (or top) edge, with a heavy
rule on the side of the text: part of the page rather than a window over it.
A header names the cards (tap to switch) and shows a short status; below it
the card's rows, which scroll in steps when they do not fit.

The sheet is painted by the reader view (it never takes the input focus), so
it remembers where everything was painted and answers `hit` for taps.

@module yomu.ui.sheet
]]

local Geom = require("ui/geometry")
local D = require("yomu/ui/draw")

local Sheet = {}
Sheet.__index = Sheet

--[[--
@param o {
  width, max_height   in pixels
  font_size           base size of the text (the header is smaller)
  tabs = { { id, title, current = bool }, … }   (may be empty: no header tabs)
  title               instead of tabs: a plain heading
  status              short text at the right of the header
  rows = { block, … } the content; a row may have `rule_above = true` and `gap_above = pixels`
  scroll              initial scroll offset in pixels
  at_top              the sheet sits at the top of the screen (rule below it)
  closable            show ✕ (default true)
}
]]
function Sheet.new(o)
    local self = setmetatable({}, Sheet)
    self.width = o.width
    self.at_top = o.at_top
    self.pad_x = D.px(14)
    self.pad_y = D.px(8)
    self.edge = D.px(3)             -- the heavy rule toward the text
    self.row_gap = D.px(5)
    self.rule_gap = D.px(9)
    local inner_w = self.width - 2 * self.pad_x
    self.inner_w = inner_w
    local small = math.max(11, (o.font_size or 18) - 5)

    -- header
    local left = {}
    for _, tab in ipairs(o.tabs or {}) do
        local t = D.text{ text = tab.title, size = small, bold = tab.current, color = tab.current and D.BLACK or D.GRAY,
            lang = "en" }
        t.action = { kind = "tab", id = tab.id }
        t.current = tab.current
        left[#left + 1] = t
    end
    if #left == 0 and o.title then
        left[1] = D.text{ text = o.title, size = small, bold = true, lang = "en" }
    end
    left.gap = D.px(18)
    local right = {}
    if o.status then right[#right + 1] = D.text{ text = o.status, size = small, color = D.GRAY, lang = "en" } end
    if o.closable ~= false then
        local x = D.text{ text = "✕", size = small, color = D.GRAY }
        x.action = { kind = "close" }
        x.close = true
        right[#right + 1] = x
    end
    right.gap = D.px(16)
    self.tabs = D.row(left)
    self.right = D.row(right)
    self.header_h = math.max(self.tabs.h, self.right.h) + D.px(6)
    self.header_total = self.header_h + D.px(1) + self.row_gap

    -- rows
    self.rows = {}
    local y = 0
    for i, row in ipairs(o.rows) do
        if i > 1 then
            y = y + (row.gap_above or (row.rule_above and self.rule_gap or self.row_gap))
        end
        if row.rule_above and i > 1 then
            self.rows[#self.rows + 1] = { rule = true, y = y }
            y = y + D.px(1) + self.rule_gap
        end
        self.rows[#self.rows + 1] = { block = row, y = y, h = row.h }
        y = y + row.h
    end
    self.content_h = y
    local chrome = self.edge + 2 * self.pad_y + self.header_total
    local max_view = math.max(o.max_height - chrome, D.px(40))
    self.view_h = math.min(self.content_h, max_view)
    self.height = chrome + self.view_h
    self.offset = 0
    self:setOffset(o.scroll or 0)
    return self
end

function Sheet:isScrollable()
    return self.content_h > self.view_h
end

-- The largest offset: the last page starts at a row, so it may end in blank space.
function Sheet:maxOffset()
    if not self:isScrollable() then return 0 end
    for _, r in ipairs(self.rows) do
        if r.block and self.content_h - r.y <= self.view_h then return r.y end
    end
    return self.content_h - self.view_h
end

function Sheet:setOffset(off)
    self.offset = math.max(0, math.min(math.floor(off), self:maxOffset()))
end

-- The offset one page further down: the first row that was not completely visible.
local function nextStop(self, off)
    local target
    for _, r in ipairs(self.rows) do
        if r.block and r.y + r.h > off + self.view_h then
            target = r.y
            break
        end
    end
    if not target or target <= off then target = off + self.view_h end
    return math.min(target, self:maxOffset())
end

--- All page positions from the top: going up stops where going down did.
function Sheet:stops()
    local list, off, max = { 0 }, 0, self:maxOffset()
    while off < max do
        off = nextStop(self, off)
        list[#list + 1] = off
    end
    return list
end

--- Scroll one page down (dir > 0) or up. Returns true if the content moved.
function Sheet:scroll(dir)
    local old = self.offset
    local target = old
    local list = self:stops()
    if dir > 0 then
        for _, off in ipairs(list) do
            if off > old then
                target = off
                break
            end
        end
    else
        for i = #list, 1, -1 do
            if list[i] < old then
                target = list[i]
                break
            end
        end
    end
    self:setOffset(target)
    return self.offset ~= old
end

--- "2/3" when the content has several pages, else nil.
function Sheet:pagePosition()
    if not self:isScrollable() then return nil end
    local list = self:stops()
    local cur = 1
    for i, off in ipairs(list) do
        if off <= self.offset then cur = i end
    end
    return cur, #list
end

function Sheet:paint(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    bb:paintRect(x, y, self.width, self.height, D.WHITE)
    local top = y
    if self.at_top then
        bb:paintRect(x, y + self.height - self.edge, self.width, self.edge, D.BLACK)
    else
        bb:paintRect(x, y, self.width, self.edge, D.BLACK)
        top = y + self.edge
    end
    local ix = x + self.pad_x
    local iy = top + self.pad_y
    -- header
    self.tabs:paint(bb, ix, iy + math.floor((self.header_h - D.px(6) - self.tabs.h) / 2))
    for _, t in ipairs(self.tabs.children) do
        if t.current and t.rect then
            bb:paintRect(t.rect.x, iy + self.header_h - D.px(3), t.rect.w, D.px(3), D.BLACK)
        end
    end
    self.right:paint(bb, ix + self.inner_w - self.right.w, iy + math.floor((self.header_h - D.px(6) - self.right.h) / 2))
    bb:paintRect(ix, iy + self.header_h, self.inner_w, D.px(1), D.LIGHT)
    self.header_rect = Geom:new{ x = x, y = y, w = self.width, h = iy + self.header_total - y }
    -- content, clipped to the viewport
    local vy = iy + self.header_total
    self.view_rect = Geom:new{ x = x, y = vy, w = self.width, h = self.view_h }
    self.view_origin = { x = ix, y = vy }
    local view = bb:viewport(ix, vy, self.inner_w, self.view_h)
    for _, r in ipairs(self.rows) do
        local ry = r.y - self.offset
        if r.rule then
            if ry >= 0 and ry < self.view_h then view:paintRect(0, ry, self.inner_w, D.px(1), D.LIGHT) end
        elseif ry + r.h > 0 and ry < self.view_h then
            r.block:paint(view, 0, ry)
            r.visible = true
        else
            r.visible = false
        end
    end
    -- where we are, when there is more
    if self:isScrollable() then
        local bw = math.max(2, D.px(3))
        local bx = x + self.width - math.floor((self.pad_x + bw) / 2)
        bb:paintRect(bx, vy, bw, self.view_h, D.FAINT)
        local total = math.max(self.content_h, self:maxOffset() + self.view_h)
        local th = math.max(D.px(14), math.floor(self.view_h * self.view_h / total))
        th = math.min(th, self.view_h)
        local ty = vy + math.floor((self.view_h - th) * self.offset / math.max(1, self:maxOffset()))
        bb:paintRect(bx, ty, bw, th, D.BLACK)
    end
end

--[[--
What is at a point of the screen:
nil (outside the sheet), an action table ({ kind = "tab", id }, { kind =
"close" }, or the action of a block of the content), or { kind = "sheet" }.
]]
function Sheet:hit(pos)
    local d = self.dimen
    if not d or not pos then return nil end
    if pos.x < d.x or pos.x >= d.x + d.w or pos.y < d.y or pos.y >= d.y + d.h then return nil end
    if self.header_rect and pos.y < self.header_rect.y + self.header_rect.h then
        -- generous targets in the header: the nearest tab or the close mark
        local best, best_dist
        local function consider(block)
            if block.action and block.rect then
                local cx = block.rect.x + block.rect.w / 2
                local dist = math.abs(pos.x - cx) - block.rect.w / 2
                if not best or dist < best_dist then best, best_dist = block, dist end
            end
        end
        for _, t in ipairs(self.tabs.children) do consider(t) end
        for _, t in ipairs(self.right.children) do consider(t) end
        if best and best_dist < D.px(40) then return best.action end
        return { kind = "sheet" }
    end
    local v = self.view_rect
    if v and pos.y >= v.y and pos.y < v.y + v.h then
        -- content blocks were painted into the viewport: their rectangles are relative to it
        local lx, ly = pos.x - self.view_origin.x, pos.y - self.view_origin.y
        for _, r in ipairs(self.rows) do
            if r.block and r.visible then
                local found = r.block:hit(lx, ly)
                if found[1] then return found[1].action end
            end
        end
    end
    return { kind = "sheet" }
end

function Sheet:free()
    self.tabs:free()
    self.right:free()
    for _, r in ipairs(self.rows) do
        if r.block then r.block:free() end
    end
    self.rows = {}
end

return Sheet
