#!/bin/bash
# Build Auth (release, arm64), assemble build/Auth.app, generate its icon, code-sign it,
# and install it into /Applications/Auth.app.
#
#   ./build.sh               build + install
#   ./build.sh --no-install  build build/Auth.app only
#   ./build.sh --relaunch    quit a running Auth first, install, then reopen it
set -euo pipefail
cd "$(dirname "$0")"

INSTALL=1
RELAUNCH=0
for arg in "$@"; do
  case "$arg" in
    --no-install) INSTALL=0 ;;
    --relaunch)   RELAUNCH=1 ;;
    -h|--help)    sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

APP="build/Auth.app"
BUNDLE_ID="local.auth.app"
VERSION="0.1.0"
BUILD_NUMBER="1"

echo "==> swift build -c release --arch arm64"
swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Auth" "$APP/Contents/MacOS/Auth"
if [ -f "Assets/auth-logo.jpg" ]; then
  cp "Assets/auth-logo.jpg" "$APP/Contents/Resources/auth-logo.jpg"
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> Generating AppIcon.icns"
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
"$APP/Contents/MacOS/Auth" --make-icon "$ICONSET" >/dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Auth</string>
  <key>CFBundleDisplayName</key><string>Auth</string>
  <key>CFBundleExecutable</key><string>Auth</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSUIElement</key><false/>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSSupportsSuddenTermination</key><false/>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "==> Code signing"
SIGN_ID="-"
if security find-identity -p codesigning 2>/dev/null | grep -q '"auth-dev"'; then
  SIGN_ID="auth-dev"
else
  DEV_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')"
  if [ -n "${DEV_ID:-}" ]; then SIGN_ID="$DEV_ID"; fi
fi
echo "    identity: $SIGN_ID"
codesign --force --deep -s "$SIGN_ID" "$APP"
codesign --verify --deep --strict "$APP"

if [ "$INSTALL" -eq 0 ]; then
  echo "Built -> $(pwd)/$APP"
  exit 0
fi

if [ "$RELAUNCH" -eq 1 ] && pgrep -x Auth >/dev/null 2>&1; then
  echo "==> Quitting running Auth"
  osascript -e "tell application id \"${BUNDLE_ID}\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do pgrep -x Auth >/dev/null 2>&1 || break; sleep 0.2; done
  pkill -x Auth >/dev/null 2>&1 || true
fi

echo "==> Installing"
rm -rf /Applications/Auth.app
cp -R "$APP" /Applications/Auth.app
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
[ -x "$LSREGISTER" ] && "$LSREGISTER" -f /Applications/Auth.app >/dev/null 2>&1 || true
echo "Installed -> /Applications/Auth.app"

if [ "$RELAUNCH" -eq 1 ]; then
  open /Applications/Auth.app
fi
