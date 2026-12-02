#!/usr/bin/env bash
# Build a KOReader Android APK with Yomu built in.
#
# Usage: scripts/build-apk.sh <koreader-checkout> [arch]
#   arch: arm64 (default, most current Android devices), arm, x86, x86_64
#
# Needs Docker (your user in the `docker` group). The build runs in the
# koreader/koandroid image that KOReader's own CI uses. The first build takes
# about 30 minutes; later builds reuse the compiled libraries and are faster.
#
# The APK is signed with the built-in debug key of the signing tool that
# KOReader's build uses. That key is the same on every build, so new builds
# install over older ones. It is NOT the official KOReader key: uninstall the
# official app before the first install.
# Your settings, books and dictionaries in /sdcard/koreader are kept.

set -euo pipefail

IMAGE="koreader/koandroid:6.0.0-22.04"
CONTAINER="yomu-apk-build"

[[ $# -ge 1 ]] || { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ko="$(cd "$1" && pwd)"
arch="${2:-arm64}"
[[ -x "${ko}/kodev" ]] || { echo "error: ${ko} is not a KOReader checkout" >&2; exit 1; }

echo "==> Installing yomu.koplugin into ${ko}/plugins"
rm -rf "${ko}/plugins/yomu.koplugin"
cp -r "${repo}/src/yomu.koplugin" "${ko}/plugins/yomu.koplugin"

# No data files are kept in this repository: build them first (see README.md)
# into src/yomu.koplugin/data/. The tokenizer's dictionary is the only one the
# plugin cannot start without; when it is missing, build it here from a
# japaneseFuriganaGenerator checkout (needs node).
data="${ko}/plugins/yomu.koplugin/data"
dic="${data}/ipadic.dat"
mkdir -p "${data}"
if [[ ! -f "${dic}" ]]; then
    gen="${FURIGANA_GENERATOR:-${repo}/../japaneseFuriganaGenerator}"
    echo "==> Building the tokenizer's dictionary from ${gen}"
    [[ -d "${gen}/scripts/kuromoji/dict" ]] || {
        echo "error: no ${dic} and ${gen} is not a japaneseFuriganaGenerator checkout (set FURIGANA_GENERATOR)." >&2
        exit 1
    }
    levels=()
    [[ -f "${data}/word-levels.dat" ]] && levels=("${data}/word-levels.dat")
    node "${repo}/scripts/build-ipadic.js" "${gen}" "${dic}" "${levels[@]}"
fi
for f in word-levels.dat jmdict-pos.dat; do
    [[ -f "${data}/${f}" ]] || echo "    note: no data/${f}; Yomu works without it, but with less (see README.md)"
done

echo "==> Applying the Search menu patch"
patch="${repo}/patches/reader_menu_order.patch"
if git -C "${ko}" apply --reverse --check "${patch}" 2>/dev/null; then
    echo "    already applied"
else
    git -C "${ko}" apply "${patch}"
fi

if [[ ! -f "${ko}/base/Makefile" ]]; then
    echo "==> Fetching submodules"
    git -C "${ko}" submodule update --init --recursive
fi

# Without the UI fonts the APK builds fine but crashes on start
# (frontend/ui/font.lua: attempt to index local 'face').
fonts="${ko}/resources/fonts"
if [[ -z "$(find "${fonts}" -name '*.ttf' -print -quit 2>/dev/null)" ]]; then
    echo "error: ${fonts} has no font files; the APK would crash on start." >&2
    echo "Restore them with:" >&2
    echo "    git -C '${ko}' submodule update --init resources/fonts" >&2
    echo "    git -C '${fonts}' restore --source=HEAD --staged --worktree ." >&2
    exit 1
fi

echo "==> Starting build container (${IMAGE})"
docker rm --force "${CONTAINER}" >/dev/null 2>&1 || true
trap 'docker rm --force "${CONTAINER}" >/dev/null 2>&1 || true' EXIT
(cd "${ko}" && ./kodev docker create "${IMAGE}" --name "${CONTAINER}" >/dev/null)
# kodev creates the container user with useradd's default home path inside the
# container, but does not create that directory; the Android build needs it.
docker exec "${CONTAINER}" install -d -o "$(id -u)" -g "$(id -g)" "/home/${USER}"

echo "==> Building android-${arch} (log: ${ko}/yomu-apk-build.log)"
# CI=1 keeps kodev from asking for an interactive terminal.
if ! (cd "${ko}" && CI=1 ./kodev docker "${CONTAINER}" release --ignore-translation "android-${arch}") \
    >"${ko}/yomu-apk-build.log" 2>&1; then
    tail -n 30 "${ko}/yomu-apk-build.log"
    echo "error: build failed, see ${ko}/yomu-apk-build.log" >&2
    exit 1
fi

apk=""
for f in "${ko}"/koreader-android-"${arch}"-*.apk; do
    [[ -z "${apk}" || "${f}" -nt "${apk}" ]] && apk="${f}"
done
echo "==> Done: ${apk}"
