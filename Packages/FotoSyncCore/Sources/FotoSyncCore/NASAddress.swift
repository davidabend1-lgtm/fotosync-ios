import Foundation

/// Prüft, was in den Einstellungen als NAS-Adresse und Freigabe eingetragen ist.
///
/// Die Adresse landet in einer `smb://`-URL. Zeichen wie `@`, `/`, `?` oder `#` könnten dort
/// Benutzer, Pfad oder Ziel verändern (z. B. „fritz.nas@anderer-server“), daher sind nur
/// Rechnernamen, IPv4- und IPv6-Adressen mit optionalem Port erlaubt.
public enum NASAddress {
    /// `nil`, wenn die Adresse gültig ist, sonst ein Hinweis für die Oberfläche.
    public static func hostProblem(_ host: String) -> String? {
        if host.isEmpty { return CoreText.t("Bitte die Adresse des NAS eintragen, z. B. fritz.nas.") }
        if host.count > 253 || !isValidHost(host) {
            return CoreText.t("Ungültige Adresse. Erlaubt sind ein Name wie fritz.nas oder eine IP-Adresse wie 192.168.178.1, ohne Leerzeichen, @ oder /.")
        }
        return nil
    }

    public static func shareProblem(_ share: String) -> String? {
        if share.isEmpty { return CoreText.t("Bitte die Freigabe eintragen, bei der FRITZ!Box FRITZ.NAS.") }
        let forbidden = Set<Character>(["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "@", "#", "%"])
        if share.count > 80 || share.contains(where: { forbidden.contains($0) || $0.isNewline || $0.asciiValue.map { $0 < 32 } == true }) {
            return CoreText.t("Ungültige Freigabe. Nur der Name der Freigabe, z. B. FRITZ.NAS, ohne / oder \\.")
        }
        return nil
    }

    public static func isValidHost(_ host: String) -> Bool {
        // [IPv6]:Port
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { return false }
            let inner = host[host.index(after: host.startIndex)..<close]
            let rest = host[host.index(after: close)...]
            guard !inner.isEmpty, inner.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }),
                  inner.contains(":") else { return false }
            if rest.isEmpty { return true }
            guard rest.first == ":" else { return false }
            return isValidPort(rest.dropFirst())
        }
        var name = Substring(host)
        if let colon = host.lastIndex(of: ":") {
            guard isValidPort(host[host.index(after: colon)...]) else { return false }
            name = host[..<colon]
        }
        guard !name.isEmpty, name.count <= 253 else { return false }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63
                && label.first != "-" && label.last != "-"
                && label.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" || $0 == "_" }
        }
    }

    /// `true`, wenn die Adresse nach einem Gerät im Heimnetz aussieht: private IPv4-/IPv6-Adressen,
    /// Namen ohne Punkt und typische Heimnetz-Endungen wie `.local`, `.box`, `.lan` oder `fritz.nas`.
    /// Nur ein Hinweis für die Oberfläche (z. B. beim Übernehmen eines Einrichtungs-Links), keine Sperre.
    public static func isLikelyHomeNetwork(_ host: String) -> Bool {
        var name = host.lowercased()
        if name.hasPrefix("[") {
            guard let close = name.firstIndex(of: "]") else { return false }
            name = String(name[name.index(after: name.startIndex)..<close])
            return isPrivateIPv6(name)
        }
        if let colon = name.lastIndex(of: ":") { name = String(name[..<colon]) }
        if name.hasSuffix(".") { name.removeLast() }
        guard !name.isEmpty else { return false }
        let octets = name.split(separator: ".", omittingEmptySubsequences: false)
        if octets.count == 4, octets.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) {
            let n = octets.compactMap { Int($0) }
            guard n.count == 4, n.allSatisfy({ (0...255).contains($0) }) else { return false }
            return n[0] == 10
                || (n[0] == 172 && (16...31).contains(n[1]))
                || (n[0] == 192 && n[1] == 168)
                || (n[0] == 169 && n[1] == 254)
                || n[0] == 127
        }
        if !name.contains(".") { return true }
        let homeSuffixes = [".local", ".box", ".lan", ".home", ".internal", ".home.arpa", ".localdomain", ".nas"]
        return homeSuffixes.contains { name.hasSuffix($0) }
    }

    private static func isPrivateIPv6(_ address: String) -> Bool {
        let a = address.lowercased()
        // fe80::/10 (Link-lokal), fc00::/7 (Unique Local)
        return a.hasPrefix("fe8") || a.hasPrefix("fe9") || a.hasPrefix("fea") || a.hasPrefix("feb")
            || a.hasPrefix("fc") || a.hasPrefix("fd")
    }

    private static func isValidPort(_ s: Substring) -> Bool {
        guard !s.isEmpty, s.count <= 5, s.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(s) else { return false }
        return (1...65535).contains(n)
    }
}
