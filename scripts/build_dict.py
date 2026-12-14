#!/usr/bin/env python3
"""
Builds volley_dict.sqlite from Rime-ice 8105.dict.yaml and base.dict.yaml.
Schema:
  entries(pinyin TEXT, prefix_stem TEXT, word TEXT, weight INTEGER, syllable_count INTEGER)
Indexes:
  idx_pinyin (pinyin, weight DESC)
  idx_prefix_stem (prefix_stem, weight DESC)
"""

import os
import sqlite3
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DICT_8105 = os.path.join(ROOT, "data", "8105.dict.yaml")
DICT_BASE = os.path.join(ROOT, "data", "base.dict.yaml")
OUT_DB = os.path.join(ROOT, "volley", "Resources", "volley_dict.sqlite")


def extract_initial(syllable: str) -> str:
    if syllable.startswith(("zh", "ch", "sh")):
        return syllable[:2]
    if syllable and syllable[0] in ("a", "e", "o"):
        return "0"  # zero-initial marker
    return syllable[:1]


def make_prefix_stem(syllables: list[str]) -> str:
    last_init = extract_initial(syllables[-1])
    if len(syllables) == 1:
        return last_init
    return " ".join(syllables[:-1]) + " " + last_init


def parse_rime_dict(path: str, is_single_char: bool = False):
    in_body = False
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not in_body:
                if line == "...":
                    in_body = True
                continue
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) < 2:
                continue
            word = parts[0].strip()
            pinyin = " ".join(parts[1].strip().lower().split())
            if not word or not pinyin:
                continue
            weight = 1
            if len(parts) >= 3 and parts[2].strip():
                try:
                    weight = int(parts[2].strip())
                except ValueError:
                    weight = 1
            syllables = pinyin.split(" ")
            # Validate syllables are ASCII alpha only
            if not all(s.isascii() and s.isalpha() for s in syllables):
                continue
            yield word, pinyin, weight, len(syllables), is_single_char


def main():
    os.makedirs(os.path.dirname(OUT_DB), exist_ok=True)
    if os.path.exists(OUT_DB):
        os.remove(OUT_DB)

    # Deduplicate (pinyin, word) keeping max weight; boost single-char table weights cleanly
    # Note: 8105.dict.yaml weights are up to ~1e8, base.dict.yaml weights are up to ~1e6.
    # Keeping them in separate scale or preserving as-is works great because single-syllable
    # queries compare single-char weights against each other, and multi-syllable queries
    # compare multi-char weights against each other.
    merged: dict[tuple[str, str], tuple[int, int]] = {}

    count_8105 = 0
    for word, pinyin, weight, scount, _ in parse_rime_dict(DICT_8105, is_single_char=True):
        key = (pinyin, word)
        # Ensure minimum positive weight
        w = max(weight, 1)
        prev = merged.get(key)
        if prev is None or w > prev[0]:
            merged[key] = (w, scount)
            count_8105 += 1

    count_base = 0
    for word, pinyin, weight, scount, _ in parse_rime_dict(DICT_BASE, is_single_char=False):
        # Skip overly long rare phrases (> 6 syllables with tiny weight) to keep DB lean & fast
        if scount > 6 and weight < 50:
            continue
        if scount > 8:
            continue
        # Filter out ultra-rare noise entries with weight <= 2 for >=3-char phrases
        if scount >= 3 and weight <= 2:
            continue
        key = (pinyin, word)
        w = max(weight, 1)
        prev = merged.get(key)
        if prev is None or w > prev[0]:
            merged[key] = (w, scount)
            count_base += 1

    conn = sqlite3.connect(OUT_DB)
    cur = conn.cursor()
    cur.execute("PRAGMA journal_mode = OFF;")
    cur.execute("PRAGMA synchronous = OFF;")
    cur.execute("PRAGMA page_size = 4096;")

    cur.execute(
        """
        CREATE TABLE entries (
            pinyin TEXT NOT NULL,
            prefix_stem TEXT NOT NULL,
            word TEXT NOT NULL,
            weight INTEGER NOT NULL,
            syllable_count INTEGER NOT NULL
        );
        """
    )

    rows = []
    for (pinyin, word), (weight, scount) in merged.items():
        syllables = pinyin.split(" ")
        prefix_stem = make_prefix_stem(syllables)
        rows.append((pinyin, prefix_stem, word, weight, scount))

    cur.executemany(
        "INSERT INTO entries (pinyin, prefix_stem, word, weight, syllable_count) VALUES (?, ?, ?, ?, ?);",
        rows,
    )

    cur.execute("CREATE INDEX idx_entries_pinyin ON entries(pinyin, weight DESC);")
    cur.execute("CREATE INDEX idx_entries_prefix_stem ON entries(prefix_stem, weight DESC);")
    conn.commit()
    cur.execute("ANALYZE;")
    cur.execute("VACUUM;")
    conn.close()

    size_mb = os.path.getsize(OUT_DB) / (1024 * 1024)
    print(f"Built {OUT_DB}: {len(rows)} entries (8105={count_8105}, base={count_base}), size={size_mb:.2f} MB")


if __name__ == "__main__":
    main()
