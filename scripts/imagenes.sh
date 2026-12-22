#!/bin/bash
# Las imágenes para mostrar Havebee, con proyectos y charlas inventados, en inglés y en español.
# Uso: scripts/imagenes.sh <carpeta>         -> home-en.png, home-en-light.png, home-es.png…
#      scripts/imagenes.sh <carpeta> video   -> havebee-en.mp4 y havebee-es.mp4
# Dibuja la ventana sin abrirla (ver Tests/HiveKitTests/ShowcaseTests.swift).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p "${1:?Indicá la carpeta para las imágenes}"
export HIVE_SHOWCASE="$(cd "$1" && pwd)"
SUITE=ShowcaseTests
[ "${2:-}" = video ] && SUITE=ShowcaseFilmTests
swift build --build-tests --force-resolved-versions
BUNDLE="$(swift build --show-bin-path)/HiveKitTests.xctest/Contents/MacOS/HiveKitTests"
XCODE="$(xcode-select -p)"
export DYLD_FRAMEWORK_PATH="$XCODE/Platforms/MacOSX.platform/Developer/Library/Frameworks"
export DYLD_LIBRARY_PATH="$XCODE/Platforms/MacOSX.platform/Developer/usr/lib"

# Quien corre las pruebas no tiene las traducciones: va adentro de una app que sí.
APP=.build/imagenes/Imagenes.app
mkdir -p "$APP/Contents/MacOS"
cp "$XCODE/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper" "$APP/Contents/MacOS/Imagenes"
scripts/compilar-textos.sh "$APP/Contents/Resources"
cat >"$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.lucianosanchez.hive.imagenes</string>
  <key>CFBundleExecutable</key><string>Imagenes</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSBackgroundOnly</key><true/>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>es</string></array>
</dict></plist>
PLIST

draw() {
  "$APP/Contents/MacOS/Imagenes" --test-bundle-path "$BUNDLE" --filter $SUITE "$BUNDLE" --testing-library swift-testing \
    -AppleLanguages "($1)" >".build/imagenes/$1.log" 2>&1 || { grep -E '✘|error' ".build/imagenes/$1.log" >&2; return 1; }
}
draw en & EN=$!
draw es
wait $EN
if [ $SUITE = ShowcaseFilmTests ]; then
  swiftc -O -o .build/imagenes/video scripts/video.swift
  for LANGUAGE in en es; do
    .build/imagenes/video "$HIVE_SHOWCASE/$LANGUAGE" Resources/AppIcon.icns "$HIVE_SHOWCASE/havebee-$LANGUAGE.mp4"
  done
fi
echo "Listo en $HIVE_SHOWCASE"
