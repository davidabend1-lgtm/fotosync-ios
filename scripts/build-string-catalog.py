#!/usr/bin/env python3
"""Erzeugt App/Resources/Localizable.xcstrings aus scripts/translations/*.json
und App/Resources/AppShortcuts.xcstrings (Siri-Sätze) aus scripts/shortcut-phrases.json.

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



def write_catalog(entries, name):
    strings = {}
    for key in sorted(entries):
        locs = {lang: {"stringUnit": {"state": "translated", "value": value}}
                for lang, value in sorted(entries[key].items())}
        strings[key] = {"localizations": locs}
    catalog = {"sourceLanguage": "de", "strings": strings, "version": "1.0"}
    out = os.path.join(root, "App", "Resources", name)
    with open(out, "w", encoding="utf-8") as fh:
        json.dump(catalog, fh, ensure_ascii=False, indent=2, sort_keys=True)
        fh.write("\n")
    print(f"{len(strings)} Texte nach {out}")


write_catalog(merged, "Localizable.xcstrings")
with open(os.path.join(root, "scripts", "shortcut-phrases.json"), encoding="utf-8") as fh:
    write_catalog(json.load(fh), "AppShortcuts.xcstrings")
