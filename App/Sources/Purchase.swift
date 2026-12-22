import FotoSyncCore
import Foundation
import Observation
import StoreKit
import SwiftUI
import UserNotifications

/// Testphase und Einmalkauf (StoreKit 2).
///
/// Die Testphase ist nach Apples Richtlinie 3.1.1 ein kostenloser, nicht verbrauchbarer
/// In-App-Kauf („7-day Trial“). Ihr Beginn steht damit im Apple-Konto und beginnt nach dem
/// Löschen und Neuinstallieren nicht von vorn. Gesperrt werden nach Ablauf nur neue
/// Sicherungen, nie das Wiederherstellen vom NAS.
///
/// Nur der Store-Build (`STORE_BUILD`, gesetzt in `testflight.yml`) verlangt den Kauf. Selbst
/// installierte Testversionen können keine In-App-Käufe und bleiben unbegrenzt nutzbar.
@MainActor
@Observable
final class License {
    static let shared = License()

    /// Müssen genau so in App Store Connect angelegt sein (siehe README) und bleiben für immer gleich.
    enum ProductID {
        static let trial = "ch.davidabend.fotonest.trial7days"
        static let full = "ch.davidabend.fotonest.fullversion"
    }

    #if STORE_BUILD
    nonisolated static let isStoreBuild = true
    #else
    nonisolated static let isStoreBuild = false
    #endif

    enum Outcome: Equatable { case success, cancelled, pending, failed(String) }

    private(set) var purchased: Bool
    private(set) var trialStart: Date?
    private(set) var trialProduct: Product?
    private(set) var fullProduct: Product?
    /// Kaufansicht über der Startseite zeigen.
    var showPaywall = false
    /// „Jetzt sichern“ wurde angetippt, aber war gesperrt: nach dem Freischalten gleich sichern.
    var backupRequested = false

    private let enforced: Bool
    private let defaults: UserDefaults
    private let now: () -> Date
    private var updates: Task<Void, Never>?

    private static let purchasedKey = "licensePurchased"
    private static let trialStartKey = "licenseTrialStart"

    init(enforced: Bool = License.isStoreBuild, defaults: UserDefaults = .standard,
         now: @escaping () -> Date = { Date() }) {
        var enforced = enforced
        var purchased = defaults.bool(forKey: Self.purchasedKey)
        var trialStart = defaults.object(forKey: Self.trialStartKey) as? Date
        #if DEBUG
        // Vorführmodus für Bildschirmfotos: trial-start, trial, trial-over
        if let screen = SyncCoordinator.Demo.screen, screen.hasPrefix("trial") {
            enforced = true
            purchased = false
            switch screen {
            case "trial": trialStart = now().addingTimeInterval(-2.5 * 86_400)
            case "trial-over": trialStart = now().addingTimeInterval(-8 * 86_400)
            default: trialStart = nil
            }
        }
        #endif
        self.enforced = enforced
        self.defaults = defaults
        self.now = now
        self.purchased = purchased
        self.trialStart = trialStart
    }

    var state: LicenseState {
        TrialPolicy.state(enforced: enforced, purchased: purchased, trialStart: trialStart, now: now())
    }

    /// Preis des Einmalkaufs in der Währung des App Stores, z. B. „9,99 €“.
    var fullPrice: String? {
        if SyncCoordinator.Demo.isActive { return Decimal(string: "9.99")!.formatted(.currency(code: "EUR")) }
        return fullProduct?.displayPrice
    }

    // MARK: - Stand

    /// Beim App-Start: auf Käufe achten, die ausserhalb der Kaufansicht eintreffen
    /// (genehmigte Kaufanfrage, anderes Gerät, Rückerstattung).
    func start() {
        guard enforced, !SyncCoordinator.Demo.isActive, updates == nil else { return }
        updates = Task { [weak self] in
            for await result in StoreKit.Transaction.updates {
                if case .verified(let transaction) = result { await transaction.finish() }
                await self?.refresh()
            }
        }
        Task { await refresh() }
    }

