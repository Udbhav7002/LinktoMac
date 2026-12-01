# LinkToMac — Deep Project Audit, UI Rebuild, Repairs, and Improvement Plan

**Audit date:** 2026-12-02

**Scope:** Current working tree, including the active `allcode` Android/macOS applications, shared protocol, legacy native client/orchestrator, tests, and release scripts.

**Method:** Source tracing, cross-platform protocol comparison, compiler/static checks, unit/integration suites, release builds, Android emulator inspection, and a real updated Android ↔ updated Mac connection.

> This report distinguishes implemented and verified work from recommendations. It does not claim that every possible device, network, or OEM behavior can be proven correct without a physical-device test matrix.

---

## 1. Executive summary

The project had two competing application architectures, a custom glass UI that obscured basic workflows, stale documentation/tests, and several important connection defects. The most serious defects were not cosmetic:

- A peer could send privileged commands before pairing approval.
- A new socket could evict an already connected phone before proving its identity.
- Android uploaded clipboard/SMS data before authenticating the Mac and accepted commands from an unverified Mac.
- Android file frames were launched as independent coroutines and could be reordered.
- Large Mac uploads could queue unbounded network buffers and could report success after reconnecting.
- The root `Makefile` built the legacy Android app instead of the active app.

The completed work addresses those root causes and replaces both user interfaces:

- **Android:** new native Material 3 Home, Settings, connection, diagnostics, and permission-setup experiences in light/dark mode.
- **macOS:** new native SwiftUI sidebar application, native forms/lists/cards/sheets, all eight workspaces, Settings, onboarding, and menu-bar UI in light/dark mode.
- **Connections:** mutual token verification, pre-authentication command/data gates, single-peer eviction protection, stale-writer protection, ordered file writes, transfer backpressure, and exact receive validation.
- **Efficiency:** one Android FIFO writer, bounded pending data for large file transfers, less frequent ADB configuration, deduplicated tunnel state updates, and removal of obsolete glass UI code.

---

## 2. Actual architecture and source of truth

### 2.1 Active applications

| Component | Active path | Role |
|---|---|---|
| Android app | `allcode/LinkToMac-Android/` | Kotlin + Jetpack Compose companion app |
| macOS app | `allcode/LinkToMac-macOS/` | SwiftUI application and `NWListener` control server |
| Native video client | `native-client/` | C++ VideoToolbox/Metal client used by native/remote mirroring paths |
| Python orchestrator | `orchestrator/` | Legacy/native-client connection UI, discovery, and relay support |

### 2.2 Legacy/duplicate components

`android-app/` and `android-server/` implement a different streaming stack. They must not be confused with the active `allcode/LinkToMac-Android` package (`com.linktomac.android`). The root `Makefile` previously built this legacy app; it now builds and deploys the active one.

### 2.3 Two protocols coexist

```text
CONTROL + FEATURE CHANNEL — TCP 54921
Android LinkConnectionService  ↔  macOS ConnectionManager
[UInt32 big-endian payload length][UInt8 frame type][payload]
  0x01 JSON control
  0x02 file chunk
  0x03 JPEG video
  0x04 PCM audio

NATIVE / REMOTE VIDEO CHANNEL — TCP 27189
Android/native streaming peer  ↔  native-client mirror_client
Token + 20-byte LINK handshake + length-prefixed compressed video
```

The two channels should remain explicitly separated in documentation and tests. They are not interchangeable and do not currently share one encryption/authentication implementation.

### 2.4 Connection flow after repairs

```text
1. Android connects and sends HELLO (+ expected token when known).
2. Mac accepts a socket only when no healthy session is active.
3. Unknown peers may knock, but cannot use any other command or binary payload.
4. Mac validates Android's token or the user accepts the pairing request.
5. Mac returns its token so Android authenticates the Mac as well.
6. Android rejects a mismatched Mac token instead of replacing saved credentials.
7. Only then are clipboard/SMS sync and privileged commands enabled in both directions.
8. Heartbeats, reconnect planning, and stale-session generation checks keep the session bounded.
```

USB retains its physical-presence bootstrap behavior. Relay peers no longer become trusted merely because Pinggy makes them appear as loopback.

---

## 3. UI rebuild completed

### 3.1 Android — native Material 3

Primary files:

- `allcode/LinkToMac-Android/app/src/main/java/com/linktomac/android/MainActivity.kt`
- `allcode/LinkToMac-Android/app/src/main/java/com/linktomac/android/MaterialAppTheme.kt`
- `app/src/main/res/drawable/ic_home.xml`
- `app/src/main/res/drawable/ic_settings.xml`
- `app/src/main/res/drawable/ic_check.xml`

Implemented:

