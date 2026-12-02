--[[--
Small drawing blocks for Yomu's cards.

A block is a table with a size (`w`, `h`), a `paint(self, bb, x, y)` method
and optionally an `action` (what a tap on it means) and `free`. Blocks are
laid out once and painted straight onto the page: the cards are part of the
reader view, not windows of their own, so they never take the input focus.

    local D = require("yomu/ui/draw")
    local line = D.row{ D.text{ text = "言葉", bold = true }, D.text{ text = "word", color = D.GRAY }, gap = D.px(8) }
    line:paint(bb, x, y)

@module yomu.ui.draw
]]

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local Screen = require("device").screen

local D = {}

D.BLACK = Blitbuffer.COLOR_BLACK
D.WHITE = Blitbuffer.COLOR_WHITE
D.GRAY = Blitbuffer.COLOR_DARK_GRAY     -- secondary text
D.LIGHT = Blitbuffer.COLOR_GRAY         -- rules
D.FAINT = Blitbuffer.COLOR_LIGHT_GRAY   -- backgrounds of meters

D.B0, D.B1 = TextBoxWidget.PTF_BOLD_START, TextBoxWidget.PTF_BOLD_END
local PTF = TextBoxWidget.PTF_HEADER

--- A size in screen pixels from a size at 160 dpi.
function D.px(n)
    return Screen:scaleBySize(n)
end

--- Text between bold markers (for D.text with `rich = true`).
function D.bold(s)
    return D.B0 .. s .. D.B1
end

--- Text without bold markers.
function D.plain(s)
    return (s:gsub(D.B0, ""):gsub(D.B1, ""):gsub(PTF, ""))
end

local function face(size)
    return Font:getFace("cfont", size)
end

local Block = {}
Block.__index = Block

function Block:paint(bb, x, y)
    self.rect = Geom:new{ x = x, y = y, w = self.w, h = self.h }
    if self.draw then self:draw(bb, x, y) end
end

function Block:free()
    if self.widget then
        self.widget:free()
        self.widget = nil
    end
    for _, c in ipairs(self.children or {}) do
        if c.free then c:free() end
    end
end

