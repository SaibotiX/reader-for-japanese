--[[--
A small, fast, in-process StarDict reader.

KOReader looks words up by starting an external program, which takes tens to hundreds of
milliseconds per word. Explaining a sentence needs dozens of lookups, so this
module reads the StarDict files itself:

  * .idx, .syn and .dict are memory-mapped (or read, where mmap fails),
  * the position of every index entry is computed once and cached on disk,
  * a lookup is a binary search using StarDict's own collation.

Supported: .ifo + .idx (32 or 64-bit offsets) + optional .syn + .dict, either
plain or as .dict.dz (gzip with a chunk table for random access, read chunk
by chunk through zlib).

@module yomu.stardict
]]

local bit = require("bit")
local ffi = require("ffi")
local C = ffi.C
require("ffi/posix_h")

local StarDict = {}
StarDict.__index = StarDict

local MAP_PRIVATE = 2
local MAP_FAILED = ffi.cast("void *", -1)
local u8p = ffi.typeof("const uint8_t *")

local function fileSize(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    f:close()
    return size
end

local function mapFile(path)
    local size = fileSize(path)
    if not size or size == 0 then return nil end
    local fd = C.open(path, C.O_RDONLY)
    if fd >= 0 then
        local p = C.mmap(nil, size, C.PROT_READ, MAP_PRIVATE, fd, 0)
        C.close(fd)
        if p ~= nil and p ~= MAP_FAILED then
            return { ptr = ffi.cast(u8p, p), size = size, mapped = p }
        end
    end
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    -- the string stays referenced, so the pointer stays valid
    return { ptr = ffi.cast(u8p, data), size = #data, str = data }
end

local function unmapFile(m)
    if m and m.mapped then
        C.munmap(m.mapped, m.size)
        m.mapped = nil
    end
end

local function readIfo(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local content = f:read("*a")
    f:close()
    if not content:find("^StarDict's dict ifo file") then return nil end
    local info = {}
    for line in content:gmatch("[^\r\n]+") do
        local k, v = line:match("^([%w_]+)=(.*)$")
        if k then info[k] = v end
    end
    return info
end

--- Folder for the index caches (set by the plugin; created on demand).
StarDict.cache_dir = nil

local function cacheDir()
    local dir = StarDict.cache_dir
    if not dir then
        local ok, DataStorage = pcall(require, "datastorage")
        if not ok then return nil end
        dir = DataStorage:getDataDir() .. "/cache/yomu"
        local lfs = require("libs/libkoreader-lfs")
        lfs.mkdir(DataStorage:getDataDir() .. "/cache")
        lfs.mkdir(dir)
        StarDict.cache_dir = dir
    end
    return dir
end

-- Position of every entry of an index file. `extra` is the number of bytes
-- after each NUL-terminated word.
local function scanOffsets(m, extra, expected)
    local p, size = m.ptr, m.size
    local cap = math.max(expected or 0, 1024) + 16
    local arr = ffi.new("uint32_t[?]", cap)
    local n, i = 0, 0
    while i < size do
        if n >= cap then
            local bigger = ffi.new("uint32_t[?]", cap * 2)
            ffi.copy(bigger, arr, cap * 4)
            arr, cap = bigger, cap * 2
        end
        arr[n] = i
        n = n + 1
        while i < size and p[i] ~= 0 do i = i + 1 end
        i = i + 1 + extra
    end
    return arr, n
end

-- The offsets from the disk cache, or computed now (and saved).
local function loadOffsets(path, m, extra, expected)
    local dir = cacheDir()
    local cache_file
    if dir then
        local lfs = require("libs/libkoreader-lfs")
        local attr = lfs.attributes(path) or {}
        local key = (path:match("([^/]+)$") or "dict"):gsub("[^%w%.%-_]", "_")
        cache_file = string.format("%s/%s_%d_%d.off", dir, key, attr.size or m.size, attr.modification or 0)
        local cm = mapFile(cache_file)
        if cm and cm.size % 4 == 0 and cm.size > 0 then
            return ffi.cast("const uint32_t *", cm.ptr), cm.size / 4, cm
        end
        unmapFile(cm)
    end
    local arr, n = scanOffsets(m, extra, expected)
    if cache_file then
        local f = io.open(cache_file, "wb")
        if f then
            f:write(ffi.string(arr, n * 4))
            f:close()
        end
    end
    return arr, n, nil
end

-- StarDict collation: g_ascii_strcasecmp(), then strcmp() to break ties.
-- Compares the key (pointer + length) with the entry at p + off.
local function compare(kp, klen, p, off)
    local i, tie = 0, 0
    while true do
        local a = i < klen and kp[i] or 0
        local b = p[off + i]
        if a ~= b then
            local la = (a >= 65 and a <= 90) and a + 32 or a
            local lb = (b >= 65 and b <= 90) and b + 32 or b
            if la ~= lb then return la < lb and -1 or 1 end
            if tie == 0 then tie = a < b and -1 or 1 end
        end
        if a == 0 then return tie end
        i = i + 1
    end
end

-- The first entry that is not smaller than the key (ignoring ASCII case).
local function lowerBound(offs, n, p, kp, klen)
    local lo, hi = 0, n
    while lo < hi do
        local mid = math.floor((lo + hi) / 2)
        if compare(kp, klen, p, offs[mid]) > 0 then
            lo = mid + 1
        else
            hi = mid
        end
    end
    return lo
end

-- The range [first, last) of entries equal to the key.
local function equalRange(offs, n, p, key)
    local klen = #key
    local kp = ffi.cast(u8p, key)
    local first = lowerBound(offs, n, p, kp, klen)
    local last = first
    while last < n and compare(kp, klen, p, offs[last]) == 0 do last = last + 1 end
    return first, last
end

----------------------------------------------------------------------------
-- zlib (.dict.dz files)
----------------------------------------------------------------------------

local zlib_ok, libz = pcall(function()
    ffi.cdef[[
    typedef struct yomu_z_stream_s {
        const unsigned char *next_in;
        unsigned int avail_in;
        unsigned long total_in;
        unsigned char *next_out;
        unsigned int avail_out;
        unsigned long total_out;
        const char *msg;
        void *state;
        void *zalloc;
        void *zfree;
        void *opaque;
        int data_type;
        unsigned long adler;
        unsigned long reserved;
    } yomu_z_stream;
    int inflateInit2_(yomu_z_stream *strm, int windowBits, const char *version, int stream_size);
    int inflate(yomu_z_stream *strm, int flush);
    int inflateEnd(yomu_z_stream *strm);
    const char *zlibVersion(void);
    ]]
    return ffi.loadlib("z", 1)
end)

local function rawInflate(src, src_len, out_size)
    local strm = ffi.new("yomu_z_stream")
    if libz.inflateInit2_(strm, -15, libz.zlibVersion(), ffi.sizeof("yomu_z_stream")) ~= 0 then return nil end
    local out = ffi.new("uint8_t[?]", out_size)
    strm.next_in, strm.avail_in = src, src_len
    strm.next_out, strm.avail_out = out, out_size
    libz.inflate(strm, 2) -- Z_SYNC_FLUSH
    local produced = out_size - strm.avail_out
    libz.inflateEnd(strm)
    return ffi.string(out, produced)
end

-- The chunk table of a .dict.dz file (RA extra field of the gzip header).
local function parseChunkTable(m)
    local p = m.ptr
    if m.size < 18 or p[0] ~= 0x1f or p[1] ~= 0x8b or p[2] ~= 8 then return nil end
    local flg = p[3]
    if bit.band(flg, 4) == 0 then return nil end -- FEXTRA is required
    local pos = 10
    local xlen = p[pos] + p[pos + 1] * 256
    pos = pos + 2
    local xend = pos + xlen
    local chlen, chunks
    while pos + 4 <= xend do
        local si1, si2 = p[pos], p[pos + 1]
        local len = p[pos + 2] + p[pos + 3] * 256
        if si1 == 82 and si2 == 65 then -- 'R' 'A'
            local q = pos + 4
            chlen = p[q + 2] + p[q + 3] * 256
            local chcnt = p[q + 4] + p[q + 5] * 256
            chunks = {}
            for i = 0, chcnt - 1 do
                chunks[i + 1] = p[q + 6 + i * 2] + p[q + 7 + i * 2] * 256
            end
        end
        pos = pos + 4 + len
    end
    if not chunks then return nil end
    pos = xend
    if bit.band(flg, 8) ~= 0 then -- FNAME
        while p[pos] ~= 0 do pos = pos + 1 end
        pos = pos + 1
    end
    if bit.band(flg, 16) ~= 0 then -- FCOMMENT
        while p[pos] ~= 0 do pos = pos + 1 end
        pos = pos + 1
    end
    if bit.band(flg, 2) ~= 0 then pos = pos + 2 end -- FHCRC
    local starts, acc = {}, pos
    for i, size in ipairs(chunks) do
        starts[i] = acc
        acc = acc + size
    end
    return { chlen = chlen, chunks = chunks, starts = starts, cache = {}, cache_n = 0 }
end

----------------------------------------------------------------------------

--- A dictionary from its .ifo file (nothing is read yet). Returns nil if it is not a StarDict .ifo.
function StarDict.open(ifo_path)
    local info = readIfo(ifo_path)
    if not info or not info.bookname then return nil end
    local base = ifo_path:gsub("%.ifo$", "")
    return setmetatable({
        name = info.bookname,
        ifo_path = ifo_path,
        base = base,
        id = base,
        info = info,
        wordcount = tonumber(info.wordcount) or 0,
        synwordcount = tonumber(info.synwordcount) or 0,
        offset_bits = tonumber(info.idxoffsetbits) or 32,
        sametypesequence = info.sametypesequence,
    }, StarDict)
end

--- Map the files and get the entry positions. Safe to call again. Returns true or false, reason.
function StarDict:load()
    if self.loaded ~= nil then return self.loaded, self.load_error end
    self.loaded = false
    local idx_path = self.base .. ".idx"
    self.idx = mapFile(idx_path)
    if not self.idx then
        self.load_error = "no uncompressed .idx file"
        return false, self.load_error
    end
    self.idx_extra = self.offset_bits == 64 and 12 or 8
    self.idx_offs, self.idx_n, self.idx_offs_map = loadOffsets(idx_path, self.idx, self.idx_extra, self.wordcount)

    local syn_path = self.base .. ".syn"
    self.syn = mapFile(syn_path)
    if self.syn then
        self.syn_offs, self.syn_n, self.syn_offs_map = loadOffsets(syn_path, self.syn, 4, self.synwordcount)
    end

    local dict_path = self.base .. ".dict"
    self.dict = mapFile(dict_path)
    if not self.dict and zlib_ok then
        self.dict = mapFile(dict_path .. ".dz")
        self.dz = self.dict and parseChunkTable(self.dict)
        if self.dict and not self.dz then
            unmapFile(self.dict)
            self.dict = nil
        end
    end
    if not self.dict then
        self.load_error = "no readable .dict file"
        return false, self.load_error
    end
    self.loaded = true
    return true
end

function StarDict:close()
    unmapFile(self.idx)
    unmapFile(self.syn)
    unmapFile(self.dict)
    unmapFile(self.idx_offs_map)
    unmapFile(self.syn_offs_map)
    self.idx, self.syn, self.dict, self.dz = nil, nil, nil, nil
    self.loaded = nil
end

local function be32(p, o)
    return ((p[o] * 256 + p[o + 1]) * 256 + p[o + 2]) * 256 + p[o + 3]
end

--- Headword, data offset and data size of index entry i (0-based).
function StarDict:entryInfo(i)
    local p = self.idx.ptr
    local o = self.idx_offs[i]
    local word = ffi.string(p + o)
    local q = o + #word + 1
    if self.idx_extra == 12 then
        return word, be32(p, q) * 4294967296 + be32(p, q + 4), be32(p, q + 8)
    end
    return word, be32(p, q), be32(p, q + 4)
end

function StarDict:readRaw(off, size)
    if not self.dz then
        if off + size > self.dict.size then return "" end
        return ffi.string(self.dict.ptr + off, size)
    end
    local dz = self.dz
    local first = math.floor(off / dz.chlen)
    local last = math.floor((off + size - 1) / dz.chlen)
    local parts = {}
    for ci = first, last do
        local data = dz.cache[ci]
        if not data then
            local idx = ci + 1
            if not dz.chunks[idx] then break end
            data = rawInflate(self.dict.ptr + dz.starts[idx], dz.chunks[idx], dz.chlen) or ""
            if dz.cache_n > 64 then dz.cache, dz.cache_n = {}, 0 end
            dz.cache[ci] = data
            dz.cache_n = dz.cache_n + 1
        end
        parts[#parts + 1] = data
    end
    local start = off - first * dz.chlen
    return table.concat(parts):sub(start + 1, start + size)
end

--- The definition of index entry i (0-based): text, type character.
function StarDict:definition(i)
    local _, off, size = self:entryInfo(i)
    local data = self:readRaw(off, size)
    local sts = self.sametypesequence
    if sts and #sts == 1 then return data, sts end
    if not sts then
        -- each field starts with its type character: take the first text field
        local rest = data:sub(2)
        local z = rest:find("\0", 1, true)
        return z and rest:sub(1, z - 1) or rest, data:sub(1, 1)
    end
    -- several types: the first field ends at a NUL
    local z = data:find("\0", 1, true)
    return z and data:sub(1, z - 1) or data, sts:sub(1, 1)
end

--[[--
Exact lookup. Returns a list of { index = i, syn = bool } (0-based entry
numbers): entries with that headword first, then entries reached through a
synonym.
]]
function StarDict:lookup(word)
    local res = {}
    if not self.loaded then return res end
    local seen = {}
    local first, last = equalRange(self.idx_offs, self.idx_n, self.idx.ptr, word)
    for i = first, last - 1 do
        seen[i] = true
        res[#res + 1] = { index = i, syn = false }
    end
    if self.syn then
        local sp = self.syn.ptr
        local sfirst, slast = equalRange(self.syn_offs, self.syn_n, sp, word)
        for s = sfirst, slast - 1 do
            local i = be32(sp, self.syn_offs[s] + #word + 1)
            if not seen[i] and i < self.idx_n then
                seen[i] = true
                res[#res + 1] = { index = i, syn = true }
            end
        end
    end
    return res
end

-- Does any entry of an index start with the key?
local function anyPrefix(offs, n, p, key)
    local klen = #key
    local kp = ffi.cast(u8p, key)
    local lo = lowerBound(offs, n, p, kp, klen)
    local function lower(c) return (c >= 65 and c <= 90) and c + 32 or c end
    -- entries sharing the prefix without regard to case follow each other from lo
    while lo < n do
        local q = p + offs[lo]
        for i = 0, klen - 1 do
            if lower(q[i]) ~= lower(kp[i]) then return false end
        end
        if C.memcmp(q, kp, klen) == 0 then return true end
        lo = lo + 1
    end
    return false
end

--- Does any headword or synonym begin with this prefix?
function StarDict:hasPrefix(prefix)
    if not self.loaded then return false end
    if anyPrefix(self.idx_offs, self.idx_n, self.idx.ptr, prefix) then return true end
    return self.syn ~= nil and anyPrefix(self.syn_offs, self.syn_n, self.syn.ptr, prefix)
end

--- All .ifo files below a folder.
function StarDict.findIfos(path, out)
    out = out or {}
    local lfs = require("libs/libkoreader-lfs")
    local ok, iter, dir_obj = pcall(lfs.dir, path)
    if not ok then return out end
    for name in iter, dir_obj do
        if name ~= "." and name ~= ".." and name ~= "res" then
            local full = path .. "/" .. name
            local mode = lfs.attributes(full, "mode")
            if mode == "directory" then
                StarDict.findIfos(full, out)
            elseif mode == "file" and name:match("%.ifo$") then
                out[#out + 1] = full
            end
        end
    end
    table.sort(out)
    return out
end

return StarDict
