import Photos
import SwiftUI
import UIKit

// MARK: - Stimmung der Startseite

/// Grundstimmung der Startseite. Sie bestimmt die Farben des Hintergrunds („Aurora“),
/// des Leuchtens hinter dem Ring und des Rings selbst. So sieht man auf einen Blick,
/// ob alles sicher ist, gerade gesichert wird oder etwas Aufmerksamkeit braucht.
enum NestMood: Equatable {
    /// Alles gesichert: ruhiges Blaugrün.
    case safe
    /// Sicherung läuft: lebendiges Blau.
    case working
    /// Fehler oder offene Dateien: warmes Bernstein.
    case attention
    /// Noch nie gesichert: frisches Violett-Blau.
    case fresh

    /// 3×3 Farben für den Mesh-Verlauf (oben nach unten, links nach rechts).
    func palette(dark: Bool) -> [Color] {
        let c = dark ? darkColors : lightColors
        return c.map { Color(red: $0.0, green: $0.1, blue: $0.2) }
    }

    /// Farben des Fortschrittsrings.
    var ringColors: [Color] {
        switch self {
        case .safe: return [Color(red: 0.20, green: 0.78, blue: 0.62), Color(red: 0.10, green: 0.56, blue: 0.80), Color(red: 0.20, green: 0.78, blue: 0.62)]
        case .working: return [Color(red: 0.25, green: 0.80, blue: 0.95), Color(red: 0.16, green: 0.42, blue: 0.95), Color(red: 0.42, green: 0.36, blue: 0.95), Color(red: 0.25, green: 0.80, blue: 0.95)]
        case .attention: return [Color(red: 1.00, green: 0.72, blue: 0.25), Color(red: 0.98, green: 0.45, blue: 0.30), Color(red: 1.00, green: 0.72, blue: 0.25)]
        case .fresh: return [Color(red: 0.55, green: 0.45, blue: 0.98), Color(red: 0.20, green: 0.55, blue: 0.98), Color(red: 0.55, green: 0.45, blue: 0.98)]
        }
    }

    /// Leuchten hinter dem Ring.
    var glow: Color {
        switch self {
        case .safe: return Color(red: 0.20, green: 0.78, blue: 0.70)
        case .working: return Color(red: 0.22, green: 0.55, blue: 1.00)
        case .attention: return Color(red: 1.00, green: 0.60, blue: 0.25)
        case .fresh: return Color(red: 0.50, green: 0.45, blue: 1.00)
        }
    }

    private typealias RGB = (Double, Double, Double)

    private var lightColors: [RGB] {
        switch self {
        case .safe:
            return [(0.47, 0.86, 0.80), (0.60, 0.90, 0.86), (0.55, 0.78, 0.97),
                    (0.70, 0.93, 0.88), (0.82, 0.95, 0.96), (0.72, 0.85, 0.99),
                    (0.90, 0.97, 0.96), (0.94, 0.97, 0.99), (0.92, 0.95, 1.00)]
        case .working:
            return [(0.45, 0.78, 1.00), (0.52, 0.66, 1.00), (0.66, 0.60, 1.00),
                    (0.62, 0.88, 1.00), (0.78, 0.86, 1.00), (0.76, 0.74, 1.00),
                    (0.90, 0.96, 1.00), (0.93, 0.95, 1.00), (0.94, 0.93, 1.00)]
        case .attention:
            return [(1.00, 0.80, 0.48), (1.00, 0.70, 0.55), (1.00, 0.62, 0.62),
                    (1.00, 0.88, 0.66), (1.00, 0.88, 0.80), (1.00, 0.80, 0.80),
                    (1.00, 0.96, 0.90), (1.00, 0.96, 0.94), (1.00, 0.95, 0.95)]
        case .fresh:
            return [(0.70, 0.62, 1.00), (0.60, 0.70, 1.00), (0.50, 0.80, 1.00),
                    (0.82, 0.76, 1.00), (0.82, 0.86, 1.00), (0.74, 0.90, 1.00),
                    (0.95, 0.94, 1.00), (0.94, 0.96, 1.00), (0.92, 0.97, 1.00)]
        }
    }

