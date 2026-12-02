# reader-for-japanese

A plugin for [KOReader](https://github.com/koreader/koreader) that helps you read Japanese books one sentence at a time, with word and grammar help on the page. Inside KOReader the plugin is called Yomu (読む).

## What it does

- One button moves to the next sentence. The other explains the current sentence with cards on the page: first the words you do not know yet and a translation, then the sentence phrase by phrase, then every word.
- It remembers which words you look up and which you stop asking about, so the help gets shorter as you read. At the end of a chapter it shows how the chapter went.
- It shows furigana on the page (only while a card is open, for unknown words, always, or never) and follows the book's own furigana where the book prints some.
- It splits sentences into words with its own tokenizer, a Lua port of [kuromoji.js](https://github.com/takuyaa/kuromoji.js) that runs on the [IPADIC](https://github.com/taku910/mecab/tree/master/mecab-ipadic) dictionary, and looks words up in [StarDict](https://github.com/huzheng001/stardict-3) dictionaries such as [JMdict](https://www.edrdg.org/jmdict/j_jmdict.html).
- It works with books with flowing text, not with scanned pages or comics.

Most of the code is MIT. `src/yomu.koplugin/yomu/tokenizer.lua` is a port of kuromoji.js and stays under Apache-2.0; its license, copyright and notice files are next to it.

Layout:

```text
src/yomu.koplugin/   the plugin (copy this folder into KOReader's plugins/ folder)
scripts/             data builders and the Android APK build
patches/             optional KOReader patch: Yomu at the top of the Search menu
```

## Requirements

- KOReader on your device.
- Node.js to build the data files.
- A checkout of [japaneseFuriganaGenerator](https://github.com/christopherball/japaneseFuriganaGenerator). The tokenizer dictionary is built from the kuromoji.js IPADIC dictionary it ships, and the furigana with its code and its copy of [WanaKana](https://github.com/WaniKani/WanaKana). Nothing from it is copied into this repository.
- Optional, for word frequency and JLPT levels: `JMdict_e.gz` from the JMdict project and the CSV files `n1.csv` to `n5.csv` of [jlpt-word-list](https://github.com/elzup/jlpt-word-list).
- Optional, for JMdict StarDict files without part-of-speech lines: a KOReader build or installation with its LuaJIT.
- StarDict dictionaries for the meanings: JMdict for words; [JMnedict](https://www.edrdg.org/enamdict/enamdict_doc.html) for names, [KANJIDIC2](https://www.edrdg.org/wiki/index.php/KANJIDIC_Project) for kanji and grammar dictionaries are optional.
- For the Android APK: [Docker](https://github.com/moby/moby) (your user in the `docker` group), Git and a KOReader source checkout.

## Install

The repository contains code only. Build the data files from the public sources into `src/yomu.koplugin/data/`:

```sh
mkdir -p src/yomu.koplugin/data
# optional: word frequency and JLPT level
node scripts/build-word-levels.js /path/to/JMdict_e.gz /path/to/jlpt-csv src/yomu.koplugin/data/word-levels.dat
# required: the tokenizer dictionary
node scripts/build-ipadic.js /path/to/japaneseFuriganaGenerator src/yomu.koplugin/data/ipadic.dat
# or, if you built word-levels.dat above, use this instead so that kana spellings know how common their word is
node scripts/build-ipadic.js /path/to/japaneseFuriganaGenerator src/yomu.koplugin/data/ipadic.dat src/yomu.koplugin/data/word-levels.dat
# optional: parts of speech for JMdict StarDict files without them, with KOReader's LuaJIT
cd /path/to/koreader && ./luajit /path/to/reader-for-japanese/scripts/build-jmdict-pos.lua /path/to/JMdict.ifo
```

The built files contain data from IPADIC, JMdict and jlpt-word-list and keep their licenses (see Third-party).

Then:

1. Copy `src/yomu.koplugin/` into KOReader's `plugins/` folder.
2. Put StarDict dictionaries into `koreader/data/dict/`, one folder each.
3. Optional: apply `patches/reader_menu_order.patch` to a KOReader source checkout to put Yomu at the top of the Search menu. The patch changes a KOReader file and is AGPL-3.0-only like KOReader (see `patches/README.md`).

### Android APK

```sh
git clone https://github.com/koreader/koreader.git ../koreader
scripts/build-apk.sh ../koreader          # arm64; also: arm, x86, x86_64
```

This copies the plugin into the KOReader checkout, builds the tokenizer dictionary if it is missing, applies the menu patch and builds KOReader in its own Docker image. The APK is KOReader with the plugin inside, so it is AGPL-3.0-only as a whole. It is signed with a debug key, so uninstall the official KOReader app first. Your `/sdcard/koreader` files are kept.

## Usage

1. Open a Japanese book. The settings are under *Search → Yomu: read Japanese* (with the patch at the top of the Search menu, without it at the end).
2. Press the forward page-turn button to go to the next sentence and the back button to explain the current one (the default "Quick" layout). Other button layouts, touch actions, the cards and their order are in the same menu.
3. Tap a word in a card for its dictionary entry; hold it to mark it as known (or unknown again).

## Configuration

- All plugin settings are in the KOReader menu (*Search → Yomu: read Japanese*).
- `src/yomu.koplugin/data/`: `ipadic.dat` is required; `word-levels.dat` and `jmdict-pos.dat` are optional.
- Dictionaries are read from KOReader's dictionary folder (`koreader/data/dict/`), the same place KOReader's own dictionary lookup uses.
- Your own cards go into `koreader/yomu_cards/`. The reading log and the known words are kept in `koreader/settings/yomu.sqlite3`.
- Translation uses the translation service set in KOReader (*Search → Settings → Translation settings*). When a card shows a translation, the sentence is sent to that service; with "Fetch the next sentences ahead while online" the next few sentences are sent too. Both can be turned off in the plugin settings.
- `scripts/build-apk.sh <koreader-checkout> [arch]`: `arch` is `arm64` (default), `arm`, `x86` or `x86_64`. The environment variable `FURIGANA_GENERATOR` points to the japaneseFuriganaGenerator checkout used when `data/ipadic.dat` is missing (default: `../japaneseFuriganaGenerator` next to this repository).

## Third-party

| Name | Link | License |
| --- | --- | --- |
| Docker Engine | https://github.com/moby/moby | Apache-2.0 |
| IPADIC | https://github.com/taku910/mecab/tree/master/mecab-ipadic | NAIST-2003; attribution: the required notice, with the ICOT Free Software terms, is in `src/yomu.koplugin/yomu/kuromoji-NOTICE.md`. Not included here; the built `data/ipadic.dat` contains it. |
| japaneseFuriganaGenerator | https://github.com/christopherball/japaneseFuriganaGenerator | MIT |
| jlpt-word-list | https://github.com/elzup/jlpt-word-list | MIT |
| JMdict (EDICT) | https://www.edrdg.org/jmdict/j_jmdict.html | CC-BY-SA-4.0; attribution: the dictionary files are the property of the Electronic Dictionary Research and Development Group and are used in conformance with its licence (https://www.edrdg.org/edrdg/licence.html). Not included here. |
| JMnedict (ENAMDICT) | https://www.edrdg.org/enamdict/enamdict_doc.html | CC-BY-SA-4.0; attribution as for JMdict. Not included here. |
| KANJIDIC2 | https://www.edrdg.org/wiki/index.php/KANJIDIC_Project | CC-BY-SA-4.0; attribution as for JMdict. Not included here. |
| koandroid Docker image (virdevenv) | https://github.com/koreader/virdevenv | No license published |
| KOReader | https://github.com/koreader/koreader | AGPL-3.0-only; `patches/reader_menu_order.patch` and the APK that `scripts/build-apk.sh` builds fall under it |
| kuromoji.js | https://github.com/takuyaa/kuromoji.js | Apache-2.0; attribution: copyright notice in `src/yomu.koplugin/yomu/kuromoji-COPYRIGHT.txt`, NOTICE in `src/yomu.koplugin/yomu/kuromoji-NOTICE.md`, license in `src/yomu.koplugin/yomu/kuromoji-LICENSE-2.0.txt`. `src/yomu.koplugin/yomu/tokenizer.lua` is a modified Lua port under Apache-2.0. |
| lua-ljsqlite3 | https://github.com/stepelu/lua-ljsqlite3 | MIT |
| SQLite | https://www.sqlite.org | blessing |
| StarDict | https://github.com/huzheng001/stardict-3 | Specification (https://github.com/huzheng001/stardict-3/blob/master/dict/doc/StarDictFileFormat) |
| WanaKana | https://github.com/WaniKani/WanaKana | MIT |

## AI-generated

Every line of code in this repository, except the third-party components listed above, was generated by AI.

## Disclaimer

This project is not maintained. Issues, pull requests and questions will not be answered, and no updates are planned.
It is provided as is, without warranty of any kind. You use it entirely at your own risk and are solely responsible for how you use it, including compliance with all laws, terms of service and licenses that apply to you. SaibotiX accepts no liability for any damage, loss or legal consequence arising from its use.
Names of third-party projects, products and services are used only to identify them. This project is not affiliated with or endorsed by any of them.

## License

MIT, see [LICENSE](LICENSE). Third-party components keep their own licenses as listed above.
