# LinktoMac

<img src="assets/AppIcon.png" width="80" alt="LinkToMac icon">

Control your Android phone from your Mac: screen mirroring, two-way clipboard sync, file and photo access, SMS threads with call alerts, and touch/keyboard input from the native macOS app.

Requires macOS 13+ and Android 10–16 (`minSdk = 29`, `targetSdk = 36`). No root required.

## Download

Prebuilt installers are on the [releases page](https://github.com/Udbhav7002/LinktoMac/releases):

- macOS: [LinkToMac.dmg](https://github.com/Udbhav7002/LinktoMac/releases/latest/download/LinkToMac.dmg)
- Android (recommended, Play-Protect-safe): [LinkToMac.apk](https://github.com/Udbhav7002/LinktoMac/releases/latest/download/LinkToMac.apk)
- Android (optional full build — SMS, Call Log, All-Files, Accessibility, Notification Listener): [LinkToMac-full.apk](https://github.com/Udbhav7002/LinktoMac/releases/latest/download/LinkToMac-full.apk)

## Install

### macOS

1. Open `LinkToMac.dmg` and drag `LinkToMac.app` into **Applications**.
2. Launch it from Applications, Launchpad, or Spotlight.
3. If Gatekeeper blocks the unnotarized build on first open:

   ```bash
   xattr -cr /Applications/LinkToMac.app
   ```

### Android

1. Download and install **`LinkToMac.apk`** (recommended — no SMS/Call Log/All-Files/Accessibility permissions, so Play Protect installs it smoothly).
2. *(Upgrading from `v1.62`–`v1.63`?)* Uninstall the old debug-signed version once before installing `v1.64+`. Every release from `v1.64` onward uses the permanent LinkToMac release certificate and updates in place.
3. Or install over USB:

   ```bash
   adb install -r LinkToMac.apk
   ```

## Connectivity

- **USB-C** — ADB reverse socket forwarding (`tcp:54921`). Works offline, no Wi-Fi needed.
- **Wi-Fi** — automatic discovery via Bonjour/mDNS (`_linktomac._tcp`).
- **Remote networks** — SSH reverse tunneling via Pinggy with Firebase account-scoped session discovery.

## Building from source

Prerequisites: macOS 13+ with Xcode Command Line Tools (`xcode-select --install`), JDK 17, and the Android SDK.

```bash
# Build the macOS app bundle and DMG installer
cd allcode/LinkToMac-macOS
bash build_mac_app.sh

# Build the Android companion & full APKs
cd allcode/LinkToMac-Android
./gradlew assembleCompanionDebug assembleFullDebug

# Run Android unit tests
./gradlew testCompanionDebugUnitTest testFullDebugUnitTest
```

```bash
# Build both platforms and package a local release directory
make release
```

## Repository layout

```text
LinktoMac/
├── allcode/
│   ├── LinkToMac-macOS/      # macOS SwiftUI application
│   └── LinkToMac-Android/    # Android companion & full app (Kotlin, Jetpack Compose)
├── android-server/           # Companion Java server JAR built by CI
├── assets/                   # App icons and banner
├── public/                   # Download landing page
├── scripts/                  # Build, ADB, and test scripts
└── tests/                    # Integration, runtime, and Swift test harnesses
```

## Privacy & Configuration

- `allcode/LinkToMac-Android/app/google-services.json` is a public Firebase client config file (restricted via Firebase Console package/SHA rules and `firestore.rules`, not a private secret).
- Release signing keystores (`*.jks`, `*.keystore`, `keystore.properties`) are never committed to Git.

## License

MIT — see [LICENSE](LICENSE).
