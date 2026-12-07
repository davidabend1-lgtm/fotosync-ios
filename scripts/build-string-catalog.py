#!/usr/bin/env python3
"""Erzeugt App/Resources/Localizable.xcstrings aus scripts/translations/*.json.

Jede JSON-Datei ist ein Objekt {"<deutscher Text>": {"en": "...", "fr": "...", "es": "...", "it": "..."}}.
Der deutsche Text ist der Schlüssel (so wie Xcode ihn aus dem Code sammelt, mit %@ / %lld).
"""
import glob
import json
import os
import sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
merged = {}
for path in sorted(glob.glob(os.path.join(root, "scripts", "translations", "*.json"))):
    with open(path, encoding="utf-8") as fh:
        for key, langs in json.load(fh).items():
            merged.setdefault(key, {}).update(langs)

strings = {}
for key in sorted(merged):
    locs = {lang: {"stringUnit": {"state": "translated", "value": value}}
            for lang, value in sorted(merged[key].items())}
    strings[key] = {"localizations": locs}

catalog = {"sourceLanguage": "de", "strings": strings, "version": "1.0"}
out = os.path.join(root, "App", "Resources", "Localizable.xcstrings")
with open(out, "w", encoding="utf-8") as fh:
    json.dump(catalog, fh, ensure_ascii=False, indent=2, sort_keys=True)
    fh.write("\n")
print(f"{len(strings)} Texte nach {out}")
