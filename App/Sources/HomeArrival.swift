import CoreLocation
import FotoSyncCore
import UIKit
import UserNotifications

/// Freiwilliger Auslöser „Beim Heimkommen sichern“.
///
/// Der Standort von Zuhause bleibt nur auf diesem iPhone (UserDefaults) und geht nie ans NAS,
/// an uns oder an Dritte. iOS meldet nur das Betreten des Bereichs (ca. 150 m), die App
/// verfolgt den Standort nicht laufend. Beim Heimkommen gibt iOS der App nur kurz Zeit:
/// sie sichert, was in rund 25 Sekunden geht, und erinnert mit einer Mitteilung an den Rest.
final class HomeArrival: NSObject, CLLocationManagerDelegate, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = HomeArrival()

    private let manager = CLLocationManager()
    private let defaults = UserDefaults.standard
    private static let regionID = "home"
    private static let enabledKey = "homeArrivalEnabled"
    private static let latitudeKey = "homeLatitude"
    private static let longitudeKey = "homeLongitude"
    private static let lastArrivalKey = "homeLastArrival"
    static let notificationCategory = "homeArrival"
    /// Radius des Bereichs „Zuhause“ in Metern.
    static let radius: CLLocationDistance = 150

    private var authorizationWaiters: [CheckedContinuation<Void, Never>] = []
    private var locationWaiter: CheckedContinuation<CLLocation?, Never>?

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    /// Beim App-Start aufrufen: iOS startet die App beim Heimkommen im Hintergrund neu
    /// und liefert das Ereignis an den Delegate, der dafür schon gesetzt sein muss.
    func start() {
        UNUserNotificationCenter.current().delegate = self
        if isEnabled && manager.monitoredRegions.isEmpty, let home { monitor(home) }
    }

    var isEnabled: Bool { defaults.bool(forKey: Self.enabledKey) }

    var home: CLLocationCoordinate2D? {
        guard defaults.object(forKey: Self.latitudeKey) != nil else { return nil }
        return CLLocationCoordinate2D(latitude: defaults.double(forKey: Self.latitudeKey),
                                      longitude: defaults.double(forKey: Self.longitudeKey))
    }

    /// `true`, wenn iOS den Standort „Immer“ erlaubt (sonst kommt beim Heimkommen nichts).
    var hasAlwaysPermission: Bool { manager.authorizationStatus == .authorizedAlways }

    enum SetupResult: Equatable {
        case ok
        case denied
        case noLocation
        case unavailable
    }

    /// Aktuellen Standort als Zuhause speichern und überwachen. Fragt nach der Erlaubnis.
    @MainActor
    func setHomeHere() async -> SetupResult {
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return .unavailable }
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
            await waitForAuthorization()
        }
        if manager.authorizationStatus == .authorizedWhenInUse {
            manager.requestAlwaysAuthorization()
            await waitForAuthorization(timeout: 30)
        }
        guard manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse else {
            return .denied
        }
        guard let location = await currentLocation() else { return .noLocation }
        defaults.set(location.coordinate.latitude, forKey: Self.latitudeKey)
        defaults.set(location.coordinate.longitude, forKey: Self.longitudeKey)
        defaults.set(true, forKey: Self.enabledKey)
        monitor(location.coordinate)
        Reminders.requestPermission()
        return hasAlwaysPermission ? .ok : .denied
    }

    /// Ausschalten und den gespeicherten Standort löschen.
    func disable() {
        for region in manager.monitoredRegions { manager.stopMonitoring(for: region) }
        defaults.removeObject(forKey: Self.enabledKey)
        defaults.removeObject(forKey: Self.latitudeKey)
        defaults.removeObject(forKey: Self.longitudeKey)
        defaults.removeObject(forKey: Self.lastArrivalKey)
    }

    private func monitor(_ center: CLLocationCoordinate2D) {
        for region in manager.monitoredRegions { manager.stopMonitoring(for: region) }
        let region = CLCircularRegion(center: center, radius: Self.radius, identifier: Self.regionID)
        region.notifyOnEntry = true
        region.notifyOnExit = false
        manager.startMonitoring(for: region)
    }

    // MARK: - Heimkommen

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard region.identifier == Self.regionID, isEnabled else { return }
        // Höchstens alle 2 Stunden (GPS-Ungenauigkeit am Rand des Bereichs).
        if let last = defaults.object(forKey: Self.lastArrivalKey) as? Date, Date().timeIntervalSince(last) < 2 * 3600 { return }
        defaults.set(Date(), forKey: Self.lastArrivalKey)
        DispatchQueue.main.async { Self.handleArrival() }
    }

    @MainActor
    private static func handleArrival() {
        let app = UIApplication.shared
        let holder = ArrivalTaskHolder()
        let work = Task { @MainActor in
            // Das WLAN verbindet sich oft erst ein paar Sekunden nach dem Betreten des Bereichs.
            for _ in 0..<6 {
                if await HomeNetwork.isOnWiFi() { break }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            let sync = SyncCoordinator.shared
            if !sync.isRunning, SyncSettings.load().isComplete {
                await sync.run(trigger: .arrival, until: Date().addingTimeInterval(20))
            }
            await sync.refreshStats()
            let open = sync.stats.pending + sync.stats.failed
            if open > 0 { notifyPending(open) }
            holder.end()
        }
        holder.id = app.beginBackgroundTask(withName: "Heimkommen") {
            work.cancel()
            holder.end()
        }
    }

    private static func notifyPending(_ count: Int) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Willkommen zu Hause")
        content.body = count == 1
            ? String(localized: "1 Datei wartet auf die Sicherung. Tippe, um jetzt zu sichern.")
            : String(localized: "\(count) Dateien warten auf die Sicherung. Tippe, um jetzt zu sichern.")
        content.categoryIdentifier = notificationCategory
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "homeArrival", content: content, trigger: nil))
    }

    /// Tippen auf die Mitteilung „Willkommen zu Hause“ startet die Sicherung.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.notification.request.content.categoryIdentifier == Self.notificationCategory {
            DispatchQueue.main.async { BackupLink.startBackup() }
        }
        completionHandler()
    }

    /// Mitteilungen auch zeigen, wenn die App offen ist (z. B. Erinnerungen).
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.content.categoryIdentifier == Self.notificationCategory ? [] : [.banner, .list])
    }

    // MARK: - Erlaubnis und Standort

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let waiters = authorizationWaiters
        authorizationWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    @MainActor
    private func waitForAuthorization(timeout: TimeInterval = 120) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            authorizationWaiters.append(c)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, !self.authorizationWaiters.isEmpty else { return }
                self.locationManagerDidChangeAuthorization(self.manager)
            }
        }
    }

    @MainActor
    private func currentLocation() async -> CLLocation? {
        await withCheckedContinuation { (c: CheckedContinuation<CLLocation?, Never>) in
            locationWaiter = c
            manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        locationWaiter?.resume(returning: locations.last)
        locationWaiter = nil
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        locationWaiter?.resume(returning: nil)
        locationWaiter = nil
    }
}

