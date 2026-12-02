--[[
Breakdown: the sentence phrase by phrase, in the order it is written.

Each phrase stands over its meaning and its job in the sentence:

    太郎は        先生の            言葉を        …   答えていた。
    Taro          the teacher       words             was answering
    topic         of                object

Read it left to right, as the Japanese goes: this is how the sentence is put
together, not a translation. Below it: the translation (when online), how the
conjugated words are built, and the grammar patterns.
]]
local _ = require("gettext")

return {
    id = "breakdown",
    title = _("Breakdown"),
    order = 20,
    enabled = true,
    wants_translation = true,
    help = _("The sentence phrase by phrase in the order it is written, each phrase over its meaning and its job (topic, object, because…). Below: the translation, how each conjugated word is built, and the grammar patterns. Tap a phrase for its words, a grammar line for the explanation."),
    rows = function(ctx)
        local D, R = ctx.D, ctx.rows
        local rows = {}
        local tiles = {}
        local small = ctx.size - 5
        local max_w = math.floor(ctx.width * 0.6)
        for _i, ph in ipairs(ctx.phrases) do
            local jp = D.text{ text = (ph.open or "") .. ph.text .. (ph.close or ""), size = ctx.size, bold = true,
                max_width = ctx.width }
            local lines = { jp }
            local gloss = ph.gloss or (not ctx.has_meanings and ph.reading) or nil
            if gloss then
                lines[#lines + 1] = D.text{ text = gloss, size = small, max_width = math.max(max_w, jp.w), lang = "en" }
            end
            if ph.role then
                lines[#lines + 1] = D.text{ text = ph.role, size = small - 1, color = D.GRAY,
                    max_width = math.max(max_w, jp.w), lang = "en" }
            end
            lines.gap = D.px(1)
            local tile = D.stack(lines)
            tile.action = { kind = "phrase", phrase = ph }
            tiles[#tiles + 1] = tile
        end
        tiles.width, tiles.hgap, tiles.vgap = ctx.width, D.px(16), D.px(10)
        rows[#rows + 1] = D.flow(tiles)
        local tr = R.translation(ctx, { offer = true, size = ctx.size - 1 })
        if tr then
            tr.rule_above = true
            rows[#rows + 1] = tr
        end
        local first = true
        for _i, w in ipairs(ctx.analysis.words) do
            if w.steps and #w.steps > 0 and w.kind == "word" then
                local row = R.conjugation(ctx, w)
                row.rule_above = first
                first = false
                rows[#rows + 1] = row
            end
        end
        first = true
        for _i, g in ipairs(R.notablePoints(ctx, true)) do
            local row = R.point(ctx, g)
            row.rule_above = first
            first = false
            rows[#rows + 1] = row
        end
        return rows
    end,
}
