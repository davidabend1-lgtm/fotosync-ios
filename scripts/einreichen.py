#!/usr/bin/env python3
"""Zeigt, was für die App-Prüfung noch fehlt, und reicht auf Wunsch ein.

  python3 scripts/einreichen.py                nur Stand anzeigen, ändert nichts
  python3 scripts/einreichen.py --hinweise     nur die Prüfhinweise eintragen (z. B. nach Rückfragen)
  python3 scripts/einreichen.py --erneut       beanstandete Einreichung nach der Korrektur neu abschicken
  python3 scripts/einreichen.py --einreichen   Prüfhinweise eintragen, Version und beide
                                               Käufe zusammen zur Prüfung einreichen

Von Hand in App Store Connect: Prüfvideo anhängen, App-Datenschutz veröffentlichen (dafür
hat Apple keine Schnittstelle). Umgebung wie bei store-eintrag.py.
"""
import argparse
import importlib.util
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("eintrag", ROOT / "scripts/store-eintrag.py")
eintrag = importlib.util.module_from_spec(spec)
spec.loader.exec_module(eintrag)
one = eintrag.one


def review_notes():
    notes = (ROOT / "docs/app-pruefung.md").read_text(encoding="utf-8").split("```")[1].strip()
    if len(notes) > 4000 or "<LINK" in notes:
        sys.exit("Prüfhinweise sind zu lang oder enthalten noch einen Platzhalter")
    return notes


def submit(store, app_id, version_id, purchase_versions):
    """Entwurf der Einreichung anlegen oder weiterverwenden, füllen und abschicken."""
    drafts = store.list(
        f"/v1/reviewSubmissions?filter[app]={app_id}&filter[platform]=IOS&filter[state]=READY_FOR_REVIEW")
    if drafts:
        draft_id = drafts[0]["id"]
    else:
        draft_id = store.create("reviewSubmissions", {"platform": "IOS"}, {"app": one("apps", app_id)})["id"]
    included = set()
    for item in store.list(f"/v1/reviewSubmissions/{draft_id}/items?include=appStoreVersion,inAppPurchaseVersion"):
        for link in item.get("relationships", {}).values():
            if isinstance(link.get("data"), dict):
                included.add(link["data"]["id"])
    wanted = [("appStoreVersion", "appStoreVersions", version_id)]
    wanted += [("inAppPurchaseVersion", "inAppPurchaseVersions", item) for item in purchase_versions]
    for relation, kind, item_id in wanted:
        if item_id not in included:
            store.create("reviewSubmissionItems", None, {
                "reviewSubmission": one("reviewSubmissions", draft_id), relation: one(kind, item_id)})
    count = len(store.list(f"/v1/reviewSubmissions/{draft_id}/items"))
    if count != len(wanted):
        sys.exit(f"Entwurf enthält {count} statt {len(wanted)} Teile, nicht eingereicht")
    store.update("reviewSubmissions", draft_id, {"submitted": True})
    state = store.call("GET", f"/v1/reviewSubmissions/{draft_id}")["data"]["attributes"]["state"]
    print(f"Eingereicht: {count} Teile, Stand {state}")


