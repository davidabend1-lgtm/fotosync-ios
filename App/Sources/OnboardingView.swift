import SwiftUI

/// Begrüßung beim ersten Start: kurz erklären, dann Fotos erlauben und NAS einrichten.
struct OnboardingView: View {
    private let onFinish: () -> Void
    @State private var showSettings = false
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            ZStack {
                Circle()
                    .fill(NestMood.fresh.glow.opacity(0.45))
                    .frame(width: 150, height: 150)
                    .blur(radius: 36)
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .fill(Theme.heroGradient)
                    .frame(width: 120, height: 120)
                    .shadow(color: Theme.accentDeep.opacity(0.35), radius: 18, y: 10)
                    .overlay {
                        RoundedRectangle(cornerRadius: 34, style: .continuous)
                            .strokeBorder(.white.opacity(0.35), lineWidth: 1)
                    }
                Image(systemName: "photo.stack.fill")
                    .font(.system(size: 52, weight: .semibold))
                    .foregroundStyle(.white)
                    .symbolEffect(.bounce, options: .nonRepeating, value: appeared)
            }
            .scaleEffect(appeared || reduceMotion ? 1 : 0.85)
            .opacity(appeared || reduceMotion ? 1 : 0)
            .padding(.bottom, 28)
            .accessibilityHidden(true)

            Text("Deine Fotos,\nsicher zu Hause")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .multilineTextAlignment(.center)
                .padding(.bottom, 12)

            Text("Picture Nest sichert die Fotos und Videos dieses iPhones auf das NAS deiner Fritzbox.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            VStack(alignment: .leading, spacing: 20) {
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
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.extraLarge)
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
        .background {
            NestBackdrop(mood: .fresh, fadeStart: 0.15)
        }
        .onAppear {
            withAnimation(.spring(duration: 0.7, bounce: 0.35).delay(0.1)) { appeared = true }
        }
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
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