- Standard top app bar and two-destination bottom navigation.
- One clear connection card with connected, reconnecting, nearby, and disconnected states.
- Connection options remain available during automatic reconnect; users are not trapped behind a disabled button.
- Material bottom sheets for QR, nearby Wi-Fi, USB, setup, and diagnostics.
- Real setup progress and per-permission status.
- Direct runtime permission requests for camera/microphone, communications, and media.
- Separate Settings screen for manual addresses, optional Google cloud sync, permissions, and help.
- Light/dark semantic color schemes, system typography, 48dp-class touch targets, safe-area-aware layout, and scrollable portrait/landscape content.
- Existing QR pairing, sharing intents, Google sign-in, screen-capture consent, USB probes, and diagnostics preserved.

Removed obsolete implementation:

- Legacy glass components, dark-only design tokens, old setup journey, and debug-only glass showcase.

### 3.2 macOS — native SwiftUI

Rebuilt active views in `allcode/LinkToMac-macOS/Sources/LinkToMac/`:

- `MainDashboardView.swift` — native `NavigationSplitView` and proper pairing/call sheets.
- `OverviewView.swift` — connection summary, quick actions, media, and clipboard.
- `MessagesView.swift` — thread list, conversations, new messages, calling, and delivery states.
- `NotificationsView.swift` — notification actions, OTP copy, mute, dismiss, and inline replies.
- `FilesPhotosView.swift` — storage bookmarks, downloads, drag/drop, transfers, and visible photo actions.
- `ClipboardView.swift` — sync preferences, history, and URL handoff.
- `MirrorCameraView.swift` — non-overlapping controls and live preview with tap/drag/scroll input.
- `PairingCallHUDView.swift` — local/remote QR pairing, help, and native call actions.
- `OnboardingView.swift`, `ConnectionStatusView.swift`, `LinkComponents.swift`, `LinkTheme.swift`, and `LinkToMacApp.swift`.

Design corrections:

- Removed forced dark mode, glass/glow effects, floating panels over content, and custom button/chrome styles.
- Added dynamic native light/dark colors and solid semantic surfaces.
- Preserved ⌘1–8 navigation, menu-bar controls, Settings, keyboard scrolling, and all backend actions.
- Used the project's existing `LocalState` wrapper because the installed SwiftUI `@State` macro plugin is unavailable.

---

## 4. Broken functions and connection defects repaired

| Area | Root cause | Implemented correction |
|---|---|---|
| Pre-approval authorization | Mac gated only `HELLO`; other envelopes and binary frames were accepted | Shared trust gate for every non-HELLO envelope and all binary file/video/audio frames |
| Outgoing authorization | UI actions could write into stale or unapproved sessions | `sendEnvelope` now requires a live session and approval except for the public HELLO |
| Active session eviction | Every incoming socket canceled the active phone before authentication | Healthy single-peer sessions reject replacement sockets; watchdog reclaims half-open sessions |
| Stale HELLO state | Pending pairing data could survive session replacement | Pending HELLO/request state reset for each accepted socket and disconnect |
| Mutual authentication | Android verified neither the Mac nor its HELLO token | Returning peers compare the Mac token; mismatches close the session; USB bootstrap remains explicit |
| Pre-auth data leakage | Android ran clipboard/SMS sync immediately after TCP connect | Sync starts only after `markMacAuthenticated`; other sends are blocked before authentication |
| Pre-auth command injection | Android accepted file/control/clipboard commands from any reachable server | Only HELLO and PAIR_ACCEPTED are processed before Mac authentication |
| Credential rotation | Any server could replace Android's saved token | A different Mac cannot rotate credentials without a valid pairing flow |
| Stale writer teardown | An old writer could close a replacement socket | Generation and socket-identity checks guard write and teardown paths |
| Frame ordering | Every Android frame launched a new coroutine | One FIFO writer thread serializes control/video frames |
| Large-file ordering | Start/chunks/end could overtake one another | Android file streams use ordered, blocking, backpressured writes |
| Mac upload backpressure | Fixed sleep plus asynchronous sends could queue unbounded buffers | Each chunk waits for `contentProcessed`; arbitrary pacing sleep removed |
| False transfer success | Send/read errors and reconnects could still produce `FILE_TRANSFER_END` + Completed | Completion requires the same live connection and no read/write failure |
| Receive integrity | Byte count was not exact and write errors were ignored | Exact expected-byte validation plus tracked disk failures; extra/truncated data fails |
| Transfer-state isolation | Counter access crossed main actor and file queue | Only `fileWriteQueue` owns counters/failure sets, with explicit Swift isolation |
| UI progress churn | Mac published progress after every 64 KiB chunk | Progress now publishes once per MiB and at completion |
| Tunnel UI churn | Every stdout chunk republished the same relay endpoint | Endpoint state is emitted only on an actual transition |
| SSH host verification | `StrictHostKeyChecking=no` and `/dev/null` disabled detection | Dedicated known-hosts file with `StrictHostKeyChecking=accept-new` (TOFU) |
| ADB process load | Every 3-second poll ran devices + reverse + screen-size commands and could overlap | Poll overlap prevention; full configuration only on change or a 15-second refresh |
| Service cleanup | Android writer/coroutine work could outlive the service | Executor shutdown and coroutine-scope cancellation on destroy |
| Build mismatch | Root `Makefile` built/deployed legacy `android-app` | Root build, deploy, and clean targets now use `allcode/LinkToMac-Android` |
| Packaging | App bundle lacked the icon in the tested build | Current release script bundles `assets/AppIcon.icns`; packaging test passes |

