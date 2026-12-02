--[[--
What the reader knows, and how the reading is going.

Yomu never asks the reader to manage word lists. It watches two things that
happen anyway:

  * a sentence was read and the reader moved on without asking for help:
    every word in it gets a little more trusted,
  * the reader asked for help on a sentence: the words shown there start over.

A word that keeps being read without help is taken as known and stops showing
up in the help; one that was once a problem and then is read without help a few
times has "stuck". The reader's level (JLPT) only sets where words start: at
N4, the N5 and N4 words are taken as known until the reader asks about one.

The same file keeps the reading log: sentences, help, time and words per day,
per chapter and per book.

Everything is in one SQLite file. Changes are collected in memory and written
together (see flush), so reading never waits for the disk.

@module yomu.knowledge
]]

local Knowledge = {}
Knowledge.__index = Knowledge

-- Sentences in a row read without help before a word counts as known:
Knowledge.KNOWN_AFTER = 3   -- a word the reader never asked about
Knowledge.STUCK_AFTER = 4   -- a word the reader once needed help with

Knowledge.STATE_AUTO, Knowledge.STATE_KNOWN, Knowledge.STATE_LEARNING = 0, 1, 2

local SCHEMA = [[
CREATE TABLE IF NOT EXISTS words (
    key TEXT PRIMARY KEY,
    form TEXT, reading TEXT, gloss TEXT,
    jlpt INTEGER DEFAULT 0,
    state INTEGER DEFAULT 0,
    seen INTEGER DEFAULT 0,
    helped INTEGER DEFAULT 0,
    streak INTEGER DEFAULT 0,
    first_day INTEGER, last_day INTEGER, stuck_day INTEGER
);
CREATE TABLE IF NOT EXISTS days (
    day INTEGER PRIMARY KEY,
    sentences INTEGER DEFAULT 0, helped INTEGER DEFAULT 0, chars INTEGER DEFAULT 0,
    seconds INTEGER DEFAULT 0, new_words INTEGER DEFAULT 0, stuck INTEGER DEFAULT 0
);
CREATE TABLE IF NOT EXISTS chapters (
    book TEXT, idx INTEGER, title TEXT,
    sentences INTEGER DEFAULT 0, helped INTEGER DEFAULT 0, chars INTEGER DEFAULT 0,
    seconds INTEGER DEFAULT 0, new_words INTEGER DEFAULT 0, stuck INTEGER DEFAULT 0,
    done_day INTEGER,
    PRIMARY KEY (book, idx)
);
CREATE TABLE IF NOT EXISTS translations (
    text TEXT, lang TEXT, result TEXT, day INTEGER,
    PRIMARY KEY (text, lang)
);
CREATE TABLE IF NOT EXISTS books (
    book TEXT PRIMARY KEY, title TEXT,
    sentences INTEGER DEFAULT 0, helped INTEGER DEFAULT 0, chars INTEGER DEFAULT 0,
    seconds INTEGER DEFAULT 0, new_words INTEGER DEFAULT 0, stuck INTEGER DEFAULT 0,
    first_day INTEGER, last_day INTEGER
);
]]

local COUNTERS = { "sentences", "helped", "chars", "seconds", "new_words", "stuck" }

--- The reading day of a time (default now): days change at 4 in the morning, local time.
function Knowledge.dayOf(time)
    time = time or os.time()
    local t = os.date("*t", time - 4 * 3600)
    -- noon of that calendar day in UTC terms keeps the number stable across DST
    return math.floor(os.time({ year = t.year, month = t.month, day = t.day, hour = 12 }) / 86400)
end

--- The calendar date of a reading day: { year, month, day, wday, … }.
function Knowledge.dateOf(day)
    return os.date("!*t", day * 86400 + 43200)
end

--[[--
Open (and create) the file.
@param path file name; ":memory:" for a store that is not kept
@param opts { level = 0 … 5 (0: no level; 5 = N5 … 1 = N1), day = function returning today }
]]
function Knowledge.open(path, opts)
    opts = opts or {}
    local SQ3 = require("lua-ljsqlite3/init")
    local conn = SQ3.open(path)
    conn:exec(SCHEMA)
    local self = setmetatable({
        path = path,
        conn = conn,
        level = opts.level or 0,
        today = opts.day or Knowledge.dayOf,
        rows = {},        -- key -> row (false: looked for, not there)
        dirty = {},       -- key -> true
        pending = { days = {}, chapters = {}, books = {} },
        n_dirty = 0,
    }, Knowledge)
    return self