private final class ArrivalTaskHolder: @unchecked Sendable {
    var id: UIBackgroundTaskIdentifier = .invalid
    func end() {
        DispatchQueue.main.async {
            guard self.id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(self.id)
            self.id = .invalid
        }
    }
}

import SwiftUI

/// Einstellung „Beim Heimkommen sichern“.
struct HomeArrivalSection: View {
    @State private var enabled = HomeArrival.shared.isEnabled
    @State private var busy = false
    @State private var problem: String?
    @State private var always = HomeArrival.shared.hasAlwaysPermission
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { enabled }, set: toggle)) {
                Label("Beim Heimkommen sichern", systemImage: "house.fill")
            }
            .disabled(busy)
            if busy {
                HStack { ProgressView(); Text("Standort wird bestimmt …") }
            }
            if enabled && !busy {
                Button {
                    Task { await setHome() }
                } label: {
                    Label("Zuhause = aktueller Standort", systemImage: "location")
                }
                if !always {
                    Text("Damit es klappt, braucht SwissPhotoSafe den Standort „Immer“. Tippe unten auf „iOS-Einstellungen öffnen“ und wähle bei Standort „Immer“.")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                    Button("iOS-Einstellungen öffnen") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
        } footer: {
            Text("Freiwillig. Steh dazu zu Hause und schalte es ein. Kommst du heim, sichert SwissPhotoSafe kurz im Hintergrund und erinnert dich an den Rest. Der Standort von Zuhause bleibt nur auf diesem iPhone, die App verfolgt dich nicht und sendet keinen Standort weg. Ausschalten löscht ihn.")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { always = HomeArrival.shared.hasAlwaysPermission }
        }
    }

    private func toggle(_ on: Bool) {
        problem = nil
        if on {
            Task { await setHome() }
        } else {
            HomeArrival.shared.disable()
            enabled = false
        }
    }

    @MainActor
    private func setHome() async {
        busy = true
        let result = await HomeArrival.shared.setHomeHere()
        busy = false
        always = HomeArrival.shared.hasAlwaysPermission
        enabled = HomeArrival.shared.isEnabled
        switch result {
        case .ok: break
        case .denied:
            if !enabled { problem = String(localized: "Ohne Erlaubnis für den Standort geht das nicht.") }
        case .noLocation: problem = String(localized: "Standort konnte nicht bestimmt werden. Versuch es draussen oder am Fenster noch einmal.")
        case .unavailable: problem = String(localized: "Dieses iPhone kann Orte nicht überwachen.")
        }
    }
}
