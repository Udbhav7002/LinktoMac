#!/usr/bin/env bash
set -e

echo "=========================================="
echo " Building LinkToMac for macOS (v1.63)..."
echo "=========================================="

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

cd "$SCRIPT_DIR"

swift build -c release

APP_DIR="build/LinkToMac.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

# 1. Main Executable & Info.plist
cp ".build/release/LinkToMac" "$MACOS_DIR/LinkToMac"
cp "Info.plist" "$CONTENTS_DIR/Info.plist"
chmod +x "$MACOS_DIR/LinkToMac"

# 1b. Inject public Firebase client config from google-services.json (avoids hardcoding keys in Swift)
GS_JSON="$REPO_ROOT/allcode/LinkToMac-Android/app/google-services.json"
if [ ! -f "$GS_JSON" ]; then
    echo "ERROR: Missing $GS_JSON — cannot inject Firebase config." >&2
    exit 1
fi
python3 - "$GS_JSON" "$CONTENTS_DIR/Info.plist" <<'PY'
import json, plistlib, sys
gs_path, plist_path = sys.argv[1], sys.argv[2]
gs = json.load(open(gs_path))
project_id = gs.get("project_info", {}).get("project_id", "linktomac")
clients = gs.get("client", [])
# Prefer com.linktomac.android explicitly over any legacy package entry.
ordered = sorted(
    clients,
    key=lambda c: 0 if c.get("client_info", {}).get("android_client_info", {}).get("package_name") == "com.linktomac.android" else 1
)
api_key = ""
for c in ordered:
    keys = c.get("api_key", [])
    if keys and keys[0].get("current_key"):
        api_key = keys[0]["current_key"]
        break
if not api_key:
    raise SystemExit("ERROR: No Firebase api_key found in google-services.json")
with open(plist_path, "rb") as f:
    pl = plistlib.load(f)
pl["FirebaseProjectID"] = project_id
pl["FirebaseWebAPIKey"] = api_key
with open(plist_path, "wb") as f:
    plistlib.dump(pl, f)
PY

# 2. Bundle App Icon
if [ -f "AppIcon.icns" ]; then
    cp "AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
elif [ -f "$REPO_ROOT/assets/AppIcon.icns" ]; then
    cp "$REPO_ROOT/assets/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

# 2b. Bundle Localization (.lproj) resources
if [ -d "Resources" ]; then
    for lproj in Resources/*.lproj; do
        [ -d "$lproj" ] && cp -R "$lproj" "$RESOURCES_DIR/"
    done
fi

# 3. Bundle ADB binary for self-contained execution
if [ -f "$REPO_ROOT/bundled/platform-tools/adb" ]; then
    cp "$REPO_ROOT/bundled/platform-tools/adb" "$MACOS_DIR/adb"
    chmod +x "$MACOS_DIR/adb"
elif command -v adb &>/dev/null; then
    cp "$(command -v adb)" "$MACOS_DIR/adb"
    chmod +x "$MACOS_DIR/adb"
fi

# 4. Ad-hoc sign so macOS Local Network & Notification permissions work smoothly
codesign --force --deep --sign - "$APP_DIR"

# 5. Build Drag-to-Install DMG
echo "💿 Creating Drag-to-Applications DMG installer..."
DMG_PATH="build/LinkToMac.dmg"
DMG_STAGING="build/dmg_staging"
rm -rf "$DMG_STAGING" "$DMG_PATH"
mkdir -p "$DMG_STAGING"

# Copy app and create symlink to /Applications
cp -R "$APP_DIR" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"

# Set DMG volume icon if present
if [ -f "AppIcon.icns" ]; then
    cp "AppIcon.icns" "$DMG_STAGING/.VolumeIcon.icns"
    SetFile -c icnC "$DMG_STAGING/.VolumeIcon.icns" 2>/dev/null || true
    SetFile -a C "$DMG_STAGING" 2>/dev/null || true
fi

# Build DMG
hdiutil create -volname "LinkToMac" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DMG_PATH"
rm -rf "$DMG_STAGING"

# 6. Install to /Applications if writable so it's instantly usable (skip on CI)
if [ -z "$CI" ] && [ -w "/Applications" ]; then
    echo "📲 Installing LinkToMac.app to /Applications..."
    rm -rf "/Applications/LinkToMac.app"
    cp -R "$APP_DIR" "/Applications/LinkToMac.app"
    # Touch /Applications to inform LaunchServices / Spotlight
    touch "/Applications/LinkToMac.app"
fi

echo "=========================================="
echo " SUCCESS: Built $APP_DIR"
echo " DMG created at: $DMG_PATH"
if [ -z "$CI" ] && [ -w "/Applications" ]; then
    echo " Installed to: /Applications/LinkToMac.app"
    echo " Run with: open /Applications/LinkToMac.app"
else
    echo " Run with: open $APP_DIR"
fi
echo "=========================================="
