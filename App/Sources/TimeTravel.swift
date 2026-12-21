import FotoSyncCore
import SwiftUI

/// Ein Aufnahmejahr: wie viele der zu sichernden Fotos und Videos schon auf dem NAS sind.
struct YearCoverage: Identifiable, Equatable, Sendable {
    let year: Int
    let total: Int
    let saved: Int

    var id: Int { year }
    var fraction: Double { total == 0 ? 1 : min(1, Double(saved) / Double(total)) }
    var isComplete: Bool { saved >= total }
}

/// Berechnet die „Zeitreise“ (Jahre und ihr Sicherungsstand). Das Durchgehen der Mediathek
/// läuft im Hintergrund und höchstens alle paar Minuten, ausser nach einer Sicherung.
@MainActor
@Observable
final class TimeTravelModel {
    static let shared = TimeTravelModel()

    private(set) var years: [YearCoverage] = []
    private(set) var isLoading = false
    private var loadedAt: Date?

    var completeCount: Int { years.filter(\.isComplete).count }

    func refresh(force: Bool = false) async {
        if SyncCoordinator.Demo.isActive {
            years = SyncCoordinator.Demo.screen == "empty" ? [] : Self.demoYears
            return
        }
        guard PhotoLibrary.isAuthorized, !isLoading else { return }
        if !force, let loadedAt, Date().timeIntervalSince(loadedAt) < 300 { return }
        guard let store = try? SyncCoordinator.shared.queueStore() else { return }
        isLoading = true
        defer { isLoading = false }
        let done = (try? await store.doneOriginalPhotoIDs()) ?? []
        let settings = SyncSettings.load()
        let result = await Task.detached(priority: .utility) {
            PhotoLibrary.yearCoverage(done: done, filter: settings.photoFilter, range: settings.photoRange)
        }.value
        withAnimation(.smooth) { years = result }
        loadedAt = Date()
    }

    private static let demoYears: [YearCoverage] = [
        (2015, 412), (2016, 688), (2017, 903), (2018, 1_204), (2019, 1_530), (2020, 1_122),
        (2021, 1_876), (2022, 2_310), (2023, 2_644), (2024, 2_987), (2025, 2_431), (2026, 1_904),
    ].map { YearCoverage(year: $0.0, total: $0.1, saved: $0.0 == 2026 ? $0.1 - 37 : $0.1) }
}

// MARK: - Karte auf der Startseite

/// Säulen je Jahr: Höhe = Anzahl Fotos, gefüllt = schon gesichert.
struct TimeTravelCard: View {
    let years: [YearCoverage]
    let completeCount: Int

    private var shown: [YearCoverage] { Array(years.suffix(10)) }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.title3)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.indigo)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Zeitreise").font(.headline)
                        Text("\(completeCount) von \(years.count) Jahren vollständig")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                YearBars(years: shown)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

private struct YearBars: View {
    let years: [YearCoverage]
    private let maxHeight: CGFloat = 74

    var body: some View {
        let largest = Double(years.map(\.total).max() ?? 1)
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(years) { year in
                let height = 18 + (maxHeight - 18) * CGFloat((Double(year.total) / max(largest, 1)).squareRoot())
                VStack(spacing: 5) {
                    ZStack(alignment: .bottom) {
                        Capsule().fill(.quaternary)
                        Capsule()
                            .fill(year.isComplete ? AnyShapeStyle(Self.complete) : AnyShapeStyle(Self.partial))
                            .frame(height: height * year.fraction)
                    }
                    .frame(height: height)
                    Text(verbatim: "’" + String(String(year.year).suffix(2)))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: maxHeight + 20, alignment: .bottom)
    }

    static let complete = LinearGradient(colors: [Color(red: 0.20, green: 0.78, blue: 0.62), Color(red: 0.10, green: 0.56, blue: 0.80)],
                                         startPoint: .top, endPoint: .bottom)
    static let partial = LinearGradient(colors: [Color(red: 1.00, green: 0.72, blue: 0.25), Color(red: 0.98, green: 0.45, blue: 0.30)],
                                        startPoint: .top, endPoint: .bottom)
}

// MARK: - Ansicht mit allen Jahren

struct TimeTravelView: View {
    private var model: TimeTravelModel { TimeTravelModel.shared }

    var body: some View {
        List {
            Section {
                ForEach(model.years.reversed()) { year in
                    YearRow(year: year)
                }
            } footer: {
                Text("Gezählt werden die Fotos und Videos auf diesem iPhone, die laut Zeitraum und Filter gesichert werden sollen.")
            }
        }
        .overlay {
            if model.years.isEmpty {
                if model.isLoading {
                    ProgressView()
                } else {
                    ContentUnavailableView("Zeitreise", systemImage: "calendar.badge.clock",
                                           description: Text("Gezählt werden die Fotos und Videos auf diesem iPhone, die laut Zeitraum und Filter gesichert werden sollen."))
                }
            }
        }
        .navigationTitle("Zeitreise")
        .refreshable { await model.refresh(force: true) }
        .task { await model.refresh() }
    }
}

private struct YearRow: View {
    let year: YearCoverage

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: String(year.year))
                    .font(.system(.title3, design: .rounded, weight: .bold))
                ProgressView(value: year.fraction)
                    .tint(year.isComplete ? .green : .orange)
                Text("\(year.saved.formatted()) von \(year.total.formatted()) gesichert")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if year.isComplete {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                    .accessibilityLabel("Vollständig")
            } else {
                Text("\(Int((year.fraction * 100).rounded(.down))) %")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
