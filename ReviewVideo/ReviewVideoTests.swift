import StoreKitTest
import XCTest

/// Spielt das Drehbuch aus docs/app-pruefung.md in der echten App im Simulator durch, während
/// record.sh den Bildschirm aufnimmt. Kein Test im üblichen Sinn und nicht Teil der normalen Tests.
///
/// Jeder Schritt landet mit Uhrzeit (und Tipp-Position) in events.jsonl, damit sich das Video
/// danach schneiden und beschriften lässt.
final class ReviewVideoTests: XCTestCase {
    private let output = ProcessInfo.processInfo.environment["REVIEW_OUTPUT"] ?? NSTemporaryDirectory()
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var shots = 0

    // Die Wartezeiten sind grosszügig: Der Runner zeichnet und kodiert ohne Grafikkarte und
    // braucht für dieselbe Szene mal Sekunden, mal Minuten. Der Schnitt nimmt die Pausen heraus.

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testReviewScript() throws {
        let store = try SKTestSession(configurationFileNamed: "PictureNest")
        store.resetToDefaultState()
        store.clearTransactions()
        store.disableDialogs = false

        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]

        // 1. Begrüssung und Fotozugriff
        app.launch()
        mark("welcome")
        allowPhotos()
        pause(2)
        tap(app.buttons["Let's go"], "lets-go")

        // 2. NAS eintragen und Verbindung testen
        let firstName = app.textFields["First name"]
        XCTAssertTrue(firstName.waitForExistence(timeout: 240))
        pause(1.5)
        mark("settings")
        tap(firstName, "first-name")
        firstName.typeText("Anna\n")
        scrollTo(app.buttons["Test connection"])
        dump("settings")
        type("anna", into: field("FRITZ!Box user"), "user")
        let password = app.secureTextFields.firstMatch
        tap(password, "password")
        password.typeText((ProcessInfo.processInfo.environment["REVIEW_PASSWORD"] ?? "") + "\n")
        pause(1)
        scrollTo(app.buttons["Test connection"])
        tap(app.buttons["Test connection"], "test-connection")
        let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'successful'")).firstMatch
        let answered = result.waitForExistence(timeout: 240)
        dump("connection")
        XCTAssertTrue(answered)
        let keepEncryption = app.buttons["Secure (keep encryption)"]
        if keepEncryption.waitForExistence(timeout: 2) { tap(keepEncryption, "keep-encryption") }
        mark("connected")
        pause(4)
        tap(app.buttons["Save"], "save")
        if springboard.buttons["Allow"].waitForExistence(timeout: 15) {
            tap(springboard.buttons["Allow"], "allow-notifications")
        }

        // iOS bietet an, das Passwort zu speichern; das Blatt läge sonst über der Kaufansicht.
        dismissSavePassword()

        // 3. Testphase starten und sichern
        let trial = app.buttons["Try free for 7 days"]
        XCTAssertTrue(trial.waitForExistence(timeout: 240))
        mark("paywall")
        pause(4)
        tap(trial, "start-trial")
        pause(4)
        dump("purchase-sheet", springboard)
        confirmPurchase()
        XCTAssertTrue(app.buttons["Back up now"].waitForExistence(timeout: 240))
        mark("home")
        pause(3)
        let backUp = app.buttons["Back up now"]
        XCTAssertTrue(backUp.waitForExistence(timeout: 20))
        tap(backUp, "back-up-now")
        mark("backup-running")
        XCTAssertTrue(backUp.waitForNonExistence(timeout: 240))
        waitForBackup(backUp)
        mark("backup-done")
        pause(2)
        scrollToTop()
        mark("backup-done-top")
        pause(4)
        dump("backup-done")

        // 4. Dateien-App: der Weg zum NAS. Weiter geht es im Simulator nicht, er bleibt bei
        // „Connecting…“ stehen, ohne den Server je anzusprechen. Darum danach dieselben Ordner
        // in Picture Nest unter „Wiederherstellen“, gelesen vom NAS.
        showInFiles()
        app.activate()
        mark("back-in-app")
        pause(2)
        showInRestore()

