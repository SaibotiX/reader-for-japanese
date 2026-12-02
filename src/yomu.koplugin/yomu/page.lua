--[[--
The page as the reader sees it: its sentences, where they are on the screen,
and the furigana the book prints over them.

The text of the page is read from the document character by character (each
with its xpointer, so that any stretch can be located on the screen later).
The book's own furigana (<rt>) are kept apart from the text and remembered
with the characters they stand over. A sentence cut by the page break is
completed from the neighbouring page, so that it can be explained as a whole.

    local page = Page.build(document)
    for _, s in ipairs(page.sentences) do print(s.full_text) end
    local lines = Page.sentenceLines(document, page, page.sentences[1])   -- where it is on the screen

@module yomu.page
]]

local Text = require("yomu/text")

local Page = {}

local MAX_CHARS = 6000      -- safety limit per page
local MAX_EXTEND = 300      -- characters to look beyond the page for a cut sentence
local MAX_SENTENCE = 400    -- a run without sentence punctuation is cut at a comma

-- Inline elements: they do not start a new paragraph.
local INLINE = {}
for _, tag in ipairs({ "ruby", "rb", "rt", "rp", "rtc", "rbc", "span", "a", "em", "strong", "b", "i", "u", "s", "small",
        "big", "sub", "sup", "font", "code", "mark", "q", "cite", "abbr", "tt", "var", "kbd", "samp", "dfn", "bdi",
        "bdo", "del", "ins", "strike", "nobr", "wbr", "img", "br", "tcy", "ruby-text" }) do
    INLINE[tag] = true
end

