--[[--
Yomu's menu, and the small dialogs that hang off the cards (a phrase's words,
a grammar explanation, how a word is conjugated, the reader's level).

@module yomu.menu
]]

local ButtonDialog = require("ui/widget/buttondialog")
local DataStorage = require("datastorage")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local Notification = require("ui/widget/notification")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local Cards = require("yomu/cards")
local Lexicon = require("yomu/lexicon")
local Screens = require("yomu/ui/screens")
local Structure = require("yomu/structure")

local Menu = {}

local LEVELS = {
    { 0, _("I am just starting"), _("Every word is explained until you have read it a few times without help.") },
    { 5, _("N5 – the first few hundred words"), _("The N5 words are taken as known.") },
    { 4, _("N4 – everyday basics"), _("The N5 and N4 words are taken as known.") },
    { 3, _("N3 – everyday Japanese"), _("The N5 to N3 words are taken as known.") },
    { 2, _("N2 – most of a newspaper"), _("The N5 to N2 words are taken as known.") },
    { 1, _("N1 – nearly everything"), _("All words of the JLPT lists are taken as known.") },
}

local ROLES = {
    { id = "vocab", text = _("Words (JMdict)") },
    { id = "names", text = _("Names (JMnedict)") },
    { id = "kanji", text = _("Kanji (KANJIDIC2)") },
    { id = "grammar", text = _("Grammar patterns") },
    { id = "expr", text = _("Set expressions") },
    { id = "off", text = _("Not used by Yomu") },
}

local function levelName(level)
    if level == false or level == nil then return _("not set") end
    if level == 0 then return _("starting") end
    return "N" .. level
end

----------------------------------------------------------------------------
-- Dialogs
----------------------------------------------------------------------------

function Menu.showText(title, text)
    UIManager:show(TextViewer:new{ title = title, text = text, lang = "ja", justified = false })
end

--- Ask the reader's level (once, after the first start; and from the menu).
function Menu.askLevel(yomu, touchmenu_instance)
    local dialog
    local buttons = {}
    for _i, l in ipairs(LEVELS) do
        buttons[#buttons + 1] = { {
            text = l[2] .. (yomu.settings.level == l[1] and "  ✓" or ""),
            align = "left",
            callback = function()
                UIManager:close(dialog)
                yomu.settings.level = l[1]
                yomu:saveSettings()
                local k = yomu:getKnowledge()
                if k then k:setLevel(l[1]) end
                yomu:knowledgeChanged()
                Notification:notify(l[3])
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end,
        } }
    end
    dialog = ButtonDialog:new{
        title = _("How much Japanese do you read already?\n\nThis only sets where Yomu starts. It learns the rest from how you read: a word you never ask about is taken as known, and one you ask about comes back until it has stuck."),
        title_align = "left",
        buttons = buttons,
    }
    UIManager:show(dialog)
end

