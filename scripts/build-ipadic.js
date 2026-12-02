#!/usr/bin/env node
/*
Builds yomu.koplugin/data/ipadic.dat, the dictionary of Yomu's tokenizer
(yomu/tokenizer.lua), from the kuromoji.js IPADIC dictionary shipped with
japaneseFuriganaGenerator (see the Third-party section of README.md).

Every dictionary entry keeps what the plugin needs to analyse a sentence:
connection ids and cost (to find the best tokenization, exactly like
kuromoji), part of speech and conjugation, the dictionary form, the reading,
and its furigana. The furigana of an entry is computed here with the
generator's own code (wanakana.toHiragana + splitToken from scripts/index.js),
so the plugin shows exactly the ruby the generator shows.

usage: node build-ipadic.js <japaneseFuriganaGenerator dir> <output file> [word-levels.dat]

With word-levels.dat (from build-word-levels.js) the kana spellings in sections
11 and 12 know how common their word is; build that file first.

File layout (little-endian), all sections 4-byte aligned:
  "YOMUDIC2", uint32 section count, then per section: uint32 offset, uint32 size
   0 base     int32[]   double-array trie BASE (kuromoji format)
   1 check    int32[]   double-array trie CHECK
   2 tokens   20 bytes per entry (entry k = kuromoji token_info_id 10*k):
                int16 left_id, int16 right_id, int16 cost, uint16 feature id,
                uint32 ruby    offset in strings (0: no ruby),
                uint32 base    offset in strings (0: same as the surface),
                uint32 reading offset in strings (0: the surface itself, or
                               the ruby pieces joined, when that is the reading)
   3 mapidx   int32[]   trie value -> offset (in int32s) into mapdata, -1 if none
   4 mapdata  int32[]   count, token index…
   5 cc       int16[]   forward dim, backward dim, matrix[fwd][bwd]
   6 strings            NUL-terminated UTF-8 (offset 0 is an empty string)
   7 charcat  uint8[65536] character class id of every UCS-2 code point
   8 classes  12 bytes per class: uint8 invoke, uint8 group, uint16 0,
                uint32 name offset in strings, int32 offset into mapdata (unknown entries)
   9 unk      unknown-word entries, same 20-byte layout as tokens
  10 features uint32[]  per feature id: offset in strings of
                "pos,pos1,pos2,pos3,conjugation type,conjugation form"
  11 xkeys    12 bytes per kana spelling, sorted by the bytes of the spelling:
                uint32 offset of the spelling in strings, uint32 first entry
                in xtokens, uint32 number of entries
  12 xtokens  20 bytes per entry: int16 left_id, int16 right_id, int16 cost,
                uint16 feature id, uint32 base (dictionary form in kana, 0:
                same as the spelling), uint32 the dictionary form with kanji,
                uint8 rank (1 most common … 60, 0 not marked as common),
                uint8 JLPT level (5 … 1, 0 none), uint8 flags (1: IPADIC has
                another word with this kana spelling), uint8 0

Ruby strings: pieces separated by \x1f; a piece is either plain text or
"base\x1ereading". Readings are stored in hiragana.

Sections 11 and 12 are not part of kuromoji: they hold the kana spellings of
words that IPADIC only has with kanji (頭 → あたま). Texts for children and
learners write many such words in kana, where plain IPADIC cuts them into pieces
(あ + たま). The plugin offers them to the lattice at a higher cost when it
analyses a sentence, but never when it only needs the furigana that
japaneseFuriganaGenerator shows.
*/
"use strict";
const fs = require("fs");
const path = require("path");
const zlib = require("zlib");

const [genDir, outFile, levelsFile] = process.argv.slice(2);
if (!genDir || !outFile) {
    console.error("usage: node build-ipadic.js <japaneseFuriganaGenerator dir> <output file> [word-levels.dat]");
    process.exit(1);
}
const scripts = path.join(genDir, "scripts");
const dictDir = path.join(scripts, "kuromoji", "dict");
const wanakana = require(path.resolve(scripts, "wanakana.min.js"));
const indexSrc = fs.readFileSync(path.join(scripts, "index.js"), "utf8");
const splitToken = new Function("wanakana",
    indexSrc.slice(0, indexSrc.indexOf("function generateFurigana")) + "; return splitToken;")(wanakana);