    /// Liest den Stand aus StoreKit. Das geht auch ohne Internet; ein bekannter Kauf gilt weiter,
    /// bis Apple ihn ausdrücklich zurücknimmt.
    func refresh() async {
        guard enforced, !SyncCoordinator.Demo.isActive else { return }
        var owned = false
        for await result in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            switch transaction.productID {
            case ProductID.full: owned = true
            case ProductID.trial: rememberTrial(transaction.originalPurchaseDate)
            default: break
            }
        }
        if owned {
            setPurchased(true)
        } else if case .verified(let last)? = await StoreKit.Transaction.latest(for: ProductID.full),
                  last.revocationDate != nil {
            setPurchased(false)
        }
        updateNotifications()
    }

    private func rememberTrial(_ date: Date) {
        let start = min(date, trialStart ?? date)
        guard start != trialStart else { return }
        trialStart = start
        defaults.set(start, forKey: Self.trialStartKey)
    }

    private func setPurchased(_ value: Bool) {
        guard value != purchased else { return }
        purchased = value
        defaults.set(value, forKey: Self.purchasedKey)
    }

    /// Darf jetzt gesichert werden? Fragt StoreKit nur, wenn der gemerkte Stand sperren würde,
    /// damit eine Sicherung nie auf den App Store wartet.
    func allowsBackup() async -> Bool {
        if state.allowsBackup { return true }
        await refresh()
        return state.allowsBackup
    }

    /// Warum nicht gesichert wird, für Startseite und Kurzbefehl.
    var blockedMessage: String? {
        switch state {
        case .notStarted:
            return String(localized: "Zum Sichern zuerst die kostenlose Testphase starten.")
        case .expired:
            return String(localized: "Die Testphase ist beendet. Neue Fotos werden erst wieder gesichert, wenn Picture Nest freigeschaltet ist.")
        case .unlimited, .trial, .purchased:
            return nil
        }
    }

    // MARK: - Kaufen

    func loadProducts() async {
        guard enforced, !SyncCoordinator.Demo.isActive, trialProduct == nil || fullProduct == nil else { return }
        let products = (try? await Product.products(for: [ProductID.trial, ProductID.full])) ?? []
        for product in products {
            if product.id == ProductID.trial { trialProduct = product }
            if product.id == ProductID.full { fullProduct = product }
        }
    }

    func startTrial() async -> Outcome { await buy(trialProduct) }
    func buyFullVersion() async -> Outcome { await buy(fullProduct) }

    private func buy(_ product: Product?) async -> Outcome {
        guard let product else { return .failed(Self.storeUnavailable) }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                if transaction.productID == ProductID.full { setPurchased(true) }
                if transaction.productID == ProductID.trial { rememberTrial(transaction.originalPurchaseDate) }
                await transaction.finish()
                updateNotifications()
                return .success
            case .success(.unverified):
                return .failed(String(localized: "Der Kauf konnte nicht bestätigt werden. Bitte „Käufe wiederherstellen“ antippen."))
            case .pending:
                return .pending
            case .userCancelled:
                return .cancelled
            @unknown default:
                return .cancelled
            }
        } catch {
            return .failed(String(localized: "Der App Store meldet einen Fehler: \(error.localizedDescription)"))
        }
    }

    /// „Käufe wiederherstellen“: gleicht mit dem Apple-Konto ab.
    func restore() async -> Outcome {
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return .cancelled
        } catch {
            return .failed(String(localized: "Der App Store meldet einen Fehler: \(error.localizedDescription)"))
        }
        await refresh()
        return purchased ? .success : .failed(String(localized: "Zu deinem Apple-Konto wurde kein Kauf gefunden."))
    }

    static var storeUnavailable: String {
        String(localized: "Der App Store ist gerade nicht erreichbar. Prüfe die Internetverbindung und versuche es noch einmal.")
    }

    // MARK: - Mitteilungen

    /// Sagt einen Tag vor dem Ende und beim Ende der Testphase Bescheid, damit niemand glaubt,
    /// es werde weiter gesichert.
    private func updateNotifications() {
        guard self === License.shared else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["trial-ending", "trial-over"])
        guard case .trial(let ends, _) = state else { return }
        schedule("trial-ending", at: ends.addingTimeInterval(-86_400),
                 title: String(localized: "Testphase endet morgen"),
                 body: String(localized: "Danach sichert Picture Nest keine neuen Fotos mehr. Mit dem Einmalkauf geht es ohne Unterbrechung weiter."))
        schedule("trial-over", at: ends,
                 title: String(localized: "Testphase beendet"),
                 body: String(localized: "Neue Fotos werden nicht mehr gesichert. Zum Weitersichern Picture Nest öffnen und einmalig freischalten."))
    }

    private func schedule(_ id: String, at date: Date, title: String, body: String) {
        let seconds = date.timeIntervalSince(now())
        guard seconds > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: id, content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)))
    }
}

