#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="IA Local"
APP_BUNDLE="build/${APP_NAME}.app"
DMG_STAGING="build/dmg_staging"
DMG_OUT="dist/IA-Local.dmg"

echo "1/4 Limpiando compilaciones anteriores..."
rm -rf build dist
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources" dist

echo "2/4 Copiando Info.plist y script ia-local..."
cp "Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
cp "Scripts/ia-local" "${APP_BUNDLE}/Contents/Resources/ia-local"
chmod +x "${APP_BUNDLE}/Contents/Resources/ia-local"

echo "3/4 Compilando binario nativo Swift (arm64, macOS 13+)..."
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 \
  -module-cache-path /tmp/swift-module-cache \
  "Sources/IALocalMenuBar.swift" \
  -o "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

xattr -cr "${APP_BUNDLE}"
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "4/4 Generando instalador ${DMG_OUT}..."
mkdir -p "${DMG_STAGING}"
cp -R "${APP_BUNDLE}" "${DMG_STAGING}/"
ln -s /Applications "${DMG_STAGING}/Applications"

hdiutil create \
  -volname "${APP_NAME}" \
  -srcfolder "${DMG_STAGING}" \
  -ov -format UDZO \
  "${DMG_OUT}" >/dev/null

rm -rf "${DMG_STAGING}"

echo "Listo:"
echo "  App: ${APP_BUNDLE}"
echo "  DMG: ${DMG_OUT}"