---

## 5. Test and verification results

### 5.1 Build verification

| Command | Result |
|---|---|
| `swift build` in `allcode/LinkToMac-macOS` | Pass |
| `CI=1 bash build_mac_app.sh` | Pass — release app + signed DMG produced |
| `./gradlew clean testDebugUnitTest assembleDebug` | Pass |
| `./gradlew assembleRelease` | Pass |
| `bash scripts/run_swift_tests.sh` | **80 passed, 0 failed** |
| `tests/integration/test_allcode_pair_loopback.py` | **13 passed, 3 environment skips** |
| Real updated Android ↔ updated Mac connection | **Pass — authenticated Wi-Fi connection shown in new Android UI** |

Integration skips are explicit, not silently hidden failures:

1. Human-driven remote-tap GUI test.
2. Two tests requiring a reachable non-loopback LAN interface; this machine selected an unreachable interface.

The macOS window could not be screenshotted in this shell because screen-recording and Accessibility permissions were unavailable. It was verified through debug/release builds and live protocol execution instead.

### 5.2 Android visual verification

The new UI was installed on Android 15 emulator and inspected in:

- Dark Home / disconnected-reconnecting state.
- Light Home / connected state.
- Light Settings.
- Light permission setup and connection diagnostics.
- Landscape connected state.
- Real authenticated Wi-Fi connection to the rebuilt Mac app.

### 5.3 Full legacy + integration suite

The root Python suite exercises orchestrator, native client, packaging, protocol fuzzers, and integration tests. Its earlier packaging failure is fixed. The outdated test requiring an unreachable Android TLS branch was corrected to assert the actual explicit plain-TCP control contract. The SDL/Metal window test now requires `LINKTOMAC_GUI_TESTS=1` instead of failing in a headless shell.

Final command:

```bash
python3 -m pytest -q
```

Final root-suite result: **127 passed, 7 explicit environment skips, 6 subtests passed**. The dedicated Android UI flow passed independently while the emulator was available.

---

## 6. Remaining risks and recommended improvements

### P1 — Encrypt the control channel and strengthen credentials

The 54921 control channel is still **plain TCP**, and the pairing token is a reusable six-digit secret. Token authentication is not transport encryption.

Recommended design:

1. TLS 1.3 with an ephemeral per-device certificate/public key pinned during QR pairing.
2. Replace the six-digit reusable credential with a high-entropy device key or short-lived authenticated session ticket.
3. Store long-term secrets in macOS Keychain and Android Keystore-backed storage, not plain preferences.
4. Add pairing-attempt rate limits and audit logs without token contents.
5. Preserve USB physical bootstrap and explicit relay warnings.

Do not describe the current relay as end-to-end encrypted: Pinggy terminates the public TCP connection and can observe plaintext application traffic.

### P1 — Review Firebase authorization rules

The Android app can read account/session relay data and publish account metadata. No Firestore rules file is present in the repository.

Required rules:

- Users may read/write only `users/{theirUid}/...` after verified Firebase Auth.
- `accounts/{email}` writes must be restricted to the authenticated owner of that email/UID.
- Session tokens must never be publicly readable.
- Remote-session writes must be authenticated and scoped to the session owner.
- Add emulator-based deny-by-default and cross-tenant tests, not only client mocks.

### P1 — Consolidate or formally isolate legacy stacks

The repository still contains two Android apps and two UI/orchestration architectures. Long-term choices:

1. Make `allcode` the only shipping app and move legacy native code into a clearly named support library; or
2. Mark `android-app`, `android-server`, and `orchestrator` as archived and exclude them from normal test/build commands.

Until then, keep protocol names and package IDs explicit in every document and CI job.

### P1 — Replace measured-sounding performance claims with benchmarks

The README historically claimed sub-2 ms USB, sub-8 ms Wi-Fi, 60–120 Hz, and hardware HEVC behavior for the product as a whole. The active in-app preview uses JPEG frames (typically ~15–20 fps), while native/scrcpy paths are separate.

