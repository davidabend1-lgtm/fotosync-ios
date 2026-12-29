# Background push, Notification Service Extensions, and PushKit / VoIP

Three push mechanisms run code without the user opening the app:

- **Background (silent) push** - the server signals that new content is available; the system wakes the app at an opportune time to fetch it.
- **Notification Service Extension** - an alert push marked `mutable-content` runs a small extension (not the app) for about 30 seconds before the notification is shown.
- **PushKit / VoIP push** - delivers an incoming-call invitation and wakes/launches the app even when not running.

## Background (silent) push

A background notification shows no alert, plays no sound, sets no badge. It wakes the app in the background. Requires the **`remote-notification`** background mode (`background-modes.md`).

### Registration and capabilities

- Enable **both** the Push Notifications capability (adds the `aps-environment` entitlement; registration fails without it) and the `remote-notification` background mode.
- Call `registerForRemoteNotifications()` on **every launch** and forward the token to your server each time. Never cache the token locally - APNs issues a new one after a restore from backup, an install on a new device, or an OS reinstall.
- **No user permission is needed.** `requestAuthorization` governs alerts, sounds, and badges only; without it the system still delivers remote notifications to the app silently. Do not gate registration on the permission prompt.

```swift
func application(_ application: UIApplication,
                 didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    application.registerForRemoteNotifications()      // every launch; shows no prompt
    return true
}

func application(_ application: UIApplication,
                 didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    let token = deviceToken.map { String(format: "%02x", $0) }.joined()
    Task { await pushTokenUploader.upload(token) }    // send it every time; never trust a cached copy
}

func application(_ application: UIApplication,
                 didFailToRegisterForRemoteNotificationsWithError error: any Error) {
    // No network, APNs unreachable, or a missing entitlement - retry later.
}
```

### Payload - only `content-available`

```json
{
  "aps": { "content-available": 1 },
  "myKey": "myValue"
}
```

The `aps` dictionary must contain **only** `content-available` and must **not** include `alert`, `sound`, or `badge` - any of those changes how the notification is handled.

### Required headers on the APNs request

- `apns-push-type: background` - **required** (required for watchOS, recommended everywhere). Missing this header is the classic cause of a silent push being silently dropped.
- `apns-priority: 5` - background pushes are low priority (use 10 only for user-facing alerts).
- `apns-topic: <bundle-id>`

### Handler

```swift
func application(_ application: UIApplication,
                 didReceiveRemoteNotification userInfo: [AnyHashable : Any],
                 fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
    Task {
        do {
            let gotNew = try await contentSync.refresh(userInfo: userInfo)
            completionHandler(gotNew ? .newData : .noData)   // call within ~30 s
        } catch {
            completionHandler(.failed)
        }
    }
}
```

- Called whether the app is foreground or background (with `remote-notification` enabled, the system launches/wakes the app into the background to call it).
- ~**30 seconds** of wall-clock time; you **must** call `completionHandler` with the best `UIBackgroundFetchResult` (`.newData` / `.noData` / `.failed`) or the app is terminated and gets fewer future wakeups.
- An `async` variant exists: `application(_:didReceiveRemoteNotification:) async -> UIBackgroundFetchResult`.
- watchOS: `WKExtensionDelegate.didReceiveRemoteNotification(_:fetchCompletionHandler:)`.

### Delivery is budgeted, not guaranteed

The system treats background pushes as **discretionary, low priority, and coalesced**:

- It may hold and delay delivery; when a newer one arrives it **discards the older held one and keeps only the newest**.
- It throttles delivery - do not send more than two or three per hour.
- A power-hungry app that processes them expensively gets woken less often.
- They are **not delivered to a force-quit app**, and a force-quit (or the app being killed) discards a push the system was holding. Otherwise a held push is delivered as soon as the user launches the app.

Never use a silent push for time-critical or guaranteed delivery. For that, use an **alert push** (`apns-push-type: alert`, `apns-priority: 10`, with `alert`/`sound`/`badge`) - delivered reliably and shown by the system even if the app is not running - or PushKit for calls. If code must run when that alert arrives, add a notification service extension (next section).

