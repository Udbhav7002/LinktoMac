# LinktoMac

<img src="assets/AppIcon.png" width="80" alt="LinkToMac icon">

Control your Android phone from your Mac: hardware-decoded screen mirroring, two-way clipboard sync, file and photo access, SMS threads with call alerts, and full touch/keyboard input from the macOS window.

Requires macOS 13+ (Apple Silicon or Intel) and Android 11–15. No root required.

## Download

Prebuilt installers are on the [releases page](https://github.com/Udbhav7002/LinktoMac/releases):

- macOS: [LinkToMac.dmg](https://github.com/Udbhav7002/LinktoMac/releases/latest/download/LinkToMac.dmg)
- Android: [LinkToMac.apk](https://github.com/Udbhav7002/LinktoMac/releases/latest/download/LinkToMac.apk)

SHA-256 checksums for the release artifacts are in [`release/SHA256SUMS.txt`](release/SHA256SUMS.txt).

## Install

### macOS

1. Open the DMG and drag LinkToMac.app into Applications.
2. Launch it from Applications, Launchpad, or Spotlight.
3. If Gatekeeper blocks the unnotarized build on first open:

   ```bash
   xattr -cr /Applications/LinkToMac.app
   ```

### Android

1. Install the APK (allow installs from unknown sources if prompted), or install over USB from your Mac:

   ```bash
   adb install -r public/downloads/LinkToMac.apk
   ```

2. Open LinkToMac on the phone and enable the LinkToMac Accessibility Service. This is required for touch and gesture injection.

## What it does

- **Screen mirroring** — an in-app JPEG preview for screen/camera streaming, a native H.264 path for remote video, and an optional low-latency USB mirror through scrcpy. These are separate paths with different performance characteristics; use the benchmark guidance in the audit rather than a single unsupported latency claim.
- **Clipboard sync** — text and links move both ways between the macOS `NSPasteboard` and the Android clipboard with no manual trigger.
- **Files and photos** — direct access to the device filesystem with drag and drop.
- **Messages and calls** — live SMS conversation threads and incoming-call alerts on the desktop.
- **Input control** — click, drag, two-finger kinetic scrolling, gestures, and keyboard typing including IME input.
- **Menu bar companion** — a popover with battery status, media controls, and alerts.

## Connectivity

- **USB-C** — ADB reverse socket forwarding (`tcp:54921`). Works offline, no Wi-Fi needed.
- **Wi-Fi** — automatic discovery via Bonjour/mDNS (`_linktomac._tcp`), pairing confirmed with a 6-digit PIN handshake.
- **Remote networks** — SSH reverse tunneling via Pinggy for connecting across different networks.

## Architecture

- **Android companion (`allcode/LinkToMac-Android`)** — Kotlin, Jetpack Compose, foreground connection service, MediaProjection/camera/microphone capture, accessibility input, SMS, notifications, files, and clipboard.
- **macOS app (`allcode/LinkToMac-macOS`)** — native SwiftUI workspaces and an `NWListener` control server on TCP 54921.
- **Control protocol (54921)** — length-prefixed JSON control, chunked files, JPEG preview frames, and PCM audio between `LinkConnectionService` and `ConnectionManager`.
- **Native video protocol (27189)** — token + 20-byte LINK handshake and compressed video used by the C++ `mirror_client` path in `native-client/`.
- **Legacy support (`orchestrator/`)** — Python discovery and native-client connection tooling retained for the separate native workflow.

See [`docs/DEEP_PROJECT_AUDIT_AND_IMPROVEMENT_PLAN.md`](docs/DEEP_PROJECT_AUDIT_AND_IMPROVEMENT_PLAN.md) for the verified protocol flow, security boundaries, and remaining production work.

## Desktop controls

| macOS input | Android event |
| :--- | :--- |
| Click / tap | Touch down / up (`MotionEvent.ACTION_DOWN` / `ACTION_UP`) |
| Click + drag | Swipe / drag gesture (`MotionEvent.ACTION_MOVE`) |
| Two-finger scroll | Kinetic vertical and horizontal wheel injection |
| Keyboard typing | Character and keycode injection |
| Escape | Back button (`KEYCODE_BACK`) |
| Cmd+1 | Home (`CATEGORY_HOME`) |
| Cmd+2 | Recents (accessibility `GLOBAL_RECENTS`) |
| Cmd+3 | Back (accessibility `GLOBAL_BACK`) |
| Cmd+C / Cmd+V | Clipboard sync |

## Building from source

Prerequisites: macOS 13+ with Xcode Command Line Tools (`xcode-select --install`), CMake (`brew install cmake`), and Android Studio or the Android SDK with platform tools.

```bash
# Build the macOS app bundle and DMG installer
cd allcode/LinkToMac-macOS
bash build_mac_app.sh

# Open the newly built bundle
open build/LinkToMac.app
```

```bash
# Build the Android companion app
cd allcode/LinkToMac-Android
./gradlew assembleDebug

# Deploy directly to a connected device
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

```bash
# Build both platforms, generate checksums, and package the release directory
make release
```

## Repository layout

```text
LinktoMac/
├── allcode/
│   ├── LinkToMac-macOS/      # macOS SwiftUI application (App, Views, Managers)
│   └── LinkToMac-Android/    # Android companion app (Kotlin, Jetpack Compose)
├── android-app/              # Legacy Android implementation (not the active package)
├── android-server/           # Legacy Java screen capture and input server
├── assets/                   # Icons (AppIcon.icns, AppIcon.png) and banners
├── docs/                     # Design docs and audits
├── native-client/            # C++ VideoToolbox / Metal decoding client
├── orchestrator/             # Legacy/native-client connection tooling
├── public/                   # Landing page and distribution downloads
├── release/                  # SHA256SUMS.txt and installation docs
├── scripts/                  # Build and packaging scripts (make_release.sh)
└── tests/                    # Adversarial stress test harnesses
```

## Privacy

- Local USB and LAN sessions travel directly between your devices and need no account.
- Optional remote connections use Pinggy; optional account-based session discovery uses Google/Firebase. Remote traffic is relayed and is **not end-to-end encrypted** by the current plain-TCP control protocol.
- Pairing requires token verification and user approval for new devices. Long-term transport encryption and secure-credential storage are tracked in the improvement plan.
- LinkToMac adds no advertising or analytics SDK. Firebase behavior is governed by the optional Google service configuration.

Note on committed Firebase configuration: this repository includes `google-services.json` files (under `android-app/app/` and `allcode/LinkToMac-Android/app/`). These are Firebase client config files, which are public by design — the API key identifies the app to Firebase and is not a secret. Access is protected through Firebase console restrictions (package-name/SHA fingerprint restrictions and security rules), not key secrecy.

## License

MIT — see [LICENSE](LICENSE).
