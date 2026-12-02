--[[
Kanji: every kanji of the sentence with its meaning (from a kanji dictionary
such as KANJIDIC2) and the word it is part of here.
]]
local _ = require("gettext")

return {
    id = "kanji",
    title = _("Kanji"),
    order = 50,
    enabled = false,
    help = _("Every kanji of the sentence with its meaning (needs a kanji dictionary such as KANJIDIC2) and the word it is part of here. Tap one for its dictionary entry."),
    rows = function(ctx)
        local D, R = ctx.D, ctx.rows
        local rows, seen = {}, {}
        for _i, w in ipairs(ctx.analysis.words) do
            for c in w.surface:gmatch(ctx.Text.CHAR) do
                if ctx.Text.isKanji(c) and not seen[c] then
                    seen[c] = true
                    local meaning = ctx.kanjiMeaning(c)
                    local word = w.dict_form or w.surface
                    if w.reading and w.reading ~= word then word = word .. "【" .. w.reading .. "】" end
                    local b = D.text{ text = D.bold(c) .. "  " .. (meaning or "–") .. "   · " .. word, size = ctx.size - 1,
                        rich = true, width = ctx.width }
                    b.action = { kind = "kanji", char = c }
                    rows[#rows + 1] = b
                end
            end
        end
        if #rows == 0 then rows[1] = R.note(ctx, _("No kanji in this sentence.")) end
        return rows
    end,
}
