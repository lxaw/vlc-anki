#!/bin/bash
# Runs the dictionary and subtitle tests.
set -euo pipefail
cd "$(dirname "$0")"
./fetch-deps.sh
mkdir -p build
swiftc -swift-version 5 -O -o build/dictionary-tests \
    Sources/Dictionary/{Dictionary,Pinyin,EntryFormatter,ChineseDefinitions}.swift \
    Sources/Subtitles/{Subtitles,SubtitleFiles}.swift Sources/Anki/{AnkiConnect,AnkiNoteType,AnkiPackage}.swift Tests/main.swift
./build/dictionary-tests