end

function Knowledge:close()
    if not self.conn then return end
    self:flush()
    for _, name in ipairs({ "get_stmt", "tr_get", "tr_put" }) do
        if self[name] then
            pcall(self[name].close, self[name])
            self[name] = nil
        end
    end
    self.conn:close()
    self.conn = nil
end

function Knowledge:setLevel(level)
    self.level = level or 0
end

----------------------------------------------------------------------------
-- Words
----------------------------------------------------------------------------

local WORD_COLUMNS = "key, form, reading, gloss, jlpt, state, seen, helped, streak, first_day, last_day, stuck_day"

local function rowFrom(r)
    return {
        key = r[1], form = r[2], reading = r[3], gloss = r[4], jlpt = tonumber(r[5]) or 0,
        state = tonumber(r[6]) or 0, seen = tonumber(r[7]) or 0, helped = tonumber(r[8]) or 0,
        streak = tonumber(r[9]) or 0, first_day = tonumber(r[10]), last_day = tonumber(r[11]),
        stuck_day = tonumber(r[12]),
    }
end

--- The record of a word, or nil if it was never met.
function Knowledge:get(key)
    local row = self.rows[key]
    if row ~= nil then return row or nil end
    if not self.get_stmt then
        self.get_stmt = self.conn:prepare("SELECT " .. WORD_COLUMNS .. " FROM words WHERE key = ?;")
    end
    local r = self.get_stmt:reset():bind(key):step()
    self.get_stmt:clearbind():reset()
    row = r and rowFrom(r) or false
    self.rows[key] = row
    return row or nil
end

local function touch(self, row)
    if not self.dirty[row.key] then
        self.dirty[row.key] = true
        self.n_dirty = self.n_dirty + 1
    end
end

-- The record of a word, created when it is met for the first time. Second value: true if new.
function Knowledge:ensure(item)
    local row = self:get(item.key)
    if row then
        -- keep the description current (a better entry may be found later)
        if item.gloss and item.gloss ~= row.gloss then
            row.gloss, row.form, row.reading = item.gloss, item.form or row.form, item.reading or row.reading
            touch(self, row)
        end
        return row, false
    end
    row = {
        key = item.key, form = item.form, reading = item.reading, gloss = item.gloss, jlpt = item.jlpt or 0,
        state = 0, seen = 0, helped = 0, streak = 0, first_day = self.today(), last_day = self.today(),
    }
    self.rows[item.key] = row
    touch(self, row)
    return row, true
end

-- Is a word of this JLPT level known from the start at the reader's level?
function Knowledge:assumed(jlpt)
    return self.level > 0 and jlpt ~= nil and jlpt > 0 and jlpt >= self.level
end

local function knownRow(self, row, jlpt)
    if row then
        if row.state == Knowledge.STATE_KNOWN then return true end
        if row.state == Knowledge.STATE_LEARNING then return false end
        if row.helped > 0 then return row.streak >= Knowledge.STUCK_AFTER end
        if self:assumed(jlpt or row.jlpt) then return true end
        return row.streak >= Knowledge.KNOWN_AFTER
    end
    return self:assumed(jlpt)
end

--- Does the reader know this word? `item` is a word of the analysis, or { key, jlpt }.
function Knowledge:isKnown(item)
    if not item.key then return false end
    return knownRow(self, self:get(item.key), item.jlpt)
end

--[[--
Where a word stands for the reader:
"new" (never met), "known", "learning" (the reader needed help with it), or
"met" (seen before, not yet trusted).
]]
function Knowledge:status(item)
    local row = item.key and self:get(item.key)
    if knownRow(self, row, item.jlpt) then return "known", row end
    if row and (row.helped > 0 or row.state == Knowledge.STATE_LEARNING) then return "learning", row end
    if not row or row.seen == 0 then return "new", row end
    return "met", row
