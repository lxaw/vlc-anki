#!/usr/bin/env python3
"""Reformats the two moedict JSON files into one compact table for the app.

Usage: convert_moedict.py CROSS_STRAIT.json REVISED.json OUTPUT.tsv

Each line is: traditional, simplified, source, pinyin, definitions (tab separated).
Definitions are joined by U+001F; an example sentence follows its definition after U+001E.
The text itself is not edited; only markup and layout symbols are rewritten.
"""
import json
import re
import sys


def clean(text):
    text = re.sub(r"<br\s*/?>", " ", text)
    text = re.sub(r"<[^>]*>", "", text)
    # Circled region markers, written with combining characters.
    text = re.sub("陸[⃝⃟]", "〔大陸〕", text)
    text = re.sub("臺[⃝⃟]", "〔臺灣〕", text)
    text = re.sub("例[⃝⃟]", "", text)
    text = re.sub("[⃝-⃠\x1e\x1f]", "", text)
    return re.sub(r"\s+", " ", text).strip()


def pinyin(raw):
    parts = [p for p in re.split(r"<br\s*/?>", raw) if p.strip()]
    return " · ".join(clean(p).replace("〔大陸〕", "大陸 ").replace("〔臺灣〕", "臺灣 ") for p in parts)


def rows(path, source):
    with open(path, encoding="utf-8") as f:
        entries = json.load(f)
    for entry in entries:
        title = clean(entry.get("title", ""))
        if not title or "{" in title:  # placeholders for characters without a code point
            continue
        for reading in entry.get("heteronyms", []):
            definitions = []
            for item in reading.get("definitions", []):
                text = clean(item.get("def", ""))
                if not text:
                    continue
                if item.get("type"):
                    text = "〔%s〕%s" % (clean(item["type"]), text)
                examples = item.get("example") or []
                if examples:
                    text += "\x1e" + clean(examples[0])
                definitions.append(text)
            if definitions:
                simplified = clean(reading.get("alt", ""))
                yield "\t".join([title, simplified, source, pinyin(reading.get("pinyin", "")),
                                 "\x1f".join(definitions)])


def main():
    cross_strait, revised, output = sys.argv[1:4]
    with open(output, "w", encoding="utf-8", newline="\n") as out:
        for path, source in ((cross_strait, "c"), (revised, "r")):
            for row in rows(path, source):
                out.write(row + "\n")


if __name__ == "__main__":
    main()
