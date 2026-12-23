#!/usr/bin/env python3
"""Füllt den Eintrag in App Store Connect: Texte, Bilder, Preise und die zwei In-App-Käufe.

Quelle der Texte ist docs/app-store-texte.md. Mehrfach ausführen ist erlaubt: Vorhandenes
wird aktualisiert, Preise und Bilder nur gesetzt, wenn sie fehlen (Bilder neu: --bilder-neu).
Reicht nichts zur Prüfung ein.

  python3 scripts/store-eintrag.py --nur-pruefen          Texte lesen und Längen prüfen
  python3 scripts/store-eintrag.py --bilder <ordner>      alles eintragen

Umgebung: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_P8 (siehe .github/workflows/store-eintrag.yml).
"""
import argparse
import hashlib
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

API = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = "ch.davidabend.fotonest"
VERSION = "1.0.0"
SITE = "https://davidabend1-lgtm.github.io/fotosync-ios/"
ROOT = Path(__file__).resolve().parent.parent
BASE_TERRITORY = "DEU"
# Festlandchina verlangt eine ICP-Registrierung und eine KI-Erklärung, darum ausgenommen.
EXCLUDED_TERRITORIES = {"CHN"}

# Abschnitt in app-store-texte.md -> Sprachen in App Store Connect, Ordner der Bilder
LANGUAGES = {
    "Deutsch": (["de-DE"], "de"),
    "English": (["en-US", "en-GB"], "en"),
    "Français": (["fr-FR", "fr-CA"], "fr"),
    "Español": (["es-ES", "es-MX"], "es"),
    "Italiano": (["it"], "it"),
}
FIELDS = ["name", "subtitle", "promotionalText", "description", "keywords", "whatsNew"]
LIMITS = {"name": 30, "subtitle": 30, "promotionalText": 170, "description": 4000, "keywords": 100}
# Ohne „settings“: dort ist im Simulator oft noch die Startseite zu sehen, also doppelt.
SCREENS = ["done", "uploading", "onboarding"]
# Kleinere Dateien sind leere Aufnahmen aus dem Simulator.
MIN_SCREENSHOT_BYTES = 1_000_000

PURCHASES = [
    {
        "productId": "ch.davidabend.fotonest.trial7days",
        "name": "7-day Trial",
        "price": 0.0,
        "note": "Free 7-day trial of all features. Shown right after setup.",
        "screenshot": "trial-start-light.png",
        "texts": {
            "de": ("7-Tage-Testphase", "7 Tage alles kostenlos testen"),
            "en": ("7-day Trial", "Try everything free for 7 days"),
            "fr": ("Essai de 7 jours", "Tout essayer gratuitement 7 jours"),
            "es": ("Prueba de 7 días", "Prueba todo gratis durante 7 días"),
            "it": ("Prova di 7 giorni", "Prova tutto gratis per 7 giorni"),
        },
    },
    {
        "productId": "ch.davidabend.fotonest.fullversion",
        "name": "Full Version",
        "price": 9.99,
        "note": "One-time purchase that unlocks new backups after the trial. No subscription.",
        "screenshot": "trial-start-light.png",
        "texts": {
            "de": ("Vollversion", "Einmalig freischalten, kein Abo"),
            "en": ("Full Version", "Unlock once, no subscription"),
            "fr": ("Version complète", "Débloquer une fois, sans abonnement"),
            "es": ("Versión completa", "Desbloquea una vez, sin suscripción"),
            "it": ("Versione completa", "Sblocca una volta, senza abbonamento"),
        },
    },
]


def read_texts():
    """Liest je Sprache die sechs Felder in der festen Reihenfolge des Dokuments."""
    source = (ROOT / "docs/app-store-texte.md").read_text(encoding="utf-8")
    texts = {}
    for section in re.split(r"^## ", source, flags=re.M)[1:]:
        language = section.split(" ", 1)[0].strip()
        if language not in LANGUAGES:
            continue
        body = section.split("\n", 1)[1].split("\n---")[0]
        parts = re.split(r"^\*\*[^*\n]+?\s?:\*\*", body, flags=re.M)[1:]
        if len(parts) != len(FIELDS):
            sys.exit(f"{language}: {len(parts)} statt {len(FIELDS)} Felder gefunden")
        texts[language] = {field: part.strip() for field, part in zip(FIELDS, parts)}
    if set(texts) != set(LANGUAGES):
        sys.exit(f"Sprachen fehlen: {set(LANGUAGES) - set(texts)}")
    problems = [
        f"{language}, {field}: {len(texts[language][field])} statt höchstens {limit} Zeichen"
        for language in texts
        for field, limit in LIMITS.items()
        if not 0 < len(texts[language][field]) <= limit
    ]
    if problems:
        sys.exit("\n".join(problems))
    return texts