end

--[[--
A sentence was read and the reader moved on.
@param items the content words of the sentence: { { key, form, reading, gloss, jlpt }, … }
@param helped true if the reader asked for help on this sentence
@param shown set of keys the help listed as not known (only those start over)
@return { new = n, stuck = { row, … } }: words met for the first time, words that stuck now
]]
function Knowledge:sentenceRead(items, helped, shown)
    local today = self.today()
    local result = { new = 0, stuck = {} }
    local done = {}
    for _, item in ipairs(items) do
        if item.key and not done[item.key] then
            done[item.key] = true
            local was_known = self:isKnown(item)
            local row, created = self:ensure(item)
            if created and not self:assumed(item.jlpt) then result.new = result.new + 1 end
            row.seen = row.seen + 1
            row.last_day = today
            if helped then
                if shown and shown[item.key] then
                    row.helped = row.helped + 1
                    row.streak = 0
                end
            else
                row.streak = row.streak + 1
                if not was_known and row.helped > 0 and row.state == 0 and row.streak >= Knowledge.STUCK_AFTER then
                    row.stuck_day = today
                    result.stuck[#result.stuck + 1] = row
                end
            end
            touch(self, row)
        end
    end
    return result
end

--- The reader looked this word up (tapped it): they did not know it.
function Knowledge:lookedUp(item)
    if not item.key then return end
    local row = self:ensure(item)
    row.helped = row.helped + 1
    row.streak = 0
    if row.state == Knowledge.STATE_KNOWN then row.state = Knowledge.STATE_AUTO end
    touch(self, row)
end

--- The reader says they know (or do not know) this word.
function Knowledge:setKnown(item, known)
    if not item.key then return end
    local row = self:ensure(item)
    row.state = known and Knowledge.STATE_KNOWN or Knowledge.STATE_LEARNING
    if not known then row.streak = 0 end
    touch(self, row)
end

--- Forget what the reader said about a word: back to watching.
function Knowledge:resetWord(key)
    local row = self:get(key)
    if not row then return end
    row.state, row.helped, row.streak = Knowledge.STATE_AUTO, 0, 0
    touch(self, row)
end

----------------------------------------------------------------------------
-- The reading log
----------------------------------------------------------------------------

local function bump(tbl, key, delta, extra)
    local t = tbl[key]
    if not t then
        t = {}
        tbl[key] = t
    end
    for _, c in ipairs(COUNTERS) do
        if delta[c] then t[c] = (t[c] or 0) + delta[c] end
    end
    for k, v in pairs(extra or {}) do t[k] = v end
    return t
end

--[[--
Add to the log.
@param where { book = id, book_title, chapter = index, chapter_title } (book may be nil)
@param delta { sentences, helped, chars, seconds, new_words, stuck }
]]
function Knowledge:log(where, delta)
    local today = self.today()
    bump(self.pending.days, today, delta)
    if where and where.book then
        bump(self.pending.books, where.book, delta, { title = where.book_title, day = today })
        if where.chapter then
            bump(self.pending.chapters, where.book .. "\0" .. where.chapter, delta,
                { book = where.book, idx = where.chapter, title = where.chapter_title })
        end
    end
    self.n_dirty = self.n_dirty + 1
end

--- Mark a chapter as finished today.
function Knowledge:chapterDone(book, idx, title)
    if not book or not idx then return end
    local t = bump(self.pending.chapters, book .. "\0" .. idx, {}, { book = book, idx = idx, title = title })
    t.done_day = self.today()
    self.n_dirty = self.n_dirty + 1
end

--- Write what has been collected. Cheap when nothing changed.
function Knowledge:flush()
    if not self.conn or self.n_dirty == 0 then return end
    local conn = self.conn
    conn:exec("BEGIN;")
    local ok, err = pcall(function()
        local stmt = conn:prepare("INSERT OR REPLACE INTO words (" .. WORD_COLUMNS .. ") VALUES (?,?,?,?,?,?,?,?,?,?,?,?);")
        for key in pairs(self.dirty) do
            local r = self.rows[key]
            if r then
                stmt:reset():bind(r.key, r.form, r.reading, r.gloss, r.jlpt or 0, r.state, r.seen, r.helped, r.streak,
                    r.first_day, r.last_day, r.stuck_day):step()
                stmt:clearbind()
            end
        end
        stmt:close()
        for day, d in pairs(self.pending.days) do
            conn:exec(string.format("INSERT OR IGNORE INTO days (day) VALUES (%d);", day))
            conn:exec(string.format("UPDATE days SET sentences = sentences + %d, helped = helped + %d, chars = chars + %d, "
                .. "seconds = seconds + %d, new_words = new_words + %d, stuck = stuck + %d WHERE day = %d;",
                d.sentences or 0, d.helped or 0, d.chars or 0, d.seconds or 0, d.new_words or 0, d.stuck or 0, day))
        end
        local ins_book = conn:prepare("INSERT OR IGNORE INTO books (book, title, first_day) VALUES (?, ?, ?);")
        local upd_book = conn:prepare("UPDATE books SET sentences = sentences + ?, helped = helped + ?, chars = chars + ?, "
            .. "seconds = seconds + ?, new_words = new_words + ?, stuck = stuck + ?, last_day = ?, title = COALESCE(?, title) WHERE book = ?;")
        for book, d in pairs(self.pending.books) do
            ins_book:reset():bind(book, d.title, d.day):step()
            ins_book:clearbind()
            upd_book:reset():bind(d.sentences or 0, d.helped or 0, d.chars or 0, d.seconds or 0, d.new_words or 0,
                d.stuck or 0, d.day, d.title, book):step()
            upd_book:clearbind()
        end
        ins_book:close()
        upd_book:close()
        local ins_ch = conn:prepare("INSERT OR IGNORE INTO chapters (book, idx, title) VALUES (?, ?, ?);")
        local upd_ch = conn:prepare("UPDATE chapters SET sentences = sentences + ?, helped = helped + ?, chars = chars + ?, "
            .. "seconds = seconds + ?, new_words = new_words + ?, stuck = stuck + ?, title = COALESCE(?, title), "
            .. "done_day = COALESCE(?, done_day) WHERE book = ? AND idx = ?;")
        for _, d in pairs(self.pending.chapters) do
            ins_ch:reset():bind(d.book, d.idx, d.title):step()
            ins_ch:clearbind()
            upd_ch:reset():bind(d.sentences or 0, d.helped or 0, d.chars or 0, d.seconds or 0, d.new_words or 0,
                d.stuck or 0, d.title, d.done_day, d.book, d.idx):step()
            upd_ch:clearbind()
        end
        ins_ch:close()
        upd_ch:close()
    end)
    conn:exec(ok and "COMMIT;" or "ROLLBACK;")
    if not ok then
        require("logger").warn("yomu: could not save the reading log:", err)
        return
    end
    self.dirty = {}
    self.pending = { days = {}, chapters = {}, books = {} }
    self.n_dirty = 0
end

-- A counter row as numbers, with what is still pending added.
local function counters(r, names, pending)
    local out = {}
    for i, c in ipairs(names) do out[c] = tonumber(r and r[i]) or 0 end
    if pending then
        for _, c in ipairs(COUNTERS) do out[c] = (out[c] or 0) + (pending[c] or 0) end
    end
    return out
end

local function one(self, sql, ...)
    local stmt = self.conn:prepare(sql)
    local r = stmt:reset():bind(...):step()
    stmt:close()
    return r
end

--- The log of one day (default today): { sentences, helped, chars, seconds, new_words, stuck }.
function Knowledge:day(day)
    day = day or self.today()
    local r = one(self, "SELECT sentences, helped, chars, seconds, new_words, stuck FROM days WHERE day = ?;", day)
    return counters(r, COUNTERS, self.pending.days[day])
end

--- The last `n` days, oldest first: { { day, sentences, … }, … } (days without reading have zeros).
function Knowledge:recentDays(n)
    local today = self.today()
    local out = {}
    for day = today - n + 1, today do
        local d = self:day(day)
        d.day = day
        out[#out + 1] = d
    end
    return out
end

--[[--
Days in a row with reading, counting back from today (a day counts from
`min_sentences`). Today not yet read does not break the run.
@return current run, the longest run on record
]]
function Knowledge:streak(min_sentences)
    min_sentences = min_sentences or 1
    local today = self.today()
    local read = {}
    local res = self.conn:exec(string.format("SELECT day FROM days WHERE sentences >= %d ORDER BY day;", min_sentences))
    if res and res[1] then
        for _, d in ipairs(res[1]) do read[tonumber(d)] = true end
    end
    for day, d in pairs(self.pending.days) do
        if (d.sentences or 0) + (self:day(day).sentences - (d.sentences or 0)) >= min_sentences then read[day] = true end
    end
    local run = 0
    local day = read[today] and today or today - 1
    while read[day] do
        run = run + 1
        day = day - 1
    end
    local longest, cur, prev = 0, 0, nil
    local days = {}
    for d in pairs(read) do days[#days + 1] = d end
    table.sort(days)
    for _, d in ipairs(days) do
        cur = (prev and d == prev + 1) and cur + 1 or 1
        if cur > longest then longest = cur end
        prev = d
    end
    return run, math.max(longest, run)
end

--- The log of a chapter: counters plus title and done_day (nil when unread).
function Knowledge:chapter(book, idx)
    local r = one(self, "SELECT sentences, helped, chars, seconds, new_words, stuck, title, done_day FROM chapters "
        .. "WHERE book = ? AND idx = ?;", book, idx)
    local pending = self.pending.chapters[book .. "\0" .. idx]
    if not r and not pending then return nil end
    local out = counters(r, COUNTERS, pending)
    out.title = (pending and pending.title) or (r and r[7])
    out.done_day = (pending and pending.done_day) or (r and tonumber(r[8]))
    return out
end

--- All logged chapters of a book in order: { { idx, title, sentences, helped, …, done_day }, … }.
function Knowledge:chapters(book)
    self:flush()
    local stmt = self.conn:prepare("SELECT idx, title, sentences, helped, chars, seconds, new_words, stuck, done_day "
        .. "FROM chapters WHERE book = ? ORDER BY idx;")
    stmt:reset():bind(book)
    local out = {}
    while true do
        local r = stmt:step()
        if not r then break end
        out[#out + 1] = { idx = tonumber(r[1]), title = r[2], sentences = tonumber(r[3]) or 0, helped = tonumber(r[4]) or 0,
            chars = tonumber(r[5]) or 0, seconds = tonumber(r[6]) or 0, new_words = tonumber(r[7]) or 0,
            stuck = tonumber(r[8]) or 0, done_day = tonumber(r[9]) }
    end
    stmt:close()
    return out
end

--- The log of a book: counters plus title, first_day, last_day (nil when unread).
function Knowledge:book(book)
    local r = one(self, "SELECT sentences, helped, chars, seconds, new_words, stuck, title, first_day, last_day FROM books "
        .. "WHERE book = ?;", book)
    local pending = self.pending.books[book]
    if not r and not pending then return nil end
    local out = counters(r, COUNTERS, pending)
    out.title = (pending and pending.title) or (r and r[7])
    out.first_day = r and tonumber(r[8])
    out.last_day = (pending and pending.day) or (r and tonumber(r[9]))
    return out
end

--- Everything ever logged: { sentences, helped, chars, seconds, new_words, stuck, days }.
function Knowledge:total()
    self:flush()
    local r = one(self, "SELECT SUM(sentences), SUM(helped), SUM(chars), SUM(seconds), SUM(new_words), SUM(stuck), "
        .. "COUNT(*) FROM days WHERE sentences > 0;")
    local out = counters(r, COUNTERS)
    out.days = tonumber(r and r[7]) or 0
    return out
end

--[[--
How fast the reader reads: characters per minute over the last days with
reading (nil until there is enough to go by).
]]
function Knowledge:pace()
    local today = self.today()
    local chars, seconds = 0, 0
    for day = today, today - 13, -1 do
        local d = self:day(day)
        chars, seconds = chars + d.chars, seconds + d.seconds
        if seconds >= 1800 then break end
    end
    if seconds < 120 or chars < 200 then return nil end
    return chars * 60 / seconds
end

--[[--
Counts of words by where they stand:
{ met = all words met, learning = asked about and not yet known, stuck = once
asked about and now known, marked = marked as known by the reader }.
]]
function Knowledge:wordCounts()
    self:flush()
    local r = one(self, string.format("SELECT COUNT(*), "
        .. "SUM(CASE WHEN state = 2 OR (state = 0 AND helped > 0 AND streak < %d) THEN 1 ELSE 0 END), "
        .. "SUM(CASE WHEN state = 0 AND helped > 0 AND streak >= %d THEN 1 ELSE 0 END), "
        .. "SUM(CASE WHEN state = 1 THEN 1 ELSE 0 END) FROM words WHERE key NOT LIKE 'G/%%';",
        Knowledge.STUCK_AFTER, Knowledge.STUCK_AFTER))
    return { met = tonumber(r and r[1]) or 0, learning = tonumber(r and r[2]) or 0, stuck = tonumber(r and r[3]) or 0,
        marked = tonumber(r and r[4]) or 0 }
end

--[[--
Words for a list.
@param kind "learning" | "stuck" | "marked" | "recent"
@return rows, newest first
]]
function Knowledge:words(kind, limit)
    self:flush()
    local where
    if kind == "learning" then
        where = string.format("(state = 2 OR (state = 0 AND helped > 0 AND streak < %d))", Knowledge.STUCK_AFTER)
    elseif kind == "stuck" then
        where = string.format("state = 0 AND helped > 0 AND streak >= %d", Knowledge.STUCK_AFTER)
    elseif kind == "marked" then
        where = "state = 1"
    else
        where = "1"
    end
    local order = kind == "stuck" and "stuck_day DESC, last_day DESC" or "last_day DESC, helped DESC"
    local stmt = self.conn:prepare("SELECT " .. WORD_COLUMNS .. " FROM words WHERE " .. where
        .. " AND key NOT LIKE 'G/%' ORDER BY " .. order .. ", key LIMIT ?;")
    stmt:reset():bind(limit or 200)
    local out = {}
    while true do
        local r = stmt:step()
        if not r then break end
        local row = rowFrom(r)
        -- the copy in memory is the current one
        out[#out + 1] = self.rows[row.key] or row
    end
    stmt:close()
    return out
end

----------------------------------------------------------------------------
-- Translations kept between sessions
----------------------------------------------------------------------------

Knowledge.MAX_TRANSLATIONS = 6000

--- A stored translation, or nil.
function Knowledge:translation(text, lang)
    if not self.conn then return nil end
    if not self.tr_get then
        self.tr_get = self.conn:prepare("SELECT result FROM translations WHERE text = ? AND lang = ?;")
    end
    local r = self.tr_get:reset():bind(text, lang):step()
    self.tr_get:clearbind():reset()
    return r and r[1] or nil
end

--- Keep a translation.
function Knowledge:saveTranslation(text, lang, result)
    if not self.conn then return end
    if not self.tr_put then
        self.tr_put = self.conn:prepare("INSERT OR REPLACE INTO translations (text, lang, result, day) VALUES (?, ?, ?, ?);")
    end
    self.tr_put:reset():bind(text, lang, result, self.today()):step()
    self.tr_put:clearbind():reset()
    self.tr_saved = (self.tr_saved or 0) + 1
    if self.tr_saved % 500 == 0 then
        -- keep the newest ones
        self.conn:exec(string.format("DELETE FROM translations WHERE rowid IN (SELECT rowid FROM translations "
            .. "ORDER BY day DESC, rowid DESC LIMIT -1 OFFSET %d);", Knowledge.MAX_TRANSLATIONS))
    end
end

--- Forget every word and the whole log.
function Knowledge:reset(what)
    self:flush()
    if what == "words" or what == nil then self.conn:exec("DELETE FROM words;") end
    if what == "log" or what == nil then
        self.conn:exec("DELETE FROM days; DELETE FROM chapters; DELETE FROM books;")
    end
    self.rows, self.dirty, self.n_dirty = {}, {}, 0
end

return Knowledge
