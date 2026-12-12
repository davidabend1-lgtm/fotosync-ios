import SwiftUI

/// Begrüßung beim ersten Start: kurz erklären, dann Fotos erlauben und NAS einrichten.
struct OnboardingView: View {
    private let onFinish: () -> Void
    @State private var showSettings = false

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            ZStack {
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(Theme.heroGradient)
                    .frame(width: 112, height: 112)
                    .shadow(color: Theme.accentDeep.opacity(0.35), radius: 18, y: 10)
                Image(systemName: "photo.stack.fill")
                    .font(.system(size: 50, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.bottom, 28)
            .accessibilityHidden(true)

            Text("Deine Fotos,\nsicher zu Hause")
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(.center)
                .padding(.bottom, 12)

            Text("SwissPhotoSafe sichert die Fotos und Videos dieses iPhones auf das NAS deiner Fritzbox.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            VStack(alignment: .leading, spacing: 22) {
                Feature(symbol: "moon.stars.fill", tint: .indigo,
                        title: String(localized: "Nachts von selbst"),
                        text: String(localized: "Während das iPhone lädt und im WLAN ist."))
                Feature(symbol: "arrow.triangle.2.circlepath", tint: Theme.accent,
                        title: String(localized: "Macht da weiter, wo es aufgehört hat"),
                        text: String(localized: "Auch bei zehntausenden Fotos und Abbrüchen."))
                Feature(symbol: "lock.fill", tint: .green,
                        title: String(localized: "Bleibt bei dir"),
                        text: String(localized: "Keine Cloud. Nichts wird auf dem NAS gelöscht."))
            }
            .padding(.horizontal, 36)
            .padding(.top, 36)

            Spacer(minLength: 24)

            Button {
                start()
            } label: {
                Text("Los geht's")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
        .background(Theme.background.ignoresSafeArea())
        #if DEBUG
        // Für die Bildschirmfotos im CI: „Los geht's“ automatisch antippen.
        .task {
            guard SyncCoordinator.Demo.screen == "onboarding-start" else { return }
            try? await Task.sleep(for: .seconds(1.5))
            start()
        }
        #endif
        // Erst wenn die Einstellungen gespeichert sind und das Blatt zu ist, weiter zur
        // Startseite. (Nicht aus dem Blatt heraus wechseln, sonst hängt die Darstellung.)
        .task {
            // Gleich beim ersten Start nach dem Fotozugriff fragen (Popup von iOS).
            guard !SyncCoordinator.Demo.isActive, PhotoLibrary.isUndetermined else { return }
            try? await Task.sleep(for: .seconds(0.8))
            guard PhotoLibrary.isUndetermined, UIApplication.shared.applicationState == .active else { return }
            _ = await PhotoLibrary.requestAuthorizationOnce()
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            if SyncSettings.load().isComplete { finish() }
        }) {
            SettingsView(showsCancel: true)
        }
    }

    private func start() {
        // Zuerst der Fotozugriff, solange nichts anderes auf dem Bildschirm wechselt. Kommt
        // keine Frage, geht es trotzdem weiter (nie hängen); die Startseite zeigt dann die
        // Karte „Zugriff erlauben“.
        Task {
            if !SyncCoordinator.Demo.isActive && PhotoLibrary.isUndetermined {
                _ = await PhotoLibrary.requestAuthorizationOnce()
            }
            showSettings = true
        }
    }

    private func finish() {
        onFinish()
    }
}

private struct Feature: View {
    let symbol: String
    let tint: Color
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
