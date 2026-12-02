#!/usr/bin/env node
/*
Builds yomu.koplugin/data/word-levels.dat: how common a word is, and its JLPT
level. Yomu uses it to choose between dictionary entries that are read the
same (はなす: 話す / 離す / 放す), and to decide which words a reader of a given
level probably knows already.

Sources:
  * JMdict_e.gz (https://www.edrdg.org/jmdict/j_jmdict.html, CC BY-SA 4.0):
    the priority tags of every spelling and reading (news1/2 and nfXX from a
    newspaper word frequency list, ichi1/2, spec1/2, gai1/2).
  * JLPT vocabulary lists n5.csv … n1.csv with the columns
    expression,reading,meaning,tags,guid, as in jlpt-word-list (MIT; see the
    Third-party section of README.md).

usage: node build-word-levels.js <JMdict_e.gz> <folder with n1.csv … n5.csv> <output file>

File layout (little-endian):
  "YOMULVL1", uint32 record count, then 12-byte records sorted by (h1, h2):
    uint32 h1, uint32 h2   two hashes (FNV-1a, djb2) of a key:
                           "spelling\treading" for one way of writing a word,
                           "=first spelling\treading" for the word as a whole
                           (the spelling is empty for words without kanji)
    uint8  rank            1 (most common) … 48 from the frequency list, 50
                           and 60 for words only marked as common, 0 unknown
    uint8  jlpt            5 (N5, easiest) … 1 (N1), 0 not in the lists
    uint16 0
*/
"use strict";
const fs = require("fs");
const path = require("path");
const zlib = require("zlib");

const [jmdictFile, jlptDir, outFile] = process.argv.slice(2);
if (!jmdictFile || !jlptDir || !outFile) {
    console.error("usage: node build-word-levels.js <JMdict_e.gz> <folder with n1.csv … n5.csv> <output file>");
    process.exit(1);
}

function hash(s) {
    const bytes = Buffer.from(s, "utf8");
    let h1 = 0x811c9dc5, h2 = 5381;
    for (const b of bytes) {
        h1 = Math.imul(h1 ^ b, 16777619) >>> 0;
        h2 = (Math.imul(h2, 33) + b) >>> 0;
    }
    return [h1, h2];
}

function rankOf(tags) {
    let rank = 0;
    const better = (r) => { if (rank === 0 || r < rank) rank = r; };
    for (const t of tags) {
        const m = /^nf(\d\d)$/.exec(t);
        if (m) better(parseInt(m[1], 10));
        else if (t === "news1" || t === "ichi1" || t === "spec1" || t === "gai1") better(50);
        else if (t === "news2" || t === "ichi2" || t === "spec2" || t === "gai2") better(60);
    }
    return rank;
}
const bestRank = (a, b) => (a === 0 ? b : b === 0 ? a : Math.min(a, b));

// --- JLPT lists: (expression, reading) -> level; the easiest level wins
function parseCsvLine(line) {
    const out = [];
    let cur = "", quoted = false;
    for (let i = 0; i < line.length; i++) {
        const c = line[i];
        if (quoted) {
            if (c === '"' && line[i + 1] === '"') { cur += '"'; i++; }
            else if (c === '"') quoted = false;
            else cur += c;
        } else if (c === '"') quoted = true;
        else if (c === ",") { out.push(cur); cur = ""; }
        else cur += c;
    }
    out.push(cur);
    return out;
}
const jlpt = new Map();        // "expression\treading" -> level
const jlptKana = new Map();    // reading -> { level, meaning }, for words listed in kana
for (let level = 1; level <= 5; level++) {
    const file = path.join(jlptDir, `n${level}.csv`);
    const lines = fs.readFileSync(file, "utf8").split(/\r?\n/).slice(1);
    for (const line of lines) {
        if (!line.trim()) continue;
        const [expression, reading, meaning] = parseCsvLine(line);
        if (!expression || !reading) continue;
        // "お土産; 御土産"-style alternatives and "～" placeholders
        for (let e of expression.split(/[;；・\/]/)) {
            e = e.replace(/[～〜~（）()]/g, "").trim();
            const r = reading.replace(/[～〜~（）()]/g, "").split(/[;；・\/]/)[0].trim();
            if (!e || !r) continue;
            const key = e + "\t" + r;
            if (!jlpt.has(key) || jlpt.get(key) < level) jlpt.set(key, level);
            if (e === r) {
                const cur = jlptKana.get(r);
                if (!cur || cur.level < level) jlptKana.set(r, { level, meaning: meaning || "" });
                else if (cur.level === level) cur.meaning += "; " + (meaning || "");
            }
        }
    }
}

