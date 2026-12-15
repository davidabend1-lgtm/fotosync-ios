import CoreImage.CIFilterBuiltins
import FotoSyncCore
import SwiftUI

/// Einrichtung per QR-Code oder Link an andere Familien-iPhones weitergeben
/// (NAS-Adresse, Freigabe, Ordner, ohne Benutzer und Passwort).
struct SetupShareView: View {
    let link: SetupLink

    var body: some View {
        List {
            Section {
                if let qr = Self.qrCode(for: link.url.absoluteString) {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 260)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical)
                        .accessibilityLabel(Text("QR-Code mit der Einrichtung"))
                }
                ShareLink(item: link.url) {
                    Label("Link senden …", systemImage: "square.and.arrow.up")
                }
            } footer: {
                Text("Auf dem anderen iPhone SwissPhotoSafe installieren, dann den QR-Code mit der Kamera scannen oder den Link antippen. Übernommen werden NAS-Adresse, Freigabe, Ordner und Ordnerart. Benutzer, Passwort und Name trägt jede Person selbst ein.")
            }
            Section("Wird weitergegeben") {
                LabeledContent("Adresse", value: link.host)
                LabeledContent("Freigabe", value: link.share)
                LabeledContent("Ordner", value: link.rootFolder.isEmpty ? "/" : link.rootFolder)
            }
        }
        .navigationTitle("Einrichtung weitergeben")
        .navigationBarTitleDisplayMode(.inline)
    }

    static func qrCode(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Ein geöffneter Einrichtungs-Link, der auf die Bestätigung wartet.
@MainActor
@Observable
final class IncomingSetup {
    static let shared = IncomingSetup()

    struct Pending: Identifiable {
        let id = UUID()
        let link: SetupLink
    }

    var pending: Pending?

    func receive(_ url: URL) -> Bool {
        guard let link = SetupLink(url: url) else { return false }
        pending = Pending(link: link)
        return true
    }

    func apply(_ link: SetupLink) {
        var settings = SyncSettings.load()
        let otherNAS = settings.host.lowercased() != link.host.lowercased()
            || settings.share.lowercased() != link.share.lowercased()
        if otherNAS {
            // Anderes NAS: Verschlüsselung neu bestimmen (beim nächsten Verbindungstest).
            EncryptionSetting.save(EncryptionPolicy(requiresEncryption: false))
            // Das gespeicherte Passwort gehört zum bisherigen NAS. Es darf nie ungefragt an eine
            // Adresse aus einem fremden Link gehen, deshalb muss es neu eingegeben werden.
            Keychain.deletePassword()
        }
        settings.host = link.host
        settings.share = link.share
        settings.rootFolder = link.rootFolder
        settings.monthFolderStyle = link.monthStyle
        // Ein Link darf die Verschlüsselung nur einschalten, nie ausschalten.
        if link.encrypt { settings.encryptTransfer = true }
        settings.save()
        SyncCoordinator.shared.show(message: String(localized: "Einrichtung übernommen. Trag in den Einstellungen deinen FRITZ!Box-Benutzer, das Passwort und deinen Namen ein und tippe auf „Verbindung testen“."))
    }
}

/// Bestätigung, bevor ein Einrichtungs-Link Einstellungen ändert.
struct SetupImportView: View {
    let link: SetupLink
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Adresse", value: link.host)
                    LabeledContent("Freigabe", value: link.share)
                    LabeledContent("Ordner", value: link.rootFolder.isEmpty ? "/" : link.rootFolder)
                } footer: {
                    Text("Übernimm die Einrichtung nur, wenn sie von jemandem aus deiner Familie kommt und die Adresse zu eurem NAS passt. Dein Passwort wird nicht übertragen. Zeigt der Link auf ein anderes NAS, gibst du dein Passwort danach neu ein.")
                }
                if !NASAddress.isLikelyHomeNetwork(link.host) {
                    Section {
                        Label("Diese Adresse liegt vermutlich nicht in deinem Heimnetz. Übernimm sie nur, wenn du sicher bist, dass es euer eigenes NAS ist.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                Section {
                    Button("Übernehmen") {
                        IncomingSetup.shared.apply(link)
                        onDone()
                    }
                    .bold()
                }
            }
            .navigationTitle("Einrichtung übernehmen?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { onDone() }
                }
            }
        }
    }
}