        // 5. Zurück auf der Startseite
        for _ in 0..<3 {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            pause(1.5)
        }
        scrollToTop()
        mark("home-again")
        pause(5)
        mark("end")
    }

    // MARK: - Schritte

    private func allowPhotos() {
        let allow = springboard.buttons["Allow Full Access"]
        XCTAssertTrue(allow.waitForExistence(timeout: 240))
        pause(2)
        tap(allow, "allow-photos")
    }

    /// Bestätigt das Kaufblatt des nachgebauten App Stores („Purchase“) und die Meldung danach („OK“).
    private func confirmPurchase() {
        for title in ["Purchase", "OK"] {
            let end = Date().addingTimeInterval(180)
            var button: XCUIElement?
            while button == nil && Date() < end {
                button = [springboard.buttons[title], app.buttons[title]].first { $0.exists }
                pause(1)
            }
            guard let button else { return XCTFail("Kaufblatt ohne „\(title)“") }
            pause(1)
            tap(button, "purchase-\(title.lowercased())")
            pause(1)
        }
    }

    private func waitForBackup(_ backUp: XCUIElement) {
        let keepEncryption = app.buttons["Secure (keep encryption)"]
        let end = Date().addingTimeInterval(600)
        while Date() < end {
            if keepEncryption.exists { tap(keepEncryption, "keep-encryption-running") }
            if backUp.exists { return }
            pause(1)
        }
        XCTFail("Sicherung nicht fertig")
    }

    private func dismissSavePassword() {
        let end = Date().addingTimeInterval(45)
        while Date() < end {
            for host in [springboard, app] {
                let notNow = host.buttons["Not Now"]
                if notNow.exists {
                    pause(1)
                    tap(notNow, "not-now")
                    return
                }
            }
            pause(0.5)
        }
        dump("no-password-sheet", springboard)
    }

    private func showInFiles() {
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launchArguments = ["-AppleLanguages", "(en)"]
        files.launch()
        mark("files")
        pause(2)
        // Zweimal: Aus einem geöffneten Ordner zurück zur Übersicht mit den Speicherorten.
        for _ in 0..<2 { tapIfThere(files.tabBars.buttons["Browse"], "files-browse"); pause(1.5) }
        tapIfThere(files.buttons["More"].firstMatch, "files-more")
        pause(1.5)
        tapIfThere(files.buttons["Connect to Server"], "files-connect")
        let server = files.textFields["ServerAddressTextField"]
        if server.waitForExistence(timeout: 90) {
            pause(1)
            files.typeText("smb://fritz.nas")
            mark("files-typed")
            pause(3)
        }
        mark("files-end")
    }

    private func showInRestore() {
        let restore = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Restore'")).firstMatch
        scrollTo(restore)
        tap(restore, "restore")
        let year = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '2026'")).firstMatch
        let found = year.waitForExistence(timeout: 120)
        if !found { dump("restore-years") }
        XCTAssertTrue(found)
        pause(2)
        tap(year, "restore-year")
        let month = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Dec2026'")).firstMatch
        let monthFound = month.waitForExistence(timeout: 120)
        if !monthFound { dump("restore-months") }
        XCTAssertTrue(monthFound)
        pause(2)
        tap(month, "restore-month")
        pause(20)
        mark("restore-open")
        dump("restore")
        pause(3)
    }

    private func scrollToTop() {
        for _ in 0..<3 { app.swipeDown() }
        pause(1)
    }

    @discardableResult
    private func tapIfThere(_ element: XCUIElement, _ name: String) -> Bool {
        guard element.waitForExistence(timeout: 3), element.isHittable else { return false }
        tap(element, name)
        return true
    }

    // MARK: - Hilfen

    private func field(_ prompt: String) -> XCUIElement {
        app.textFields.matching(NSPredicate(format: "placeholderValue == %@ OR label == %@", prompt, prompt)).firstMatch
    }

    private func type(_ text: String, into element: XCUIElement, _ name: String) {
        tap(element, name)
        element.typeText(text + "\n")
        pause(0.5)
    }

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<8 where !(element.exists && element.isHittable) {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.62))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.36)))
        }
    }

    private func tap(_ element: XCUIElement, _ name: String) {
        XCTAssertTrue(element.waitForExistence(timeout: 120), name)
        let f = element.frame
        mark("tap-" + name, at: CGPoint(x: f.midX, y: f.midY))
        element.tap()
        mark("tapped-" + name)
    }

    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func mark(_ name: String, at point: CGPoint? = nil) {
        var event: [String: Any] = ["t": Date().timeIntervalSince1970, "name": name]
        if let point { event["x"] = point.x; event["y"] = point.y }
        guard var line = try? JSONSerialization.data(withJSONObject: event) else { return }
        line.append(0x0A)
        append(line, to: "events.jsonl")
    }

    /// Bild und Aufbau der Oberfläche festhalten, um den Ablauf anpassen zu können.
    private func dump(_ name: String, _ target: XCUIApplication? = nil) {
        shots += 1
        let base = String(format: "%02d-%@", shots, name)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: output + "/\(base).png"))
        append(Data((target ?? app).debugDescription.utf8), to: base + ".txt")
    }

    private func append(_ data: Data, to file: String) {
        let path = output + "/" + file
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    }
}
