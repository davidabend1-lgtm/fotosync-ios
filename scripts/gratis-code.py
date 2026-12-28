#!/usr/bin/env python3
"""Legt nach Apples Freigabe einen Code an, mit dem man die Vollversion gratis bekommt.

  python3 scripts/gratis-code.py

Der Code steht nie im Repository oder im Protokoll. Er kommt aus der Umgebung (CODE) oder aus
der Eingabe «code» des Workflows «Gratis-Code». Weitere Angaben: ANZAHL (Einlösungen).
App und Kauf müssen freigegeben sein. Umgebung sonst wie bei store-eintrag.py.
"""
import importlib.util
import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("eintrag", ROOT / "scripts/store-eintrag.py")
eintrag = importlib.util.module_from_spec(spec)
spec.loader.exec_module(eintrag)
one, many = eintrag.one, eintrag.many

PRODUCT = "ch.davidabend.fotonest.fullversion"
OFFER = "Vollversion gratis"


def read_input():
    inputs = {}
    if os.environ.get("GITHUB_EVENT_PATH"):
        inputs = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text()).get("inputs") or {}
    code = (os.environ.get("CODE") or inputs.get("code") or "").strip().upper()
    count = int(os.environ.get("ANZAHL") or inputs.get("anzahl") or 25)
    if not (code.isascii() and code.isalnum() and len(code) <= 64):
        sys.exit("Code fehlt oder enthält Sonderzeichen")
    if os.environ.get("GITHUB_ACTIONS"):
        print(f"::add-mask::{code}")
    return code, count


def free_offer(store, item_id):
    """Angebot für alle, in allen Verkaufsländern gratis. Lässt sich bei Apple nicht mehr ändern."""
    for offer in store.list(f"/v2/inAppPurchases/{item_id}/offerCodes"):
        if offer["attributes"]["name"] == OFFER and offer["attributes"].get("active"):
            return offer["id"]
    base = eintrag.find_price_point(
        store, f"/v2/inAppPurchases/{item_id}/pricePoints?filter[territory]={eintrag.BASE_TERRITORY}&limit=200", 0.0)
    points = {eintrag.BASE_TERRITORY: base}
    for point in store.list(f"/v1/inAppPurchasePricePoints/{base}/equalizations?include=territory&limit=200"):
        if float(point["attributes"]["customerPrice"]) != 0:
            sys.exit("Ein Land hätte einen Preis über 0, nichts angelegt")
        points[point["relationships"]["territory"]["data"]["id"]] = point["id"]
    for territory in eintrag.EXCLUDED_TERRITORIES:
        points.pop(territory, None)
    names = {territory: "${" + territory + "}" for territory in points}
    offer = store.create("inAppPurchaseOfferCodes", {
        "name": OFFER, "customerEligibilities": ["NON_SPENDER", "ACTIVE_SPENDER", "CHURNED_SPENDER"]}, {
            "inAppPurchase": one("inAppPurchases", item_id),
            "prices": many("inAppPurchaseOfferPrices", names.values())},
        included=[{"type": "inAppPurchaseOfferPrices", "id": name, "relationships": {
            "territory": one("territories", territory),
            "pricePoint": one("inAppPurchasePricePoints", points[territory])}}
            for territory, name in names.items()])
    print(f"Angebot angelegt, gratis in {len(points)} Ländern")
    return offer["id"]


def main():
    code, count = read_input()
    store = eintrag.Store()
    apps = store.list(f"/v1/apps?filter[bundleId]={eintrag.BUNDLE_ID}")
    app_id = next(a["id"] for a in apps if a["attributes"]["bundleId"] == eintrag.BUNDLE_ID)
    purchase = next(p for p in store.list(f"/v1/apps/{app_id}/inAppPurchasesV2")
                    if p["attributes"]["productId"] == PRODUCT)
    if purchase["attributes"]["state"] != "APPROVED":
        sys.exit(f"Kauf ist noch nicht freigegeben: {purchase['attributes']['state']}")
    offer_id = free_offer(store, purchase["id"])
    listing = f"/v1/inAppPurchaseOfferCodes/{offer_id}/customCodes"
    if not any(c["attributes"]["customCode"].upper() == code for c in store.list(listing)):
        store.create("inAppPurchaseOfferCodeCustomCodes", {"customCode": code, "numberOfCodes": count},
                     {"offerCode": one("inAppPurchaseOfferCodes", offer_id)})
    for item in store.list(listing):
        a = item["attributes"]
        print("Code angelegt:", a["numberOfCodes"], "Einlösungen, Ablauf", a.get("expirationDate"), "aktiv", a.get("active"))


if __name__ == "__main__":
    main()
