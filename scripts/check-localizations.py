#!/usr/bin/env python3
"""Vergleicht die von Xcode gesammelten Texte mit dem String-Katalog.

Aufruf: check-localizations.py <Exportordner> <Katalog.xcstrings> [weitere Kataloge …]
Gibt jeden fehlenden Text als Zeile "FEHLT <sprache>\t<schlüssel>" aus und
alle gesammelten Schlüssel als JSON-Zeilen ("KEY {...}"), endet mit Fehler,
wenn etwas fehlt.
"""
import glob
import json
import os
import sys
import xml.etree.ElementTree as ET

LANGS = ["en", "fr", "es", "it"]
NS = {"x": "urn:oasis:names:tc:xliff:document:1.2"}

export_dir, catalog_paths = sys.argv[1], sys.argv[2:]
keys = {}
for xliff in glob.glob(os.path.join(export_dir, "**", "*.xliff"), recursive=True):
    root = ET.parse(xliff).getroot()
    for f in root.findall("x:file", NS):
        original = f.get("original", "")
        if "InfoPlist" in original or original.endswith("Info.plist"):
            continue  # Info.plist-Texte stehen in InfoPlist.xcstrings
        for unit in f.findall(".//x:trans-unit", NS):
            src = unit.find("x:source", NS)
            if src is None:
                continue
            keys[unit.get("id")] = src.text or ""

catalog = {}
for catalog_path in catalog_paths:
    if os.path.exists(catalog_path):
        with open(catalog_path, encoding="utf-8") as fh:
            catalog.update(json.load(fh).get("strings", {}))

missing = 0
for key in sorted(keys):
    print("KEY " + json.dumps(key, ensure_ascii=False))
    entry = catalog.get(key)
    locs = (entry or {}).get("localizations", {})
    for lang in LANGS:
        if lang not in locs:
            print(f"FEHLT {lang}\t" + json.dumps(key, ensure_ascii=False))
            missing += 1

print(f"{len(keys)} Texte gesammelt, {missing} Übersetzungen fehlen.")
sys.exit(1 if missing else 0)
