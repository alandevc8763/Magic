#!/usr/bin/env python3
"""Compares the strings the compiler found (scripts/build.sh strings) with the translation, and fails on a difference."""
import glob
import json
import re
import subprocess
import sys

PLACEHOLDER = re.compile(r"%(?:\d+\$)?(lld|@|lf|d)")

used = set()
for path in glob.glob("build/strings/*.stringsdata"):
    with open(path, encoding="utf-8") as file:
        for entries in json.load(file)["tables"].values():
            used.update(entry["key"] for entry in entries)
# Only placeholders and punctuation: nothing to translate.
used = {key for key in used if re.search(r"[A-Za-z]", PLACEHOLDER.sub("", key))}
if not used:
    sys.exit("No strings found, run scripts/build.sh strings first.")

table = "Resources/zh-Hant.lproj/Localizable.strings"
translated = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", table]))
problems = [f"not translated: {key!r}" for key in sorted(used - translated.keys())]
problems += [f"not used any more: {key!r}" for key in sorted(translated.keys() - used)]
problems += [f"placeholders differ: {key!r}" for key, text in translated.items()
             if sorted(PLACEHOLDER.findall(key)) != sorted(PLACEHOLDER.findall(text))]
print("\n".join(problems) or f"{len(used)} strings, all translated")
sys.exit(bool(problems))
