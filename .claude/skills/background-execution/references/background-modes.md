# Background modes (UIBackgroundModes)

Some background work is granted by declaring a **capability** rather than scheduling a task. Background modes live in the `UIBackgroundModes` array in `Info.plist`; add them via Xcode -> target -> Signing and Capabilities -> + Capability -> Background Modes, then check the modes you need.

> The Background Modes capability is **not available for macOS apps**. For watchOS, add it to the appropriate watch target.

> **Use modes sparingly.** Apple: "If an alternative to executing in the background exists, use the alternative instead." Declaring modes you cannot justify draws App Review scrutiny and rejection (e.g. requesting continuous `location` when significant-change monitoring would do).

## The matrix

| Xcode label | `UIBackgroundModes` value | Grants | Platforms |
|---|---|---|---|
| Audio, AirPlay, and Picture in Picture | `audio` | Play audible content in background; AirPlay; PiP | iOS, tvOS, visionOS, watchOS |
| Location updates | `location` | Standard location service in background | iOS, watchOS |
| Voice over IP | `voip` | VoIP services (use with CallKit) | iOS, visionOS, watchOS |
| External accessory communication | `external-accessory` | Talk to an ExternalAccessory device delivering data at intervals | iOS |
| Uses Bluetooth LE accessories | `bluetooth-central` | Core Bluetooth central role in background | iOS, visionOS |
| Acts as a Bluetooth LE accessory | `bluetooth-peripheral` | Core Bluetooth peripheral role in background | iOS |
| Background fetch | `fetch` | Fetch content at intervals (now via `BGAppRefreshTask`) | iOS, tvOS, visionOS |
| Remote notifications | `remote-notification` | Silent/background push (`content-available`) | iOS, tvOS, visionOS, watchOS |
| Background processing | `processing` | `BGProcessingTask` scheduled work | iOS, tvOS, visionOS |
| Workout processing | `workout-processing` | Track activity via a watch workout session | watchOS |
| Uses Nearby Interaction | `nearby-interaction` | NearbyInteraction in background | iOS |
| Push to Talk | `push-to-talk` | Launch on push and play audio (PushToTalk framework) | iOS |

`fetch` and `processing` are covered in `bg-task-scheduler.md`; `remote-notification` and `voip` in `background-push.md`. The rest follow.

## Background location

Pick the lightest service that does the job. The `location` mode is for the *standard* (continuous) location service only; the event-driven services are delivered by Core Location waking or relaunching the app.

| Need | Service | `location` mode |
|---|---|---|
| Continuous track (navigation, workout) | `CLLocationUpdate.liveUpdates()` (iOS 17+) or `startUpdatingLocation()` | **Required** |
| Arrive at / leave a place, beacon proximity (geofence) | `CLMonitor` (iOS 17+) or `startMonitoring(for:)` | Not needed with Always authorization |
| Coarse movement (~500 m) | `startMonitoringSignificantLocationChanges()` | Not needed - Apple's named alternative to the mode |

`liveUpdates`, `CLMonitor`, region monitoring, and significant-change all **relaunch a terminated app into the background** when there is something to deliver. The app must restart the same service at launch (below) or delivery stops.

### Continuous updates (`CLLocationManager`)

```swift
var allowsBackgroundLocationUpdates: Bool   // CLLocationManager, iOS 9+, default false
```

- Requires `location` in `UIBackgroundModes`. **Setting `allowsBackgroundLocationUpdates = true` without the `location` mode is a fatal error that terminates the app.**
- With it `true` and `startUpdatingLocation()` called, Core Location keeps the app running for continuous updates after backgrounding.
- **Prefer the significant-change service** where possible - it is battery-friendly and **relaunches a terminated app** on a new event:
  ```swift
  locationManager.startMonitoringSignificantLocationChanges()
  ```
  On relaunch, the launch options contain `UIApplication.LaunchOptionsKey.location`; recreate the location manager and call the method again to keep receiving events. Expect events no sooner than ~500 m of movement and at most about every 5 minutes. Region monitoring (`startMonitoring(for:)`) behaves similarly - it wakes/relaunches on enter/exit.
