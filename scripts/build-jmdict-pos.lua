--[[
Builds yomu.koplugin/data/jmdict-pos.dat: the part of speech of every sense of
JMdict, for JMdict StarDict files made without the <i>Ichidan verb</i> lines
(so that the dictionary popup only shows the meanings). Yomu needs them: the
verb class to undo a conjugation, noun / adjective / particle to tell what a
word does in the sentence.

Usage, from a KOReader directory (a build or an installation) with its LuaJIT:

  cd <koreader> && ./luajit <this repo>/scripts/build-jmdict-pos.lua <JMdict.ifo with POS lines> [out.dat]

The keys are computed with Yomu's own entry parser on the entry with the POS
lines removed, that is, exactly as Yomu will see the entry in the dictionary
without them. The file format is described in yomu/lexicon.lua.
]]

require("setupkoenv")

local script_dir = (arg[0]:match("^(.*)/[^/]*$") or ".")
local plugin_dir = script_dir .. "/../src/yomu.koplugin"
package.path = plugin_dir .. "/?.lua;" .. package.path

local ifo = arg[1]
if not ifo then
    io.stderr:write("usage: ./luajit build-jmdict-pos.lua <JMdict.ifo> [out.dat]\n")
    os.exit(1)
end
local out = arg[2] or (plugin_dir .. "/data/jmdict-pos.dat")

local StarDict = require("yomu/stardict")
local Lexicon = require("yomu/lexicon")

-- the index caches go to a folder of their own
local tmp = os.tmpname()
os.remove(tmp)
os.execute('mkdir -p "' .. tmp .. '"')
StarDict.cache_dir = tmp

local sd = assert(StarDict.open(ifo))
assert(sd:load())

local MAGIC = "YOMUPOS1"

local function u32(n)
    return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256)
end

-- items: { { key_a, key_b, senses = { { "Ichidan verb", … }, … } }, … }
local function build(items, path)
    local names, name_idx = {}, {}
    local patterns, pattern_idx = {}, {}
    local function patternOf(senses)
        local bytes = {}
        for si, list in ipairs(senses) do
            if si > 1 then bytes[#bytes + 1] = 0 end
            for _, name in ipairs(list) do
                local id = name_idx[name]
                if not id then
                    names[#names + 1] = name
                    id = #names
                    name_idx[name] = id
                    if id > 255 then error("more than 255 part-of-speech names") end
                end
                bytes[#bytes + 1] = id
            end
        end
        local p = string.char(unpack(bytes))
        local pi = pattern_idx[p]
        if not pi then
            patterns[#patterns + 1] = p
            pi = #patterns - 1
            pattern_idx[p] = pi
        end
        return pi
    end
    -- key -> pattern; false when the same key has different patterns
    local by_a, by_b = {}, {}
    for _, it in ipairs(items) do
        local pi = patternOf(it.senses)
        if by_a[it.key_a] == nil then by_a[it.key_a] = pi
        elseif by_a[it.key_a] ~= pi then by_a[it.key_a] = false end
        if by_b[it.key_b] == nil then by_b[it.key_b] = pi
        elseif by_b[it.key_b] ~= pi then by_b[it.key_b] = false end
    end
    local stats = { names = #names, patterns = #patterns, collisions = 0, ambiguous = 0 }
    local recs, seen = {}, {}
    local function add(key, pi)
        local h1, h2 = Lexicon.hash(key)
        local hk = h1 * 4294967296 + h2
        if seen[hk] ~= nil then
            if seen[hk] ~= pi then stats.collisions = stats.collisions + 1 end
            return
        end
        seen[hk] = pi
        recs[#recs + 1] = { h1, h2, pi }
    end
    for key, pi in pairs(by_b) do
        -- B only where the spellings and readings name a single entry (or entries alike)
        if pi then add(key, pi) end
    end
    for key, pi in pairs(by_a) do
        if pi == false then
            stats.ambiguous = stats.ambiguous + 1
        else
            local key_b = key:match("^(.-\t[^\t]*)\t")
            if not (key_b and by_b[key_b] == pi) then add(key, pi) end
        end
    end
    table.sort(recs, function(x, y)
        if x[1] ~= y[1] then return x[1] < y[1] end
        return x[2] < y[2]
    end)
    stats.records = #recs
    local names_blob = table.concat(names, "\n")
    names_blob = names_blob .. string.rep("\n", (4 - #names_blob % 4) % 4) -- align the offsets
    local offs, blob, pos = {}, {}, 0
    for i, p in ipairs(patterns) do
        offs[i] = u32(pos)
        blob[i] = p
        pos = pos + #p
    end
    offs[#offs + 1] = u32(pos)
    local parts = { MAGIC, u32(#names), u32(#names_blob), u32(#patterns), u32(pos), u32(#recs),
        names_blob, table.concat(offs), table.concat(blob) }
    -- the records are read as 32-bit numbers: they start at a multiple of 4
    local head = table.concat(parts)
    head = head .. string.rep("\0", (4 - #head % 4) % 4)
    local body = {}
    for i, r in ipairs(recs) do body[i] = u32(r[1]) .. u32(r[2]) .. u32(r[3]) end
    local f, err = io.open(path, "wb")
    if not f then return nil, err end
    f:write(head, table.concat(body))
    f:close()
    return stats
end

local items, with_pos, without_pos, mismatched = {}, 0, 0, 0
for i = 0, sd.idx_n - 1 do
    local word = sd:entryInfo(i)
    local html = sd:definition(i)
    local full = Lexicon.parseEntry(html, word)
    local senses, any = {}, false
    for si, s in ipairs(full.senses) do
        senses[si] = s.pos
        if #s.pos > 0 then any = true end
    end
    if any then
        with_pos = with_pos + 1
        local bare = Lexicon.parseEntry((html:gsub("<i>[^<]*</i><br>", "")), word)
        if #bare.senses ~= #senses or bare.generic then
            mismatched = mismatched + 1
        else
            local a, b = Lexicon.PosTable.keys(bare)
            items[#items + 1] = { key_a = a, key_b = b, senses = senses }
        end
    else
        without_pos = without_pos + 1
    end
end
sd:close()
os.execute('rm -rf "' .. tmp .. '"')

if with_pos == 0 then
    io.stderr:write("no <i>POS</i> lines found: this dictionary has no parts of speech\n")
    os.exit(1)
end
os.execute('mkdir -p "' .. out:match("^(.*)/[^/]*$") .. '"')
local stats = assert(build(items, out))
print(string.format("%d entries with POS, %d without, %d skipped (sense mismatch)", with_pos, without_pos, mismatched))
print(string.format("%d records, %d patterns, %d POS names, %d hash collisions, %d ambiguous keys",
    stats.records, stats.patterns, stats.names, stats.collisions, stats.ambiguous))
print("wrote " .. out)