// MARK: - Startseite

/// Karte auf der Startseite: Testphase starten, verbleibende Tage oder abgelaufen.
/// Unsichtbar, wenn gekauft oder kein Kauf nötig ist.
struct LicenseCard: View {
    private var license: License { License.shared }

    var body: some View {
        switch license.state {
        case .unlimited, .purchased:
            EmptyView()
        case .notStarted:
            card(symbol: "gift.fill", tint: Theme.accent,
                 title: String(localized: "7 Tage kostenlos testen"),
                 text: String(localized: "Starte die Testphase, damit Picture Nest deine Fotos sichert."),
                 button: String(localized: "Testphase ansehen"))
        case .trial(_, let daysLeft):
            card(symbol: "hourglass", tint: Theme.accent,
                 title: LicenseText.daysLeft(daysLeft),
                 text: String(localized: "Danach einmalig freischalten, kein Abo."),
                 button: String(localized: "Freischalten"))
        case .expired:
            card(symbol: "lock.fill", tint: Theme.warning,
                 title: String(localized: "Testphase beendet"),
                 text: String(localized: "Neue Fotos werden nicht mehr gesichert. Deine Fotos auf dem NAS bleiben, und du kannst sie weiter wiederherstellen."),
                 button: String(localized: "Einmalig freischalten"))
        }
    }

