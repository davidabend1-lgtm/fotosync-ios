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
            ActivitySheet(items: [ReportMail.subject, Diagnostics.shared.logURL])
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
        let log = Diagnostics.shared.logURL
        if Diagnostics.shared.hasLog, let data = try? Data(contentsOf: log) {
            mail.addAttachmentData(data, mimeType: "text/plain", fileName: log.lastPathComponent)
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
