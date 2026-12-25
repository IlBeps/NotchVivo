#!/bin/zsh
# Crea NotchVivo-<versione>.dmg, da aprire e trascinare in Applicazioni.
# Non installa e non pubblica nulla.
cd "$(dirname "$0")" || exit 1
LOG="$PWD/build.log"
VERSIONE="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)" || exit 1
DMG="$PWD/NotchVivo-$VERSIONE.dmg"

if ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "Mancano gli strumenti Apple per compilare. Installali con: xcode-select --install"
    exit 1
fi

BUILD="$(mktemp -d)" || exit 1
trap 'rm -rf "$BUILD"' EXIT
DISCO="$BUILD/disco"
APP="$DISCO/NotchVivo.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp logo/NotchVivo.icns "$APP/Contents/Resources/NotchVivo.icns" || exit 1

# Una compilazione per i Mac Apple e una per gli Intel, insieme, poi unite in un'app sola.
echo "Compilo per Mac Apple e Intel..."
compila() {
    xcrun swiftc -O -swift-version 5 -parse-as-library \
        -target "$1-apple-macos14.2" \
        Sources/*.swift -o "$BUILD/NotchVivo-$1" >"$BUILD/$1.log" 2>&1
}
compila arm64 & PID_ARM="$!"
compila x86_64 & PID_INTEL="$!"
ESITO=0
wait "$PID_ARM" || { echo "Compilazione per Mac Apple non riuscita:"; grep -A3 "error:" "$BUILD/arm64.log" | head -60; ESITO=1; }
wait "$PID_INTEL" || { echo "Compilazione per Intel non riuscita:"; grep -A3 "error:" "$BUILD/x86_64.log" | head -60; ESITO=1; }
cat "$BUILD/arm64.log" "$BUILD/x86_64.log" >"$LOG"
[ $ESITO -eq 0 ] || exit 1
xcrun lipo -create "$BUILD/NotchVivo-arm64" "$BUILD/NotchVivo-x86_64" \
    -output "$APP/Contents/MacOS/NotchVivo" || exit 1

codesign --force --sign - "$APP" || exit 1
codesign --verify --strict "$APP" || exit 1

ln -s /Applications "$DISCO/Applications"
cp logo/NotchVivo.icns "$DISCO/.VolumeIcon.icns" || exit 1

# L'icona del disco si imposta su un'immagine scrivibile, che poi viene compressa.
echo "Creo il DMG..."
MONTATO="$BUILD/montato"
mkdir "$MONTATO"
hdiutil create -volname "NotchVivo" -srcfolder "$DISCO" -fs HFS+ \
    -format UDRW -quiet "$BUILD/bozza.dmg" || exit 1
hdiutil attach -nobrowse -noautoopen -quiet -mountpoint "$MONTATO" "$BUILD/bozza.dmg" || exit 1
xcrun SetFile -a C "$MONTATO"
ICONA=$?
hdiutil detach -quiet "$MONTATO" || hdiutil detach -force -quiet "$MONTATO" || exit 1
[ $ICONA -eq 0 ] || { echo "Non riesco a impostare l'icona del disco."; exit 1; }
hdiutil convert "$BUILD/bozza.dmg" -format UDZO -ov -quiet -o "$DMG" || exit 1
echo "Fatto! $DMG"
