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

    private func showInFiles() {
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launchArguments = ["-AppleLanguages", "(en)"]
        files.launch()
        mark("files")
        pause(4)
        dump("files", files)
        let browse = files.tabBars.buttons["Browse"]
        if browse.exists { browse.tap(); pause(2) }
        dump("files-browse", files)
        for name in ["More", "Menu", "More options", "OverflowBarButtonItem"] {
            let more = files.buttons[name].firstMatch
            guard more.exists && more.isHittable else { continue }
            tap(more, "files-more")
            pause(2)
            dump("files-more", files)
            break
        }
        let connect = files.buttons["Connect to Server"]
        guard connect.exists else { return }
        tap(connect, "files-connect")
        pause(3)
        dump("files-connect", files)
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
