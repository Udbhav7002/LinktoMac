# Android Settings Matrix — verified truth for the LinktoMac setup journey

**Purpose.** Every instruction the setup journey shows must match the real Settings screen on the user's phone. This document is the verified truth about where each permission control actually lives, per OEM and Android version, which deep link opens it, and what the app should say word-for-word.

**How this was verified (2026-11-20).**

- **Hands-on (screenshots):** stock Google system image, Android 15 (API 35), emulator `linkmac_test` (serial `emulator-5554`), with the real `com.linktomac.android` build installed. Evidence PNGs live in `docs/design/evidence/` (`avd_*.png`). Nothing was toggled, installed, or uninstalled; dialogs were opened and dismissed with Back only.
- **AOSP source (exact strings):** `packages/apps/Settings` strings + `AndroidManifest.xml`, `packages/modules/Permission` (PermissionController) strings, `frameworks/base` SystemUI strings and `Settings.java` constants from `android.googlesource.com` main branch, cross-checked against release tags `android-8.1.0_r1` … `android-15.0.0_r1`.
- **OEM research (cited):** Samsung support pages, Xiaomi/mi.com FAQ, dontkillmyapp.com, Hyper Bridge docs, Stack Overflow/XDA for Xiaomi gates.
- **Scope note:** the physical Pixel (serial `5C241JEA309567`, Android 16) was **deliberately not used** — the owner asked that their personal phone not be driven remotely. Pixel/Android-16 rows below therefore come from AOSP main source (which is Android 16-era) plus the API 35 emulator, and are labeled `SOURCE`/`RESEARCH` rather than `DEVICE`.

**Status legend**

| Tag | Meaning |
|---|---|
| `DEVICE` | Verified live with a screenshot on the API 35 emulator (`docs/design/evidence/...`) |
| `SOURCE` | Verified against AOSP source code (strings.xml / manifest / Settings.java) |
| `RESEARCH` | OEM-specific path from the cited vendor/community source |
| `DOCS-ONLY` | Described in official docs; could not be triggered non-destructively here (see notes) |

---

## 0. Universal facts — read this first

### 0.1 Deep-link actions: verified values

Extracted from AOSP `frameworks/base/core/java/android/provider/Settings.java` (main branch = Android 16) and tested on the API 35 emulator:

