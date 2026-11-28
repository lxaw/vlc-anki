#!/bin/bash
# Downloads VLC's libraries and the dictionary data into ./vendor, and builds
# whisper.cpp there. Your installed VLC app is not touched.
set -euo pipefail
cd "$(dirname "$0")"

VLC_VERSION=3.0.24
VLC_SHA256=64a89d93cdd30b0e97131743e246373db82d6826ea882d265d46d74b136da2b7
WHISPER_VERSION=1.9.6
WHISPER_SHA256=7ab15dc88022d2425ad94dcffd8abbf1b6d7018089b4e48d6b40780738e0b445

[ "$(uname -m)" = arm64 ] || { echo "This script fetches the Apple Silicon build of VLC only." >&2; exit 1; }

tmp=$(mktemp -d)
cleanup() {
    [ -d "$tmp/mount/VLC.app" ] && hdiutil detach "$tmp/mount" >/dev/null 2>&1
    rm -rf "$tmp"
}
trap cleanup EXIT

if [ ! -f vendor/vlc/.complete ]; then
    echo "Downloading VLC $VLC_VERSION..."
    curl -fL --progress-bar -o "$tmp/vlc.dmg" \
        "https://download.videolan.org/pub/videolan/vlc/$VLC_VERSION/macosx/vlc-$VLC_VERSION-arm64.dmg"
    echo "$VLC_SHA256  $tmp/vlc.dmg" | shasum -a 256 -c -
    mkdir "$tmp/mount"
    hdiutil attach -nobrowse -readonly -mountpoint "$tmp/mount" "$tmp/vlc.dmg" >/dev/null
    rm -rf vendor/vlc
    mkdir -p vendor/vlc
    for part in lib plugins include; do
        cp -R "$tmp/mount/VLC.app/Contents/MacOS/$part" vendor/vlc/
    done
    touch vendor/vlc/.complete
fi

command -v xz >/dev/null || [ -f vendor/data/chinese.tsv ] || { echo "xz is needed: brew install xz" >&2; exit 1; }

mkdir -p vendor/data
if [ ! -f vendor/data/cedict_ts.u8 ]; then
    echo "Downloading the CC-CEDICT dictionary..."
    curl -fL --progress-bar -o "$tmp/cedict.gz" \
        https://www.mdbg.net/chinese/export/cedict/cedict_1_0_ts_utf-8_mdbg.txt.gz
    gunzip -c "$tmp/cedict.gz" > "$tmp/cedict_ts.u8"
    mv "$tmp/cedict_ts.u8" vendor/data/cedict_ts.u8
fi
if [ ! -f vendor/data/frequency.txt ]; then
    echo "Downloading word frequencies..."
    curl -fL --progress-bar -o "$tmp/frequency.txt" \
        https://raw.githubusercontent.com/fxsjy/jieba/master/jieba/dict.txt
    mv "$tmp/frequency.txt" vendor/data/frequency.txt
fi
if [ ! -f vendor/data/chinese.tsv ]; then
    echo "Downloading the Chinese-Chinese dictionaries..."
    curl -fL --progress-bar -o "$tmp/cross-strait.json" \
        https://raw.githubusercontent.com/g0v/moedict-data-csld/master/dict-csld.json
    curl -fL --progress-bar -o "$tmp/revised.json.xz" \
        https://raw.githubusercontent.com/g0v/moedict-data/master/dict-revised.json.xz
    xz -d "$tmp/revised.json.xz"
    python3 -I tools/convert_moedict.py "$tmp/cross-strait.json" "$tmp/revised.json" "$tmp/chinese.tsv"
    mv "$tmp/chinese.tsv" vendor/data/chinese.tsv
fi

if [ ! -x vendor/whisper/whisper-cli ]; then
    command -v cmake >/dev/null || { echo "cmake is needed to build whisper.cpp: brew install cmake" >&2; exit 1; }
    echo "Building whisper.cpp $WHISPER_VERSION (speech recognition)..."
    curl -fL --progress-bar -o "$tmp/whisper.tar.gz" \
        "https://github.com/ggml-org/whisper.cpp/archive/refs/tags/v$WHISPER_VERSION.tar.gz"
    echo "$WHISPER_SHA256  $tmp/whisper.tar.gz" | shasum -a 256 -c -
    tar -xzf "$tmp/whisper.tar.gz" -C "$tmp"
    cmake -S "$tmp/whisper.cpp-$WHISPER_VERSION" -B "$tmp/whisper-build" -DCMAKE_BUILD_TYPE=Release \
        -DBUILD_SHARED_LIBS=OFF -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_OPENMP=OFF \
        -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF >"$tmp/cmake.log" 2>&1 \
        && cmake --build "$tmp/whisper-build" --target whisper-cli -j 8 >>"$tmp/cmake.log" 2>&1 \
        || { tail -40 "$tmp/cmake.log" >&2; exit 1; }
    mkdir -p vendor/whisper
    cp "$tmp/whisper-build/bin/whisper-cli" vendor/whisper/whisper-cli
fi
echo "Dependencies are ready."