To send test pushes without a server, see `testing-and-debugging.md`.

## Notification Service Extension

A separate target (File > New > Target > Notification Service Extension) that the system launches **in its own process** when a qualifying alert push arrives. It gets about **30 seconds** to rewrite the notification before it is displayed: decrypt an end-to-end-encrypted body, download an image or other attachment too big for the payload, or fill in content from data on the device. The app is not launched or woken.

This is the dependable way to run code on push arrival: the trigger is a user-visible alert push, not a low-priority background push that the system throttles and coalesces. The cost is that it exists only for notifications the user will see. `UNNotificationServiceExtension`: iOS 10+, macOS 10.14+, watchOS 6+, visionOS 1+.

### When it runs (all required)

- `aps` contains `"mutable-content": 1`.
- `aps` contains an `alert` with a title, subtitle, or body. **A silent push, or one that only plays a sound or sets a badge, never reaches the extension.**
- The user allows alerts for the app. With alerts disabled the extension is not used, so unlike silent push this path depends on notification authorization.

```json
{
  "aps": {
    "mutable-content": 1,
    "alert": { "title": "New photo", "body": "Open to view" }
  },
  "image-url": "https://example.com/photo.jpg"
}
```

Send it with `apns-push-type: alert`. Make the payload's `alert` a usable fallback: it is exactly what the user sees if the extension fails or runs out of time.

### The contract

- Call `contentHandler` **exactly once**, as early as you can.
- At about 30 seconds the system calls `serviceExtensionTimeWillExpire()`: cancel in-flight work and deliver the best attempt immediately. If neither method calls the handler, the system shows the original content.
- Async work and the expiry callback run on different threads, so make the hand-off single-shot and guarded.

```swift
import UserNotifications

final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private let lock = NSLock()   // the download callback and the expiry callback run on different threads
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttempt: UNMutableNotificationContent?
    private var download: URLSessionDownloadTask?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        lock.withLock {
            self.contentHandler = contentHandler
            bestAttempt = request.content.mutableCopy() as? UNMutableNotificationContent
        }
        guard let link = request.content.userInfo["image-url"] as? String,
              let url = URL(string: link) else { deliver(); return }

        let task = URLSession.shared.downloadTask(with: url) { location, _, _ in
            // `location` is deleted when this closure returns: move it first, keeping a file extension.
            if let location, let attachment = try? Self.makeAttachment(movingFrom: location) {
                self.lock.withLock { self.bestAttempt?.attachments = [attachment] }
            }
            self.deliver()
        }
        lock.withLock { download = task }
        task.resume()
    }

    override func serviceExtensionTimeWillExpire() {
        lock.withLock { download }?.cancel()   // about 30 s are up
        deliver()                              // hand back whatever is ready, now
    }

    private func deliver() {                   // exactly once, whichever path gets here first
        lock.lock()
        let handler = contentHandler, content = bestAttempt
        contentHandler = nil
        lock.unlock()
        if let handler, let content { handler(content) }
    }

    private static func makeAttachment(movingFrom location: URL) throws -> UNNotificationAttachment {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        try FileManager.default.moveItem(at: location, to: file)
        return try UNNotificationAttachment(identifier: "image", url: file)
    }
}
```

### What the extension can and cannot do

- **It is not the app.** It has its own sandbox and lifetime, and nothing in the app's memory is reachable. Share files, defaults, and databases through an **app group** container, and credentials through a shared keychain access group.
- **It usually runs while the device is locked.** Whatever it reads must be readable then: keychain items stored `kSecAttrAccessibleAfterFirstUnlock`, files protected no more strictly than `.completeUntilFirstUserAuthentication`.
- **It cannot hide a notification.** Whatever it hands back is displayed. Suppressing delivery (handing back an empty `UNNotificationContent()`) needs the `com.apple.developer.usernotifications.filtering` entitlement on the extension target (iOS 13.3+), which Apple grants on request.
- **No extra runtime.** `beginBackgroundTask` is unavailable in extensions (`task-assertions.md`); the 30 seconds are the whole budget. Do one decrypt or one download, not a sync.
- **It does not wake the app.** To refresh the app's own content, send a background push as well.

