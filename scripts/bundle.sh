#!/bin/zsh
# Builds a release binary and wraps it in build/window-management.app.
# A stable bundle id + signing certificate keeps the Accessibility grant
# across rebuilds (see setup-signing.sh).
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
APP=build/window-management.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/window-management "$APP/Contents/MacOS/window-management"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.hmcphail.window-management</string>
    <key>CFBundleName</key><string>window-management</string>
    <key>CFBundleDisplayName</key><string>window-management</string>
    <key>CFBundleExecutable</key><string>window-management</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

IDENTITY="window-management Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    codesign --force --sign "$IDENTITY" --identifier com.hmcphail.window-management "$APP"
else
    echo "warning: no \"$IDENTITY\" certificate (run scripts/setup-signing.sh); ad-hoc signing," \
        "so macOS will ask for Accessibility again after this rebuild" >&2
    codesign --force --sign - --identifier com.hmcphail.window-management "$APP"
fi
echo "Built $APP"
