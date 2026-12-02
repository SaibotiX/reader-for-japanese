--[[--
What Yomu draws on the page itself: the mark under the current sentence, and
furigana over its words.

The mark follows the letters, not the line boxes: one unbroken line under each
line of the sentence at the same distance from the text, whether or not the
book prints furigana above it.

@module yomu.ui.overlay
]]

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local RenderText = require("ui/rendertext")
local Screen = require("device").screen
local Page = require("yomu/page")
local Text = require("yomu/text")

local Overlay = {}

Overlay.STYLES = { "underline", "marker", "corners", "none" }

local function px(n) return Screen:scaleBySize(n) end

--[[--
Mark the lines of a sentence.
@param lines from Page.sentenceLines
@param style "underline" | "marker" (a gray band behind the text) | "corners" (marks at its start and end) | "none"
]]
function Overlay.paintSentence(bb, lines, vertical, style)
    if style == "none" or not lines then return end
    local thick = math.max(2, px(2))
    local gap = math.max(2, px(2))
    if style == "marker" then
        for _, l in ipairs(lines) do
            if vertical then
                bb:darkenRect(l.text0 - gap, l.y, l.text1 - l.text0 + 2 * gap, l.h, 0.14)
            else
                bb:darkenRect(l.x, l.text0 - gap, l.w, l.text1 - l.text0 + 2 * gap, 0.14)
            end
        end
    elseif style == "corners" then
        local first, last = lines[1], lines[#lines]
        if not first then return end
        local arm = math.max(px(8), math.floor(first.em * 0.35))
        if vertical then
            -- ⌐ above the first character, ⌙ below the last
            bb:paintRect(first.text0 - gap, first.y - gap - thick, first.text1 - first.text0 + 2 * gap, thick, Blitbuffer.COLOR_BLACK)
            bb:paintRect(first.text1 + gap - thick, first.y - gap, thick, arm, Blitbuffer.COLOR_BLACK)
            bb:paintRect(last.text0 - gap, last.y + last.h + gap, last.text1 - last.text0 + 2 * gap, thick, Blitbuffer.COLOR_BLACK)
            bb:paintRect(last.text0 - gap, last.y + last.h + gap - arm, thick, arm, Blitbuffer.COLOR_BLACK)
        else
            -- ┌ before the first character, ┘ after the last
            bb:paintRect(first.x - gap - thick, first.text0 - gap, thick, first.text1 - first.text0 + 2 * gap, Blitbuffer.COLOR_BLACK)
            bb:paintRect(first.x - gap, first.text0 - gap, arm, thick, Blitbuffer.COLOR_BLACK)
            bb:paintRect(last.x + last.w + gap, last.text0 - gap, thick, last.text1 - last.text0 + 2 * gap, Blitbuffer.COLOR_BLACK)
            bb:paintRect(last.x + last.w + gap - arm, last.text1 + gap - thick, arm, thick, Blitbuffer.COLOR_BLACK)
        end
    else
        for _, l in ipairs(lines) do
            if vertical then
                -- a line along the right side of the column
                bb:paintRect(l.text1 + gap, l.y, thick, l.h, Blitbuffer.COLOR_BLACK)
            else
                bb:paintRect(l.x, l.text1 + gap, l.w, thick, Blitbuffer.COLOR_BLACK)
            end
        end
    end
end

--- The part of the screen a sentence and its marks and furigana take: a Geom, or nil.
function Overlay.region(lines, vertical)
    local x0, y0, x1, y1
    for _, l in ipairs(lines or {}) do
        local m = math.floor(l.em * 0.75) + px(4)
        local ax, ay, bx, by = l.x - px(8), l.y - px(4), l.x + l.w + px(8), l.y + l.h + px(4)
        -- furigana may reach half a letter beyond a word, and stand outside a line without room for them
        if vertical then
            ay, by = ay - l.em, by + l.em
            bx = math.max(bx, l.text1 + m)
        else
            ax, bx = ax - l.em, bx + l.em
            ay = math.min(ay, l.text0 - m)
            by = math.max(by, l.text1 + px(10))
        end
        x0 = x0 and math.min(x0, ax) or ax
        y0 = y0 and math.min(y0, ay) or ay
        x1 = x1 and math.max(x1, bx) or bx
        y1 = y1 and math.max(y1, by) or by
    end
    if not x0 then return nil end
    x0, y0 = math.max(0, x0), math.max(0, y0)
    x1, y1 = math.min(Screen:getWidth(), x1), math.min(Screen:getHeight(), y1)
    return Geom:new{ x = x0, y = y0, w = x1 - x0, h = y1 - y0 }
end

----------------------------------------------------------------------------
-- Furigana over the sentence on the page
----------------------------------------------------------------------------

-- A face whose letters are about `size` pixels high.
local function faceForPixels(size)
    local orig = math.max(4, math.floor(size * 100 / Screen:scaleBySize(100) + 0.5))
    return Font:getFace("cfont", orig)
end

local function textWidth(face, text)
    return RenderText:sizeUtf8Text(0, Screen:getWidth() * 2, face, text, true, false).x
end

--[[--
Where to draw the readings of a sentence.
@param pieces furigana of the sentence's full text (Structure.furigana)
@return { vertical, items = { { rt, lines } }, erase = { box }, needed }
        `needed` is false when the book prints every one of these readings itself
]]
function Overlay.furiganaLayout(doc, page, s, pieces)
    local out = { items = {}, erase = {}, needed = false }
    local visible = s.last - s.first + 1
    for _, p in ipairs(pieces or {}) do
        if p.rt then
            -- the piece in characters of the page
            local a = p.first - s.offset
            local b = p.last - s.offset
            if a >= 1 and b <= visible then
                local lines, vertical = Page.lines(doc, page, s.first + a - 1, s.first + b - 1)
                out.vertical = vertical
                if #lines > 0 then
                    out.items[#out.items + 1] = { rt = p.rt, lines = lines, n = b - a + 1 }
                    if p.source ~= "book" then out.needed = true end
                end
            end
        end
    end
    if out.needed then
        -- the book's own readings make way, so that all words look alike
        out.erase = Page.rubyBoxes(doc, page, s.first, s.last)
        -- ... and ours are as large as the book's
        out.size = Page.rubySize(doc, page)
    else
        out.items = {}
    end
    return out
end

-- Split a reading between the lines a word is broken over, by their length.
local function distribute(rt, lines, vertical)
    if #lines == 1 then return { rt } end
    local rc = Text.chars(rt)
    local total = 0
    for _, l in ipairs(lines) do total = total + (vertical and l.h or l.w) end
    local parts, used = {}, 0
    for i, l in ipairs(lines) do
        local take
        if i == #lines then
            take = #rc - used
        else
            take = math.floor(#rc * (vertical and l.h or l.w) / total + 0.5)
            take = math.max(0, math.min(take, #rc - used))
        end
        parts[i] = table.concat(rc, "", used + 1, used + take)
        used = used + take
    end
    return parts
end

function Overlay.paintFurigana(bb, layout)
    if not layout or #layout.items == 0 then return end
    for _, b in ipairs(layout.erase) do
        bb:paintRect(b.x, b.y, b.w, b.h, Blitbuffer.COLOR_WHITE)
    end
    for _, it in ipairs(layout.items) do
        local parts = distribute(it.rt, it.lines, layout.vertical)
        for i, l in ipairs(it.lines) do
            local rt = parts[i]
            if rt and rt ~= "" then
                local size = math.max(6, layout.size or math.floor(l.em * 0.5 + 0.5))
                if layout.vertical then
                    local rc = Text.chars(rt)
                    local limit = l.h + l.em
                    if #rc * size > limit then size = math.max(6, math.floor(limit / #rc)) end
                    local face = faceForPixels(size)
                    -- in the room the column has for furigana, or right beside the letters
                    local band = (l.ruby1 or 0) - (l.ruby0 or 0)
                    local x = band >= size and (l.ruby0 + math.floor((band - size) / 2)) or (l.text1 + 1)
                    local y = l.y + math.floor((l.h - size * #rc) / 2)
                    bb:paintRect(x, y, size + 1, size * #rc, Blitbuffer.COLOR_WHITE)
                    for k, c in ipairs(rc) do
                        local cw = textWidth(face, c)
                        RenderText:renderUtf8Text(bb, x + math.floor((size - cw) / 2),
                            y + (k - 1) * size + math.floor(size * 0.88), face, c, true, false, Blitbuffer.COLOR_BLACK)
                    end
                else
                    local face = faceForPixels(size)
                    local w = textWidth(face, rt)
                    -- a long reading over a short word may reach half a letter beyond it on each side
                    local limit = l.w + l.em
                    if w > limit then
                        size = math.max(6, math.floor(size * limit / w))
                        face = faceForPixels(size)
                        w = textWidth(face, rt)
                    end
                    -- where the book prints its furigana on this line; on a line
                    -- without room for them, right above the letters
                    local band = (l.ruby1 or 0) - (l.ruby0 or 0)
                    local top
                    if band >= size then
                        top = l.ruby0 + math.floor((band - size) / 2)
                    else
                        -- no room on this line: close above the letters, in the space between the lines
                        local room = l.h - l.em
                        local gap = math.max(1, math.min(math.floor((room - size) / 2), math.floor(l.em * 0.1 + 0.5)))
                        top = l.text0 - gap - size
                    end
                    local x = l.x + math.floor((l.w - w) / 2)
                    bb:paintRect(x - 1, top, w + 2, size + 1, Blitbuffer.COLOR_WHITE)
                    RenderText:renderUtf8Text(bb, x, top + math.floor(size * 0.86 + 0.5), face, rt, true, false,
                        Blitbuffer.COLOR_BLACK)
                end
            end
        end
    end
end

return Overlay