-- Every block with an action whose painted rectangle contains the point: the innermost first.
function Block:hit(x, y, found)
    found = found or {}
    for _, c in ipairs(self.children or {}) do c:hit(x, y, found) end
    local r = self.rect
    if self.action and r and x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then
        found[#found + 1] = self
    end
    return found
end

local function new(t)
    return setmetatable(t, Block)
end
D.block = new

--[[--
Text.
@param o { text, size (default 18), bold, color, width (wrap at this width),
           max_width (cut with … at this width), rich (text uses D.bold),
           align ("left" | "center" | "right", with width), line_height, action }
]]
function D.text(o)
    local size = o.size or 18
    local b
    if o.width then
        local text = o.text
        if o.rich then text = PTF .. text end
        local w = TextBoxWidget:new{
            text = text, face = face(size), width = o.width, fgcolor = o.color or D.BLACK,
            bold = o.bold or nil, lang = o.lang or "ja", line_height = o.line_height or 0.18,
            alignment = o.align or "left",
        }
        local sz = w:getSize()
        b = new{ w = o.width, h = sz.h, widget = w, action = o.action }
    else
        local w = TextWidget:new{
            text = o.text, face = face(size), bold = o.bold or false, fgcolor = o.color or D.BLACK,
            max_width = o.max_width, lang = o.lang or "ja", padding = o.padding or 0,
        }
        local sz = w:getSize()
        b = new{ w = sz.w, h = sz.h, widget = w, baseline = w:getBaseline(), action = o.action }
    end
    function b:draw(bb, x, y)
        self.widget:paintTo(bb, x, y)
    end
    return b
end

--- Empty space.
function D.space(w, h)
    return new{ w = w or 0, h = h or 0 }
end

--- A horizontal line.
function D.rule(w, thickness, color)
    local b = new{ w = w, h = thickness or 1 }
    function b:draw(bb, x, y)
        bb:paintRect(x, y, self.w, self.h, color or D.LIGHT)
    end
    return b
end

--[[--
Blocks side by side.
@param o { block, …, gap, valign ("center" | "top" | "bottom" | "baseline"), width (fixed; the last
           block is pushed to the right edge when `spread`), spread, action }
]]
function D.row(o)
    local gap = o.gap or 0
    local w, h, base = 0, 0, 0
    for i, c in ipairs(o) do
        w = w + c.w + (i > 1 and gap or 0)
        if c.h > h then h = c.h end
        if c.baseline and c.baseline > base then base = c.baseline end
    end
    local b = new{ w = o.width or w, h = h, children = o, action = o.action }
    local natural = w
    function b:draw(bb, x, y)
        local cx = x
        for i, c in ipairs(self.children) do
            if o.spread and i == #self.children and i > 1 then
                cx = x + self.w - c.w
            end
            local cy = y
            if o.valign == "baseline" and c.baseline then
                cy = y + base - c.baseline
            elseif o.valign == "bottom" then
                cy = y + self.h - c.h
            elseif o.valign ~= "top" then
                cy = y + math.floor((self.h - c.h) / 2)
            end
            c:paint(bb, cx, cy)
            cx = cx + c.w + gap
        end
    end
    b.natural_w = natural
    return b
end

--[[--
Blocks one under the other.
@param o { block, …, gap, width, align ("left" | "center" | "right"), action }
]]
function D.stack(o)
    local gap = o.gap or 0
    local w, h = o.width or 0, 0
    for i, c in ipairs(o) do
        if c.w > w then w = c.w end
        h = h + c.h + (i > 1 and gap or 0)
    end
    local b = new{ w = w, h = h, children = o, action = o.action }
    function b:draw(bb, x, y)
        local cy = y
        for _, c in ipairs(self.children) do
            local cx = x
            if o.align == "center" then cx = x + math.floor((self.w - c.w) / 2)
            elseif o.align == "right" then cx = x + self.w - c.w end
            c:paint(bb, cx, cy)
            cy = cy + c.h + gap
        end
    end
    return b
end

--[[--
Blocks flowing like words: side by side, wrapping to the next line at `width`.
@param o { block, …, width, hgap, vgap }
]]
function D.flow(o)
    local hgap, vgap = o.hgap or 0, o.vgap or 0
    local lines = { { h = 0, w = 0 } }
    for _, c in ipairs(o) do
        local line = lines[#lines]
        local need = c.w + (#line > 0 and hgap or 0)
        if #line > 0 and line.w + need > o.width then
            line = { h = 0, w = 0 }
            lines[#lines + 1] = line
            need = c.w
        end
        line[#line + 1] = c
        line.w = line.w + need
        if c.h > line.h then line.h = c.h end
    end
    local h = 0
    for i, line in ipairs(lines) do h = h + line.h + (i > 1 and vgap or 0) end
    local b = new{ w = o.width, h = h, children = o, lines = lines }
    function b:draw(bb, x, y)
        local cy = y
        for _, line in ipairs(self.lines) do
            local cx = x
            for _, c in ipairs(line) do
                c:paint(bb, cx, cy + (o.valign == "bottom" and (line.h - c.h) or 0))
                cx = cx + c.w + hgap
            end
            cy = cy + line.h + vgap
        end
    end
    return b
end

--[[--
A small label in a rounded outline (or filled, with `inverted`).
@param o { text, size (default 12), inverted, color }
]]
function D.pill(o)
    local size = o.size or 12
    local label = TextWidget:new{ text = o.text, face = face(size), bold = true, padding = 0, lang = o.lang or "ja",
        fgcolor = o.inverted and D.WHITE or (o.color or D.BLACK) }
    local sz = label:getSize()
    local pad_x, pad_y = D.px(5), D.px(1)
    local b = new{ w = sz.w + 2 * pad_x, h = sz.h + 2 * pad_y, widget = label, action = o.action }
    function b:draw(bb, x, y)
        local r = math.floor(self.h / 2)
        if o.inverted then
            bb:paintRoundedRect(x, y, self.w, self.h, o.color or D.BLACK, r)
        else
            bb:paintBorder(x, y, self.w, self.h, math.max(1, D.px(1)), o.color or D.BLACK, r)
        end
        self.widget:paintTo(bb, x + pad_x, y + pad_y)
    end
    return b
end

--[[--
A meter: a bar of `width` filled to `value` (0 … 1).
]]
function D.meter(width, height, value)
    local b = new{ w = width, h = height }
    function b:draw(bb, x, y)
        local line = math.max(1, D.px(1))
        bb:paintBorder(x, y, self.w, self.h, line, D.BLACK)
        local inner = self.w - 2 * line
        local fill = math.floor(inner * math.max(0, math.min(1, value)) + 0.5)
        if fill > 0 then bb:paintRect(x + line, y + line, fill, self.h - 2 * line, D.BLACK) end
    end
    return b
end

--[[--
Dots for the last days: filled for a day with reading, hollow without; the
last one (today) is ringed.
@param days list of booleans, oldest first
]]
function D.dots(days, size, gap)
    size = size or D.px(10)
    gap = gap or D.px(5)
    local b = new{ w = #days * size + (#days - 1) * gap, h = size }
    function b:draw(bb, x, y)
        local line = math.max(1, D.px(1))
        for i, on in ipairs(days) do
            local cx = x + (i - 1) * (size + gap)
            local r = math.floor(size / 2)
            if on then
                bb:paintRoundedRect(cx, y, size, size, D.BLACK, r)
            else
                bb:paintBorder(cx, y, size, size, line, i == #days and D.BLACK or D.LIGHT, r)
            end
        end
    end
    return b
end

--- A block with padding around another (and optionally a frame).
function D.pad(child, left, top, right, bottom, frame)
    top = top or left
    right = right or left
    bottom = bottom or top
    local b = new{ w = child.w + left + right, h = child.h + top + bottom, children = { child }, action = nil }
    function b:draw(bb, x, y)
        if frame then
            bb:paintBorder(x, y, self.w, self.h, math.max(1, D.px(1)), frame.color or D.LIGHT, frame.radius or 0)
        end
        child:paint(bb, x + left, y + top)
    end
    return b
end

return D
