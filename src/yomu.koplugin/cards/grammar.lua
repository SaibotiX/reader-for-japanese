--[[
Grammar: the grammar of the sentence spelled out.

  ◆ the patterns from your grammar and expression dictionaries, with their explanation
  how every conjugated word is built, and what each step means
  what every particle does here
]]
local _ = require("gettext")

return {
    id = "grammar",
    title = _("Grammar"),
    order = 40,
    enabled = false,
    help = _("The grammar of the sentence spelled out: the patterns from your grammar dictionaries with their explanation, every conjugated word step by step, and what each particle does here."),
    rows = function(ctx)
        local D, R = ctx.D, ctx.rows
        local rows = {}
        for _i, g in ipairs(ctx.points) do
            if not g.basic then
                local item = g.items[1]
                local text = "◆ " .. D.bold(g.text) .. "  " .. g.title
                if item and item.meaning and item.meaning ~= g.title then text = text .. "\n" .. item.meaning end
                local b = D.text{ text = text, size = ctx.size - 2, rich = true, width = ctx.width }
                b.action = { kind = "grammar", point = g }
                rows[#rows + 1] = b
            end
        end
        local first = true
        for _i, w in ipairs(ctx.analysis.words) do
            if w.steps and #w.steps > 0 and w.kind == "word" then
                local row = R.conjugation(ctx, w, { size = ctx.size - 2 })
                row.rule_above = first and #rows > 0
                first = false
                rows[#rows + 1] = row
                for _i, s in ipairs(w.steps) do
                    local note = D.text{ text = "    " .. D.bold(s.label) .. "  " .. ctx.stepNote(s), size = ctx.size - 5,
                        rich = true, width = ctx.width, color = D.GRAY }
                    note.action = { kind = "steps", word = w }
                    rows[#rows + 1] = note
                end
            end
        end
        first = true
        local seen = {}
        for _i, ph in ipairs(ctx.phrases) do
            for _i, p in ipairs(ph.tail) do
                if p.kind == "particle" and p.gloss and not seen[p.surface .. p.gloss] then
                    seen[p.surface .. p.gloss] = true
                    local b = D.text{ text = D.bold(p.surface) .. "  " .. p.gloss, size = ctx.size - 4, rich = true,
                        width = ctx.width }
                    b.rule_above = first and #rows > 0
                    first = false
                    rows[#rows + 1] = b
                end
            end
        end
        if #rows == 0 then rows[1] = R.note(ctx, _("No grammar to point out in this sentence.")) end
        return rows
    end,
}