-- What an xpointer tells about a character, cached per text node:
-- { block = path of its paragraph, rt = true for furigana text, ruby = path of
--   its <ruby> element (or nil), pair = number of the rb/rt pair inside it }
local function nodeInfo(cache, path)
    local info = cache[path]
    if info then return info end
    info = {}
    local text_index = tonumber(path:match("/text%(%)%[(%d+)%]$")) or 1
    local p = path:gsub("/text%(%)[^/]*$", "")
    info.rt = p:find("/rt[%[/]") ~= nil or p:find("/rt$") ~= nil
    info.skip = p:find("/rp[%[/]") ~= nil or p:find("/rp$") ~= nil
    local ruby = p:match("^(.*/ruby%[%d+%])") or p:match("^(.*/ruby)[/$]") or (p:match("/ruby$") and p)
    if ruby then
        info.ruby = ruby
        -- <rb>/<rt> pairs go by their number; text directly inside <ruby> by
        -- the number of its text node (text 1 belongs to rt 1, text 2 to rt 2)
        local rest = p:sub(#ruby + 1)
        info.pair = tonumber(rest:match("^/r[bt]%[(%d+)%]")) or (rest:match("^/r[bt]") and 1) or text_index
    end
    local block = p
    while true do
        local parent, last = block:match("^(.*)/([%a][%w%-]*)[^/]*$")
        if parent and INLINE[last:lower()] then block = parent else break end
    end
    info.block = block
    cache[path] = info
    return info
end

-- The characters of a text node (cached): the offset of an xpointer indexes them.
local function nodeChars(doc, cache, path, xp)
    local chars = cache[path]
    if not chars then
        chars = Text.chars(doc:getTextFromXPointer(xp) or "")
        cache[path] = chars
    end
    return chars
end

--[[
Walk the visible characters forward from xpointer `xp`.
fn(xp, next_xp, char, info) is called for each; it returns true to stop.
`state` carries the caches between walks.
]]
local function walk(doc, state, xp, limit, fn)
    local count = 0
    while xp and count < limit do
        local nx = doc:getNextVisibleChar(xp)
        if not nx or nx == xp then return end
        local path, off = xp:match("^(.*)%.(%d+)$")
        if path then
            local chars = nodeChars(doc, state.text, path, xp)
            local c = chars[tonumber(off) + 1]
            if c and fn(xp, nx, c, nodeInfo(state.info, path)) then return end
        end
        xp = nx
        count = count + 1
    end
end

local function walkBack(doc, state, xp, limit, fn)
    local count = 0
    while xp and count < limit do
        local px = doc:getPrevVisibleChar(xp)
        if not px or px == xp then return end
        local path, off = px:match("^(.*)%.(%d+)$")
        if path then
            local chars = nodeChars(doc, state.text, path, px)
            local c = chars[tonumber(off) + 1]
            if c and fn(px, xp, c, nodeInfo(state.info, path)) then return end
        end
        xp = px
        count = count + 1
    end
end

--[[
Collect text from `xp` on: characters (without furigana text) and the book's
furigana. `stop(xp, char, info, n)` ends the collection before a character.
Returns chars = { { xp, nx, c, block, new_block } }, ruby = { { first, last, rt } }.
]]
local function collect(doc, state, xp, limit, stop)
    local chars, ruby = {}, {}
    local open = {}      -- "ruby path#pair" -> group being filled
    local prev_block
    walk(doc, state, xp, limit, function(a, b, c, info)
        if stop and stop(a, c, info, #chars) then return true end
        if info.skip then return false end
        if info.rt then
            if info.ruby then
                local key = info.ruby .. "#" .. info.pair
                local g = open[key]
                if not g then
                    -- (a group without characters on this page is dropped later)
                    g = { rt = {}, key = key }
                    open[key] = g
                    ruby[#ruby + 1] = g
                end
                g.rt[#g.rt + 1] = c
                g.rt_xp = g.rt_xp or a
                g.rt_nx = b
            end
            return false
        end
        if c == "\n" or c == "\r" or c == "\t" then return false end
        chars[#chars + 1] = { xp = a, nx = b, c = c, block = info.block,
            new_block = prev_block ~= nil and info.block ~= prev_block }
        prev_block = info.block
        if info.ruby then
            local key = info.ruby .. "#" .. info.pair
            local g = open[key]
            if not g then
                g = { rt = {}, key = key }
                open[key] = g
                ruby[#ruby + 1] = g
            end
            g.first = g.first or #chars
            g.last = #chars
        end
        return false
    end)
    local out = {}
    for _, g in ipairs(ruby) do
        if g.first and #g.rt > 0 then
            out[#out + 1] = { first = g.first, last = g.last, rt = table.concat(g.rt), rt_xp = g.rt_xp, rt_nx = g.rt_nx }
        end
    end
    return chars, out
end

-- Split characters into sentences: { { first, last } }.
local function split(chars)
    local out = {}
    local n = #chars
    local start = 1
    local function close(last)
        local i, j = start, last
        while i <= j and Text.charType(chars[i].c) == "space" do i = i + 1 end
        while j >= i and Text.charType(chars[j].c) == "space" do j = j - 1 end
        if i <= j then out[#out + 1] = { first = i, last = j } end
        start = last + 1
    end
    local TERM, CLOSE, ELL, COMMA, CONT = Text.TERMINATORS, Text.CLOSERS, Text.ELLIPSIS, Text.COMMAS,
        Text.QUOTE_CONTINUATION
    local k = 1
    while k <= n do
        local ch = chars[k]
        if ch.new_block and k > start then close(k - 1) end
        if TERM[ch.c] then
            local j = k
            while j < n and not chars[j + 1].new_block
                    and (TERM[chars[j + 1].c] or CLOSE[chars[j + 1].c] or ELL[chars[j + 1].c]) do
                j = j + 1
            end
            local nxt = chars[j + 1]
            local embedded = nxt and not nxt.new_block and CLOSE[chars[j].c] and CONT[nxt.c]
            if not embedded then close(j) end
            k = j + 1
        else
            if k - start + 1 >= MAX_SENTENCE and COMMA[ch.c] then close(k) end
            k = k + 1
        end
    end
    if start <= n then close(n) end
    return out
end

local function textOf(chars, i, j)
    local buf = {}
    for k = i, j do buf[#buf + 1] = chars[k].c end
    return table.concat(buf)
end

--[[--
The sentences on the current page of a reflowable KOReader document.

Returns {
  chars     = { { xp, nx, c } … }   the characters on the page (no furigana text)
  ruby      = { { first, last, rt } … }   the book's furigana over chars[first..last]
  sentences = { {
      first, last      its characters on this page (indices into chars)
      pos0, pos1       xpointers of that stretch
      text             the part on this page
      full_text        the whole sentence (with what is on the neighbouring page)
      offset           characters of full_text before `text` (0 unless cut_before)
      ruby             the book's furigana in full_text: { { start, len, rt } … }
      cut_before, cut_after
  } … }
}
or nil when the page has no text.
]]
function Page.build(doc, opts)
    opts = opts or {}
    local state = { text = {}, info = {} }
    local pos0, next_page
    if opts.pos0 then
        pos0, next_page = opts.pos0, opts.pos1
    else
        pos0 = doc:getXPointer()
        local page = doc:getCurrentPage()
        local visible = doc.getVisiblePageCount and doc:getVisiblePageCount() or 1
        if page and page + visible <= doc:getPageCount() then
            next_page = doc:getPageXPointer(page + visible)
        end
    end
    if not pos0 then return nil end
    -- the page ends where the next one begins
    local next_path, next_off
    if next_page then
        next_path, next_off = next_page:match("^(.*)%.(%d+)$")
        next_off = tonumber(next_off)
    end
    local checked = {}
    local function pastPage(xp)
        if not next_page then return false end
        local path, off = xp:match("^(.*)%.(%d+)$")
        if path == next_path then return tonumber(off) >= next_off end
        local c = checked[path]
        if c == nil then
            c = doc:compareXPointers(xp, next_page) ~= 1 -- not before the next page
            checked[path] = c
        end
        return c
    end
    local chars, ruby = collect(doc, state, pos0, MAX_CHARS, function(xp) return pastPage(xp) end)
    if #chars == 0 then return { chars = {}, ruby = {}, sentences = {} } end

    local n = #chars
    local sentences = {}
    for _, r in ipairs(split(chars)) do
        sentences[#sentences + 1] = {
            first = r.first, last = r.last,
            pos0 = chars[r.first].xp, pos1 = chars[r.last].nx,
            text = textOf(chars, r.first, r.last),
            offset = 0,
        }
    end
    -- furigana per sentence, positions counted in the sentence
    local function rubyOf(list, first, last, shift)
        local out = {}
        for _, g in ipairs(list) do
            if g.first >= first and g.last <= last then
                out[#out + 1] = { start = g.first - first + 1 + shift, len = g.last - g.first + 1, rt = g.rt }
            end
        end
        return out
    end

    -- a first sentence that began on the page before
    local first_s, last_s = sentences[1], sentences[#sentences]
    if first_s and first_s.first == 1 and not opts.no_extend then
        local block = chars[1].block
        local start_xp
        local count = 0
        local passed_end = false
        walkBack(doc, state, pos0, MAX_EXTEND, function(a, _b, c, info)
            if info.block ~= block then return true end
            if info.rt or info.skip then return false end
            if Text.TERMINATORS[c] then
                passed_end = true
                return true
            end
            start_xp = a
            count = count + 1
            return false
        end)
        if start_xp and count > 0 then
            local before, before_ruby = collect(doc, state, start_xp, MAX_EXTEND + 50, function(xp)
                return xp == pos0
            end)
            -- closing brackets and spaces right after the previous sentence's end are its own
            local skip = 0
            if passed_end then
                while before[skip + 1] and (Text.CLOSERS[before[skip + 1].c]
                        or Text.charType(before[skip + 1].c) == "space") do
                    skip = skip + 1
                end
            else
                while before[skip + 1] and Text.charType(before[skip + 1].c) == "space" do skip = skip + 1 end
            end
            if #before - skip > 0 then
                first_s.cut_before = true
                first_s.prefix = textOf(before, skip + 1, #before)
                first_s.offset = #before - skip
                first_s.prefix_ruby = rubyOf(before_ruby, skip + 1, #before, 0)
                first_s.start_xp = before[skip + 1].xp
            end
        end
    end
    -- a last sentence that goes on on the next page
    if last_s and last_s.last == n and not Text.TERMINATORS[chars[n].c] and not Text.CLOSERS[chars[n].c]
            and not opts.no_extend then
        local block = chars[n].block
        local terminated = false
        local after, after_ruby = collect(doc, state, chars[n].nx, MAX_EXTEND, function(_xp, c, info)
            if info.rt or info.skip then return false end
            if info.block ~= block then return true end
            if terminated and not (Text.CLOSERS[c] or Text.TERMINATORS[c] or Text.ELLIPSIS[c]) then return true end
            if Text.TERMINATORS[c] then terminated = true end
            return false
        end)
        if #after > 0 then
            last_s.cut_after = true
            last_s.suffix = textOf(after, 1, #after)
            last_s.suffix_ruby = after_ruby
        end
    end
    for _, s in ipairs(sentences) do
        s.full_text = (s.prefix or "") .. s.text .. (s.suffix or "")
        local list = {}
        for _, g in ipairs(s.prefix_ruby or {}) do list[#list + 1] = g end
        for _, g in ipairs(rubyOf(ruby, s.first, s.last, s.offset)) do list[#list + 1] = g end
        local shift = s.offset + (s.last - s.first + 1)
        for _, g in ipairs(s.suffix_ruby or {}) do
            list[#list + 1] = { start = g.first + shift, len = g.last - g.first + 1, rt = g.rt }
        end
        s.ruby = list
        s.prefix_ruby, s.suffix_ruby = nil, nil
    end
    return { chars = chars, ruby = ruby, sentences = sentences, pos0 = pos0, pos1 = next_page }
end

----------------------------------------------------------------------------
-- On the screen
----------------------------------------------------------------------------

--- The box of one character of the page on the screen (nil if it cannot be located).
function Page.charBox(doc, page, k)
    local c = page.chars[k]
    if not c then return nil end
    if c.box == nil then
        local boxes = doc:getScreenBoxesFromPositions(c.xp, c.nx, true)
        c.box = boxes and boxes[1] or false
    end
    return c.box or nil
end

--- Is the text of the page set vertically (top to bottom, lines right to left)?
function Page.isVertical(doc, page)
    if page.vertical ~= nil then return page.vertical end
    -- Neighbouring characters stand side by side or one under the other. Their
    -- boxes differ in height where the book prints furigana, so what counts
    -- is in which direction the boxes overlap; several pairs vote.
    local side, under = 0, 0
    for k = 1, #page.chars - 1 do
        local a, b = Page.charBox(doc, page, k), Page.charBox(doc, page, k + 1)
        if a and b and a.w > 0 and b.w > 0 and a.h > 0 and b.h > 0 then
            local ox = math.min(a.x + a.w, b.x + b.w) - math.max(a.x, b.x)
            local oy = math.min(a.y + a.h, b.y + b.h) - math.max(a.y, b.y)
            if oy > math.min(a.h, b.h) / 2 and ox <= 1 then
                side = side + 1
            elseif ox > math.min(a.w, b.w) / 2 and oy <= 1 then
                under = under + 1
            end
            if side + under >= 12 then break end
        end
        if k > 60 then break end
    end
    -- a line break looks like "one under the other" too: vertical text needs a clear majority
    page.vertical = under > side * 2 and under >= 3
    return page.vertical
end

-- Are two character boxes on the same line (the same column in vertical text)?
local function onSameLine(a, b, vertical)
    if vertical then
        return math.min(a.x + a.w, b.x + b.w) - math.max(a.x, b.x) > math.min(a.w, b.w) / 2
    end
    return math.min(a.y + a.h, b.y + b.h) - math.max(a.y, b.y) > math.min(a.h, b.h) / 2
end

--[[
The line of the page a character stands on, measured over all its characters
(not only those of one sentence): { first, last, lo, hi, em, text0, text1,
ruby0, ruby1 }.

The engine reports for a character the box of its line, which says little
about where the letters are: books leave different amounts of room above and
below them, and a line that carries furigana may be higher than one that does
not. But a character under furigana has a box of its own, just around the
letters, and all letters of a line stand at the same height. So where a line
has such boxes, their middle is the middle of the letters (`text0`..`text1`),
and what is above them is the room for furigana (`ruby0`..`ruby1`). A line
without has its letters in its middle, and no such room.
]]
local function visualLine(doc, page, k, vertical)
    page.vlines = page.vlines or {}
    local v = page.vlines[k]
    if v ~= nil then return v or nil end
    local box = Page.charBox(doc, page, k)
    if not (box and box.w > 0 and box.h > 0) then
        page.vlines[k] = false
        return nil
    end
    local first, last = k, k
    local edge = box
    for i = k - 1, math.max(1, k - 200), -1 do
        local b = Page.charBox(doc, page, i)
        if b and b.w > 0 and b.h > 0 then
            if not onSameLine(b, edge, vertical) then break end
            first, edge = i, b
        end
    end
    edge = box
    for i = k + 1, math.min(#page.chars, k + 200) do
        local b = Page.charBox(doc, page, i)
        if b and b.w > 0 and b.h > 0 then
            if not onSameLine(b, edge, vertical) then break end
            last, edge = i, b
        end
    end
    -- extent across the line (top and bottom; left and right of a column), size along it
    local lo, hi
    local spans, sizes = {}, {}
    for i = first, last do
        local b = Page.charBox(doc, page, i)
        if b and b.w > 0 and b.h > 0 then
            local a, z, along
            if vertical then a, z, along = b.x, b.x + b.w, b.h else a, z, along = b.y, b.y + b.h, b.w end
            lo = lo and math.min(lo, a) or a
            hi = hi and math.max(hi, z) or z
            spans[#spans + 1] = { a, z }
            sizes[#sizes + 1] = along
        end
    end
    local height = hi - lo
    -- the size of a letter: most characters of Japanese text are as wide as they are high
    table.sort(sizes)
    local em = sizes[math.ceil(#sizes / 2)]
    if em > height then em = height end
    -- a lone narrow character (punctuation) says little about the size
    if #sizes == 1 and em < height * 0.4 then em = math.floor(height * 0.55) end
    local centers = {}
    local inner_lo, inner_hi
    for _, sp in ipairs(spans) do
        if sp[2] - sp[1] < height - 1 then
            centers[#centers + 1] = (sp[1] + sp[2]) / 2
            inner_lo = inner_lo and math.min(inner_lo, sp[1]) or sp[1]
            inner_hi = inner_hi and math.max(inner_hi, sp[2]) or sp[2]
        end
    end
    local center
    v = { first = first, last = last, lo = lo, hi = hi, em = em }
    if #centers > 0 then
        table.sort(centers)
        center = centers[math.ceil(#centers / 2)]
        if vertical then
            v.ruby0, v.ruby1 = inner_hi, hi     -- furigana stand to the right of a column
        else
            v.ruby0, v.ruby1 = lo, inner_lo
        end
    else
        center = (lo + hi) / 2
        if vertical then v.ruby0, v.ruby1 = hi, hi else v.ruby0, v.ruby1 = lo, lo end
    end
    v.text0 = math.floor(center - em / 2 + 0.5)
    v.text1 = v.text0 + em
    for i = first, last do
        if page.vlines[i] == nil then page.vlines[i] = v end
    end
    page.vlines[k] = v
    return v
end

--[[--
Where characters first..last of the page are on the screen, line by line:
{ { x, y, w, h, first, last, em, text0, text1, ruby0, ruby1 }, … } with one box
per line of text (per column in vertical text). The box is as wide as the
characters first..last of that line and as high as the line.

The line's height says little about where the letters are (a line with
furigana is higher). `text0` and `text1` do: the top and bottom of the letters
(left and right in vertical text), `em` their size. An underline belongs just
below text1. `ruby0`..`ruby1` is the room the line has for furigana above the
letters (ruby1 - ruby0 is 0 on a line without).
]]
function Page.lines(doc, page, first, last)
    local vertical = Page.isVertical(doc, page)
    local lines = {}
    local cur
    for k = first, last do
        local b = Page.charBox(doc, page, k)
        if b and b.w > 0 and b.h > 0 then
            local v = visualLine(doc, page, k, vertical)
            local a, z
            if vertical then a, z = b.y, b.y + b.h else a, z = b.x, b.x + b.w end
            if cur and cur.vline == v then
                if a < cur.a then cur.a = a end
                if z > cur.z then cur.z = z end
                cur.last = k
            else
                cur = { vline = v, first = k, last = k, a = a, z = z }
                lines[#lines + 1] = cur
            end
        end
    end
    for _, l in ipairs(lines) do
        local v = l.vline
        if vertical then
            l.x, l.w, l.y, l.h = v.lo, v.hi - v.lo, l.a, l.z - l.a
        else
            l.x, l.w, l.y, l.h = l.a, l.z - l.a, v.lo, v.hi - v.lo
        end
        l.em, l.text0, l.text1, l.ruby0, l.ruby1 = v.em, v.text0, v.text1, v.ruby0, v.ruby1
        l.vline, l.a, l.z = nil, nil, nil
    end
    return lines, vertical
end

--- The lines of a sentence (cached on it).
function Page.sentenceLines(doc, page, s)
    if not s.lines then
        s.lines, s.vertical = Page.lines(doc, page, s.first, s.last)
    end
    return s.lines, s.vertical
end

--- The rectangle around a sentence: { x, y, w, h }, or nil.
function Page.bounds(doc, page, s)
    local x0, y0, x1, y1
    for _, b in ipairs(Page.sentenceLines(doc, page, s)) do
        x0 = x0 and math.min(x0, b.x) or b.x
        y0 = y0 and math.min(y0, b.y) or b.y
        x1 = x1 and math.max(x1, b.x + b.w) or b.x + b.w
        y1 = y1 and math.max(y1, b.y + b.h) or b.y + b.h
    end
    if not x0 then return nil end
    return { x = x0, y = y0, w = x1 - x0, h = y1 - y0 }
end

--- The sentence at a point of the screen, or nil.
function Page.sentenceAt(doc, page, x, y, slack)
    slack = slack or 0
    for i, s in ipairs(page.sentences) do
        for _, b in ipairs(Page.sentenceLines(doc, page, s)) do
            if x >= b.x - slack and x < b.x + b.w + slack and y >= b.y - slack and y < b.y + b.h + slack then
                return i, s
            end
        end
    end
    return nil
end

--- The size of the book's own furigana on this page in pixels (nil when it prints none).
function Page.rubySize(doc, page)
    if page.ruby_size ~= nil then return page.ruby_size or nil end
    local vertical = Page.isVertical(doc, page)
    local sizes = {}
    for _, g in ipairs(page.ruby) do
        if #sizes >= 9 then break end
        if g.rt_xp and g.rt and g.rt ~= "" then
            if g.boxes == nil then
                g.boxes = doc:getScreenBoxesFromPositions(g.rt_xp, g.rt_nx, true) or {}
            end
            local n = Text.len(g.rt)
            if #g.boxes == 1 and n > 0 then
                local b = g.boxes[1]
                local size = (vertical and b.h or b.w) / n
                if size >= 4 then sizes[#sizes + 1] = size end
            end
        end
    end
    if #sizes == 0 then
        page.ruby_size = false
        return nil
    end
    table.sort(sizes)
    page.ruby_size = math.floor(sizes[math.ceil(#sizes / 2)] + 0.5)
    return page.ruby_size
end

--- Screen boxes of the book's own furigana over characters first..last (to paint over them).
function Page.rubyBoxes(doc, page, first, last)
    local out = {}
    for _, g in ipairs(page.ruby) do
        if g.first >= first and g.last <= last and g.rt_xp then
            if g.boxes == nil then
                g.boxes = doc:getScreenBoxesFromPositions(g.rt_xp, g.rt_nx, true) or {}
            end
            for _, b in ipairs(g.boxes) do out[#out + 1] = b end
        end
    end
    return out
end

Page.split = split

return Page