const load = (name) => zlib.gunzipSync(fs.readFileSync(path.join(dictDir, name + ".dat.gz")));
const i32 = (b) => new Int32Array(b.buffer, b.byteOffset, b.byteLength >> 2);

// --- trie: trim the unused tail
const base = i32(load("base"));
const check = i32(load("check"));
let n = check.length;
while (n > 1 && check[n - 1] < 0) n--;
const baseOut = Buffer.from(base.buffer, base.byteOffset, n * 4);
const checkOut = Buffer.from(check.buffer, check.byteOffset, n * 4);

// --- strings
const strParts = [Buffer.from([0])];
let strLen = 1;
const strIndex = new Map();
function addString(s) {
    if (s === "") return 0;
    if (strIndex.has(s)) return strIndex.get(s);
    const b = Buffer.from(s + "\0", "utf8");
    const off = strLen;
    strParts.push(b);
    strLen += b.length;
    strIndex.set(s, off);
    return off;
}

function readCString(buf, off) {
    let e = off;
    while (e < buf.length && buf[e] !== 0) e++;
    return buf.toString("utf8", off, e);
}

// Same decision as generateFurigana() in index.js.
function rubyOf(surface, reading) {
    if (reading === undefined || reading === "") return "";
    const hira = wanakana.toHiragana(reading);
    if (surface === hira || surface === reading) return "";
    const html = splitToken(surface, hira);
    const pieces = [];
    const re = /<ruby>(.*?)<rt>(.*?)<\/rt><\/ruby>|([^<]+)/g;
    let m;
    while ((m = re.exec(html))) {
        if (m[3] !== undefined) pieces.push(m[3]);
        else pieces.push(m[1] + "\x1e" + m[2]);
    }
    return pieces.join("\x1f");
}

// What the plugin gets when it joins the ruby pieces (or takes the surface).
function readingFromRuby(surface, ruby) {
    if (ruby === "") return surface;
    return ruby.split("\x1f").map((p) => {
        const i = p.indexOf("\x1e");
        return i < 0 ? p : p.slice(i + 1);
    }).join("");
}

// Katakana -> hiragana, leaving ー and everything else alone (the reading the plugin compares with).
function kataToHira(s) {
    let out = "";
    for (const ch of s) {
        const cp = ch.codePointAt(0);
        out += (cp >= 0x30a1 && cp <= 0x30f6) ? String.fromCodePoint(cp - 0x60) : ch;
    }
    return out;
}

// --- features
const featIndex = new Map();
const featList = [];
function featureId(f) {
    const key = f.join(",");
    let id = featIndex.get(key);
    if (id === undefined) {
        id = featList.length;
        if (id > 65535) throw new Error("too many feature tuples");
        featIndex.set(key, id);
        featList.push(key);
    }
    return id;
}

const REC = 20;
let explicitReadings = 0;
const knownEntries = []; // { surface, left, right, cost, feat, f, reading }

// --- token entries
function convertTokens(tid, pos, known) {
    const count = Math.floor(tid.length / 10);
    const out = Buffer.alloc(count * REC);
    let used = 0;
    for (let k = 0; k < count; k++) {
        const o = k * 10;
        const left = tid.readInt16LE(o), right = tid.readInt16LE(o + 2), cost = tid.readInt16LE(o + 4);
        const posId = tid.readInt32LE(o + 6);
        // the buffers are zero-padded
        if (left === 0 && right === 0 && cost === 0 && posId === 0 && k > 0) continue;
        const f = readCString(pos, posId).split(",");
        // f: surface (or class name), pos ×4, conjugation type, form, base form, reading, pronunciation
        const w = k * REC;
        out.writeInt16LE(left, w);
        out.writeInt16LE(right, w + 2);
        out.writeInt16LE(cost, w + 4);
        out.writeUInt16LE(featureId(f.slice(1, 7)), w + 6);
        if (known) {
            const surface = f[0];
            const ruby = rubyOf(surface, f[8]);
            out.writeUInt32LE(addString(ruby), w + 8);
            const baseForm = f[7];
            out.writeUInt32LE((baseForm && baseForm !== "*" && baseForm !== surface) ? addString(baseForm) : 0, w + 12);
            const reading = f[8] ? kataToHira(f[8]) : "";
            if (reading !== "" && reading !== kataToHira(readingFromRuby(surface, ruby))) {
                out.writeUInt32LE(addString(reading), w + 16);
                explicitReadings++;
            }
            knownEntries.push({ surface, left, right, cost, feat: out.readUInt16LE(w + 6), f, reading });
        }
        used = k + 1;
    }
    return out.subarray(0, used * REC);
}

