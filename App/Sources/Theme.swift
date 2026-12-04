import SwiftUI
import UIKit

/// Farben und Verläufe der App an einem Ort.
enum Theme {
    /// Akzent: ruhiges Blaugrün, passend zu "sicher aufbewahrt".
    static let accent = Color.accentColor
    static let accentDeep = Color(red: 0.08, green: 0.36, blue: 0.72)
    static let success = Color.green
    static let warning = Color.orange

    static let background = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let ringTrack = Color(uiColor: .tertiarySystemFill)

    static let ringGradient = AngularGradient(
        colors: [Color(red: 0.16, green: 0.72, blue: 0.78), accentDeep, Color(red: 0.16, green: 0.72, blue: 0.78)],
        center: .center,
        startAngle: .degrees(0),
        endAngle: .degrees(360))

    static let heroGradient = LinearGradient(
        colors: [Color(red: 0.16, green: 0.72, blue: 0.78), accentDeep],
        startPoint: .topLeading,
        endPoint: .bottomTrailing)
}
