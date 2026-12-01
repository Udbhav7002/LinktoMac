# MAC_TRUTH_FIXLIST — macOS SwiftUI app pre-Liquid-Glass audit

Scope: `allcode/LinkToMac-macOS/Sources/LinkToMac/` (21 Swift files, all read in full; Android
sources consulted only to verify wire-contract claims). Audited 2026-11-20 on macOS 27.2.1
(Build 26B131). Every `file:line` below was verified against the current working tree.

Purpose: the definitive truth (honesty) fix list to clear **before** the Liquid Glass premium
rebuild, so glass is applied to surfaces that already tell the truth.

Severity key:
- **HIGH** — UI asserts something false, or a core action silently fails.
- **MEDIUM** — misleading state, dead logic, or feedback a user can notice.
- **LOW** — duplication / dead code / polish; cheap to do during the glass refactor.

Total truth fixes: **26** (HIGH 10 · MEDIUM 11 · LOW 5). Plus 12 copy rewrites, 11 HIG idioms,
15 glass surfaces, deep-link verdicts.

---

## 1. TRUTH FIXES

| id | file:line | current | problem | exact fix | sev |
|----|-----------|---------|---------|-----------|-----|
| T1 | ConnectionStatusView.swift:15–25, 27–47, 145, 148, 159, 162, 345–352, 381, 387–397 | `ConnectionPhase` cases `.wifiConnecting` / `.disconnected`; pulse ring `if case .wifiConnecting`; glow `phase == .connected("")` | `currentPhase` (lines 27–47) can never return `.wifiConnecting` or `.disconnected` → dead headline/subtitle strings ("Connecting over Wi-Fi…", "Not Connected"), a dead pulse-animation branch (345–352), and dead `dotColor` branches. Also line 381 `phase == .connected("")` is never true because `connectionTransport` is never `""` (defaults "Waiting…", becomes "USB"/"Local Wi-Fi"/"Remote Relay") → the "inner glow for connected state" never renders. | Delete the two enum cases + their strings/branches; change line 381 to `if case .connected = phase` so the glow actually shows; drop the dead `.wifiConnecting`/`.disconnected` arms of `dotColor`. Do this first — the glass rebuild animates this dot. | MED |
| T2 | ConnectionStatusView.swift:483–488 (`ConnectionBannerView.quickActions`) | `if conn.isConnected { Button("Stop Mirror") { conn.setStreamMode("NONE") } }` | "Stop Mirror" is shown whenever connected, even when `activeStreamMode == "NONE"` (plain clipboard/messages session). The label lies about what is running, and clicking it does nothing visible. | Show the button only when `conn.activeStreamMode != "NONE"` and label it "Stop streaming"; hide it otherwise. (Optionally offer a separate "Disconnect" that cancels `activeConnection`.) | HIGH |
| T3 | ConnectionStatusView.swift:139–165 vs 466/469/475 | sidebar card: "USB Ready — Open Mirror & Camera" / "Waiting for Android on Wi-Fi"; banner: "USB Ready — device detected" / "Waiting for Android" | Connection-phase logic and copy are duplicated between `ConnectionStatusView` (card) and `ConnectionBannerView` with **different wording and granularity** for identical states — two surfaces assert different truths at the same moment (both are visible at once: sidebar + top banner). | Make `ConnectionBannerView` consume the same phase (expose `ConnectionStatusView.currentPhase` as a shared `ConnectionPhase(of:)` helper) and derive headline/subtitle from one table. Keep only the length difference (banner is one-line). | MED |
| T4 | PairingCallHUDView.swift:345 | `MonoValue(label: "Mac address", value: conn.localIPAddress)` | Label says "Mac address" but the value is the **LAN IP address** (v4 from `detectLocalIPAddress`). ConnectionStatusView.swift:234 already calls the same value "Mac IP". | Rename to "Mac IP" (match :234). If a real MAC address is ever wanted, it must come from `NWInterface`/`ifaddrs` hardware addr — do not mix. | HIGH |
| T5 | ConnectionStatusView.swift:267 and PairingCallHUDView.swift:373 | "With USB debugging enabled/on, port 54921 is bridged automatically for zero-latency transfers and screen-off mirroring." | (a) Near-verbatim duplication in two files — drift already started ("enabled" vs "on"). (b) "zero-latency" is false (see C5). (c) "screen-off mirroring" is only true of the scrcpy path, not the in-app mirror — the sentence promises the toggle does something it doesn't (see T6). | Extract one shared USB-bridge explainer string constant and use it in both places; rewrite per C5. | MED |
| T6 | MirrorCameraView.swift:67 (toggle) vs 72 (MIRROR) vs 81 (scrcpy) | `Toggle("Turn phone screen off while mirroring", isOn: $conn.isScreenOffMirror)` | The toggle is read **only** at line 81 in `adb.launchNativeScrcpy(screenOff:…)`. The Wi-Fi/in-app mirror path (`conn.setStreamMode("MIRROR")`, line 72) never receives it — on Wi-Fi the phone screen stays on no matter what the toggle says. | Rename the toggle to "Turn phone screen off (USB scrcpy mirror only)" and add `.help("Applies to the native USB mirror. The in-app Wi-Fi mirror keeps the phone screen on.")`. Disable it with the same help when `!adb.isUSBDeviceConnected`. | HIGH |
| T7 | MirrorCameraView.swift:79–85 | `if adb.isScrcpyAvailable && adb.isUSBDeviceConnected { Button("USB mirror") … }` | When scrcpy isn't installed the button silently vanishes — users who read about "USB mirror" elsewhere can't tell whether the feature is missing, broken, or conditionally hidden. | Always render the button; `.disabled(!adb.isScrcpyAvailable || !adb.isUSBDeviceConnected)`; help text: "Requires scrcpy (`brew install scrcpy`) and a USB-connected phone." | MED |
| T8 | Mac: ConnectionManager.swift:509–545 (`applyHelloPayload`), MirrorCameraView.swift:88–93, 261–266, 312–315, 325–337. Phone: LinkConnectionService.kt:296–312 (`statusPayload`), ScreenCameraStreamer.kt:110–122 (`requireAccessibility`), :296 | Remote taps/drags/scroll/keys (`REMOTE_TAP/TOUCH/SCROLL/KEY`) require the phone's `LinkTouchAccessibilityService`. When it's off (Android disables accessibility on every app update), the phone **silently no-ops** and writes a hint into its *local* `statusMessage`, which is **never sent to the Mac** — `STATUS_UPDATE` carries only deviceName/battery/charging/transport/mediaTitle/mediaArtist/screenWidth/screenHeight. | From the Mac, remote control looks alive: the mirror canvas accepts clicks, Home/Back/Apps/Lock buttons render — nothing happens on the phone, no hint anywhere on macOS. | Wire contract fix (both sides): (1) Android adds `"accessibility" to (LinkTouchAccessibilityService.instance != null).toString()` to `statusPayload`. (2) Mac `applyHelloPayload` reads it into `@Published var isPhoneAccessibilityEnabled = true`; when connected && false, show a warning row in the Mirror controls panel ("Remote taps and keys are off — enable LinkToMac's Accessibility service on your phone") and disable `KeyButton`/`VideoKeyButton` with that tooltip. | HIGH |
| T9 | NotificationsView.swift:19 vs 118–125; ConnectionManager.swift:778–784 | `Button("Clear all") { conn.notifications.removeAll() }` — per-row dismiss calls `dismissNotification` which **does** send `NOTIFICATION_REMOVED` to the phone (handler exists: LinkConnectionService.kt:427–430) | "Clear all" is local-only: any notification still active on the phone can be re-posted (`NOTIFICATION_POSTED`, ConnectionManager.swift:583–591) and reappear after being cleared. Inconsistent with the row X button one line below. | Add to ConnectionManager: `func clearAllNotifications() { let ids = notifications.map(\.id); notifications.removeAll(); for id in ids { sendEnvelope(LinkEnvelope(type: "NOTIFICATION_REMOVED", payload: ["id": id])) } }` and call it from the button. No Android change needed. | HIGH |
| T10 | MessagesView.swift:41–55; ConnectionManager.swift:598–604, 807–815 | "Chat" with an arbitrary number inserts a fabricated thread (`lastMessage: "New conversation"`, `contactName: trimmed`, empty messages) | (a) The placeholder row shows fabricated content as if synced. (b) The next `SMS_THREADS_SYNC` **replaces the whole array** — the fabricated thread (and any optimistic messages in it) silently vanishes, so the user can be mid-conversation and watch the thread disappear. `sendSms` (ConnectionManager:807–815) fabricates the same way. | Don't fabricate persisted threads. Keep a transient "New SMS to <number>" composer state (selected address only, no fake thread in the list) until the phone's next sync confirms it, and have sync merge instead of replace when a matching address is absent locally. At minimum, stop writing `"New conversation"` as `lastMessage`. | MED |
| T11 | MessagesView.swift:159–164; ConnectionManager.swift:786–816; phone SmsContactsCallBridge.kt:125–134 | `sendCurrentDraft` clears the draft immediately after `conn.sendSms`; `sendSms` optimistic-appends the bubble | No send result exists anywhere: the phone's `sendSms` failures are logged into its **local** `statusMessage` only — the Mac never learns of failure. A message that failed (no SIM, missing permission, radio off) displays as a sent bubble forever. | Phone: send an `SMS_SENT`/`SMS_FAILED` envelope keyed by the message id (pass a `msgId` in `SMS_SEND`). Mac: mark the optimistic bubble pending → sent/failed in `handleJSONPayload`; on failure restore the draft. Until the phone ships this, at minimum delay clearing the draft until the message appears in a real sync. | HIGH |
| T12 | OnboardingView.swift:22 | "Enable USB Debugging on your Android, connect the cable, and you're mirroring at 60 FPS with zero latency." | False. The in-app mirror is a software JPEG stream with frame coalescing (ConnectionManager.swift:479–495 — comments state main-thread decode stutters at ~20 fps); real-world ≈15–20 fps with visible latency. "Zero latency" is impossible. | Rewrite per C1. | HIGH |
| T13 | OnboardingView.swift:16, 34, 40 | Page 1: "all over your local network. No cloud required." Page 4: relay "Powered by Pinggy." Page 5: "Direct peer-to-peer connections. Your screen, messages, and files never leave your devices." | Internally contradictory: when the Pinggy relay is on, traffic deliberately leaves the local network through Pinggy's third-party servers (PinggyTunnelManager.swift:148–160). Page 5's absolute privacy claim is false for that mode. | Rewrite per C2–C3: qualify "no cloud required" as "no vendor cloud; optional relay is third-party", and make page 5 say "Peer-to-peer by default. If you turn on the remote relay, traffic is relayed through Pinggy's servers." | HIGH |
| T14 | OnboardingView.swift:179–213 (`OnboardingGate` + `onboardingGate` extension); MainDashboardView.swift:41–59 | Dead modifier duplicating the inline gate | `OnboardingGate`/`onboardingGate` are referenced nowhere (grep confirms: only their definitions). MainDashboardView re-implements the identical logic inline (same UserDefaults key "LinkToMac.OnboardingCompleted"). Two copies of the onboarding gate = future drift. | Delete OnboardingView.swift:179–213. Keep the MainDashboardView inline gate as the single implementation (or extract it and use it — but only one copy). | LOW |
| T15 | LinkToMacApp.swift:8–67 | No `Settings` scene, no `Commands` block; menu-bar `Button("Play / Pause Android Media")` (line 45) | (a) No Settings window: clipboard toggles, pairing-request timeout (ConnectionManager.swift:364–367 UserDefaults-only), and muted-app management have no home. (b) No menu-bar commands or ⌘ shortcuts for the 8 dashboard sections or media actions. (c) The Play/Pause button gives zero feedback — no now-playing line in the menu bar (OverviewView has one; the menu bar doesn't). | Add `Settings { … }` scene (clipboard sync + password exclusion, pairing timeout, muted apps, notification-permission status w/ deep link, relay preference). Add `.commands { … }` with ⌘1–8 section switching and Media/Ring commands. Add a now-playing line to the MenuBarExtra (reuse `conn.nowPlayingTitle`). | MED |
| T16 | ConnectionManager.swift:20, 324; LinkToMacApp.swift:22; ADBBridge.swift:116 | `connectedDeviceName: String = "No Android Connected"` sentinel; scrcpy window title `"LinkToMac — \(…connectedDeviceName)"` | A human sentence is used as a sentinel value, then string-compared (`!= "No Android Connected"` in two places) and interpolated into the scrcpy window title — if a user launches scrcpy before ever connecting, the window is titled "LinkToMac — No Android Connected". | Make the name optional: `@Published var connectedDeviceName: String?`; persist as today (ConnectionManager:104–106); update the two comparisons to `!= nil`; scrcpy title falls back to "LinkToMac" when nil. | MED |
| T17 | ConnectionManager.swift:1120–1126 (grant result ignored: `{ _, _ in }`), 1128–1136 (`postNativeMacNotification` never checks settings) | Notification permission requested at launch; denial is invisible | If the user denies (or never answers) notification permission, Notification Center silently gets nothing while the in-app Notifications workspace shows every item — the feature looks like it mirrors to the desktop when it doesn't. | Track `@Published var macNotificationAccess` (`.unknown/.granted/.denied`) via `getNotificationSettings` (re-check before each `postNativeMacNotification`). When denied, show a banner in NotificationsWorkspaceView ("Desktop alerts are off — LinkToMac is not allowed to post notifications") with a button deep-linking to `x-apple.systempreferences:com.apple.Notifications-Settings.extension` (verified working, see §2). | HIGH |
| T18 | ConnectionManager.swift:526–529; OverviewView.swift:86–93 | `if let track = env.payload["mediaTitle"], !track.isEmpty { nowPlayingTitle = track … }` | Empty `mediaTitle` (playback stopped) is skipped → the Media remote card keeps showing the **stale last track as if playing** indefinitely. | On empty/missing mediaTitle reset to `("Nothing Playing", "Android Media Remote")` (or a `@Published isPlaying` flag driven by the same field). | MED |
| T19 | ConnectionManager.swift:1012–1021 (`setStreamMode` sets `activeStreamMode` optimistically; no ack), MirrorCameraView.swift:128–155 (checkmark), 294–302 | Stream-mode checkmarks and labels are optimistic with no phone acknowledgment or timeout | If the phone can't start the stream (camera busy, permission revoked), the Mac UI still shows "Rear camera ✓" / "Screen mirror" while the canvas shows "No live stream" — contradictory states that never resolve. | Have `STATUS_UPDATE` carry `streamMode` (phone knows its real state in ScreenCameraStreamer) and treat that as the source of truth for checkmarks/chips; add a 5 s fallback that clears `activeStreamMode` when no frame arrives after a mode change. | MED |
| T20 | ConnectionManager.swift:773–775; NotificationsView.swift:70–76 | `replySentText` set immediately on send; row shows "Reply sent — "x"" | Inline reply feedback is optimistic — the phone's `performInlineReply` can fail (permission, notification gone) and the Mac still claims "Reply sent". | Introduce a pending state ("Reply handed to phone…") and flip to "Reply sent" only on a `NOTIFICATION_REPLY_ACK` (phone-side addition), or soften the copy to "Reply sent from your phone" only after the phone acks. | MED |
| T21 | ConnectionManager.swift:747–751 (silent `sendEnvelope` guard), 868–871 (send dropped with only a `print`); FilesPhotosView.swift:34 ("Send files"), 88–91 (`onDrop` returns `true` unconditionally), 282–298 (Photos refresh/empty-state action); ClipboardView.swift:29–35 ("Open on phone"), 112–118 (row handoff); MessagesView.swift:26–32 (sync refresh) | Buttons active while disconnected; commands vanish silently | `sendEnvelope` no-ops when there is no connection, so: "Send files"/drag-drop, "Load recent photos", "Open on phone", and the Messages/Files/Photos refresh buttons all do **nothing** with no feedback when the phone is disconnected. The drop overlay even accepts drops it will discard. | Gate user-facing send/sync buttons on `conn.isConnected` (`\.disabled(!conn.isConnected)` + explain in empty states: "Connect your phone first"). Return `false` from `onDrop` when disconnected so the overlay never promises acceptance. | HIGH |
| T22 | ConnectionManager.swift:42 (`mutedApps`), ClipboardSyncManager.swift:8–9 (`isSyncEnabled`, `ignoreConcealedPasswords`) | Runtime-only settings | Muted apps and both clipboard toggles reset on every app launch (UserDefaults is used for other prefs, so this reads as a bug): users must re-mute chatty apps each launch, and clipboard sync silently re-enables. | Persist all three (`@AppStorage`/UserDefaults in `didSet`). Migrate `mutedApps` as a `Set<String>` (array-encoded). | MED |
| T23 | ClipboardView.swift:26–35; ClipboardSyncManager.swift:83–88 | "Open on phone" accepts any text | `handoffURLToAndroid` sends any non-empty string; Android does `Uri.parse` + `ACTION_VIEW` — for non-URLs the phone silently opens nothing. The button's label promises an outcome it can't deliver for non-URL input. | Validate `URL(string:)` with scheme `http`/`https` before enabling the button; show an inline "That doesn't look like a URL" hint otherwise. (Row handoff buttons already only appear for `isUrl` items.) | LOW |
| T24 | ADBBridge.swift:49–50 (`guard let adbPath = findBinary("adb") else { return }`); ConnectionStatusView.swift:256; PairingCallHUDView.swift:360–363 | adb missing is indistinguishable from "no phone" | When the adb binary isn't installed at all, USB polling silently does nothing and both UIs report "No USB phone detected" — misleading diagnosis (install platform-tools vs plug in cable). | Expose `@Published var isAdbAvailable` from `findBinary("adb")`; when false show "USB bridge unavailable — install Android platform-tools (adb)" in both USB sections. | LOW |
| T25 | ConnectionStatusView.swift:281–312 vs PairingCallHUDView.swift:158–185 (also placeholder card 292–324) | Two hand-built relay status rows | Relay status (dot + host:port + statusMessage + Start/Stop Relay) is duplicated with slightly different states/wording ("Connecting…" vs "Negotiating tunnel…" vs "Relay Offline") — the same relay can read differently in the sidebar and the pairing screen. | Extract a single `RelayStatusRow` component (dot, label, endpoint, Start/Stop buttons) used by both; derive labels from `PinggyTunnelManager` state in one place. | LOW |
| T26 | ADBBridge.swift:131–149 (`injectTapNormalized`, `injectKeyEvent`); ConnectionManager.swift:24 + 525 (`ringerMode`); PinggyTunnelManager.swift:28 (`publicURL`) | Dead code / dead published state | Grep confirms the two adb-injection functions are called nowhere (wire path replaced them — see comments at ConnectionManager.swift:1023–1026, 1066–1071). `ringerMode` is published and parsed but never displayed; `publicURL` is stored but never surfaced. Dead code gets glass-polished unless removed first. | Delete ADBBridge.swift:131–149. Delete `ringerMode` (or surface it — decide). Delete `publicURL` or show it (e.g. as the shareable relay URL). | LOW |

---

## 2. DEEP LINKS (verified on this machine)

Host: macOS **27.2.1** (Build **26B131**), Darwin 27.2.0, arm64 (`sw_vers`). Method: `open "<url>"`,
then read the resulting window title via System Events and the selected pane via
`tell application "System Settings" to get the id of the current pane`; detail-pane content
cross-checked with an accessibility static-text dump.

| URL | Result on 27.2.1 | Verdict |
|-----|------------------|---------|
| `x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork` | Opens System Settings → **Privacy & Security** (pane id `com.apple.settings.PrivacySecurity.extension`, window title "Privacy & Security"). The `?Privacy_LocalNetwork` anchor is **not honored as a sub-pane** on this OS — the AX text dump shows the top-level Privacy & Security landing copy, so the user must click "Local Network" in the sidebar. | **PARTIAL — keep, but set expectations** |
| `x-apple.systempreferences:com.apple.preference.notifications` | Opens **Notifications** pane (window title "Notifications", pane id `com.apple.Notifications-Settings.extension`). Legacy identifier still mapped. | **WORKS** |
| `x-apple.systempreferences:com.apple.Notifications-Settings.extension` | Identical result (Notifications pane). This is the canonical modern form. | **WORKS (canonical)** |
| `x-apple.systempreferences:com.apple.LoginItems-Settings.extension` | Opens **Login Items** pane (window title "Login Items"; pane-id query reports the enclosing `GeneralSettings`, but the title confirms). Relevant for a future launch-at-login setting. | **WORKS (canonical)** |
| `x-apple.systempreferences:com.apple.LocalNetwork.extension` | Does not resolve — System Settings lands on its general/landing view. | **FAILS — do not use** |
| `x-apple.systempreferences:com.apple.Local-Network-Settings.extension` | Does not resolve. | **FAILS — do not use** |
| `x-apple.systempreferences:com.apple.settings.privacy?Privacy_LocalNetwork` | Does not resolve. | **FAILS — do not use** |

Conclusions for the app (used at PairingCallHUDView.swift:213, and planned for T17):

1. **Local Network (PairingCallHUDView.swift:212–216):** the existing URL is the *best available* — there is no working direct sub-pane anchor on 27.2.1. Change the button label to "Open Privacy & Security Settings" and append to `helpStep` 1 body: "then click **Local Network** in the sidebar". (The registered pane list confirms no dedicated Local Network extension id exists.)
2. **Notifications (new, for T17):** use `x-apple.systempreferences:com.apple.Notifications-Settings.extension`. A per-app row cannot be deep-linked; opening the pane lands the user in the right list.
3. **Login Items:** `x-apple.systempreferences:com.apple.LoginItems-Settings.extension` is canonical if/when "Launch at login" is added (there is currently no login-item code in the app).

---

## 3. HIG IDIOMS TO ADOPT

Concise list of where the app should move to native AppKit/SwiftUI idiom (targets are exact):

1. **Native button styles — restore focus rings.** Replace custom `PrimaryButtonStyle` /
   `QuietButtonStyle` / `IconButtonStyle` (LinkComponents.swift:29–88) at all call sites with
   `.buttonStyle(.borderedProminent)` / `.bordered` + `.tint(LinkTheme.accent|danger|warning)` +
   `.controlSize(...)`. Custom styles drop the native focus ring entirely, breaking keyboard
   navigation affordance. Keep the `.primary`/`.quietDanger` convenience names by swapping their
   implementations to native styles where possible, or sweep call sites
   (`.buttonStyle(.primary)` appears across ConnectionStatusView, MessagesView, NotificationsView,
   FilesPhotosView, ClipboardView, OverviewView, MirrorCameraView, PairingCallHUDView,
   OnboardingView, LinkComponents' EmptyStateView).
2. **Native text fields.** `LinkTextFieldStyle` (LinkComponents.swift:91–104) drops the focus
   ring/highlight too. Use `.textFieldStyle(.roundedBorder)` (or `.plain` on tinted surfaces) and
   keep the fill via a container if needed.
3. **`Settings` scene.** LinkToMacApp.swift:8 — add `Settings { SettingsView() }` hosting the
   clipboard toggles (ClipboardView.swift:13–19), pairing-request timeout
   (ConnectionManager.swift:364–367), muted-app management, notification-permission status (T17).
4. **`Commands` + ⌘1–8.** LinkToMacApp.swift — add a `.commands` block: section navigation with
   `.keyboardShortcut("1" … "8")` mapping to `DashboardSection.allCases` order
   (MainDashboardView.swift:4–13: Dashboard, Messages, Notifications, Files, Photos, Clipboard,
   Mirror & Camera, Pair Device), plus Play/Pause, Ring phone, Start/Stop Relay menu items.
5. **`DisclosureGroup` over hand-rolled chevron cards.** PairingCallHUDView.swift:117–156
   (`remoteDisclosure`) and :188–232 (`helpDisclosure`) — keep the auto-start side effect
   (lines 125–127) in `onExpand`.
6. **Context menus.** Add `.contextMenu` to: `FileRow` (FilesPhotosView.swift:187–224 — Open /
   Download), `ThreadRow` (MessagesView.swift:171–198 — Call on phone), `ClipboardRow`
   (ClipboardView.swift:74–130 — Copy here / Open on phone), `NotificationRow`
   (NotificationsView.swift:62–127 — Copy code / Mute / Dismiss). Matches Mac conventions where
   every row is right-clickable.
7. **`.searchable` / filter field.** MessagesView.swift:72 (thread list), FilesPhotosView.swift:82
   (remote file list), NotificationsView.swift:31–50 (notification list). Any list longer than a
   dozen rows should filter.
8. **Sidebar cleanup.** MainDashboardView.swift:159–180 — `List(selection:)` already drives
   selection; the `NavigationLink(value:)` (line 161) has no `navigationDestination` and is dead
   weight. Keep `Label` + badges; let the system sidebar style handle highlights.
9. **Toolbar instead of ad-hoc floating buttons where appropriate.** MirrorCameraView.swift:32–48
   (controls toggle) can stay floating (full-bleed canvas), but give it `.toolbar`-grade
   accessibility; MainDashboardView.swift:81–112 has no `.toolbar` at all — a toolbar item showing
   in-flight transfers / stream state would replace repeated per-view status rows (ties to T3/T25).
10. **MenuBarExtra polish.** LinkToMacApp.swift:16–66 — add now-playing text, disable media/ring
    buttons when disconnected, add "Open LinkToMac" item; keep `.menuBarExtraStyle(.window)`.
11. **Onboarding keyboard nav.** OnboardingView.swift:74–103 — add Left/Right arrow
    `.keyboardShortcut`s for Back/Next ("Get Started" already has `.defaultAction`, line 101).

Engineering note (not user-facing): `LocalState` (LocalState.swift:3–31) re-implements `@State` via
`StateObject`. If it exists only to hold plain view state, migrate to `@State` during the glass
refactor unless a specific re-render ordering depends on it — verify per call site.

---

## 4. GLASS SURFACES (current material inventory)

Where the Liquid Glass premium pass applies, with what each surface uses **today**. Materials in
the codebase today: `.ultraThinMaterial` ×2, `.ultraThickMaterial` ×2, matte `LinkTheme.surface` /
`surfaceAlt` / `canvas` fills via `linkCard()` (LinkComponents.swift:8–17), and exactly **three**
shadows (PairingCallHUDView.swift:455, MainDashboardView.swift:228 — radius 24 y 8; FilesPhotosView.swift:355 — radius 4 y 1).

| # | surface | file:line | today | glass treatment |
|---|---------|-----------|-------|-----------------|
| G1 | App sidebar | MainDashboardView.swift:116–181 | system sidebar `List(.sidebar)` in `NavigationSplitView` — no custom material | let the system sidebar pick up Liquid Glass; do not wrap it |
| G2 | Connection status card (sidebar) | ConnectionStatusView.swift:70–137 | `linkCard()` = `LinkTheme.surface` + 1px `hairline` (LinkComponents.swift:8–17) | primary glass card; pulse dot (T1-fixed) animates on glass |
| G3 | Connection banner (detail top) | ConnectionStatusView.swift:408–452; placed at MainDashboardView.swift:103–109 | `LinkTheme.surface` + hairline, floating over detail | floating glass capsule/bar; consider merging with a `.toolbar` item (HIG-9) |
| G4 | Mirror controls panel | MirrorCameraView.swift:16–30 | `.ultraThinMaterial` in RoundedRectangle + hairline | direct swap to glass; highest-value surface |
| G5 | Mirror controls toggle (circle) | MirrorCameraView.swift:32–48 | `.ultraThinMaterial` circle | glass circle |
| G6 | Mode chip + floating key capsule (over video) | MirrorCameraView.swift:245–271 | `Color.black.opacity(0.55)` capsules | keep near-opaque (contrast over video) or test glass with scrim; functional, not decorative |
| G7 | Incoming-call HUD | PairingCallHUDView.swift:448–457 | `.ultraThickMaterial` + hairline + the "one allowed shadow" (24, 8) | prime glass floating overlay; retire the custom shadow |
| G8 | Pairing-request HUD | MainDashboardView.swift:221–229 | `.ultraThickMaterial` + hairline + shadow (24, 8) | prime glass floating overlay; retire the custom shadow |
| G9 | Overview cards (hero, quick-access grid, media remote, clipboard) | OverviewView.swift:26–49, 52–76, 79–114, 117–146 | `linkCard()` matte | glass cards |
| G10 | Workspace row/facts cards | NotificationsView.swift:78; ClipboardView.swift:129; PairingCallHUDView.swift:335; ConnectionStatusView.swift:246, 278, 311 | `linkCard()` matte | glass cards (one shared `linkCard` change may carry most of these) |
| G11 | Photo hover "Save" capsule | FilesPhotosView.swift:344–356 | `LinkTheme.surface` capsule + small shadow (4, 1) | glass capsule; retire the shadow |
| G12 | Drag-and-drop overlay | FilesPhotosView.swift:100–115 | accent 6% fill + 1.5px accent stroke | keep accent stroke; glass fill acceptable |
| G13 | Transfers pane | FilesPhotosView.swift:146–149 | `LinkTheme.surface` + 1px hairline divider | glass side panel |
| G14 | MenuBarExtra popover | LinkToMacApp.swift:16–66 | system window-style popover (no custom material) | system material already; verify glass renders in MenuBarExtra windows |
| G15 | Onboarding window | OnboardingView.swift:108–109 | flat `LinkTheme.canvas` | optional; onboarding is transient — flat is fine |

**Do not glass:** MirrorCameraView.swift:186 (`Color.black` video well — functional), QR white
card PairingCallHUDView.swift:263–265 (scan reliability), `PhotoCard` thumbnails
(FilesPhotosView.swift:324–342).

Pre-glass dependency: T1 (dead dot states), T3/T25 (duplicated status/relay rows), T5 (duplicated
caption) should land first so glass is applied to a single source of truth per surface.

---

## 5. COPY REWRITES

| id | file:line | current (verbatim) | honest replacement |
|----|-----------|--------------------|--------------------|
| C1 | OnboardingView.swift:22 | "Enable USB Debugging on your Android, connect the cable, and you're mirroring at 60 FPS with zero latency." | "Enable USB Debugging on your Android, connect the cable, and mirror your screen over USB. Expect smooth everyday control — for the lowest-latency experience, install scrcpy and use the native USB mirror." |
| C2 | OnboardingView.swift:16 | "Screen mirroring, messages, files, clipboard, calls — all over your local network. No cloud required." | "Screen mirroring, messages, files, clipboard, calls — over your local network or USB. No vendor cloud; the only third-party hop is the optional relay below." |
| C3 | OnboardingView.swift:40 | "Direct peer-to-peer connections. Your screen, messages, and files never leave your devices. No accounts, no tracking." | "Peer-to-peer by default. If you turn on the remote relay, traffic is relayed through Pinggy's servers — turn it off when you don't need it. No accounts, no tracking." |
| C4 | PairingCallHUDView.swift:345 | "Mac address" | "Mac IP" |
| C5 | ConnectionStatusView.swift:267 + PairingCallHUDView.swift:373 | "With USB debugging enabled/on, port 54921 is bridged automatically for zero-latency transfers and screen-off mirroring." | "With USB debugging on, your Mac bridges this port over the cable automatically — the fastest path for files, clipboard, and the optional native USB mirror (screen-off included)." |
| C6 | MirrorCameraView.swift:67 | "Turn phone screen off while mirroring" | "Turn phone screen off (USB scrcpy mirror only)" + help "Applies to the native USB mirror. The in-app Wi-Fi mirror keeps the phone screen on." |
| C7 | MirrorCameraView.swift:84 | "Launch scrcpy over the USB ADB bridge — lowest latency" | "Open the native scrcpy window over USB — lowest-latency mirroring" |
| C8 | ConnectionStatusView.swift:484 | "Stop Mirror" (shown whenever connected) | "Stop streaming" — and only while `activeStreamMode != "NONE"` (see T2) |
| C9 | NotificationsView.swift:71 | "Reply sent — "\(sent)"" | "Reply handed to your phone…" until a phone ack, then "Reply sent from your phone — "\(sent)"" (see T20) |
| C10 | OnboardingView.swift:34 | "Start the remote relay to connect from anywhere — cellular, coffee shop Wi-Fi, another country. Powered by Pinggy." | "Connect from anywhere through the Pinggy relay — cellular, coffee shop Wi-Fi, another country. Relay traffic passes through Pinggy's servers." |
| C11 | MirrorCameraView.swift:282 | "Start mirroring or a camera stream from the controls. Click the video to tap your phone." | "Start mirroring or a camera stream from the controls. Click the video to tap your phone — remote taps and keys need LinkToMac's Accessibility service on your phone." |
| C12 | OverviewView.swift:71 | "Screen mirroring, screen-off mode, webcam & media remote" | "Screen mirroring, webcam & media remote — screen-off mirroring over USB with scrcpy" |

Related (not strictly copy): button labels for deep links in PairingCallHUDView.swift:212 —
"Open System Settings → Privacy → Local Network" should become "Open Privacy & Security Settings"
with the "click Local Network in the sidebar" instruction moved into the step body (§2, item 1).

---

## Appendix — verification evidence

- `sw_vers`: ProductName macOS, ProductVersion 27.2.1, BuildVersion 26B131.
- Deep-link test: `open "<url>"` + AppleScript window title + `id of current pane` + AX
  static-text dump (full transcripts summarized in §2).
- Wire-contract claims (T8, T9, T11) verified against:
  - `allcode/LinkToMac-Android/app/src/main/java/com/linktomac/android/LinkConnectionService.kt`
    (statusPayload :296–312; NOTIFICATION_REMOVED handler :427–430; SMS_SEND handler :429–435)
  - `.../ScreenCameraStreamer.kt` (requireAccessibility :110–122; canvas warning text :296)
  - `.../SmsContactsCallBridge.kt` (sendSms :125–134 — failure stays phone-local).
- Dead-state claims (T1, T14, T26) verified by grep across
  `allcode/LinkToMac-macOS/Sources/LinkToMac/` (OnboardingGate: definitions only; inject*:
  definitions only; ringerMode/publicURL: written, never read).