// --- JMdict
const jmdict = zlib.gunzipSync(fs.readFileSync(jmdictFile)).toString("utf8");
const records = new Map(); // key string -> { rank, jlpt }
function put(key, rank, level) {
    if (rank === 0 && level === 0) return;
    const cur = records.get(key);
    if (cur) {
        cur.rank = bestRank(cur.rank, rank);
        cur.jlpt = Math.max(cur.jlpt, level);
    } else {
        records.set(key, { rank, jlpt: level });
    }
}
let entries = 0, matchedJlpt = new Set();
// Words the lists give in kana (なる, ある, かける…) can be several dictionary
// entries read alike: { reading -> [ { key, glosses } ] }. The entry whose
// meaning is the one in the list gets the level.
const kanaCandidates = new Map();
const entryRe = /<entry>([\s\S]*?)<\/entry>/g;
let m;
while ((m = entryRe.exec(jmdict))) {
    entries++;
    const body = m[1];
    const kanji = [];
    for (const k of body.matchAll(/<k_ele>([\s\S]*?)<\/k_ele>/g)) {
        kanji.push({
            text: /<keb>(.*?)<\/keb>/.exec(k[1])[1],
            rank: rankOf([...k[1].matchAll(/<ke_pri>(.*?)<\/ke_pri>/g)].map((x) => x[1])),
        });
    }
    const readings = [];
    for (const r of body.matchAll(/<r_ele>([\s\S]*?)<\/r_ele>/g)) {
        readings.push({
            text: /<reb>(.*?)<\/reb>/.exec(r[1])[1],
            rank: rankOf([...r[1].matchAll(/<re_pri>(.*?)<\/re_pri>/g)].map((x) => x[1])),
            restr: [...r[1].matchAll(/<re_restr>(.*?)<\/re_restr>/g)].map((x) => x[1]),
            nokanji: r[1].includes("<re_nokanji"),
        });
    }
    const usuallyKana = body.includes("&uk;");
    // the word as a whole: as common as its most common spelling or reading
    const head = kanji.length > 0 ? kanji[0].text : "";
    let wordRank = 0;
    for (const k of kanji) wordRank = bestRank(wordRank, k.rank);
    for (const r of readings) wordRank = bestRank(wordRank, r.rank);
    for (const r of readings) {
        let wordLevel = 0;
        for (const k of kanji) {
            if (r.nokanji) continue;
            if (r.restr.length > 0 && !r.restr.includes(k.text)) continue;
            // "spelling\treading": one way of writing and reading the word. It
            // is as common as its own tags say: an untagged spelling of a
            // common word is not common itself, and neither is an untagged
            // reading of a common spelling (二人 is ふたり; ににん is rare).
            const key = k.text + "\t" + r.text;
            const level = jlpt.get(key) || 0;
            if (level) matchedJlpt.add(key);
            wordLevel = Math.max(wordLevel, level);
            put(key, (k.rank === 0 || r.rank === 0) ? 0 : bestRank(k.rank, r.rank), level);
        }
        // "=first spelling\treading": the word as a whole (used for text in kana)
        const wordKey = "=" + head + "\t" + r.text;
        put(wordKey, wordRank, wordLevel);
        // words listed in kana (ある, する, これ…): decided below
        if ((kanji.length === 0 || usuallyKana || r.nokanji) && jlptKana.has(r.text)) {
            let list = kanaCandidates.get(r.text);
            if (!list) kanaCandidates.set(r.text, list = []);
            list.push({
                key: wordKey,
                glosses: [...body.matchAll(/<gloss[^>]*>(.*?)<\/gloss>/g)].map((x) => x[1].toLowerCase()).join("; "),
            });
        }
    }
}
const STOP = new Set(["to", "a", "an", "the", "of", "in", "on", "at", "be", "is", "and", "or", "for", "with", "by",
    "one", "one's", "something", "someone", "etc", "e.g", "esp"]);
const wordsOf = (text) => text.toLowerCase().replace(/[^a-z' -]/g, " ").split(/\s+/)
    .filter((w) => w.length > 1 && !STOP.has(w));
let ambiguousKana = 0;
for (const [reading, list] of kanaCandidates) {
    const { level, meaning } = jlptKana.get(reading);
    matchedJlpt.add(reading + "\t" + reading);
    let chosen = list;
    if (list.length > 1) {
        const want = wordsOf(meaning);
        const scored = list.map((c) => {
            const have = new Set(wordsOf(c.glosses));
            return { c, score: want.filter((w) => have.has(w)).length };
        });
        const best = Math.max(...scored.map((x) => x.score));
        if (best > 0) chosen = scored.filter((x) => x.score === best).map((x) => x.c);
        else ambiguousKana++;
    }
    for (const c of chosen) put(c.key, 0, level);
}

const list = [...records.entries()].map(([key, v]) => {
    const [h1, h2] = hash(key);
    return { h1, h2, rank: v.rank, jlpt: v.jlpt, key };
});
list.sort((a, b) => (a.h1 - b.h1) || (a.h2 - b.h2));
let collisions = 0;
for (let i = 1; i < list.length; i++) {
    if (list[i].h1 === list[i - 1].h1 && list[i].h2 === list[i - 1].h2) collisions++;
}
const out = Buffer.alloc(12 + list.length * 12);
out.write("YOMULVL1", 0, "ascii");
out.writeUInt32LE(list.length, 8);
list.forEach((r, i) => {
    const o = 12 + i * 12;
    out.writeUInt32LE(r.h1, o);
    out.writeUInt32LE(r.h2, o + 4);
    out[o + 8] = r.rank;
    out[o + 9] = r.jlpt;
});
fs.mkdirSync(path.dirname(outFile), { recursive: true });
fs.writeFileSync(outFile, out);
console.log(`wrote ${outFile}: ${out.length} bytes, ${list.length} records from ${entries} JMdict entries; ` +
    `JLPT words matched: ${matchedJlpt.size} of ${jlpt.size} (${ambiguousKana} kana words left with several entries); ` +
    `hash collisions: ${collisions}`);