## PushKit / VoIP

For **incoming-call invitations only**. `PKPushRegistry` (iOS 8+, macOS 10.15+, watchOS 6+, visionOS 1+); `PKPushType.voIP` (iOS 9+, watchOS 9+, visionOS 1+, Mac Catalyst 14+). VoIP payloads can be up to **5 KB** (vs 4 KB for normal pushes). Topic is `<bundle-id>.voip`. Set `apns-expiration: 0` so a stale call invite is not delivered late.

### The hard rule (iOS 13 SDK and later): every VoIP push must report a call to CallKit

If your app links against the iOS 13 SDK or later, **PushKit requires CallKit**. On **every** VoIP push you must promptly report an incoming call with `CXProvider.reportNewIncomingCall(with:update:completion:)`. If you fail to, the system **terminates the app**; repeated failures **revoke your app's VoIP-push launch privileges**. If you cannot adopt CallKit, do not use PushKit - use User Notifications (with a Notification Service Extension to decrypt content). Do not use VoIP pushes for chat, refresh, or any non-call data.

```swift
func registerForVoIPPushes() {
    voipRegistry = PKPushRegistry(queue: nil)
    voipRegistry.delegate = self
    voipRegistry.desiredPushTypes = [.voIP]    // assign LAST; this starts registration
}

func pushRegistry(_ registry: PKPushRegistry,
                  didReceiveIncomingPushWith payload: PKPushPayload,
                  for type: PKPushType,
                  completion: @escaping () -> Void) {
    guard type == .voIP else { completion(); return }
    let update = CXCallUpdate()
    update.remoteHandle = CXHandle(type: .phoneNumber, value: callerHandle)
    callProvider.reportNewIncomingCall(with: callUUID, update: update) { error in
        completion()                            // tell PushKit you are done
    }
    establishConnection(for: callUUID)          // connect to your VoIP server in parallel
}
```

Create the `CXProvider` early with a `CXProviderConfiguration`. After the initial push, exchange further call state over your own connection, not more pushes.

## APNs request shapes (server side, for reference)

```
# background (silent)
apns-push-type: background
apns-priority: 5
apns-topic: com.example.myapp
{ "aps": { "content-available": 1 } }

# alert (contrast: reliable, user-facing)
apns-push-type: alert
apns-priority: 10
apns-topic: com.example.myapp
{ "aps": { "alert": { "title": "Hi", "body": "New message" }, "sound": "default" } }

# alert that runs the notification service extension first
apns-push-type: alert
apns-priority: 10
apns-topic: com.example.myapp
{ "aps": { "mutable-content": 1, "alert": { "title": "New photo", "body": "Open to view" } }, "image-url": "https://..." }

# VoIP (PushKit)
apns-push-type: voip
apns-topic: com.example.myapp.voip
apns-expiration: 0
{ "callUUID": "1B4F...", "handle": "+15551234567", "callerName": "Jane" }
```

## Common mistakes

- Omitting `apns-push-type: background` -> the silent push is dropped with no client signal.
- Expecting silent push to always deliver -> it is throttled, coalesced, and not delivered to force-quit apps.
- Putting `alert`/`sound`/`badge` next to `content-available` -> changes the handling.
- Not calling the completion handler within ~30 s -> termination and fewer future wakeups.
- Waiting for the notification permission prompt before calling `registerForRemoteNotifications()`, or reusing a cached device token -> background pushes never arrive, or go to a dead token.
- Expecting a silent (or sound/badge-only) push to run the service extension -> it needs `mutable-content: 1` plus a visible `alert`, with alerts allowed.
- Leaving a path in the service extension that never calls the content handler, or skipping `serviceExtensionTimeWillExpire()` -> the user sees the raw fallback payload.
- Reading app-only state from the service extension -> use an app group and a shared keychain group, readable while the device is locked.
- Not reporting a CallKit call on every VoIP push (iOS 13+) -> termination, then loss of VoIP-push privileges.
- Using VoIP pushes for non-call data -> disallowed; use User Notifications instead.
