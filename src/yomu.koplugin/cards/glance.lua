--[[
Glance: what you need to read on, and nothing else.

  ≫ the translation (when online)
  the words you do not know yet, with reading and meaning
  the words you know, in one small line
  ◆ grammar patterns you have not met often

As you read, words move from the list to the small line by themselves: a word
you keep reading without asking for help is taken as known.
]]
local _ = require("gettext")
local T = require("ffi/util").template

return {
    id = "glance",
    title = _("Glance"),
    order = 10,
    enabled = true,
    wants_translation = true,
    help = _("What you need to read on: the translation (when online), the words you do not know yet with reading and meaning, and grammar patterns that are new to you. Words you keep reading without help move out of the list by themselves. Tap a word for its dictionary entry; long-press it to say \"I know this one\"."),
    rows = function(ctx)
        local D, R = ctx.D, ctx.rows
        local rows = {}
        local tr = R.translation(ctx, { offer = ctx.settings.translation ~= "off" and not ctx.has_meanings })
        if tr then rows[#rows + 1] = tr end
        local words = R.contentWords(ctx)
        local known, shown = {}, 0
        for _i, w in ipairs(words) do
            if ctx.knowledge:isKnown(w) then
                known[#known + 1] = w
            else
                local row = R.word(ctx, w)
                if shown == 0 and #rows > 0 then row.rule_above = true end
                rows[#rows + 1] = row
                shown = shown + 1
                ctx.shown[w.key] = true
            end
        end
        if not ctx.has_meanings then
            rows[#rows + 1] = R.note(ctx, _("No word dictionary found: readings only. Menu → Yomu → Dictionaries shows where to put JMdict."))
        elseif shown == 0 and #words > 0 then
            rows[#rows + 1] = R.note(ctx, _("✓ You know every word in this sentence."))
        end
        if #known > 0 and ctx.settings.show_known then
            -- the known words, small: tap one if it is not so known after all
            local items = { D.text{ text = _("known:"), size = ctx.size - 5, color = D.GRAY, lang = "en" } }
            for _i, w in ipairs(known) do
                local b = D.text{ text = w.dict_form or w.surface, size = ctx.size - 4, color = D.GRAY }
                b.action = { kind = "word", word = w }
                items[#items + 1] = b
            end
            items.width, items.hgap, items.vgap = ctx.width, D.px(12), D.px(3)
            local flow = D.flow(items)
            flow.rule_above = #rows > 0
            rows[#rows + 1] = flow
        end
        local points = R.notablePoints(ctx)
        for i, g in ipairs(points) do
            if i > 3 then break end
            local row = R.point(ctx, g)
            row.rule_above = i == 1 and #rows > 0
            rows[#rows + 1] = row
            ctx.shown[g.id] = true
        end
        local status
        if #words > 0 and ctx.has_meanings then
            status = T(_("%1 of %2 words known"), #known, #words)
        end
        return rows, status
    end,
}
