#!/bin/zsh
# Builds a release binary and wraps it in build/mwmtwisb.app.
# A stable bundle id + signing certificate keeps the Accessibility grant
# across rebuilds (see setup-signing.sh).
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
APP=build/mwmtwisb.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/mwmtwisb "$APP/Contents/MacOS/mwmtwisb"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.hmcphail.mwmtwisb</string>
    <key>CFBundleName</key><string>mwmtwisb</string>
    <key>CFBundleDisplayName</key><string>mwmtwisb</string>
    <key>CFBundleExecutable</key><string>mwmtwisb</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

IDENTITY="mwmtwisb Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    codesign --force --sign "$IDENTITY" --identifier com.hmcphail.mwmtwisb "$APP"
else
    echo "warning: no \"$IDENTITY\" certificate (run scripts/setup-signing.sh); ad-hoc signing," \
        "so macOS will ask for Accessibility again after this rebuild" >&2
    codesign --force --sign - --identifier com.hmcphail.mwmtwisb "$APP"
fi
echo "Built $APP"