def resubmit(store, app_id, notes_current):
    """Beanstandete Einreichung nach der Korrektur erneut abschicken."""
    if not notes_current:
        sys.exit("Prüfhinweise sind nicht aktuell, zuerst --hinweise")
    found = store.list(
        f"/v1/reviewSubmissions?filter[app]={app_id}&filter[platform]=IOS&filter[state]=UNRESOLVED_ISSUES")
    if len(found) != 1:
        sys.exit(f"{len(found)} beanstandete Einreichungen statt einer")
    submission_id = found[0]["id"]
    for item in store.list(f"/v1/reviewSubmissions/{submission_id}/items"):
        if item["attributes"].get("state") == "REJECTED":
            store.update("reviewSubmissionItems", item["id"], {"resolved": True})
    store.update("reviewSubmissions", submission_id, {"submitted": True})
    state = store.call("GET", f"/v1/reviewSubmissions/{submission_id}")["data"]["attributes"]["state"]
    parts = [p["attributes"].get("state") for p in store.list(f"/v1/reviewSubmissions/{submission_id}/items")]
    print(f"Erneut eingereicht: Stand {state}, Teile {parts}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--einreichen", action="store_true")
    parser.add_argument("--hinweise", action="store_true")
    parser.add_argument("--erneut", action="store_true")
    options = parser.parse_args()
    notes = review_notes()
    store = eintrag.Store()
    apps = store.list(f"/v1/apps?filter[bundleId]={eintrag.BUNDLE_ID}")
    app_id = next(a["id"] for a in apps if a["attributes"]["bundleId"] == eintrag.BUNDLE_ID)
    versions = store.list(f"/v1/apps/{app_id}/appStoreVersions?filter[platform]=IOS")
    version = next(v for v in versions if v["attributes"]["versionString"] == eintrag.VERSION)
    print("Version:", version["attributes"]["versionString"], version["attributes"].get("appVersionState"))
    for item in store.list(f"/v1/reviewSubmissions?filter[app]={app_id}&filter[platform]=IOS"):
        print("Einreichung:", item["attributes"].get("state"), item["attributes"].get("submittedDate"))
        parts = store.list(f"/v1/reviewSubmissions/{item['id']}/items")
        print("  Teile:", [p["attributes"].get("state") for p in parts])
    missing = []

    build = store.call("GET", f"/v1/appStoreVersions/{version['id']}/build", missing_ok=True)
    build = (build or {}).get("data")
    print("Build:", build["attributes"]["version"] if build else "fehlt")
    if not build:
        missing.append("Build")

    detail = store.call("GET", f"/v1/appStoreVersions/{version['id']}/appStoreReviewDetail")["data"]
    if options.hinweise:
        store.update("appStoreReviewDetails", detail["id"], {"notes": notes})
        detail = store.call("GET", f"/v1/appStoreVersions/{version['id']}/appStoreReviewDetail")["data"]
    notes_current = (detail["attributes"].get("notes") or "").strip() == notes
    print("Prüfhinweise aktuell:", notes_current)
    videos = store.list(f"/v1/appStoreReviewDetails/{detail['id']}/appStoreReviewAttachments")
    states = [(v["attributes"]["fileName"], (v["attributes"].get("assetDeliveryState") or {}).get("state"),
               v["attributes"].get("fileSize"), v["attributes"].get("sourceFileChecksum")) for v in videos]
    print("Anhang:", states or "fehlt")
    if len(states) != 1 or states[0][1] != "COMPLETE":
        missing.append("genau ein fertig verarbeitetes Prüfvideo")

    purchase_versions = []
    products = {p["productId"] for p in eintrag.PURCHASES}
    for purchase in store.list(f"/v1/apps/{app_id}/inAppPurchasesV2"):
        if purchase["attributes"]["productId"] not in products:
            continue
        found = store.list(f"/v2/inAppPurchases/{purchase['id']}/versions")
        open_ones = [v for v in found if v["attributes"]["state"] in ("PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW")]
        print("Kauf:", purchase["attributes"]["name"], purchase["attributes"]["state"],
              [v["attributes"]["state"] for v in found])
        purchase_versions += [v["id"] for v in open_ones[:1]]
    if len(purchase_versions) != len(products):
        missing.append("beide Käufe bereit")

    print("Es fehlt:", ", ".join(missing) if missing else "nichts (App-Datenschutz prüft Apple beim Einreichen)")
    if options.erneut:
        resubmit(store, app_id, notes_current)
        return
    if not options.einreichen:
        return
    if missing:
        sys.exit("Nicht eingereicht")
    eintrag.fill_app_price(store, app_id)
    store.update("appStoreReviewDetails", detail["id"], {"notes": notes})
    submit(store, app_id, version["id"], purchase_versions)


if __name__ == "__main__":
    main()