- `showsBackgroundLocationIndicator` (iOS 11+) controls the blue indicator for **Always**-authorized apps. **When In Use** apps always get the indicator automatically when location is used in background.
- Authorization: unattended background use (geofences / significant-change waking a terminated app) needs **Always**. **When In Use** supports background continuation only while an update session is running with `allowsBackgroundLocationUpdates = true`. Add the `NSLocation*UsageDescription` purpose strings.

### Continuous updates (`CLLocationUpdate.liveUpdates`, iOS 17+)

`for try await update in CLLocationUpdate.liveUpdates(.fitness)` replaces the delegate. With the `location` mode declared, there are two ways to keep updates flowing after the app backgrounds:

- an active **Live Activity** - Apple's preferred way, with nothing else to hold; or
- a held **`CLBackgroundActivitySession`**, which shows the blue location indicator and keeps a When In Use app "in use".

```swift
@MainActor
final class WorkoutTracker {
    private var backgroundActivity: CLBackgroundActivitySession?   // deallocation ends background access
    private var updates: Task<Void, Never>?

    /// Start from the foreground; call again at launch to rejoin a session that was already running.
    func start() {
        guard updates == nil else { return }
        backgroundActivity = CLBackgroundActivitySession()
        updates = Task {
            do {
                for try await update in CLLocationUpdate.liveUpdates(.fitness) {
                    if let location = update.location { record(location) }
                }
            } catch { /* log */ }
        }
    }

    func stop() {
        updates?.cancel(); updates = nil
        backgroundActivity?.invalidate(); backgroundActivity = nil
    }
}
```

- **Hold the session in a long-lived property.** Releasing it invalidates it and ends background access.
- A *new* session can only start in the foreground; from the background you can only rejoin one that was already running.
- The session covers the app's location use as a whole: `CLMonitor` events flow under it too.

### Geofencing (`CLMonitor`, iOS 17+)

`CLMonitor` is an actor that watches *conditions* - `CLMonitor.CircularGeographicCondition(center:radius:)` or `CLMonitor.BeaconIdentityCondition` - and reports each change of state through the `events` async sequence. It replaces `startMonitoring(for:)`.

```swift
@MainActor
final class GeofenceService {
    static let shared = GeofenceService()
    private var session: CLServiceSession?     // hold it for as long as the feature is on
    private var events: Task<Void, Never>?

    /// Call when the user turns the feature on (foreground), and again on EVERY launch while it is on.
    func start() {
        guard events == nil else { return }                       // one monitor per name, one consumer
        session = CLServiceSession(authorization: .always)        // iOS 18+: what makes Always effective
        events = Task {
            let monitor = await CLMonitor("geofences")            // same name on every launch
            if await monitor.record(for: "home") == nil {         // conditions persist across launches
                let home = CLLocationCoordinate2D(latitude: 37.3349, longitude: -122.0090)
                await monitor.add(CLMonitor.CircularGeographicCondition(center: home, radius: 200),
                                  identifier: "home", assuming: .unsatisfied)
            }
            do {
                for try await event in await monitor.events {     // never stop awaiting
                    if event.state == .satisfied { await arrived(at: event.identifier) }
                }
            } catch { /* log */ }
        }
    }
}

// AppDelegate - a geofence event relaunches the app straight into the background:
func application(_ application: UIApplication,
                 didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    if settings.geofencingEnabled { GeofenceService.shared.start() }
    return true
}
```

Rules:

- **Re-create the monitor with the same name at every launch** and start awaiting `events` again - one way is `didFinishLaunchingWithOptions`. If the app does not, a relaunch delivers nothing.
- **Only one `CLMonitor` instance per name** at a time; a second one misbehaves. Keep one long-lived task awaiting `events`: a change that happens while nobody is awaiting is not reflected until someone does.
- Conditions and their last state **persist across launches**. Read them back with `record(for:)` / `identifiers` instead of re-adding blindly or mirroring them in your own store. A new condition starts as `.unknown` unless you pass `assuming:`.
- At most **20 conditions per app** at a time, of any type. Monitoring only begins after the first unlock following a reboot.
- Use it from the app only. From a widget or extension it launches the app instead and breaks the one-instance rule.
- The wake is brief. Do a small write or post a notification; take a task assertion (`task-assertions.md`) for anything longer.