-- Everything about one word, as text.
local function wordDetails(yomu, w, out)
    local head = w.surface
    local form = w.dict_form or w.lemma
    if form and form ~= w.surface then head = head .. " → " .. form end
    if w.reading and w.reading ~= form then head = head .. "【" .. w.reading .. "】" end
    out[#out + 1] = head
    if w.entry and w.kind ~= "particle" then
        for i, sense in ipairs(w.entry.senses) do
            if i > 6 then break end
            if sense.gloss and sense.gloss ~= "" then
                out[#out + 1] = string.format("   %d. %s", i, sense.gloss)
            end
        end
    elseif w.gloss then
        out[#out + 1] = "   " .. w.gloss
    end
    if w.steps and #w.steps > 0 then
        for _i, s in ipairs(w.steps) do
            out[#out + 1] = "   + " .. s.label .. ": " .. yomu:stepNote(s)
        end
    end
    if w.alternatives then
        local alt = {}
        for _i, e in ipairs(w.alternatives) do
            alt[#alt + 1] = (e.heads[1] or e.readings[1] or "?") .. " (" .. (Lexicon.firstGloss(e) or "?") .. ")"
        end
        out[#out + 1] = "   " .. _("written in kana it could also be: ") .. table.concat(alt, ", ")
    end
    if (w.jlpt or 0) > 0 then out[#out + 1] = "   JLPT N" .. w.jlpt end
end

--- A phrase of the Breakdown card: its words, each a tap from the dictionary.
function Menu.showPhrase(yomu, ph)
    local dialog
    local buttons = {}
    for _i, w in ipairs(ph.words) do
        if w.entry and w.kind ~= "particle" then
            buttons[#buttons + 1] = { {
                text = (w.dict_form or w.surface)
                    .. ((w.reading and w.reading ~= (w.dict_form or w.surface)) and ("【" .. w.reading .. "】") or "")
                    .. "  " .. (w.short or w.gloss or ""),
                align = "left",
                callback = function()
                    UIManager:close(dialog)
                    yomu:openWord(w)
                end,
            } }
        end
    end
    local details = {}
    for _i, w in ipairs(ph.words) do
        wordDetails(yomu, w, details)
    end
    buttons[#buttons + 1] = { {
        text = _("Everything about this phrase"),
        callback = function()
            UIManager:close(dialog)
            local out = { ph.text, "" }
            if ph.gloss then out[#out + 1] = ph.gloss .. (ph.role and ("   (" .. ph.role .. ")") or "") end
            out[#out + 1] = ""
            for _i, l in ipairs(details) do out[#out + 1] = l end
            Menu.showText(ph.text, table.concat(out, "\n"))
        end,
    }, {
        text = _("Close"),
        callback = function() UIManager:close(dialog) end,
    } }
    local title = { ph.text .. ((ph.reading and ph.reading ~= ph.text) and ("【" .. ph.reading .. "】") or "") }
    if ph.gloss then
        title[#title + 1] = ph.gloss .. (ph.role and ("   · " .. ph.role) or "")
    end
    local notes = {}
    for _i, p in ipairs(ph.tail) do
        if p.kind == "particle" and p.gloss then notes[#notes + 1] = p.surface .. "  " .. p.gloss end
    end
    if #notes > 0 then
        title[#title + 1] = ""
        for _i, n in ipairs(notes) do title[#title + 1] = n end
    end
    dialog = ButtonDialog:new{
        title = table.concat(title, "\n"),
        title_align = "left",
        buttons = buttons,
    }
    UIManager:show(dialog)
end

--- A grammar point: what the reader's grammar dictionary says about it.
function Menu.showGrammar(yomu, g)
    local out = {}
    for _i, item in ipairs(g.items) do
        out[#out + 1] = item.title or item.word
        if item.meaning then out[#out + 1] = item.meaning end
        for _i, e in ipairs(item.extra or {}) do out[#out + 1] = e end
        out[#out + 1] = "— " .. (item.dict_name or "")
        out[#out + 1] = ""
    end
    local k = yomu:getKnowledge()
    local dialog
    local viewer_text = table.concat(out, "\n")
    local known = k and k:isKnown({ key = g.id })
    dialog = TextViewer:new{
        title = "◆ " .. g.text,
        text = viewer_text,
        lang = "ja",
        justified = false,
        buttons_table = {
            { {
                text = known and _("Show this pattern again") or _("I know this pattern"),
                callback = function()
                    if k then
                        k:setKnown({ key = g.id, form = g.text, gloss = g.title }, not known)
                        yomu:knowledgeChanged()
                    end
                    UIManager:close(dialog)
                end,
            }, {
                text = _("Close"),
                callback = function() UIManager:close(dialog) end,
            } },
        },
    }
    UIManager:show(dialog)
end

--- How a conjugated word is built, step by step.
function Menu.showSteps(yomu, w)
    local out = {}
    local form = w.dict_form or w.lemma or w.surface
    local line = { w.surface, " = ", form }
    for _i, s in ipairs(w.steps or {}) do line[#line + 1] = " + " .. s.label end
    out[#out + 1] = table.concat(line)
    out[#out + 1] = ""
    out[#out + 1] = form .. (w.reading and w.reading ~= form and ("【" .. w.reading .. "】") or "") .. "  " .. (w.gloss or "")
    for _i, s in ipairs(w.steps or {}) do
        out[#out + 1] = ""
        out[#out + 1] = "+ " .. s.label .. (s.gloss and ("  (" .. s.gloss .. ")") or "")
        out[#out + 1] = "   " .. yomu:stepNote(s)
        local items = Structure.lookupPattern(yomu.lexicon, s.label)
        local item = items and items[1]
        if item then
            if item.meaning then out[#out + 1] = "   " .. item.meaning end
            for _i, e in ipairs(item.extra or {}) do out[#out + 1] = "   " .. e end
        end
    end
    Menu.showText(w.surface, table.concat(out, "\n"))
end

----------------------------------------------------------------------------
-- Menu helpers
----------------------------------------------------------------------------

local function changed(yomu)
    yomu.settings_rev = (yomu.settings_rev or 0) + 1
    yomu.sheet_key = nil
    yomu.furigana_layout = nil
    yomu:saveSettings()
    yomu:refresh(true)
end

local function toggle(yomu, key, text, help, after)
    return {
        text = text,
        help_text = help,
        checked_func = function() return yomu.settings[key] == true end,
        callback = function()
            yomu.settings[key] = not yomu.settings[key]
            changed(yomu)
            if after then after() end
        end,
    }
end

local function choice(yomu, key, value, text, help, after)
    return {
        text = text,
        help_text = help,
        radio = true,
        checked_func = function() return yomu.settings[key] == value end,
        callback = function()
            yomu.settings[key] = value
            changed(yomu)
            if after then after() end
        end,
    }
end

local function range(yomu, title, key, values, fmt)
    local items = {}
    for _i, v in ipairs(values) do
        items[#items + 1] = choice(yomu, key, v, T(fmt, v))
    end
    return {
        text_func = function() return T(title, T(fmt, yomu.settings[key])) end,
        sub_item_table = items,
    }
end

local function captureKey(yomu, key, touchmenu_instance)
    local msg = InfoMessage:new{ text = _("Press the button you want to use now.\n\n(Tap here to cancel.)") }
    -- the message would swallow the key press: catch it there
    msg.onKeyPress = function(_self, k)
        if k.key == "Back" then return false end
        yomu.settings[key] = { k.key }
        yomu:saveSettings()
        UIManager:close(msg)
        Notification:notify(T(_("Button set: %1"), k.key))
        if touchmenu_instance then touchmenu_instance:updateItems() end
        return true
    end
    UIManager:show(msg)
end

local function actionText(yomu, id)
    for _i, a in ipairs(yomu.ACTIONS) do
        if a.id == id then return a.text end
    end
    return id
end

local function actionMenu(yomu, key)
    local items = {}
    for _i, a in ipairs(yomu.ACTIONS) do
        items[#items + 1] = choice(yomu, key, a.id, a.text)
    end
    return items
end

----------------------------------------------------------------------------
-- Sub-menus
----------------------------------------------------------------------------

local function buttonsMenu(yomu)
    local function names(list) return table.concat(list, ", ") end
    local function custom() return yomu.settings.layout == "custom" end
    local items = {
        choice(yomu, "layout", "quick", _("Quick: forward = next sentence, back = explain"),
            _("One button to go on, one to ask.\n\n• Forward: the next sentence, at once.\n• Back: explain this sentence. Again: the next card. After the last card it closes.\n• Back twice, quickly: one sentence back.\n\nForward has no double press here, so it acts the moment it is pressed: reading on stays fast. Back waits for the double-press time before the card appears, since a second press may follow.")),
        choice(yomu, "layout", "classic", _("Classic: forward / back = next / previous, double press = explain"),
            _("Each button moves and explains.\n\n• Forward / back: next / previous sentence.\n• Forward twice, quickly: explain this sentence; again: the next card.\n• Back twice, quickly: the card before.\n\nBoth buttons have a double press here, so each press waits for the double-press time before it acts: a second press may follow. Two quick presses forward therefore open the card rather than going on two sentences. For reading on quickly, Quick is the better fit: there forward acts at once.")),
        choice(yomu, "layout", "custom", _("My own"),
            _("Choose what each press and double press does (below).")),
    }
    items[#items].separator = true
    for _i, def in ipairs({
        { "fwd_short", _("Forward, press: %1") }, { "fwd_double", _("Forward, double press: %1") },
        { "back_short", _("Back, press: %1") }, { "back_double", _("Back, double press: %1") },
    }) do
        items[#items + 1] = {
            text_func = function()
                local short, double = yomu:buttonActions(def[1]:match("^(%a+)_"))
                local shown = def[1]:find("short") and short or double
                return T(def[2], actionText(yomu, shown))
            end,
            enabled_func = custom,
            sub_item_table_func = function() return actionMenu(yomu, def[1]) end,
        }
    end
    items[#items].separator = true
    items[#items + 1] = {
        text_func = function() return T(_("Forward button: %1"), names(yomu.settings.keys_fwd)) end,
        keep_menu_open = true,
        callback = function(tmi) captureKey(yomu, "keys_fwd", tmi) end,
        hold_callback = function(tmi)
            yomu.settings.keys_fwd = util.tableDeepCopy(yomu.DEFAULTS.keys_fwd)
            yomu:saveSettings()
            if tmi then tmi:updateItems() end
        end,
        help_text = _("Tap, then press the button to use. Long-press this line to go back to the page-turn buttons. On Android the volume buttons are the page-turn buttons; if they feel the wrong way round, set them here."),
    }
    items[#items + 1] = {
        text_func = function() return T(_("Back button: %1"), names(yomu.settings.keys_back)) end,
        keep_menu_open = true,
        callback = function(tmi) captureKey(yomu, "keys_back", tmi) end,
        hold_callback = function(tmi)
            yomu.settings.keys_back = util.tableDeepCopy(yomu.DEFAULTS.keys_back)
            yomu:saveSettings()
            if tmi then tmi:updateItems() end
        end,
        help_text = _("Tap, then press the button to use. Long-press this line to go back to the page-turn buttons."),
    }
    local speed = range(yomu, _("Double press: within %1"), "double_press", { 0.2, 0.25, 0.3, 0.35, 0.4, 0.5, 0.6 }, _("%1 s"))
    speed.help_text = _("How quickly the second press of a double press must follow the first.\n\nA button that has a double press waits this long before a single press acts, because a second press may follow; nothing is done first and taken back. Shorter: the button answers sooner, and double presses must be quicker. A button without a double press never waits.")
    items[#items + 1] = speed
    return items
end

local function cardsMenu(yomu)
    local items = {
        {
            text = _("Arrange cards"),
            keep_menu_open = true,
            callback = function(tmi)
                local SortWidget = require("ui/widget/sortwidget")
                local state, list = {}, {}
                for _i, def in ipairs(Cards.ordered(yomu.settings)) do
                    state[def.id] = Cards.isEnabled(yomu.settings, def)
                    list[#list + 1] = {
                        text = def.title, id = def.id,
                        checked_func = function() return state[def.id] end,
                        callback = function() state[def.id] = not state[def.id] end,
                    }
                end
                UIManager:show(SortWidget:new{
                    title = _("Arrange cards"),
                    item_table = list,
                    callback = function()
                        local order = {}
                        for _i, item in ipairs(list) do
                            order[#order + 1] = item.id
                            yomu.settings.card_state[item.id] = state[item.id]
                        end
                        yomu.settings.card_order = order
                        changed(yomu)
                        if tmi then tmi:updateItems() end
                    end,
                })
            end,
            help_text = T(_("The cards the help goes through, and in which order.\n\nEach card is a file in the plugin's cards folder. Your own cards can go in:\n%1\n(the format is described in yomu/cards.lua)."),
                DataStorage:getDataDir() .. "/yomu_cards"),
            separator = true,
        },
    }
    for _i, def in ipairs(Cards.ordered(yomu.settings)) do
        items[#items + 1] = {
            text = def.title,
            help_text = def.help,
            checked_func = function() return Cards.isEnabled(yomu.settings, def) end,
            callback = function()
                yomu.settings.card_state[def.id] = not Cards.isEnabled(yomu.settings, def)
                yomu.card_index = nil
                changed(yomu)
            end,
            hold_callback = function() yomu:showCardById(def.id) end,
        }
    end
    items[#items].separator = true
    items[#items + 1] = toggle(yomu, "keep_open", _("Keep the card open when moving on"),
        _("Off: a card is for the sentence you asked about, and closes when you move on. On: it stays and shows the next sentence too."))
    items[#items + 1] = toggle(yomu, "show_known", _("Glance: list the words I know in a small line"))
    items[#items + 1] = toggle(yomu, "words_particles", _("Words: list the particles too"))
    items[#items].separator = true
    items[#items + 1] = range(yomu, _("Text size: %1"), "font_size", { 14, 15, 16, 17, 18, 19, 20, 22, 24, 26 }, "%1")
    items[#items + 1] = range(yomu, _("Height: at most %1"), "sheet_height", { 30, 38, 46, 55, 65, 75 }, _("%1 % of the screen"))
    items[#items + 1] = {
        text = _("Place"),
        sub_item_table = {
            choice(yomu, "sheet_position", "auto", _("Away from the sentence (bottom, or top when the sentence is low)")),
            choice(yomu, "sheet_position", "bottom", _("Always at the bottom")),
            choice(yomu, "sheet_position", "top", _("Always at the top")),
        },
        separator = true,
    }
    items[#items + 1] = {
        text = _("Read the card files again"),
        keep_menu_open = true,
        callback = function()
            Cards.load()
            changed(yomu)
            Notification:notify(T(_("%1 cards"), #Cards.list))
        end,
        help_text = _("After adding or editing a card file."),
    }
    return items
end

local function pageMenu(yomu)
    return {
        {
            text = _("Mark the sentence with"),
            sub_item_table = {
                choice(yomu, "highlight", "underline", _("A line under it")),
                choice(yomu, "highlight", "marker", _("A gray band behind it")),
                choice(yomu, "highlight", "corners", _("Marks at its start and end")),
                choice(yomu, "highlight", "none", _("Nothing")),
            },
        },
        {
            text = _("Furigana over the sentence"),
            sub_item_table = {
                choice(yomu, "furigana", "help", _("While a card is open"),
                    _("When you ask for help, the readings appear over the sentence on the page as well.")),
                choice(yomu, "furigana", "unknown", _("Always, over words I do not know yet"),
                    _("The readings of words that are new to you are there as soon as you reach the sentence. They disappear word by word as you get to know them.")),
                choice(yomu, "furigana", "always", _("Always, over every word")),
                choice(yomu, "furigana", "off", _("Never")),
            },
            help_text = _("Where the book prints furigana itself, those are the readings Yomu uses: the book knows best. Where it prints none, Yomu's own appear. In a sentence that has both, all are redrawn so that they look alike."),
        },
        toggle(yomu, "furigana_exact", _("Readings exactly as japaneseFuriganaGenerator gives them"),
            _("Yomu's readings come from the same tokenizer and dictionary as japaneseFuriganaGenerator. Off (the default): where the word dictionary knows better — 大急ぎ is おおいそぎ, 二人 is ふたり — its reading is used. On: nothing is corrected.")),
    }
end

local function translationMenu(yomu)
    return {
        choice(yomu, "translation", "on", _("Translate the sentence in the cards"),
            _("The Glance and Breakdown cards show a machine translation when the device is online. Translations are kept, so a sentence read before is there offline too.")),
        choice(yomu, "translation", "off", _("No translation")),
        toggle(yomu, "prefetch", _("Fetch the next sentences ahead while online"),
            _("So that the translation is there the moment you ask. Only while you are using the cards: when you read on without help, nothing is sent to the translation service.")),
        {
            text = _("Service and language…"),
            keep_menu_open = true,
            callback = function()
                local Translator = require("ui/translator")
                local lang = Translator:getTargetLanguage()
                UIManager:show(InfoMessage:new{ text = T(_("Yomu uses KOReader's translation service.\n\nLanguage and service are set under Search → Settings → Translation settings.\nTranslating into: %1"),
                    Translator:getLanguageName(lang, lang)) })
            end,
        },
    }
end

local function progressMenu(yomu)
    local goals = {}
    for _i, g in ipairs({ 0, 50, 100, 200, 300, 500, 800 }) do
        goals[#goals + 1] = choice(yomu, "daily_goal", g, g == 0 and _("No goal") or T(_("%1 sentences a day"), g))
    end
    return {
        toggle(yomu, "chapter_card", _("A card at the end of each chapter"),
            _("How the chapter went — how much you read without help, new words, words that stuck — and what the next one holds. Forward reads on.")),
        toggle(yomu, "welcome_card", _("A card when I come back to a book"),
            _("Where you are, and how far it is to the end of the chapter.")),
        {
            text = _("Today's sentences in the status bar"),
            checked_func = function() return yomu.settings.footer end,
            callback = function()
                yomu.settings.footer = not yomu.settings.footer
                local footer = yomu.view and yomu.view.footer
                if footer and footer.addAdditionalFooterContent then
                    if yomu.settings.footer and not yomu.footer_added then
                        footer:addAdditionalFooterContent(yomu.footer_content)
                        yomu.footer_added = true
                    elseif not yomu.settings.footer and yomu.footer_added then
                        footer:removeAdditionalFooterContent(yomu.footer_content)
                        yomu.footer_added = false
                    end
                end
                changed(yomu)
            end,
            help_text = _("Adds 文 124 (文 124/200 with a daily goal) to KOReader's status bar as one more of its items (\"External content\"). It stands next to the others when the status bar is set to show all items at once; otherwise tap the status bar until it comes round."),
        },
        {
            text_func = function()
                local g = yomu.settings.daily_goal or 0
                return g == 0 and _("Daily goal: none") or T(_("Daily goal: %1 sentences"), g)
            end,
            sub_item_table = goals,
        },
    }
end

local function dictionariesMenu(yomu)
    local items = {}
    local found = yomu:findDictionaries()
    local dir = yomu:dictDirs()[1]
    if #found == 0 then
        items[#items + 1] = {
            text = _("No dictionaries found"),
            keep_menu_open = true,
            callback = function()
                UIManager:show(InfoMessage:new{ text = T(_("Put StarDict dictionaries into\n%1\n(one folder each):\n\n• JMdict – words: the meanings in the cards\n• JMnedict – names, optional\n• KANJIDIC2 – kanji, optional\n• grammar or expression dictionaries, optional\n\nWithout a word dictionary Yomu still shows readings, how words are conjugated and how the sentence is built."), dir) })
            end,
        }
        return items
    end
    for _i, sd in ipairs(found) do
        local sub = {}
        for _i, role in ipairs(ROLES) do
            sub[#sub + 1] = {
                text = role.text,
                radio = true,
                checked_func = function()
                    return (yomu.settings.roles[sd.name] or Lexicon.guessRole(sd.name)) == role.id
                end,
                callback = function()
                    yomu.settings.roles[sd.name] = role.id
                    yomu:saveSettings()
                    yomu:reloadDictionaries()
                end,
            }
        end
        items[#items + 1] = {
            text_func = function()
                local id = yomu.settings.roles[sd.name] or Lexicon.guessRole(sd.name)
                for _i, r in ipairs(ROLES) do
                    if r.id == id then return T("%1: %2", sd.name, r.text) end
                end
                return sd.name
            end,
            sub_item_table = sub,
        }
    end
    items[#items].separator = true
    items[#items + 1] = {
        text = _("Where dictionaries go"),
        keep_menu_open = true,
        callback = function()
            local lines = { T(_("StarDict dictionaries are read from\n%1\n(one folder each), the same place KOReader's dictionary lookup uses."), dir), "" }
            lines[#lines + 1] = yomu:hasMeanings() and _("✓ A word dictionary is in use.")
                or _("✗ No word dictionary: the cards show readings, not meanings. Add JMdict.")
            for _i, f in ipairs(yomu.Shared.dict_problems or {}) do
                lines[#lines + 1] = T(_("✗ %1 could not be read: %2"), f.name, f.error)
            end
            UIManager:show(InfoMessage:new{ text = table.concat(lines, "\n") })
        end,
    }
    return items
end

local function wordsMenu(yomu)
    local function entry(kind, text)
        return {
            text_func = function()
                local k = yomu:getKnowledge()
                local c = k and k:wordCounts() or {}
                return T(text, c[kind] or 0)
            end,
            callback = function() Screens.words(yomu, kind) end,
        }
    end
    return {
        entry("learning", _("Learning: %1")),
        entry("stuck", _("Stuck: %1")),
        entry("marked", _("Marked as known: %1")),
        {
            text = _("All words I met"),
            callback = function() Screens.words(yomu, "recent") end,
            separator = true,
        },
        {
            text = _("Start over…"),
            keep_menu_open = true,
            callback = function()
                local dialog
                dialog = ButtonDialog:new{
                    title = _("Forget what Yomu has learned about you?"),
                    buttons = {
                        { { text = _("Forget my words"), callback = function()
                            UIManager:close(dialog)
                            local k = yomu:getKnowledge()
                            if k then k:reset("words") end
                            yomu:knowledgeChanged()
                        end } },
                        { { text = _("Forget my reading log"), callback = function()
                            UIManager:close(dialog)
                            local k = yomu:getKnowledge()
                            if k then k:reset("log") end
                        end } },
                        { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
                    },
                }
                UIManager:show(dialog)
            end,
        },
    }
end

----------------------------------------------------------------------------

--- The Yomu menu.
function Menu.build(yomu)
    local touch_items = {
        choice(yomu, "tap", "explain", _("Tap a sentence: go there and explain it"),
            _("Tap any sentence on the page to have it explained; tap the marked sentence for the next card. The strips at the top and bottom of the screen keep opening KOReader's menus.")),
        choice(yomu, "tap", "move", _("Tap the sides: next / previous sentence"),
            _("For devices without buttons: the right three quarters of the screen go to the next sentence, the left quarter goes back. Tap the marked sentence to have it explained.")),
        choice(yomu, "tap", "off", _("Leave taps to KOReader")),
    }
    return {
        {
            text = _("Sentence mode in this book"),
            checked_func = function() return yomu.active == true end,
            enabled_func = function() return yomu:isSupported() end,
            callback = function() yomu:setActive(not yomu.active) end,
        },
        toggle(yomu, "auto_enable", _("Turn it on by itself for Japanese books")),
        {
            text = _("My reading"),
            callback = function() Screens.reading(yomu) end,
            help_text = _("Today, the last four weeks, and the book chapter by chapter."),
            separator = true,
        },
        {
            text = _("My words"),
            sub_item_table_func = function() return wordsMenu(yomu) end,
        },
        {
            text_func = function() return T(_("My level: %1"), levelName(yomu.settings.level)) end,
            keep_menu_open = true,
            callback = function(tmi) Menu.askLevel(yomu, tmi) end,
            separator = true,
        },
        { text = _("Buttons"), sub_item_table_func = function() return buttonsMenu(yomu) end },
        { text = _("Touch"), sub_item_table = touch_items },
        { text = _("Cards"), sub_item_table_func = function() return cardsMenu(yomu) end },
        { text = _("On the page"), sub_item_table_func = function() return pageMenu(yomu) end },
        { text = _("Translation"), sub_item_table_func = function() return translationMenu(yomu) end },
        { text = _("Progress"), sub_item_table_func = function() return progressMenu(yomu) end },
        { text = _("Dictionaries"), sub_item_table_func = function() return dictionariesMenu(yomu) end, separator = true },
        {
            text = _("How it works"),
            keep_menu_open = true,
            callback = function()
                if yomu.active and yomu.started then
                    yomu:showMoment("tour")
                    Notification:notify(_("Close the menu to see it."))
                else
                    Menu.showText(_("Yomu"), _("Open a Japanese book and turn on sentence mode. A line under the text shows the sentence you are on. One button goes on, the other asks for help: first only the words you do not know yet and a translation, then the sentence phrase by phrase. Yomu notices which words you no longer ask about, so the help gets shorter as you read."))
                end
            end,
        },
    }
end

Menu.LEVELS = LEVELS

return Menu