function convertMap(buf) {
    // int32 key count, then (key, n, values…)*, zero padded
    const idx = new Map();
    let p = 4, maxKey = -1;
    while (p + 8 <= buf.length) {
        const key = buf.readInt32LE(p), cnt = buf.readInt32LE(p + 4);
        p += 8;
        if (cnt === 0) continue;
        const vals = [];
        for (let i = 0; i < cnt; i++) { vals.push(buf.readInt32LE(p)); p += 4; }
        // kuromoji appends to the existing list when a key repeats
        if (idx.has(key)) idx.get(key).push(...vals); else idx.set(key, vals);
        if (key > maxKey) maxKey = key;
    }
    return { idx, maxKey };
}

const tid = load("tid"), tidPos = load("tid_pos"), tidMap = load("tid_map");
const unk = load("unk"), unkPos = load("unk_pos"), unkMap = load("unk_map");
const unkChar = load("unk_char"), unkInvoke = load("unk_invoke");
const cc = load("cc");

const tokens = convertTokens(tid, tidPos, true);
const unkTokens = convertTokens(unk, unkPos, false);

const mapData = [];
const known = convertMap(tidMap);
const mapIdx = new Int32Array(known.maxKey + 1).fill(-1);
for (const [key, vals] of known.idx) {
    mapIdx[key] = mapData.length;
    mapData.push(vals.length);
    for (const v of vals) {
        if (v % 10 !== 0) throw new Error("unexpected token id " + v);
        mapData.push(v / 10);
    }
}

// character classes (InvokeDefinitionMap: uint8 invoke, uint8 group, int32 max length, string)
const unknownMap = convertMap(unkMap);
const classes = [];
{
    let p = 0;
    while (p + 1 < unkInvoke.length) {
        const invoke = unkInvoke[p], group = unkInvoke[p + 1];
        p += 2 + 4;
        const name = readCString(unkInvoke, p);
        p += Buffer.byteLength(name, "utf8") + 1;
        if (name === "") break;
        classes.push({ invoke, group, name });
    }
}
const classBuf = Buffer.alloc(classes.length * 12);
classes.forEach((c, id) => {
    let off = -1;
    const vals = unknownMap.idx.get(id);
    if (vals) {
        off = mapData.length;
        mapData.push(vals.length);
        for (const v of vals) mapData.push(v / 10);
    }
    classBuf[id * 12] = c.invoke;
    classBuf[id * 12 + 1] = c.group;
    classBuf.writeUInt32LE(addString(c.name), id * 12 + 4);
    classBuf.writeInt32LE(off, id * 12 + 8);
});

const ccDims = [cc.readInt16LE(0), cc.readInt16LE(2)];
const ccOut = cc.subarray(0, (ccDims[0] * ccDims[1] + 2) * 2);

// --- kana spellings of words IPADIC only has with kanji

