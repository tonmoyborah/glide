#!/bin/zsh
# Builds build/Glide.app from source. Used by install.sh; run it directly while developing.
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Swift isn't installed. Run:  xcode-select --install   then try again." >&2
  exit 1
fi

APP=build/Glide.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "→ Compiling…"
swiftc -O -swift-version 5 -suppress-warnings -target "$(uname -m)-apple-macos14.0" \
  Sources/*.swift -o "$APP/Contents/MacOS/Glide"
cp Info.plist "$APP/Contents/Info.plist"

if [[ ! -f build/AppIcon.icns ]]; then
  echo "→ Drawing the icon…"
  swift scripts/make_icon.swift build/AppIcon.iconset >/dev/null
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# A stable signing identity (scripts/create-signing-cert.sh) lets macOS keep
# Glide's permissions across rebuilds. Without one, sign ad hoc: it works, but
# macOS asks for permissions again after every rebuild.
if security find-certificate -c "Glide Local Signing" >/dev/null 2>&1; then
  codesign --force --sign "Glide Local Signing" --identifier local.glide.voiceslides "$APP"
else
  codesign --force --sign - --identifier local.glide.voiceslides "$APP"
fi
echo "✓ Built $APP"