    private func card(symbol: String, tint: Color, title: String, text: String, button: String) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                Text(text).font(.caption).foregroundStyle(.secondary)
                Button {
                    license.showPaywall = true
                } label: {
                    Text(button)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(tint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

enum LicenseText {
    static func daysLeft(_ days: Int) -> String {
        days == 1 ? String(localized: "Testphase: noch 1 Tag") : String(localized: "Testphase: noch \(days) Tage")
    }
}

/// Zeile in den Einstellungen mit dem Stand der Freischaltung.
struct LicenseSection: View {
    private var license: License { License.shared }

    var body: some View {
        if license.state != .unlimited {
            Section {
                NavigationLink {
                    PaywallView()
                } label: {
                    LabeledContent {
                        Text(status)
                    } label: {
                        Label("Vollversion", systemImage: "checkmark.seal")
                    }
                }
            }
        }
    }

    private var status: String {
        switch license.state {
        case .unlimited: return ""
        case .notStarted: return String(localized: "Nicht gestartet")
        case .trial(_, let days): return LicenseText.daysLeft(days)
        case .expired: return String(localized: "Testphase beendet")
        case .purchased: return String(localized: "Freigeschaltet")
        }
    }
}

// MARK: - Kaufansicht

/// Testphase starten und Einmalkauf. Nennt vor dem Start Dauer, Preis und was danach nicht mehr
/// geht (von Apple verlangt).
struct PaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var loading = true
    @State private var message: String?
    @State private var showRedeem = false
    /// Code-Fenster wurde geöffnet: eine Freischaltung ab jetzt kommt vom eingelösten Code.
    @State private var redeeming = false
    private var license: License { License.shared }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image(systemName: license.state == .purchased ? "checkmark.seal.fill" : "photo.stack.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 96, height: 96)
                    .background(Theme.heroGradient, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .accessibilityHidden(true)
                    .padding(.top, 24)

                Text(title)
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .multilineTextAlignment(.center)

                if license.state == .purchased {
                    Text("Danke! Picture Nest sichert deine Fotos ohne zeitliche Grenze.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    facts
                    buttons
                }

                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(Theme.warning)
                        .multilineTextAlignment(.center)
                }
                links
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
        .task { await load() }
        .offerCodeRedemption(isPresented: $showRedeem) { result in
            if case .failure(let error) = result {
                redeeming = false
                message = String(localized: "Der App Store meldet einen Fehler: \(error.localizedDescription)")
            } else {
                Task { await license.refresh() }
            }
        }
        // Der Kauf aus einem Code kann auch erst nach dem Schliessen des Fensters eintreffen.
        .onChange(of: license.state) { _, state in
            guard redeeming, state == .purchased else { return }
            redeeming = false
            finish()
        }
    }

    private var title: String {
        switch license.state {
        case .notStarted: return String(localized: "7 Tage kostenlos testen")
        case .trial(_, let days): return LicenseText.daysLeft(days)
        case .expired: return String(localized: "Testphase beendet")
        case .purchased, .unlimited: return String(localized: "Freigeschaltet")
        }
    }

    private var facts: some View {
        Card {
            VStack(alignment: .leading, spacing: 16) {
                if license.state != .expired {
                    fact("gift", String(localized: "7 Tage lang ist alles ohne Einschränkung nutzbar."))
                }
                fact("lock", license.state == .expired
                     ? String(localized: "Neue Fotos, Videos, Ordner und Kontakte werden nicht mehr gesichert, auch nicht nachts.")
                     : String(localized: "Danach werden neue Fotos, Videos, Ordner und Kontakte nicht mehr gesichert, auch nicht nachts."))
                fact("arrow.down.to.line", String(localized: "Gesicherte Fotos bleiben auf deinem NAS. Wiederherstellen geht immer, auch ohne Kauf."))
                fact("tag", priceText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var priceText: String {
        if let price = license.fullPrice {
            return String(localized: "Freischalten kostet einmalig \(price). Kein Abo, es wird nichts automatisch abgebucht.")
        }
        return String(localized: "Freischalten ist ein Einmalkauf. Kein Abo, es wird nichts automatisch abgebucht.")
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: symbol)
                .foregroundStyle(Theme.accent)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(text).font(.subheadline)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if license.fullPrice == nil {
            // Ohne Preis nichts anbieten: er muss vor dem Start der Testphase sichtbar sein.
            if loading {
                ProgressView()
            } else {
                Text(License.storeUnavailable)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Erneut versuchen") { Task { await load() } }
                    .buttonStyle(.bordered)
            }
        } else {
            VStack(spacing: 12) {
                if license.state == .notStarted {
                    Button {
                        perform { await license.startTrial() }
                    } label: {
                        wide(String(localized: "7 Tage kostenlos testen"))
                    }
                    .buttonStyle(.glassProminent)
                    Button {
                        perform { await license.buyFullVersion() }
                    } label: {
                        wide(buyTitle)
                    }
                    .buttonStyle(.glass)
                } else {
                    Button {
                        perform { await license.buyFullVersion() }
                    } label: {
                        wide(buyTitle)
                    }
                    .buttonStyle(.glassProminent)
                }
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(working)
        }
    }

    private var buyTitle: String {
        String(localized: "Einmalig freischalten für \(license.fullPrice ?? "")")
    }

    private func wide(_ text: String) -> some View {
        Text(text)
            .font(.headline)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
    }

    private var links: some View {
        VStack(spacing: 12) {
            if license.state != .purchased {
                HStack(spacing: 20) {
                    Button("Käufe wiederherstellen") {
                        perform { await license.restore() }
                    }
                    // Gratis-Codes gibt es in App Store Connect. Apple erlaubt keine eigenen Schlüssel (3.1.1).
                    Button("Code einlösen") {
                        message = nil
                        redeeming = true
                        showRedeem = true
                    }
                }
                .disabled(working)
            }
            HStack(spacing: 20) {
                if let url = AppLinks.privacyPolicy { Link("Datenschutzerklärung", destination: url) }
                if let url = AppLinks.support { Link("Hilfe und Kontakt", destination: url) }
            }
            .foregroundStyle(.secondary)
        }
        .font(.footnote)
    }

    private func load() async {
        loading = true
        await license.refresh()
        await license.loadProducts()
        loading = false
    }

    private func perform(_ action: @escaping () async -> License.Outcome) {
        working = true
        message = nil
        redeeming = false
        Task {
            let outcome = await action()
            working = false
            switch outcome {
            case .success: finish()
            case .cancelled: break
            case .pending: message = String(localized: "Der Kauf wartet noch auf eine Zustimmung, z. B. in der Familie. Danach schaltet sich Picture Nest von selbst frei.")
            case .failed(let text): message = text
            }
        }
    }

    private func finish() {
        let sync = SyncCoordinator.shared
        if license.state == .purchased {
            sync.show(message: String(localized: "Picture Nest ist freigeschaltet. Danke!"))
        } else {
            sync.show(message: String(localized: "Testphase gestartet: 7 Tage kostenlos."))
            // Damit die Hinweise zum Ende der Testphase ankommen.
            Reminders.requestPermission()
        }
        let startBackup = license.backupRequested
        license.backupRequested = false
        dismiss()
        if startBackup { ManualBackup.start() }
    }
}
