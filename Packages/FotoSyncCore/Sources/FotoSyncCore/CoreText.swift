import Foundation

/// Texte des Sync-Kerns, die in der App angezeigt werden. Der deutsche Text ist zugleich
/// der Schlüssel im String-Katalog der App (App/Resources/Localizable.xcstrings).
/// Unter Linux (Tests) bleibt der deutsche Text stehen.
enum CoreText {
    static func t(_ german: String) -> String {
        #if canImport(Darwin)
        return Bundle.main.localizedString(forKey: german, value: german, table: nil)
        #else
        return german
        #endif
    }
}