| Constant | Exact string value | Resolves on API 35? |
|---|---|---|
| `ACTION_NOTIFICATION_LISTENER_SETTINGS` | `android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS` | YES (`DEVICE`) |
| `ACTION_ACCESSIBILITY_SETTINGS` | `android.settings.ACCESSIBILITY_SETTINGS` | YES (`DEVICE`) |
| `ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS` | `android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS` | YES (`DEVICE`) |
| `ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` | `android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` (needs `data="package:com.linktomac.android"`) | YES (`DEVICE`) |
| `ACTION_APPLICATION_DEVELOPMENT_SETTINGS` | `android.settings.APPLICATION_DEVELOPMENT_SETTINGS` | YES, but if Developer options are OFF it only shows a toast and does not navigate (`DEVICE`, see §4) |
| `ACTION_APPLICATION_DETAILS_SETTINGS` | `android.settings.APPLICATION_DETAILS_SETTINGS` (needs `data="package:..."`) | YES (`DEVICE`) — **the universal fallback, works on every OEM** |
| `ACTION_APP_NOTIFICATION_SETTINGS` | `android.settings.APP_NOTIFICATION_SETTINGS` | SOURCE |
| `ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS` | `android.settings.NOTIFICATION_LISTENER_DETAIL_SETTINGS` (+ `EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME`) | SOURCE (opens one app's listener detail directly) |
| `ACTION_ACCESSIBILITY_DETAILS_SETTINGS` | `android.settings.ACCESSIBILITY_DETAILS_SETTINGS` | **Do not use — it is `@SystemApi`; threw on the emulator when started via shell** (`DEVICE` fail-note) |

**Two deep links that do NOT exist** (task assumptions corrected — both were tried and failed with `ActivityNotFoundException` on API 35):

- `android.settings.NOTIFICATION_LISTENER_SETTINGS` (the pre-Oreo spelling) — **fails on Android 15**. The SDK constant has been `android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS` at least since Android 8.1 (`SOURCE`, checked tags 8.1→15). Always use the `ACTION_` spelling.
- `android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATION_SETTINGS` — not a real constant. The list screen is `android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS`.

### 0.2 OEM detection (`Build.MANUFACTURER` / `Build.BRAND`)

`DEVICE` on the emulator: `ro.product.manufacturer = Google`, `ro.product.brand = google` — note the **case differs** (`Google` vs `google`), so always compare case-insensitively.

| OEM | `Build.MANUFACTURER` | `Build.BRAND` | Branch to |
|---|---|---|---|
| Google/Pixel | `Google` | `google` | Stock Android rows (this doc's default) |
| Samsung | `samsung` (lowercase) | `samsung` | One UI rows |
| Xiaomi/Redmi/POCO | `Xiaomi` (also `XIAOMI` on some builds) | `Xiaomi` / `POCO` / `Redmi` | MIUI/HyperOS rows |
| Oppo | `OPPO` or `OPLUS` (newer merged codebase) | `OPPO` / `realme` | ColorOS rows |
| OnePlus | `OnePlus` or `oplus` | `OnePlus` | OxygenOS rows (ColorOS-family paths) |

Rule: `Build.MANUFACTURER.lowercase()` and check the whole OEM family (`"samsung"`, `"xiaomi"`, `"oneplus"/"oplus"/"oppo"`, `"realme"`), defaulting to stock-Android instructions. Sources: [Stack Overflow — MIUI autostart branching](https://stackoverflow.com/questions/49473230/android-how-to-enable-autostart-option-programmatically-in-xiaomi-devices), [OEM BLE Hell (OnePlus/OPLUS values)](https://bleadvertiserapp.medium.com/oem-ble-hell-why-samsung-xiaomi-oneplus-break-your-app-dbb5e5da4167).

### 0.3 "Restricted setting" — applies to LinktoMac on Android 13+ on ALL OEMs

LinktoMac is distributed by sideload (adb / downloaded APK), not a store session installer. On Android 13+ every sideloaded app is blocked from granting **Accessibility** and **Notification listener** until the user unlocks "Allow restricted settings" (`SOURCE`: Android 13 behavior change; `RESEARCH`: [Google Support — Learn about restricted settings](https://support.google.com/android/answer/12623953?hl=en)).

Exact strings (`SOURCE`, `packages/apps/Settings`):

| Where | Exact text |
|---|---|
| Blocked popup title | **Restricted setting** |
| Blocked popup body | **For your security, this setting is currently unavailable.** |
| Remedy menu item (App info ⋮) | **Allow restricted settings** |
| Success toast after unlocking | **Restricted settings allowed for \<app name\>** |

User remedy flow (`RESEARCH`, Google Support — wording matches Samsung/Xiaomi too because the menu is AOSP App-info UI):

1. Settings → **Apps** → tap **LinkToMac** (tap **See all apps** if not listed)
2. Tap the **⋮ / More** menu → **Allow restricted settings**
3. Follow the on-screen prompt, then go back to the permission screen

> `DOCS-ONLY` note: the live popup could not be screenshotted on the emulator because the installed LinkToMac build already had its restricted grants unlocked from earlier testing and installing anything new was out of scope. Strings above are from AOSP source and the Google Support page; the flow is identical on Samsung/Xiaomi since the App-info UI is AOSP-based (`RESEARCH`: [Lawnchair restricted-settings doc](https://docs.lawnchair.app/troubleshooting/restricted-settings), [DroidWin](https://droidwin.com/android-13-restricted-settings-for-sideloaded-apps-how-to-bypass)).

---

## 1. Notification access (Notification listener)

### 1.1 Truth table

| OEM × version | Exact screen path | Screen title / row wording | Deep link that works | Fallback | Status |
|---|---|---|---|---|---|
| **Stock (Pixel) — Android 15/16** | Settings → **Notifications** → (Advanced) → **Notification read, reply & control** | Title: **Notification read, reply & control**; sections **Allowed** / **Not allowed**; per-app detail toggle **Allow notification access** | `android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS` | App info via `android.settings.APPLICATION_DETAILS_SETTINGS` | Title+toggles `DEVICE` (evidence: `avd_notification_listener.png`) + `SOURCE` (`manage_notification_access_title`, manifest action, `Settings$NotificationAccessSettingsActivity`) |
| **Stock — Android 13/14** | Settings → Notifications → **Device & app notifications** | Title: **Device & app notifications** | same action | same | `RESEARCH` (screen title on ≤14; renamed to "Notification read, reply & control" from Android 15 per search + AOSP main string) |
| **Samsung One UI 6/7 (Android 14/15)** | Settings → **Apps** → ⋮ → **Special access** → **Device & app notifications**; or Settings → **Notifications** → **Advanced settings** → **Device & app notifications** | Row toggle: **Allow notification access** → confirm **Allow** | same action (Samsung registers AOSP actions) | App info; Special access path | `RESEARCH` ([Google Support widget steps](https://support.google.com/contacts/answer/14441684?hl=en), r/AndroidAuto thread) |
| **Xiaomi MIUI 14** | Settings → **Privacy** → **Manage** → **Special app access** → **Notification access** | toggle the app on | same action; MIUI also lists it under App info → **Other permissions** | App info | `RESEARCH` (mi.com FAQ, Hyper Bridge docs) |
| **Xiaomi HyperOS** | Settings → **Notifications** → **Device & app notifications**; or Apps → Manage apps → app → permissions | same AOSP naming | same action | App info | `RESEARCH` |
| **Oppo ColorOS / OnePlus OxygenOS** | Settings → **Apps** → **Special app access** → **Device & app notifications** (some builds: Security → More security settings) | same | same action | App info | `RESEARCH` ([dontkillmyapp.com/oppo](https://dontkillmyapp.com/oppo), [dontkillmyapp.com/oneplus](https://dontkillmyapp.com/oneplus)) |

### 1.2 Verified behavior details (`DEVICE` + `SOURCE`)

- The deep-linked page lists every app that declared a `NotificationListenerService`: **Allowed** group first, then **Not allowed** (evidence: `avd_notification_listener.png`, LinkToMac visible under Allowed).
- Detail toggle: **Allow notification access** (`SOURCE`: `notification_access_detail_switch`). Toggling ON asks: **Allow notification access for \<app\>?** — body warns the app "will be able to read all notifications" (`SOURCE`: `notification_listener_security_warning_title/summary`).
- Sideloaded apps on 13+: the toggle tap is intercepted by the **Restricted setting** popup (see §0.3).

---

## 2. Accessibility

### 2.1 Truth table

| OEM × version | Exact screen path | Screen title / row wording | Deep link | Fallback | Status |
|---|---|---|---|---|---|
| **Stock (Pixel) — Android 15/16** | Settings → **Accessibility** → **Downloaded apps** → **\<service label\>** | Page title **Accessibility**; category header **Downloaded apps**; row = service label ("LinkToMac Wireless Touch & Mirror Bridge") + status **On/Off**; detail toggle: **Use \<service label\>**; rows **App info** below | `android.settings.ACCESSIBILITY_SETTINGS` | App info → app's own "Open accessibility settings" | `DEVICE` (evidence: `avd_accessibility_main.png`, `avd_accessibility_service_detail.png`) + `SOURCE` (`user_installed_services_category_title` = "Downloaded apps", `accessibility_service_primary_switch_title` = "Use …") |
| **Stock — Android 12/13/14** | Settings → **Accessibility** → **Downloaded apps** | same structure | same | same | `SOURCE` (same strings in 13/14 trees) |
| **Samsung One UI 6/7** | Settings → **Accessibility** → **Installed apps** → app | Samsung renames the category to **Installed apps** | same | same | `RESEARCH` (One UI accessibility tree, community docs) |
| **Xiaomi MIUI 14 / HyperOS** | Settings → **Additional settings** → **Accessibility** (HyperOS may surface it directly in Settings) → **Downloaded services** | services under Downloaded services | same | App info | `RESEARCH` (AirDroid MIUI guide, community) |
| **Oppo ColorOS / OnePlus OxygenOS** | Settings → **Accessibility** (ColorOS 12-15 may nest under Additional Settings) → **Installed services/Downloaded apps** | per-build; searchable | same | App info | `RESEARCH` ([dam-it.io ColorOS accessibility guide](https://dam-it.io), dontkillmyapp) |

### 2.2 Verified detail-page anatomy (`DEVICE`, API 35)

Service detail page (evidence `avd_accessibility_service_detail.png`):

- Title = the service's label, e.g. **LinkToMac Wireless Touch & Mirror Bridge**
- Primary toggle card: **Use LinkToMac Wireless Touch & Mirror Bridge** (this is the switch users must enable; `SOURCE` string template "Use \<app\>")
- **Options** → shortcut toggle row (Off by default)
- **App info** row (useful as our fallback target)
- The app's own service description at the bottom

Restricted-setting lock: for a sideloaded app with restrictions not yet allowed, tapping the **Use …** switch raises the **Restricted setting** popup instead of enabling; remedy = §0.3.

---

## 3. Battery optimization / background execution

### 3.1 Stock Android truth (`DEVICE` unless noted)

| Screen | Deep link | What the user actually sees (Android 15/16) | Status |
|---|---|---|---|
| Optimization list | `android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS` | Page **App battery usage** with an **All apps** filter chip and every app listed (evidence: `avd_battery_optimization_list.png`) | `DEVICE` |
| Direct allowlist dialog | `android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` + `data="package:com.linktomac.android"` (app must hold `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`) | Dialog: title **Let app always run in background?** — body **"Allowing LinkToMac to always run in the background may reduce battery life."** + **"You can change this later from Settings > Apps."** — buttons **Deny** / **Allow** (evidence: `avd_battery_ignore_dialog.png`) | `DEVICE` + `SOURCE` (`high_power_prompt_title`, `high_power_prompt_body`) |
| Per-app battery page | App info → **App battery usage** | **Manage battery usage** section with one toggle **Allow background usage** — subtext **"Enable for real-time updates, disable to save battery"** (evidence: `avd_app_battery_usage_page.png`, `avd_battery_radios_chrome.png` — same for Chrome, i.e. it is the system UI, not app-specific) | `DEVICE` + `SOURCE` (`manager_battery_usage_allow_background_usage_title/summary`) |
| Per-app battery radios (Android 13/14 style and non-SPA builds) | App info → Battery | Options **Unrestricted** ("Allow battery usage in background without restrictions. May use more battery.") / **Optimized** ("Optimize based on your usage. Recommended for most apps.") / **Restricted** ("Restrict battery usage while in background. App may not work as expected. Notifications may be delayed.") | `SOURCE` (`manager_battery_usage_unrestricted/optimized/restricted_*`) |
| Auto-revoke (permissions) | App info → **Unused app settings** | **Pause app activity if unused** — "Remove permissions, delete temporary files, and stop notifications" (name was **Remove permissions if app unused** on Android 11–13) | `SOURCE` (`unused_apps_switch`) |

Play-policy note (`RESEARCH`, [Doze/App Standby docs](https://developer.android.com/training/monitoring-device-state/doze-standby)): the direct dialog intent is acceptable use-case gated; some OEM ROMs silently swallow it (MIUI 12 case: [Dexter issue #2131](https://github.com/Karumi/Dexter/issues/91)) — so the app must always offer the manual path below.

### 3.2 OEM battery paths

| OEM | Exact path | Wording the user sees | Status |
|---|---|---|---|
| **Samsung One UI 6/7** | Settings → **Battery and device care** → **Battery** → **Background usage limits** → 4 lists: **Sleeping apps**, **Deep sleeping apps**, **Never sleeping apps**, **Unused apps**. To whitelist: open **Deep sleeping apps** / **Sleeping apps**, select app, remove (– or ⋮ → Remove); to guarantee background: add app under **Never sleeping apps** (+). Also Battery → **More battery settings** → **Adaptive battery** (toggle off) and App info → **Battery** → **Unrestricted** | list names above are literal | `RESEARCH` ([Samsung US ANS10003442](https://www.samsung.com/us/support/answer/ANS10003442), [Samsung AE sleeping-apps guide](https://www.samsung.com/ae/support/mobile-devices/how-to-manage-sleeping-apps-to-save-battery-life-on-your-galaxy-device)) |
| **Samsung alternate** | App info → **Battery** → **Unrestricted** | Samsung uses the AOSP Unrestricted/Optimized/Restricted chooser on One UI 5+ | `RESEARCH` |
| **Xiaomi MIUI 14 / HyperOS** | (a) Settings → **Apps** → **Manage apps** → LinkToMac → toggle **Autostart** ON. (b) Same screen → **Battery saver** → select **No restrictions**. (c) HyperOS also offers Settings → Apps → **Permissions** → **Background autostart** per-app list | menu names: **Autostart**, **Battery saver**, **No restrictions** | `RESEARCH` ([mi.com global FAQ KA-492576](https://www.mi.com/global/support/faq/details/KA-492576), r/miui HyperOS threads) |
| **Oppo ColorOS / OnePlus OxygenOS** | Settings → **Apps** → **App management** → app → **Allow auto-launch** ON; same screen → **Battery usage** → **Allow background activity** ON (+ remove from battery optimization). OnePlus also has sleep-standby "deep optimization" | menu names: **Allow auto-launch**, **Allow background activity** | `RESEARCH` ([dontkillmyapp.com/oppo](https://dontkillmyapp.com/oppo), [dontkillmyapp.com/oneplus](https://dontkillmyapp.com/oneplus)) |

---

## 4. USB debugging (Developer options)

### 4.1 Verified deep-link behavior when developer mode is OFF (`DEVICE`, API 35)

`am start -a android.settings.APPLICATION_DEVELOPMENT_SETTINGS` with Developer options never enabled: **nothing navigates** — the screen stays put and a toast appears: **"Please enable developer options first."** (evidence: `avd_developer_options_disabled_toast.png`; `SOURCE`: `dev_settings_disabled_warning`). Conclusion: the setup journey must never deep-link straight to Developer options on a fresh device; it must show the enable path first, then optionally deep-link.

### 4.2 Paths to Developer options

| OEM × version | Exact steps | Row names | Status |
|---|---|---|---|
| **Pixel / stock — Android 16 (all current versions)** | Settings → **About phone** → scroll to bottom → tap **Build number** 7× → "You are now a developer!" toast → Developer options appears in **Settings** (bottom, above About phone; on older Android under **System**) | **About phone**, **Build number** | `RESEARCH` ([Google Support community guide](https://support.google.com/android/community-guide/273205728/how-to-enable-developer-options-on-android-pixels-6-secret-android-tips?hl=en)) |
| **Samsung One UI 6/7** | Settings → **About phone** → **Software information** → tap **Build number** 7× → back out; **Developer options** appears at the bottom of the main Settings list (above About phone) | **About phone**, **Software information**, **Build number** | `RESEARCH` ([Samsung US ANS10003430](https://www.samsung.com/us/support/answer/ANS10003430)) |
| **Xiaomi MIUI 14 / HyperOS** | Settings → **About phone** → tap **MIUI version** (MIUI) / **OS version** (HyperOS) 7× → Developer options lives in **Additional settings** (MIUI) or main Settings (HyperOS). Two Xiaomi-only gates inside Developer options: **Install via USB** and **USB debugging (Security settings)** require a **logged-in Mi account and often a SIM**; without one they show **"The device is temporarily restricted"** | **About phone**, **MIUI version / OS version**, **Install via USB**, **USB debugging** | `RESEARCH` ([Stack Overflow](https://stackoverflow.com/questions/46020237/install-app-via-usb-the-device-is-temporarily-restricted), [Android SE](https://android.stackexchange.com/questions/185116/enable-install-via-usb-without-creating-mi-account), XDA) |

### 4.3 The first-plug RSA dialog (exact wording)

`SOURCE` (`frameworks/base` SystemUI `UsbDebuggingActivity` strings — used by stock/Pixel and most OEMs):

| Element | Exact text |
|---|---|
| Dialog title | **Allow USB debugging?** |
| Body | **The computer's RSA key fingerprint is:** `<SHA-256 fingerprint>` |
| Checkbox | **Always allow from this computer** |
| Buttons | **Allow** / **Cancel** (order: Cancel left, Allow right) |

Multi-user restriction message (`SOURCE`): **USB debugging not allowed** — "The user currently signed in to this device can't turn on USB debugging. To use this feature, switch to an admin user."

---

## 5. Runtime permission dialogs (Camera, Mic, SMS, Contacts, Phone, Notifications, Photos & videos)

These are `PermissionController` UI, identical on stock and (in practice) all OEM skins — triggered by the app itself, **not** by Settings deep links; there is no Settings screen for a runtime grant. Exact wording from AOSP `packages/modules/Permission` strings.xml (`SOURCE`), shown with `<b>` emphasis on the app name:

| Permission group | Dialog text | Buttons |
|---|---|---|
| Camera (`CAMERA`) | **Allow \<app\> to take pictures and record video?** | **While using the app** / **Only this time** / **Don't allow** |
| Record audio (`RECORD_AUDIO`) | **Allow \<app\> to record audio?** | **While using the app** / **Only this time** / **Don't allow** |
| SMS (`SEND_SMS`/`READ_SMS`) | **Allow \<app\> to send and view SMS messages?** | **Allow** / **Don't allow** |
| Contacts (`READ_CONTACTS`) | **Allow \<app\> to access your contacts?** | **Allow** / **Don't allow** |
| Phone (`CALL_PHONE`/`ANSWER_PHONE_CALLS` etc.) | **Allow \<app\> to make and manage phone calls?** | **Allow** / **Don't allow** |
| Notifications (`POST_NOTIFICATIONS`, Android 13+) | **Allow \<app\> to send you notifications?** | **Allow** / **Don't allow** |
| Photos & videos (`READ_MEDIA_IMAGES`/`READ_MEDIA_VIDEO`, Android 13+) | **Allow \<app\> to access photos and videos on this device?** | **Select photos and videos** / **Allow all** / **Don't allow** |

`SOURCE` string names: `permgrouprequest_camera`, `permgrouprequest_microphone`, `permgrouprequest_sms`, `permgrouprequest_contacts`, `permgrouprequest_phone`, `permgrouprequest_notifications`, `permgrouprequest_read_media_visual`, `grant_dialog_button_allow_foreground` = "While using the app", `grant_dialog_button_allow_one_time` = "Only this time", `grant_dialog_button_deny` = "Don't allow", `grant_dialog_button_allow_selected_photos` = "Select photos and videos", `grant_dialog_button_allow_all` = "Allow all".

`DOCS-ONLY` caveat: the dialogs could not be screenshotted here because triggering one requires the app to request the permission at runtime (installing/building variants was out of scope for this pass). AOSP wording is stable since Android 13; on Android 14+ the photo-picker dialog adds a **Select more** flow (`permgrouprequest_more_photos`).

Related verified Settings surface (`DEVICE`, evidence `avd_app_notifications_page.png`): App info → **Notifications** shows master toggle **All \<app\> notifications** and, when off, the message **"You haven't allowed notifications from this app"** — useful as the "notifications are off" diagnostics screen.

---

## 6. Deep-link fallback chains (implementation order)

All chains end at the one deep link that works everywhere: **`ACTION_APPLICATION_DETAILS_SETTINGS`** + `package:` URI (verified `DEVICE`; registers on every OEM because every vendor ships AOSP App info).

1. **Notification access**
   `ACTION_NOTIFICATION_LISTENER_SETTINGS` (`android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS`) → on `ActivityNotFoundException` (rare; Samsung/OPPO builds occasionally drop it) → **App info** (`ACTION_APPLICATION_DETAILS_SETTINGS`) with instructions "Apps → Special access → Device & app notifications" (Samsung/OPPO wording) or "Notifications → Device & app notifications".
2. **Accessibility**
   `ACTION_ACCESSIBILITY_SETTINGS` → fallback **App info**. Do **not** use `ACCESSIBILITY_DETAILS_SETTINGS` (SystemApi; threw when tested). If our service is restricted-blocked, deep-link App info directly and instruct ⋮ → **Allow restricted settings**.
3. **Battery**
   Try in-app `ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` with package URI (only if `PowerManager.isIgnoringBatteryOptimizations()` is false and the app holds the permission) → on exception/no-op (MIUI swallowed it historically) → list screen `ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS` → fallback **App info** ("Battery" row). OEM extras (branch on `Build.MANUFACTURER`): Samsung → instructions for **Battery and device care → Battery → Background usage limits → Never sleeping apps**; Xiaomi → **Manage apps → Autostart + Battery saver → No restrictions**; Oppo/OnePlus → **Allow auto-launch / Allow background activity**.
4. **USB debugging**
   Never deep-link first. Show the enable path (per §4.2, branched by OEM). Only after the user confirms Developer options are enabled, deep-link `ACTION_APPLICATION_DEVELOPMENT_SETTINGS` (safe: worst case is the "Please enable developer options first." toast).
5. **Universal fallback for any OEM's missing pane**
   `ACTION_APPLICATION_DETAILS_SETTINGS` → App info covers Permissions / Notifications / Battery / Storage / Open. Additionally `ACTION_APP_NOTIFICATION_SETTINGS` (`android.settings.APP_NOTIFICATION_SETTINGS`) jumps straight to the app's notification settings on 9+ (`SOURCE`).

Known OEM quirks for the fallback logic: MIUI lacks some AOSP panes (their own Security app owns them); Samsung keeps AOSP actions but renames screens; OPPO/OnePlus sometimes move notification access under Security. Always wrap `startActivity` in try/catch for `ActivityNotFoundException` and route to App info (this is exactly what community libs do — [Dexter OEM issues](https://github.com/Karumi/Dexter/issues/91)).

---

## 7. INSTRUCTION STRINGS (literal text to show in the setup journey)

Plain language, matches the real screens word-for-word. Branch by `Build.MANUFACTURER.lowercase()`.

### Stock Android / Pixel / Google (`google`)

- Notification access: "Open **Settings → Notifications → Notification read, reply & control** and set **LinkToMac** to **Allow**." (Android ≤ 14: "…→ **Device & app notifications**".)
- Accessibility: "Open **Settings → Accessibility → Downloaded apps → LinkToMac Wireless Touch & Mirror Bridge** and turn on **Use LinkToMac Wireless Touch & Mirror Bridge**."
- Battery: "Tap **Allow** on the 'Let app always run in background?' prompt. Or open **Settings → Apps → LinkToMac → App battery usage** and enable **Allow background usage**."
- Developer options: "Open **Settings → About phone**, then tap **Build number** seven times. Return to Settings and open **Developer options**, then enable **USB debugging**."
- When the phone asks about the computer: "Tick **Always allow from this computer** and tap **Allow** on the **Allow USB debugging?** dialog."
- Restricted popup seen: "Android blocked this for sideloaded apps. Tap **Settings → Apps → LinkToMac → ⋮ → Allow restricted settings**, then come back and retry."

### Samsung One UI (`samsung`)

- Notification access: "Open **Settings → Notifications → Advanced settings → Device & app notifications**, tap **LinkToMac**, and switch on **Allow notification access**." (Alternative: "Settings → Apps → ⋮ → Special access → Device & app notifications".)
- Accessibility: "Open **Settings → Accessibility → Installed apps → LinkToMac** and turn the service on."
- Battery: "Open **Settings → Battery and device care → Battery → Background usage limits → Deep sleeping apps**, remove LinkToMac from the list, then add it under **Never sleeping apps**."
- Developer options: "Open **Settings → About phone → Software information** and tap **Build number** seven times. Developer options appears at the bottom of Settings."
- Restricted popup: same remedy text as stock (the App-info ⋮ menu is the same).

### Xiaomi MIUI 14 / HyperOS (`xiaomi`)

- Notification access: "Open **Settings → Privacy → Manage → Special app access → Notification access** and allow **LinkToMac**." (HyperOS: "Settings → Notifications → Device & app notifications".)
- Accessibility: "Open **Settings → Additional settings → Accessibility → Downloaded services → LinkToMac** and turn it on."
- Battery: "Open **Settings → Apps → Manage apps → LinkToMac**: switch **Autostart** on, then open **Battery saver** and choose **No restrictions**."
- Developer options: "Open **Settings → About phone** and tap **MIUI version** (or **OS version** on HyperOS) seven times. Then open **Additional settings → Developer options** and enable **USB debugging**." Plus the honest caveat: "**Install via USB** may ask you to sign in to a Mi account; Xiaomi restricts it without one."
- Restricted popup: same remedy text as stock.

### Oppo ColorOS / OnePlus OxygenOS (`oppo` / `oplus` / `oneplus` / `realme`)

- Notification access: "Open **Settings → Apps → Special app access → Device & app notifications** and allow **LinkToMac**."
- Accessibility: "Open **Settings → Accessibility → Installed services** (some versions: Additional Settings → Accessibility) and turn LinkToMac on."
- Battery: "Open **Settings → Apps → App management → LinkToMac**: switch **Allow auto-launch** on, and in **Battery usage** switch **Allow background activity** on."
- Developer options: "Open **Settings → About device** and tap **Version / Build number** seven times, then open **Additional settings → Developer options**."

---

## Evidence index (`docs/design/evidence/`)

| File | Shows |
|---|---|
| `avd_notification_listener.png` | API 35: "Notification read, reply & control" page, Allowed/Not allowed, LinkToMac under Allowed |
| `avd_accessibility_main.png` | API 35: Accessibility page, **Downloaded apps** category, LinkToMac service row "On" |
| `avd_accessibility_service_detail.png` | API 35: service detail page, **Use …** toggle card, App info row |
| `avd_battery_optimization_list.png` | API 35: **App battery usage** list via the correct deep link |
| `avd_battery_ignore_dialog.png` | API 35: **Let app always run in background?** dialog, Deny/Allow |
| `avd_app_battery_usage_page.png` | API 35: per-app **App battery usage** → **Allow background usage** toggle |
| `avd_battery_radios_chrome.png` | API 35: same toggle page for Chrome (proves it's system UI) |
| `avd_developer_options_disabled_toast.png` | API 35: **Please enable developer options first.** toast |
| `avd_app_info_linktomac.png` | API 35: App info page anatomy for LinkToMac |
| `avd_app_notifications_page.png` | API 35: "All LinkToMac notifications" toggle + "You haven't allowed notifications from this app" |
| `avd_home.png` | API 35 home (session context) |

**Not captured (and why):** live "Restricted setting" popup and "Allow restricted settings" menu item (app already unlocked on the AVD; installing a fresh copy was prohibited), live runtime permission dialogs (requires a fresh runtime request during install/build — out of scope). Both are covered by exact AOSP strings (`SOURCE`) and Google/Samsung/Xiaomi docs (`RESEARCH`). Pixel (Android 16) screenshots are absent by user request; AOSP main source is Android 16-era, so string-level claims hold for Pixel Android 16.

## Sources

- Google Support — [Learn about restricted settings](https://support.google.com/android/answer/12623953?hl=en)
- AOSP source — [Settings app strings.xml](https://android.googlesource.com/platform/packages/apps/Settings/+/refs/heads/main/res/values/strings.xml), [Settings AndroidManifest.xml](https://android.googlesource.com/platform/packages/apps/Settings/+/refs/heads/main/AndroidManifest.xml), [Settings.java constants](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/core/java/android/provider/Settings.java), [SystemUI strings.xml (USB debugging)](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/packages/SystemUI/res/values/strings.xml), [PermissionController strings.xml](https://android.googlesource.com/platform/packages/modules/Permission/+/refs/heads/main/PermissionController/res/values/strings.xml)
- Samsung — [Developer options ANS10003430](https://www.samsung.com/us/support/answer/ANS10003430), [Sleeping apps ANS10003442](https://www.samsung.com/us/support/answer/ANS10003442), [Sleeping apps guide (Samsung AE)](https://www.samsung.com/ae/support/mobile-devices/how-to-manage-sleeping-apps-to-save-battery-life-on-your-galaxy-device)
- Xiaomi — [mi.com global FAQ KA-492576 (autostart/battery)](https://www.mi.com/global/support/faq/details/KA-492576), [Install via USB restriction (SO)](https://stackoverflow.com/questions/46020237/install-app-via-usb-the-device-is-temporarily-restricted), [Install via USB Mi account (Android SE)](https://android.stackexchange.com/questions/185116/enable-install-via-usb-without-creating-mi-account), [r/Xiaomi Mi account gate](https://www.reddit.com/r/Xiaomi/comments/a87al5/enable_install_via_usb_without_signing_in_to)
- Oppo/OnePlus — [dontkillmyapp.com/oppo](https://dontkillmyapp.com/oppo), [dontkillmyapp.com/oneplus](https://dontkillmyapp.com/oneplus), [dam-it.io ColorOS accessibility guide](https://dam-it.io)
- Notification access naming per version — [Google Support contacts widgets](https://support.google.com/contacts/answer/14441684?hl=en), [r/AndroidAuto thread](https://www.reddit.com/r/AndroidAuto/comments/1dxio09/), [Hyper Bridge notification-listener docs](https://hyper-bridge.app/docs/permissions/notification-listener)
- Developer options (Pixel) — [Google Support community guide](https://support.google.com/android/community-guide/273205728/how-to-enable-developer-options-on-android-pixels-6-secret-android-tips?hl=en)
- Battery intent docs & quirks — [Optimize for Doze and App Standby](https://developer.android.com/training/monitoring-device-state/doze-standby), [Settings.ActionRequestIgnoreBatteryOptimizations reference](https://developer.android.com/reference/android/provider/Settings.ActionRequestIgnoreBatteryOptimizations), [Dexter OEM issue #91](https://github.com/Karumi/Dexter/issues/91)
- OEM detection — [SO: MIUI autostart branching](https://stackoverflow.com/questions/49473230/android-how-to-enable-autostart-option-programmatically-in-xiaomi-devices), [OEM BLE Hell (OnePlus/OPLUS)](https://bleadvertiserapp.medium.com/oem-ble-hell-why-samsung-xiaomi-oneplus-break-your-app-dbb5e5da4167)
- Restricted setting community write-ups — [Lawnchair docs](https://docs.lawnchair.app/troubleshooting/restricted-settings), [DroidWin](https://droidwin.com/android-13-restricted-settings-for-sideloaded-apps-how-to-bypass)