// How common a word is: word-levels.dat, see build-word-levels.js.
let levels = null;
if (levelsFile) {
    const buf = fs.readFileSync(levelsFile);
    if (buf.toString("ascii", 0, 8) !== "YOMULVL1") throw new Error("not a word level table: " + levelsFile);
    levels = { buf, n: buf.readUInt32LE(8) };
}
function levelHash(str) {
    const bytes = Buffer.from(str, "utf8");
    let h1 = 0x811c9dc5, h2 = 5381;
    for (const b of bytes) {
        h1 = Math.imul(h1 ^ b, 16777619) >>> 0;
        h2 = (Math.imul(h2, 33) + b) >>> 0;
    }
    return [h1, h2];
}
// [rank, jlpt] of a key of the level table, or null
function levelOf(key) {
    if (!levels) return null;
    const [h1, h2] = levelHash(key);
    let lo = 0, hi = levels.n - 1;
    while (lo <= hi) {
        const mid = (lo + hi) >> 1, o = 12 + mid * 12;
        const m1 = levels.buf.readUInt32LE(o), m2 = levels.buf.readUInt32LE(o + 4);
        if (m1 === h1 && m2 === h2) return [levels.buf[o + 8], levels.buf[o + 9]];
        if (m1 < h1 || (m1 === h1 && m2 < h2)) lo = mid + 1; else hi = mid - 1;
    }
    return null;
}
// the word as a whole, else this way of writing it
function wordLevel(spelling, reading) {
    return levelOf("=" + spelling + "\t" + reading) || levelOf(spelling + "\t" + reading) || [0, 0];
}

const HAS_KANJI = /[㐀-䶿一-鿿々〆]/;
const ALL_HIRAGANA = /^[ぁ-ゖー]+$/;
const NOUN_KINDS = new Set(["一般", "サ変接続", "形容動詞語幹", "副詞可能", "ナイ形容詞語幹", "代名詞"]);
function eligible(f) {
    const pos = f[1], pos1 = f[2];
    if (pos === "名詞") return NOUN_KINDS.has(pos1);
    if (pos === "動詞" || pos === "形容詞") return pos1 === "自立";
    return pos === "副詞" || pos === "連体詞" || pos === "接続詞" || pos === "感動詞";
}
// kana surfaces IPADIC has already, with the connection ids they have there
const existing = new Map();
// readings of dictionary forms: "base\0conjugation type" -> [reading…]
const baseReadings = new Map();
for (const e of knownEntries) {
    if (!HAS_KANJI.test(e.surface)) {
        let ids = existing.get(e.surface);
        if (!ids) existing.set(e.surface, ids = new Set());
        ids.add(e.left);
    }
    if (e.f[5] !== "*" && e.f[0] === e.f[7] && e.reading) {
        const key = e.f[7] + "\0" + e.f[5];
        let list = baseReadings.get(key);
        if (!list) baseReadings.set(key, list = []);
        if (!list.includes(e.reading)) list.push(e.reading);
    }
}
function commonPrefix(a, b) {
    let n = 0;
    while (n < a.length && n < b.length && a[n] === b[n]) n++;
    return n;
}
// rank 0 means "not marked as common": worse than any rank
const betterLevel = (a, b) => {
    const ra = a.rank || 999, rb = b.rank || 999;
    if (a.jlpt !== b.jlpt) return a.jlpt > b.jlpt;
    return ra < rb;
};
const extras = new Map(); // "kana\0left\0right\0feat" -> entry
let extraSkippedBase = 0;
for (const e of knownEntries) {
    if (!eligible(e.f) || !HAS_KANJI.test(e.surface) || !e.reading) continue;
    const kana = e.reading;
    if (!ALL_HIRAGANA.test(kana) || [...kana].length < 2) continue;
    const ids = existing.get(kana);
    if (ids && ids.has(e.left)) continue;
    let base = kana;
    if (e.f[5] !== "*") {
        const candidates = baseReadings.get(e.f[7] + "\0" + e.f[5]);
        if (!candidates) { extraSkippedBase++; continue; }
        base = candidates[0];
        let best = -1;
        for (const c of candidates) {
            const n = commonPrefix(c, kana);
            if (n > best) { best = n; base = c; }
        }
    }
    const [rank, jlpt] = wordLevel(e.f[7], base);
    const key = kana + "\0" + e.left + "\0" + e.right + "\0" + e.feat;
    const cur = extras.get(key);
    if (!cur) {
        extras.set(key, { kana, left: e.left, right: e.right, cost: e.cost, feat: e.feat, base, orig: e.f[7],
            rank, jlpt, collides: !!ids });
    } else {
        // several words are spelled like this in kana: the connection cost of
        // the cheapest one, and the name and level of the most common one
        if (e.cost < cur.cost) cur.cost = e.cost;
        if (betterLevel({ rank, jlpt }, cur)) {
            cur.rank = rank; cur.jlpt = jlpt; cur.orig = e.f[7]; cur.base = base;
        }
    }
}
const byKana = new Map();
for (const x of extras.values()) {
    let list = byKana.get(x.kana);
    if (!list) byKana.set(x.kana, list = []);
    list.push(x);
}
const XREC = 20;
const xkeysSorted = [...byKana.keys()].map((k) => ({ k, b: Buffer.from(k, "utf8") }))
    .sort((a, b) => Buffer.compare(a.b, b.b));