### Authorization for background location (`CLServiceSession`, iOS 18+)

A `CLServiceSession` declares the authorization a feature needs; Core Location prompts as needed while it is held.

- Iterating `liveUpdates` or `CLMonitor.events` already holds an *implicit* When In Use session (unless `NSLocationRequireExplicitServiceSession` is set in `Info.plist`).
- **Always authorization only takes effect while an explicit `CLServiceSession(authorization: .always)` is held**, and one can only start being held in the foreground. An Always-authorized app with no such session gets nothing from `liveUpdates` or `CLMonitor.events` once it is no longer in use.
- Tie each session's lifetime to the feature, and hold it through backgrounding.
- **After any relaunch, re-take every session and restart every sequence immediately.** Core Location remembers a terminated app's sessions and relaunches it to deliver events, but only keeps that memory for a few seconds after launch; whatever the app has not re-created by then is dropped.
- A When In Use app receives nothing in the background unless a Live Activity or `CLBackgroundActivitySession` is in effect.
- When updates stop, read the reason instead of guessing: `CLLocationUpdate` and `CLMonitor.Event` carry diagnostic flags (`authorizationDenied`, `insufficientlyInUse`, `serviceSessionRequired`, ...), and `session.diagnostics` reports `alwaysAuthorizationDenied`.

## Background audio

The `audio` mode keeps the app running for playback or microphone capture, but only alongside an **active** `AVAudioSession` with a background-capable category - the mode alone is not enough. Background audio is deep enough (categories, recording while locked, interruptions, route changes, mic permission) to have its own file: see `background-audio.md`.

## Bluetooth, external accessory, nearby interaction, push-to-talk

- `bluetooth-central` / `bluetooth-peripheral` let a Core Bluetooth app keep a BLE connection alive in the background (central or peripheral role). State preservation/restoration lets the system relaunch the app for Bluetooth events.
- `external-accessory` keeps an ExternalAccessory session alive for hardware that streams data at intervals.
- `nearby-interaction` allows NearbyInteraction ranging in background (details below).
- `push-to-talk` (PushToTalk framework) launches the app on a PTT push and plays audio.

These are niche; reach for them only with concrete hardware/protocol requirements, and expect App Review to ask why.

### Nearby Interaction (UWB ranging)

By default an `NISession` is **suspended when the app backgrounds or the screen locks** (`sessionWasSuspended(_:)`), and is invalidated if the app stays in the background too long. A suspended session does not resume on its own: after `sessionSuspensionEnded(_:)`, call `run(_:)` again with the same configuration. Declare the `nearby-interaction` mode and use one of two ways to keep ranging:

- **An active Live Activity (iOS 18.4+).** While the app has one, it can keep using Nearby Interaction for UWB ranging in the background. The Live Activity is the user-visible sign that ranging continues, and its lifetime caps the session: the system ends a Live Activity after 8 hours.
- **A paired Bluetooth LE accessory (iOS 16+).** Run the session with `NINearbyAccessoryConfiguration(accessoryData:bluetoothPeerIdentifier:)` for an accessory that is LE-paired and connected, and also declare `bluetooth-central`. The session keeps running, but **the app gets no runtime and no `session(_:didUpdate:)` callbacks until it returns to the foreground** - the accessory consumes the UWB measurements and decides what to do.

## Deprecated background fetch

The legacy fetch path is **deprecated; use `BGAppRefreshTask`** (`bg-task-scheduler.md`):

```swift
// Deprecated - do not use in new code:
func application(_:performFetchWithCompletionHandler:)
UIApplication.shared.setMinimumBackgroundFetchInterval(_:)
```

Adding `BGTaskSchedulerPermittedIdentifiers` to `Info.plist` disables this old path entirely.
