#!/bin/bash
# Compila Muxboard.app y la instala en el Escritorio (o en la carpeta indicada).
set -euo pipefail
cd "$(dirname "$0")"

DEST="${1:-$HOME/Desktop}"
APP="build/Muxboard.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.bareRepository GIT_CONFIG_VALUE_0=all swift build -c release
cp .build/release/Muxboard "$APP/Contents/MacOS/Muxboard"
cp .build/checkouts/SwiftTerm/LICENSE "$APP/Contents/Resources/SwiftTerm-LICENSE.new"
mv -f "$APP/Contents/Resources/SwiftTerm-LICENSE.new" "$APP/Contents/Resources/SwiftTerm-LICENSE"
swift icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Muxboard</string>
  <key>CFBundleIdentifier</key><string>local.muxboard</string>
  <key>CFBundleName</key><string>Muxboard</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Para «Actualizar Muxboard»: de qué carpeta y commit se compiló esta copia (solo en tu Mac).
plutil -insert MuxboardSource -string "$(pwd -P)" "$APP/Contents/Info.plist"
plutil -insert MuxboardCommit -string "$(git rev-parse HEAD 2>/dev/null || echo desconocido)" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd -P)"
if [ "$DEST" = "$(pwd -P)/build" ]; then
  echo "El destino no puede ser el directorio de compilación." >&2
  exit 1
fi
STAGING="$(mktemp -d "$DEST/.muxboard-install.XXXXXX")"
ditto "$APP" "$STAGING/Muxboard.app"
codesign --verify "$STAGING/Muxboard.app"
if [ -e "$DEST/Muxboard.app" ]; then
  mv "$DEST/Muxboard.app" "$STAGING/Muxboard anterior.app"
fi
if ! mv "$STAGING/Muxboard.app" "$DEST/Muxboard.app"; then
  if [ -e "$STAGING/Muxboard anterior.app" ]; then
    mv "$STAGING/Muxboard anterior.app" "$DEST/Muxboard.app"
  fi
  exit 1
fi
if [ -e "$STAGING/Muxboard anterior.app" ]; then
  echo "Versión anterior conservada en $STAGING/Muxboard anterior.app"
else
  rmdir "$STAGING"
fi
echo "Instalada en $DEST/Muxboard.app"
if pgrep -x Muxboard >/dev/null; then
  echo "La app está abierta: ciérrala (⌘Q) y vuelve a abrirla para usar la versión nueva."
fi