const xkeysBuf = Buffer.alloc(xkeysSorted.length * 12);
const xtokParts = [];
let xcount = 0, xcommon = 0;
xkeysSorted.forEach(({ k }, i) => {
    const list = byKana.get(k).sort((a, b) => a.cost - b.cost);
    xkeysBuf.writeUInt32LE(addString(k), i * 12);
    xkeysBuf.writeUInt32LE(xcount, i * 12 + 4);
    xkeysBuf.writeUInt32LE(list.length, i * 12 + 8);
    for (const x of list) {
        const b = Buffer.alloc(XREC);
        b.writeInt16LE(x.left, 0);
        b.writeInt16LE(x.right, 2);
        b.writeInt16LE(x.cost, 4);
        b.writeUInt16LE(x.feat, 6);
        b.writeUInt32LE(x.base !== x.kana ? addString(x.base) : 0, 8);
        b.writeUInt32LE(addString(x.orig), 12);
        b[16] = x.rank;
        b[17] = x.jlpt;
        b[18] = x.collides ? 1 : 0;
        xtokParts.push(b);
        xcount++;
        if (x.rank || x.jlpt) xcommon++;
    }
});
const xtokBuf = Buffer.concat(xtokParts);

const featBuf = Buffer.alloc(featList.length * 4);
featList.forEach((f, id) => featBuf.writeUInt32LE(addString(f), id * 4));

const sections = [
    baseOut, checkOut, tokens,
    Buffer.from(mapIdx.buffer), Buffer.from(Int32Array.from(mapData).buffer),
    ccOut, Buffer.concat(strParts), unkChar.subarray(0, 65536), classBuf, unkTokens, featBuf,
    xkeysBuf, xtokBuf,
];
const headerSize = 8 + 4 + sections.length * 8;
const header = Buffer.alloc(headerSize);
header.write("YOMUDIC2", 0, "ascii");
header.writeUInt32LE(sections.length, 8);
const chunks = [header];
let off = headerSize;
sections.forEach((s, i) => {
    const pad = (4 - (off % 4)) % 4;
    if (pad) { chunks.push(Buffer.alloc(pad)); off += pad; }
    header.writeUInt32LE(off, 12 + i * 8);
    header.writeUInt32LE(s.length, 16 + i * 8);
    chunks.push(s);
    off += s.length;
});
fs.mkdirSync(path.dirname(outFile), { recursive: true });
fs.writeFileSync(outFile, Buffer.concat(chunks));
console.log(`wrote ${outFile}: ${off} bytes, trie ${n}, tokens ${tokens.length / REC}, ` +
    `unknown ${unkTokens.length / REC}, features ${featList.length}, explicit readings ${explicitReadings}, ` +
    `strings ${strLen}, classes ${classes.map(c => c.name).join(" ")}, cc ${ccDims.join("x")}, ` +
    `kana spellings ${xkeysSorted.length} (${xcount} entries, ${xcommon} of common words` +
    `${levels ? "" : ": no word-levels.dat given"}, ${extraSkippedBase} without a dictionary form)`);
