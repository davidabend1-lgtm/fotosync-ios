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
        XCTAssertTrue(firstName.waitForExistence(timeout: 30))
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
        let result = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'successful'")).firstMatch
        let answered = result.waitForExistence(timeout: 90)
        dump("connection")
        XCTAssertTrue(answered)
        let keepEncryption = app.buttons["Secure (keep encryption)"]
        if keepEncryption.waitForExistence(timeout: 2) { tap(keepEncryption, "keep-encryption") }
        mark("connected")
        pause(4)
        tap(app.buttons["Save"], "save")
        if springboard.buttons["Allow"].waitForExistence(timeout: 6) {
            tap(springboard.buttons["Allow"], "allow-notifications")
        }

        // iOS bietet an, das Passwort zu speichern; das Blatt läge sonst über der Kaufansicht.
        dismissSavePassword()

        // 3. Testphase starten und sichern
        let trial = app.buttons["Try free for 7 days"]
        XCTAssertTrue(trial.waitForExistence(timeout: 40))
        mark("paywall")
        pause(4)
        tap(trial, "start-trial")
        pause(4)
        dump("purchase-sheet", springboard)
        confirmPurchase()
        XCTAssertTrue(trial.waitForNonExistence(timeout: 30))
        mark("home")
        pause(3)
        let backUp = app.buttons["Back up now"]
        XCTAssertTrue(backUp.waitForExistence(timeout: 20))
        tap(backUp, "back-up-now")
        mark("backup-running")
        XCTAssertTrue(backUp.waitForNonExistence(timeout: 15))
        XCTAssertTrue(backUp.waitForExistence(timeout: 240))
        mark("backup-done")
        pause(3)
        dump("backup-done")

        // 4. Die Fotos auf dem NAS, gesehen mit der Dateien-App von iOS
        showInFiles()

        // 5. Zurück in Picture Nest
        app.activate()
        mark("back-in-app")
        pause(5)

        // Dieselben Fotos in „Wiederherstellen“, gelesen vom NAS
        let restore = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Restore'")).firstMatch
        if restore.exists {
            scrollTo(restore)
            tap(restore, "restore")
            pause(8)
            mark("restore-open")
            dump("restore")
            pause(2)
        }
        mark("end")
    }

    // MARK: - Schritte

    private func allowPhotos() {
        let allow = springboard.buttons["Allow Full Access"]
        XCTAssertTrue(allow.waitForExistence(timeout: 30))
        pause(2)
        tap(allow, "allow-photos")
    }

    /// Bestätigt das Kaufblatt des nachgebauten App Stores.
    private func confirmPurchase() {
        for _ in 0..<4 {
            for host in [springboard, app] {
                for title in ["Get", "Purchase", "Buy", "Confirm", "OK"] {
                    let button = host.buttons[title]
                    if button.exists && button.isHittable {
                        tap(button, "purchase-\(title.lowercased())")
                        pause(3)
                        break
                    }
                }
            }
            if app.buttons["Back up now"].exists && !app.buttons["Try free for 7 days"].exists { return }
            pause(1)
        }
    }

    private func dismissSavePassword() {
        let end = Date().addingTimeInterval(20)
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

    /// Verbindet die Dateien-App mit dem NAS und öffnet den Ordner mit den gesicherten Fotos.
    /// Klappt etwas nicht, läuft die Aufnahme weiter: die Abzüge zeigen, wo es hing.
    private func showInFiles() {
        continueAfterFailure = true
        defer { continueAfterFailure = false }
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launchArguments = ["-AppleLanguages", "(en)"]
        files.launch()
        mark("files")
        pause(4)
        dump("files", files)
        // Zweimal: Aus einem geöffneten Ordner zurück zur Übersicht mit den Speicherorten.
        for _ in 0..<2 { tapIfThere(files.tabBars.buttons["Browse"], "files-browse"); pause(1.5) }
        dump("files-browse", files)
        for name in ["More", "OverflowBarButtonItem", "Menu", "More options"] {
            if tapIfThere(files.buttons[name].firstMatch, "files-more") { break }
        }
        pause(2)
        dump("files-more", files)
        guard tapIfThere(files.buttons["Connect to Server"], "files-connect") else { return }
        pause(2)
        dump("files-connect", files)
        let server = files.textFields.firstMatch
        guard tapIfThere(server, "files-server") else { return }
        server.typeText("smb://fritz.nas")
        pause(1)
        tapIfThere(files.buttons["Connect"].firstMatch, "files-connect-now")
        pause(4)
        dump("files-login", files)
        for label in ["Registered User"] {
            for element in [files.buttons[label], files.cells[label], files.staticTexts[label]] {
                if tapIfThere(element.firstMatch, "files-registered") { break }
            }
        }
        pause(1)
        if tapIfThere(files.textFields.firstMatch, "files-user") {
            files.textFields.firstMatch.typeText("anna")
        }
        if tapIfThere(files.secureTextFields.firstMatch, "files-password") {
            files.secureTextFields.firstMatch.typeText(ProcessInfo.processInfo.environment["REVIEW_PASSWORD"] ?? "")
        }
        dump("files-credentials", files)
        for name in ["Next", "Connect"] where tapIfThere(files.buttons[name].firstMatch, "files-next") { break }
        pause(5)
        mark("files-connected")
        dump("files-connected", files)
        tapIfThere(files.buttons["Done"].firstMatch, "files-done")
        pause(2)
        for folder in ["FRITZ.NAS", "Fotos", "Anna", "2026", "Dec2026"] {
            for element in [files.cells.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier BEGINSWITH %@", folder, folder)).firstMatch,
                            files.staticTexts[folder].firstMatch] {
                if tapIfThere(element, "files-folder-\(folder)") { break }
            }
            pause(3)
            dump("files-\(folder)", files)
        }
        pause(6)
        mark("files-photos")
        dump("files-photos", files)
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
        XCTAssertTrue(element.waitForExistence(timeout: 20), name)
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