class Store:
    def __init__(self):
        self.token, self.expires = None, 0

    def auth(self):
        import jwt  # PyJWT mit cryptography

        if time.time() > self.expires - 60:
            now = int(time.time())
            self.expires = now + 900
            self.token = jwt.encode(
                {"iss": os.environ["ASC_ISSUER_ID"].strip(), "iat": now, "exp": self.expires,
                 "aud": "appstoreconnect-v1"},
                os.environ["ASC_KEY_P8"].strip() + "\n",
                algorithm="ES256",
                headers={"kid": os.environ["ASC_KEY_ID"].strip()},
            )
        return self.token

    def call(self, method, path, body=None, missing_ok=False):
        url = path if path.startswith("http") else API + path
        data = json.dumps(body).encode() if body is not None else None
        for attempt in range(4):
            request = urllib.request.Request(url, data=data, method=method, headers={
                "Authorization": f"Bearer {self.auth()}", "Content-Type": "application/json"})
            try:
                with urllib.request.urlopen(request, timeout=60) as response:
                    raw = response.read()
                    return json.loads(raw) if raw else {}
            except urllib.error.HTTPError as error:
                detail = error.read().decode(errors="replace")
                if error.code == 404 and missing_ok:
                    return None
                # Nur Lesen wiederholen: ein Anlegen könnte trotz 5xx geklappt haben.
                if error.code == 429 or (error.code >= 500 and method == "GET"):
                    if attempt < 3:
                        time.sleep(5 * 2 ** attempt)
                        continue
                raise RuntimeError(f"{method} {urllib.parse.urlsplit(url).path}: {error.code}\n{detail}") from None

    def list(self, path):
        items = []
        while path:
            page = self.call("GET", path)
            items += page["data"]
            path = page.get("links", {}).get("next")
        return items

    def create(self, kind, attributes, relationships, version="v1", included=None):
        body = {"data": {"type": kind, "relationships": relationships}}
        if attributes:
            body["data"]["attributes"] = attributes
        if included:
            body["included"] = included
        return self.call("POST", f"/{version}/{kind}", body)["data"]

    def update(self, kind, item_id, attributes=None, relationships=None, version="v1"):
        data = {"type": kind, "id": item_id}
        if attributes:
            data["attributes"] = attributes
        if relationships:
            data["relationships"] = relationships
        return self.call("PATCH", f"/{version}/{kind}/{item_id}", {"data": data})

    def upload(self, kind, file, relationships):
        """Bild reservieren, in Teilen hochladen und bestätigen."""
        data = file.read_bytes()
        item = self.create(kind, {"fileName": file.name, "fileSize": len(data)}, relationships)
        for step in item["attributes"]["uploadOperations"]:
            chunk = data[step["offset"]:step["offset"] + step["length"]]
            request = urllib.request.Request(step["url"], data=chunk, method=step["method"], headers={
                header["name"]: header["value"] for header in step["requestHeaders"]})
            urllib.request.urlopen(request, timeout=300).close()
        self.update(kind, item["id"], {
            "uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()})


def one(kind, item_id):
    return {"data": {"type": kind, "id": item_id}}


def many(kind, ids):
    return {"data": [{"type": kind, "id": item_id} for item_id in ids]}


def site_url(folder, page):
    if folder == "de":
        return SITE + {"privacy": "datenschutz.html", "support": "support.html"}[page]
    return SITE + "en/" + {"privacy": "privacy.html", "support": "support.html"}[page]


def upsert_localizations(store, kind, listing, parent, wanted):
    existing = {item["attributes"]["locale"]: item["id"] for item in store.list(listing)}
    result = {}
    for locale, attributes in wanted.items():
        if locale in existing:
            store.update(kind, existing[locale], attributes)
            result[locale] = existing[locale]
        else:
            result[locale] = store.create(kind, {"locale": locale, **attributes}, parent)["id"]
    return result


def find_price_point(store, path, price):
    for point in store.list(path):
        if abs(float(point["attributes"]["customerPrice"]) - price) < 0.001:
            return point["id"]
    sys.exit(f"Kein Preispunkt für {price} in {BASE_TERRITORY}")


def fill_app(store, app_id, texts):
    store.update("apps", app_id, {"contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT"})
    infos = store.list(f"/v1/apps/{app_id}/appInfos")
    info = next(i for i in infos if i["attributes"].get("state") != "READY_FOR_DISTRIBUTION")
    store.update("appInfos", info["id"], relationships={
        "primaryCategory": one("appCategories", "PHOTO_AND_VIDEO"),
        "secondaryCategory": one("appCategories", "UTILITIES")})
    wanted = {
        locale: {"name": texts[language]["name"], "subtitle": texts[language]["subtitle"],
                 "privacyPolicyUrl": site_url(folder, "privacy")}
        for language, (locales, folder) in LANGUAGES.items() for locale in locales}
    upsert_localizations(store, "appInfoLocalizations", f"/v1/appInfos/{info['id']}/appInfoLocalizations",
                         {"appInfo": one("appInfos", info["id"])}, wanted)
    print("Name, Untertitel, Kategorie und Datenschutz-Adresse eingetragen")


def fill_version(store, app_id, texts):
    versions = store.list(f"/v1/apps/{app_id}/appStoreVersions?filter[platform]=IOS")
    if len(versions) != 1:
        sys.exit("Dieses Skript ist nur für die erste Version gedacht")
    version_id = versions[0]["id"]
    store.update("appStoreVersions", version_id, {
        "versionString": VERSION, "copyright": "2026 David Abend", "releaseType": "AFTER_APPROVAL"})
    # „Neu in dieser Version“ nimmt Apple bei der ersten Version nicht an.
    wanted = {
        locale: {**{f: texts[language][f] for f in ("promotionalText", "description", "keywords")},
                 "supportUrl": site_url(folder, "support")}
        for language, (locales, folder) in LANGUAGES.items() for locale in locales}
    ids = upsert_localizations(
        store, "appStoreVersionLocalizations", f"/v1/appStoreVersions/{version_id}/appStoreVersionLocalizations",
        {"appStoreVersion": one("appStoreVersions", version_id)}, wanted)
    print("Beschreibungen und Schlüsselwörter eingetragen:", ", ".join(ids))
    return ids


def fill_screenshots(store, localizations, images, renew):
    for locales, folder in LANGUAGES.values():
        files = [images / "store" / folder / f"{screen}.png" for screen in SCREENS]
        unusable = [f.name for f in files if not f.exists() or f.stat().st_size < MIN_SCREENSHOT_BYTES]
        if unusable:
            sys.exit(f"Leere oder fehlende Bilder für {folder}: {', '.join(unusable)}")
        for locale in locales:
            parent = localizations[locale]
            sets = store.list(f"/v1/appStoreVersionLocalizations/{parent}/appScreenshotSets")
            # 6,9-Zoll-Bilder gehören in der Schnittstelle zum Typ „6.7“.
            found = [s for s in sets if s["attributes"]["screenshotDisplayType"] == "APP_IPHONE_67"]
            if found:
                old = store.list(f"/v1/appScreenshotSets/{found[0]['id']}/appScreenshots")
                complete = len(old) == len(files) and all(
                    (s["attributes"].get("assetDeliveryState") or {}).get("state") in ("COMPLETE", "UPLOAD_COMPLETE")
                    for s in old)
                if complete and not renew:
                    continue
                for item in old:
                    store.call("DELETE", f"/v1/appScreenshots/{item['id']}")
                set_id = found[0]["id"]
            else:
                set_id = store.create(
                    "appScreenshotSets", {"screenshotDisplayType": "APP_IPHONE_67"},
                    {"appStoreVersionLocalization": one("appStoreVersionLocalizations", parent)})["id"]
            for file in files:
                store.upload("appScreenshots", file, {"appScreenshotSet": one("appScreenshotSets", set_id)})
            print(f"{len(files)} Bilder für {locale} hochgeladen")


def fill_app_price(store, app_id):
    """Die App selbst ist gratis, verkauft wird über die In-App-Käufe."""
    # Apple liefert auch ohne Preis einen leeren Preisplan, darum die Preise selbst zählen.
    schedule = (store.call("GET", f"/v1/apps/{app_id}/appPriceSchedule", missing_ok=True) or {}).get("data")
    prices = store.call("GET", f"/v1/appPriceSchedules/{schedule['id']}/manualPrices", missing_ok=True) if schedule else None
    if not (prices or {}).get("data"):
        point = find_price_point(
            store, f"/v1/apps/{app_id}/appPricePoints?filter[territory]={BASE_TERRITORY}&limit=200", 0.0)
        store.create("appPriceSchedules", None, {
            "app": one("apps", app_id), "baseTerritory": one("territories", BASE_TERRITORY),
            "manualPrices": many("appPrices", ["${price}"])},
            included=[{"type": "appPrices", "id": "${price}", "attributes": {"startDate": None},
                       "relationships": {"appPricePoint": one("appPricePoints", point)}}])
        print("App-Preis: gratis")


def fill_price_and_countries(store, app_id, territories):
    fill_app_price(store, app_id)
    if store.call("GET", f"/v1/apps/{app_id}/appAvailabilityV2", missing_ok=True) is None:
        # Apple verlangt alle Länder, die ausgenommenen mit available = false.
        names = {t: "${" + t + "}" for t in territories}
        store.create("appAvailabilities", {"availableInNewTerritories": True}, {
            "app": one("apps", app_id),
            "territoryAvailabilities": many("territoryAvailabilities", names.values())}, version="v2",
            included=[{"type": "territoryAvailabilities", "id": name, "attributes": {"available": t not in EXCLUDED_TERRITORIES},
                       "relationships": {"territory": one("territories", t)}} for t, name in names.items()])
        print(f"Verfügbar in {len(set(territories) - EXCLUDED_TERRITORIES)} Ländern")


def fill_purchases(store, app_id, territories, images):
    existing = {p["attributes"]["productId"]: p["id"] for p in store.list(f"/v1/apps/{app_id}/inAppPurchasesV2")}
    for purchase in PURCHASES:
        product = purchase["productId"]
        base = {"name": purchase["name"], "reviewNote": purchase["note"], "familySharable": False}
        if product in existing:
            item_id = existing[product]
            store.update("inAppPurchases", item_id, {"name": base["name"], "reviewNote": base["reviewNote"]},
                         version="v2")
        else:
            item_id = store.create("inAppPurchases", {
                **base, "productId": product, "inAppPurchaseType": "NON_CONSUMABLE"},
                {"app": one("apps", app_id)}, version="v2")["id"]
        parent = {"inAppPurchaseV2": one("inAppPurchases", item_id)}
        upsert_localizations(
            store, "inAppPurchaseLocalizations", f"/v2/inAppPurchases/{item_id}/inAppPurchaseLocalizations", parent,
            {locale: dict(zip(("name", "description"), purchase["texts"][folder]))
             for locales, folder in LANGUAGES.values() for locale in locales})
        if store.call("GET", f"/v2/inAppPurchases/{item_id}/iapPriceSchedule", missing_ok=True) is None:
            point = find_price_point(
                store, f"/v2/inAppPurchases/{item_id}/pricePoints?filter[territory]={BASE_TERRITORY}&limit=200",
                purchase["price"])
            store.create("inAppPurchasePriceSchedules", None, {
                "inAppPurchase": one("inAppPurchases", item_id),
                "baseTerritory": one("territories", BASE_TERRITORY),
                "manualPrices": many("inAppPurchasePrices", ["${price}"])},
                included=[{"type": "inAppPurchasePrices", "id": "${price}", "attributes": {"startDate": None},
                           "relationships": {
                               "inAppPurchaseV2": one("inAppPurchases", item_id),
                               "inAppPurchasePricePoint": one("inAppPurchasePricePoints", point)}}])
        if store.call("GET", f"/v2/inAppPurchases/{item_id}/inAppPurchaseAvailability", missing_ok=True) is None:
            store.create("inAppPurchaseAvailabilities", {"availableInNewTerritories": True}, {
                "inAppPurchase": one("inAppPurchases", item_id),
                "availableTerritories": many("territories", territories)})
        shot = store.call("GET", f"/v2/inAppPurchases/{item_id}/appStoreReviewScreenshot", missing_ok=True)
        if not (shot or {}).get("data"):
            store.upload("inAppPurchaseAppStoreReviewScreenshots", images / purchase["screenshot"], parent)
        state = store.call("GET", f"/v2/inAppPurchases/{item_id}")["data"]["attributes"]["state"]
        print(f"Kauf {purchase['name']}: {state}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--nur-pruefen", action="store_true")
    parser.add_argument("--bilder", type=Path)
    parser.add_argument("--bilder-neu", action="store_true")
    options = parser.parse_args()
    texts = read_texts()
    print("Texte gelesen, Längen in Ordnung:", ", ".join(texts))
    if options.nur_pruefen:
        return
    if not options.bilder:
        sys.exit("--bilder fehlt")
    store = Store()
    apps = store.list(f"/v1/apps?filter[bundleId]={BUNDLE_ID}")
    app_id = next(a["id"] for a in apps if a["attributes"]["bundleId"] == BUNDLE_ID)
    all_territories = sorted(t["id"] for t in store.list("/v1/territories?limit=200"))
    territories = [t for t in all_territories if t not in EXCLUDED_TERRITORIES]
    steps = [
        lambda: fill_app(store, app_id, texts),
        lambda: fill_screenshots(store, fill_version(store, app_id, texts), options.bilder, options.bilder_neu),
        lambda: fill_price_and_countries(store, app_id, all_territories),
        lambda: fill_purchases(store, app_id, territories, options.bilder),
    ]
    failed = False
    for step in steps:  # alle Teile versuchen, damit ein Lauf alle Fehler zeigt
        try:
            step()
        except RuntimeError as error:
            failed = True
            print(f"::error::{str(error).splitlines()[0]}")
            print(error)
    if failed:
        sys.exit(1)
    print("Fertig. Eingereicht wurde nichts.")


if __name__ == "__main__":
    main()
