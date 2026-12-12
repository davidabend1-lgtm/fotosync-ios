import Foundation

/// Einrichtung an andere Familien-iPhones weitergeben: NAS-Adresse, Freigabe, Ordner
/// und Ordnerart als Link `swissphotosafe://setup?…` (auch als QR-Code).
///
/// Bewusst ohne Benutzer, Passwort und Namen: jedes Familienmitglied hat einen eigenen
/// FRITZ!Box-Benutzer und einen eigenen Ordner.
public struct SetupLink: Equatable, Sendable {
    public var host: String
    public var share: String
    public var rootFolder: String
    public var monthStyle: MonthFolderStyle
    public var encrypt: Bool

    public init(host: String, share: String, rootFolder: String, monthStyle: MonthFolderStyle, encrypt: Bool) {
        self.host = host
        self.share = share
        self.rootFolder = rootFolder
        self.monthStyle = monthStyle
        self.encrypt = encrypt
    }

    public static let scheme = "swissphotosafe"

    public var url: URL {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = "setup"
        c.queryItems = [
            URLQueryItem(name: "v", value: "1"),
            URLQueryItem(name: "host", value: host),
            URLQueryItem(name: "share", value: share),
            URLQueryItem(name: "root", value: rootFolder),
            URLQueryItem(name: "months", value: monthStyle.rawValue),
            URLQueryItem(name: "enc", value: encrypt ? "1" : "0"),
        ]
        return c.url!
    }

    /// Liest einen Einrichtungs-Link. `nil`, wenn es keiner ist oder die Adresse ungültig ist.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == "setup",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let host = value("host"), !host.isEmpty, host.count <= 253,
              NASAddress.hostProblem(host) == nil,
              let share = value("share"), !share.isEmpty, share.count <= 80,
              NASAddress.shareProblem(share) == nil else { return nil }
        self.host = host
        self.share = share
        self.rootFolder = RemotePathBuilder.sanitizePath(String((value("root") ?? "").prefix(200)))
        self.monthStyle = value("months").flatMap(MonthFolderStyle.init(rawValue:)) ?? .name
        self.encrypt = value("enc") != "0"
    }
}
