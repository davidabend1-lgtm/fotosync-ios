import MessageUI
import SwiftUI
import UIKit

/// Fehlerbericht per E-Mail an den Support: Empfänger, Betreff mit Version und Gerät sowie
/// das Diagnoseprotokoll (falls vorhanden) sind schon eingetragen. Ist auf dem iPhone kein
/// Mail-Konto eingerichtet, öffnet sich stattdessen das Teilen-Menü mit dem Protokoll bzw.
/// eine mailto-Adresse.
struct ReportProblemButton<Label: View>: View {
    @ViewBuilder var label: () -> Label

    @State private var showMail = false
    @State private var showShare = false

    var body: some View {
        Button {
            if MFMailComposeViewController.canSendMail() {
                showMail = true
            } else if Diagnostics.shared.hasLog {
                showShare = true
            } else if let url = ReportMail.mailtoURL {
                UIApplication.shared.open(url)
            }
        } label: {
            label()
        }
        .sheet(isPresented: $showMail) {
            MailComposer().ignoresSafeArea()
        }
        .sheet(isPresented: $showShare) {
            ActivitySheet(items: [ReportMail.subject, ReportMail.attachmentURL() ?? Diagnostics.shared.logURL])
        }
    }
}

enum ReportMail {
    static var subject: String {
        "SwissPhotoSafe \(AppVersionFooter.versionText): " + String(localized: "Problembericht")
    }

    static var body: String {
        let device = UIDevice.current
        return String(localized: "Bitte beschreibe kurz, was passiert ist:")
            + "\n\n\n\n"
            + "SwissPhotoSafe \(AppVersionFooter.versionText), \(device.model), \(device.systemName) \(device.systemVersion)"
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
        return data
    }

    /// Gekürzte Kopie als Datei, für das Teilen-Menü.
    static func attachmentURL() -> URL? {
        guard let data = attachmentData() else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(Diagnostics.shared.logURL.lastPathComponent)
        return (try? data.write(to: url, options: .atomic)) != nil ? url : nil
    }

    static var mailtoURL: URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = AppLinks.supportEmail
        parts.queryItems = [URLQueryItem(name: "subject", value: subject),
                            URLQueryItem(name: "body", value: body)]
        return parts.url
    }
}

/// Apple-Mailfenster mit vorausgefülltem Bericht.
private struct MailComposer: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let mail = MFMailComposeViewController()
        mail.mailComposeDelegate = context.coordinator
        mail.setToRecipients([AppLinks.supportEmail])
        mail.setSubject(ReportMail.subject)
        mail.setMessageBody(ReportMail.body, isHTML: false)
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