    private var darkColors: [RGB] {
        switch self {
        case .safe:
            return [(0.02, 0.34, 0.34), (0.03, 0.40, 0.36), (0.04, 0.24, 0.44),
                    (0.02, 0.22, 0.24), (0.03, 0.26, 0.30), (0.04, 0.16, 0.32),
                    (0.00, 0.06, 0.07), (0.00, 0.07, 0.09), (0.01, 0.05, 0.10)]
        case .working:
            return [(0.04, 0.26, 0.56), (0.10, 0.18, 0.62), (0.22, 0.12, 0.56),
                    (0.03, 0.30, 0.46), (0.06, 0.18, 0.44), (0.16, 0.10, 0.40),
                    (0.00, 0.07, 0.14), (0.01, 0.05, 0.14), (0.04, 0.03, 0.12)]
        case .attention:
            return [(0.48, 0.26, 0.04), (0.50, 0.16, 0.10), (0.46, 0.10, 0.18),
                    (0.34, 0.20, 0.04), (0.34, 0.12, 0.08), (0.30, 0.07, 0.14),
                    (0.09, 0.05, 0.01), (0.09, 0.03, 0.02), (0.08, 0.02, 0.04)]
        case .fresh:
            return [(0.24, 0.14, 0.56), (0.14, 0.18, 0.56), (0.04, 0.28, 0.52),
                    (0.18, 0.10, 0.40), (0.10, 0.14, 0.40), (0.03, 0.20, 0.38),
                    (0.05, 0.03, 0.12), (0.03, 0.04, 0.12), (0.01, 0.06, 0.11)]
        }
    }
}

// MARK: - Aurora-Hintergrund

/// Weicher Farbverlauf oben auf der Seite, der nach unten in den Hintergrund ausläuft.
/// Während einer Sicherung bewegt er sich langsam („atmet“); sonst steht er still, damit
/// er keinen Akku kostet. Bei „Bewegung reduzieren“ bewegt er sich nie.
struct NestBackdrop: View {
    let mood: NestMood
    var animated = false
    /// Anteil der Höhe, ab dem der Verlauf ausläuft.
    var fadeStart: Double = 0.30

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animated || reduceMotion)) { context in
            let t = animated && !reduceMotion ? context.date.timeIntervalSinceReferenceDate : 0
            MeshGradient(width: 3, height: 3,
                         points: Self.points(at: t),
                         colors: mood.palette(dark: colorScheme == .dark))
        }
        .mask {
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: fadeStart),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        }
        .background(Theme.background)
        .animation(.easeInOut(duration: 1.2), value: mood)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// Stützpunkte des 3×3-Gitters. Ecken bleiben fest, die Mitte wandert sanft.
    static func points(at t: TimeInterval) -> [SIMD2<Float>] {
        let a = Float(sin(t * 0.45)), b = Float(cos(t * 0.35)), c = Float(sin(t * 0.25 + 1))
        func p(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2<Float>(x, y) }
        let midTop = p(0.5 + 0.12 * a, 0)
        let midLeft = p(0, 0.45 + 0.10 * b)
        let center = p(0.5 + 0.16 * b, 0.5 + 0.12 * c)
        let midRight = p(1, 0.55 - 0.10 * a)
        let midBottom = p(0.5 - 0.12 * c, 1)
        return [p(0, 0), midTop, p(1, 0),
                midLeft, center, midRight,
                p(0, 1), midBottom, p(1, 1)]
    }
}

// MARK: - Fortschrittsring mit Glas-Kern

/// Der Ring der Startseite: farbiger Fortschritt um einen Kern aus „Liquid Glass“,
/// mit weichem Leuchten dahinter. Während der Sicherung pulsiert ein Lichtpunkt
/// an der Spitze des Rings.
struct NestRing<Center: View>: View {
    let fraction: Double
    let mood: NestMood
    let isActive: Bool
    var size: CGFloat = 230
    var lineWidth: CGFloat = 16
    @ViewBuilder let center: Center

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = min(max(fraction, 0), 1)
        ZStack {
            Circle()
                .fill(mood.glow.opacity(colorScheme == .dark ? 0.45 : 0.35))
                .frame(width: size * 0.95, height: size * 0.95)
                .blur(radius: 40)

            Circle()
                .stroke(.white.opacity(colorScheme == .dark ? 0.10 : 0.55), lineWidth: lineWidth)

            Circle()
                .trim(from: 0, to: shown)
                .stroke(AngularGradient(colors: mood.ringColors, center: .center,
                                        startAngle: .degrees(0), endAngle: .degrees(360)),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: mood.glow.opacity(0.5), radius: isActive ? 10 : 6)
                .opacity(shown > 0 ? 1 : 0)

            if isActive && shown > 0.01 {
                tip(at: shown)
            }

            center
                .frame(width: size - lineWidth * 2 - 22, height: size - lineWidth * 2 - 22)
                .glassEffect(.regular, in: Circle())
        }
        .frame(width: size, height: size)
        .animation(.smooth(duration: 0.8), value: shown)
    }

    /// Pulsierender Lichtpunkt an der Spitze des Fortschritts.
    private func tip(at shown: Double) -> some View {
        let radius = (size - lineWidth) / 2
        let angle = Angle.degrees(shown * 360 - 90).radians
        return Circle()
            .fill(.white)
            .frame(width: lineWidth * 0.55, height: lineWidth * 0.55)
            .shadow(color: .white.opacity(0.9), radius: 6)
            .phaseAnimator(reduceMotion || SyncCoordinator.Demo.isActive ? [1.0] : [0.7, 1.15]) { dot, scale in
                dot.scaleEffect(scale)
            } animation: { _ in .easeInOut(duration: 0.9) }
            .offset(x: radius * cos(angle), y: radius * sin(angle))
            .accessibilityHidden(true)
    }
}