Add a repeatable benchmark that reports:

- Resolution, codec, frame rate, device model, transport, and build hash.
- Encode + network + decode + present latency percentiles (p50/p95/p99).
- Dropped/coalesced frame count, memory high-water mark, and battery impact.
- Separate results for JPEG preview, native H.264/HEVC, and scrcpy.

### P2 — Bound streaming queues under slow networks

The Android writer is FIFO and file streams apply backpressure. JPEG production should additionally coalesce to the newest pending frame when the network cannot keep up, so preview latency and memory cannot grow indefinitely. Audio should remain ordered and should not use the same drop policy.

### P2 — Move expensive Android request handlers off the read loop

Directory listing and photo thumbnail generation can still execute on the socket read loop. Move them onto the existing I/O coroutine scope, as was already done for file streaming, so slow SD cards cannot delay heartbeat/control frames.

### P2 — Finish concurrency hardening in streaming

Audit `ScreenCameraStreamer` for callback generation, image cleanup on every exception path, camera/session teardown ordering, and encoder drain interruption. Add stress tests for rapid MIRROR → CAMERA → MIC → NONE transitions and disconnect during encoder startup.

### P2 — Modernize deprecations and CI

- Replace deprecated NSD resolution/host APIs where supported.
- Replace legacy camera capture-session and telephony APIs with current alternatives.
- Remove the non-null assertion in `ReconnectPlanner` and unused notification variable.
- Keep Gradle/Android SDK versions aligned; address Gradle 9 deprecations before upgrading.
- Add debug + release builds and unit/integration tests to a required CI gate.

### P2 — Physical device matrix

Emulator verification cannot prove OEM permission flows, USB authorization, camera formats, battery behavior, or real Wi-Fi roaming. Test at minimum:

- Pixel/stock Android and Samsung One UI.
- One Xiaomi/HyperOS device and one OPPO/OnePlus device if those paths remain supported.
- Android 11, 13, 14, and 15.
- USB, same-subnet Wi-Fi, guest/AP-isolated Wi-Fi, cellular relay, sleep/wake, and DHCP changes.

---

## 7. Recommended delivery order

### Phase 1 — Release candidate hardening

1. Run the full suite on macOS and Android CI.
2. Perform physical-device smoke tests for pairing, setup, file transfer, messages, and mirror input.
3. Verify Firebase rules in the actual project, not only source mocks.
4. Update README privacy/performance wording to match the active implementation.

### Phase 2 — Transport security

1. Introduce versioned TLS negotiation without breaking older peers.
2. Move pairing secrets to platform secure storage.
3. Add relay MITM/credential-replay/rate-limit tests.

### Phase 3 — Streaming efficiency

1. Add newest-frame coalescing for JPEG preview.
2. Move all blocking request handlers off read loops.
3. Publish benchmark results and set regression budgets for memory/latency.

### Phase 4 — Repository consolidation

1. Select one shipping Android app and one desktop entry point.
2. Archive duplicate source and stale audits.
3. Keep a single protocol contract generated or documented from shared constants.

---

## 8. Developer commands

```bash
# Active Android debug build + unit tests
cd allcode/LinkToMac-Android
./gradlew clean testDebugUnitTest assembleDebug

# Active Android release build
./gradlew assembleRelease

# Active macOS debug build
cd ../LinkToMac-macOS
swift build

# Active macOS release app + DMG without installing into /Applications
CI=1 bash build_mac_app.sh

# Swift tunnel/parser suites
cd ../..
bash scripts/run_swift_tests.sh

# Cross-stack loopback integration
python3 -m pytest tests/integration/test_allcode_pair_loopback.py -q

# Full repository suite
python3 -m pytest -q

# SDL/Metal test only in a real GUI session
LINKTOMAC_GUI_TESTS=1 python3 -m pytest \
  tests/adversarial_native/test_python_bindings_stream.py::test_connect_mode_streaming -q
```

Python dependencies for this audit were installed in an isolated temporary virtual environment; the system Python installation was not modified.

---

## 9. Final verification note

- Debug and release macOS builds: **passed**.
- Debug and release Android builds: **passed**.
- Swift parser/adversarial suites: **80/80 passed**.
- Cross-stack loopback integration: **13 passed, 3 explicit environment skips**.
- Updated Android ↔ updated Mac authenticated connection: **passed**.
- Root full-suite result: **127 passed, 7 explicit environment skips, 6 subtests passed** (the emulator stopped during this run; its device-flow test skipped).
- Dedicated Android device-flow test: **passed twice**, including QR scanner/flashlight, setup, diagnostics, navigation, and invalid-address recovery.

The working tree already contained extensive uncommitted user work before this audit. No reset, destructive branch operation, or wholesale reversion was performed; changes were made against that current state.
