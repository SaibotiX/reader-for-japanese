--[[
Words: every word of the sentence, in order, with more of its meanings, its
JLPT level and where it stands for you (new, met a few times, known).
]]
local _ = require("gettext")

return {
    id = "words",
    title = _("Words"),
    order = 30,
    enabled = true,
    help = _("Every word of the sentence in order, with more of its meanings, its JLPT level and where it stands for you: new, met a few times (3×), or known (✓). The particles come with what they do. Tap a word for its dictionary entry; long-press it to mark it as known or not known."),
    rows = function(ctx)
        local D, R = ctx.D, ctx.rows
        local rows, seen = {}, {}
        for _i, w in ipairs(ctx.analysis.words) do
            local key = w.key or w.surface
            if w.kind ~= "punct" and not seen[key] and not w.stutter then
                seen[key] = true
                if w.content then
                    rows[#rows + 1] = R.word(ctx, w, { long = true, level = true, mark_known = true })
                elseif ctx.settings.words_particles and w.gloss then
                    local b = D.text{ text = D.bold(w.surface) .. "  " .. w.gloss, size = ctx.size - 3, rich = true,
                        width = ctx.width, color = D.GRAY }
                    if w.entry then b.action = { kind = "word", word = w } end
                    rows[#rows + 1] = b
                end
            end
        end
        return rows
    end,
}