// MARK: - Sicher im Nest (neueste gesicherte Fotos)

/// Ein Fächer mit den neuesten Fotos, die schon auf dem NAS liegen. Macht sichtbar, was
/// die App eigentlich tut: Erinnerungen in Sicherheit bringen.
struct SafeInNestStrip: View {
    /// PHAsset-IDs, neueste zuerst.
    let identifiers: [String]
    /// Vorführmodus: gezeichnete Platzhalter statt echter Fotos.
    var demo = false

    @State private var images: [String: UIImage] = [:]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale

    private var tile: CGFloat { dynamicTypeSize.isAccessibilitySize ? 96 : 74 }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title3)
                        .foregroundStyle(.green.gradient)
                        .symbolRenderingMode(.hierarchical)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Sicher im Nest").font(.headline)
                        Text("Deine neuesten Fotos, sicher auf dem NAS")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: -14) {
                        ForEach(Array(shown.enumerated()), id: \.element) { index, id in
                            thumbnail(id: id, index: index)
                                .zIndex(Double(shown.count - index))
                        }
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 6)
                }
                .scrollClipDisabled()
                .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: identifiers) { await load() }
    }

    private var shown: [String] { Array(identifiers.prefix(8)) }

    private func thumbnail(id: String, index: Int) -> some View {
        ZStack {
            if let image = images[id] {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if demo {
                DemoPhoto(seed: index)
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .frame(width: tile, height: tile)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.9), lineWidth: 2.5)
        }
        .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
        .rotationEffect(.degrees(index.isMultiple(of: 2) ? -4 : 3.5))
        .offset(y: index.isMultiple(of: 2) ? 0 : 3)
    }

    private func load() async {
        guard !demo, PhotoLibrary.isAuthorized, !shown.isEmpty else { return }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: shown, options: nil)
        var assets: [String: PHAsset] = [:]
        result.enumerateObjects { asset, _, _ in assets[asset.localIdentifier] = asset }
        let pixels = tile * displayScale
        for id in shown where images[id] == nil {
            guard let asset = assets[id] else { continue }
            if let image = await PhotoThumbnails.image(for: asset, pixels: pixels) {
                withAnimation(.easeOut(duration: 0.25)) { images[id] = image }
            }
            if Task.isCancelled { return }
        }
    }
}

/// Gezeichnete Platzhalter-Fotos für die Bildschirmfotos (keine echten Bilder im Repository).
private struct DemoPhoto: View {
    let seed: Int

    private static let scenes: [(symbol: String, colors: [Color])] = [
        ("mountain.2.fill", [Color(red: 0.36, green: 0.62, blue: 0.95), Color(red: 0.75, green: 0.88, blue: 1.0)]),
        ("sun.horizon.fill", [Color(red: 1.0, green: 0.55, blue: 0.35), Color(red: 1.0, green: 0.82, blue: 0.45)]),
        ("leaf.fill", [Color(red: 0.25, green: 0.62, blue: 0.38), Color(red: 0.70, green: 0.88, blue: 0.55)]),
        ("water.waves", [Color(red: 0.10, green: 0.55, blue: 0.75), Color(red: 0.50, green: 0.85, blue: 0.90)]),
        ("birthday.cake.fill", [Color(red: 0.95, green: 0.45, blue: 0.62), Color(red: 1.0, green: 0.78, blue: 0.80)]),
        ("snowflake", [Color(red: 0.55, green: 0.70, blue: 0.90), Color(red: 0.92, green: 0.95, blue: 1.0)]),
        ("pawprint.fill", [Color(red: 0.70, green: 0.50, blue: 0.35), Color(red: 0.95, green: 0.82, blue: 0.62)]),
        ("moon.stars.fill", [Color(red: 0.16, green: 0.18, blue: 0.45), Color(red: 0.45, green: 0.38, blue: 0.75)]),
    ]

    var body: some View {
        let scene = Self.scenes[seed % Self.scenes.count]
        LinearGradient(colors: scene.colors, startPoint: .bottomLeading, endPoint: .topTrailing)
            .overlay {
                Image(systemName: scene.symbol)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            }
    }
}

// MARK: - Aktionskachel

/// Grosse Kachel für eine Hauptfunktion (z. B. „Speicher freigeben“).
struct ActionTile: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
