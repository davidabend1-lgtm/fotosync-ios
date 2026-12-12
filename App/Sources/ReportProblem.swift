import MessageUI
import SwiftUI
import UIKit

/// Fehlerbericht per E-Mail an den Support: Empfänger, Betreff mit Version und Gerät sowie
/// das Diagnoseprotokoll (falls vorhanden) sind schon eingetragen. Ist auf dem iPhone kein
/// Mail-Konto eingerichtet, öffnet sich stattdessen das Teilen-Menü mit dem Protokoll bzw.
/// eine mailto-Adresse.
struct ReportProblemButton<Label: View>: View {
    /// Zusätzlicher Abschnitt für den Bericht, z. B. die Zusammenfassung der letzten Sicherung.
    /// Wird vor dem Senden wie das Protokoll von privaten Angaben bereinigt.
    var context: String? = nil
    @ViewBuilder var label: () -> Label

    @State private var showMail = false
    @State private var showShare = false

    var body: some View {
        Button {
            if MFMailComposeViewController.canSendMail() {
                showMail = true
            } else if Diagnostics.shared.hasLog {
                showShare = true
            } else if let url = ReportMail.mailtoURL(context: context) {
                UIApplication.shared.open(url)
            }
        } label: {
            label()
        }
        .sheet(isPresented: $showMail) {
            MailComposer(summary: context).ignoresSafeArea()
        }
        .sheet(isPresented: $showShare) {
            ActivitySheet(items: [ReportMail.body(context: context) as Any] + (ReportMail.attachmentURL().map { [$0 as Any] } ?? []))
        }
    }
}

enum ReportMail {
    static var subject: String {
        "SwissPhotoSafe \(AppVersionFooter.versionText): " + String(localized: "Problembericht")
    }

    /// Text der E-Mail. Enthält nur App-Version, Gerätetyp, iOS-Version und die bereinigte
    /// Zusammenfassung, keine Namen, Adressen oder Dateinamen.
    static func body(context: String?) -> String {
        let device = UIDevice.current
        var text = String(localized: "Bitte beschreibe kurz, was passiert ist:")
            + "\n\n\n\n---\n"
            + "SwissPhotoSafe \(AppVersionFooter.versionText), \(device.model), \(device.systemName) \(device.systemVersion)\n"
        if let context, !context.isEmpty {
            text += ReportPrivacy.scrub(context) + "\n"
        }
        return text
    }

    /// Höchstens so viel Protokoll geht mit (nur das Ende, dort steht der Fehler).
    /// Hält jeden Bericht deutlich unter 5 MB.
    static let maxAttachmentBytes = 1_000_000

    /// Das Ende des Diagnoseprotokolls, auf `maxAttachmentBytes` gekürzt.
    static func attachmentData() -> Data? {
        let log = Diagnostics.shared.logURL
        guard Diagnostics.shared.hasLog, let handle = try? FileHandle(forReadingFrom: log) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(maxAttachmentBytes) ? size - UInt64(maxAttachmentBytes) : 0
        try? handle.seek(toOffset: start)
        guard var data = try? handle.readToEnd() else { return nil }
        if start > 0, let newline = data.firstIndex(of: 0x0A) {
            data = Data("[…]\n".utf8) + data[data.index(after: newline)...]
        }
        // Private Angaben entfernen, bevor etwas das iPhone verlässt.
        return Data(ReportPrivacy.scrub(String(decoding: data, as: UTF8.self)).utf8)
    }

    /// Gekürzte Kopie als Datei, für das Teilen-Menü.
    static func attachmentURL() -> URL? {
        guard let data = attachmentData() else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(Diagnostics.shared.logURL.lastPathComponent)
        return (try? data.write(to: url, options: .atomic)) != nil ? url : nil
    }

    static func mailtoURL(context: String?) -> URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = AppLinks.supportEmail
        parts.queryItems = [URLQueryItem(name: "subject", value: subject),
                            URLQueryItem(name: "body", value: body(context: context))]
        return parts.url
    }
}

/// Apple-Mailfenster mit vorausgefülltem Bericht.
private struct MailComposer: UIViewControllerRepresentable {
    let summary: String?
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let mail = MFMailComposeViewController()
        mail.mailComposeDelegate = context.coordinator
        mail.setToRecipients([AppLinks.supportEmail])
        mail.setSubject(ReportMail.subject)
        mail.setMessageBody(ReportMail.body(context: summary), isHTML: false)
        if let data = ReportMail.attachmentData() {
            mail.addAttachmentData(data, mimeType: "text/plain",
                                   fileName: Diagnostics.shared.logURL.lastPathComponent)
        }
        return mail
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let dismiss: DismissAction
        init(dismiss: DismissAction) { self.dismiss = dismiss }

        func mailComposeController(_ controller: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult, error: Error?) {
            dismiss()
        }
    }
}

/// Teilen-Menü, falls kein Mail-Konto eingerichtet ist.
private struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Entfernt alles Private aus Berichten: NAS-Adresse, Freigabe, Benutzername, Name der Person,
/// Ordnernamen, IP- und E-Mail-Adressen, Pfade und Dateinamen. Kennwörter stehen nie im Protokoll.
enum ReportPrivacy {
    static func scrub(_ input: String) -> String {
        var text = input
        let settings = SyncSettings.load()
        let known: [(String, String)] = [
            (settings.host, "[NAS]"), (settings.share, "[Freigabe]"), (settings.username, "[Benutzer]"),
            (settings.ownerName, "[Name]"), (settings.rootFolder, "[Ordner]"),
        ]
        // Längere Werte zuerst, damit ein kurzer Wert nicht in einem längeren ersetzt wird.
        for (value, placeholder) in known.sorted(by: { $0.0.count > $1.0.count }) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 else { continue }
            text = text.replacingOccurrences(of: trimmed, with: placeholder, options: [.caseInsensitive])
        }
        for (pattern, replacement) in patterns {
            text = text.replacingOccurrences(of: pattern, with: replacement,
                                             options: [.regularExpression, .caseInsensitive])
        }
        return text
    }

    /// Reihenfolge wichtig: zuerst ganze Adressen und Pfade, dann einzelne Dateinamen.
    static let patterns: [(String, String)] = [
        (#"[a-z][a-z0-9+.-]*://[^\s"'<>]+"#, "[Adresse]"),
        (#"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, "[E-Mail]"),
        (#"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, "[IP]"),
        (#"(?<![\w:])(?=[0-9a-f:]*[a-f])(?:[0-9a-f]{0,4}:){2,7}[0-9a-f]{0,4}(?![\w:])"#, "[IP]"),
        (#"(?:[^\s/\\"'<>:]*[/\\])+[^\s/\\"'<>:]+\.[a-z0-9]{2,5}\b"#, "[Pfad]"),
        (#"(?:[/\\][^\s/\\"'<>:]+){2,}"#, "[Pfad]"),
        (#"[^\s/\\"'<>:()\[\]]+\.(heic|heif|jpe?g|png|gif|tiff?|dng|raw|webp|mov|mp4|m4v|avi|aae|vcf|pdf|txt|zip)\b"#, "[Datei].$1"),
    ]
}
