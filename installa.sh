#!/bin/zsh
# Compila NotchVivo, lo mette in ~/Applications e lo avvia.
cd "$(dirname "$0")" || exit 1
ID="it.notchvivo.app"
DEST="$HOME/Applications/NotchVivo.app"
LOG="$PWD/build.log"

if ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "Mancano gli strumenti Apple per compilare: ora si apre la finestra per installarli."
    echo "Quando ha finito, rilancia questo comando."
    xcode-select --install
    exit 1
fi

echo "Compilo (circa un minuto)..."
BUILD="$(mktemp -d)"
APP="$BUILD/NotchVivo.app"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"

if ! xcrun swiftc -O -swift-version 5 -parse-as-library \
        -target "$(uname -m)-apple-macos14.2" \
        Sources/*.swift -o "$APP/Contents/MacOS/NotchVivo" >"$LOG" 2>&1; then
    echo
    echo "La compilazione non è riuscita. Copia queste righe per segnalare il problema:"
    echo
    { sw_vers -productVersion; xcrun swiftc --version 2>&1 | head -1; grep -A3 "error:" "$LOG" | head -60; }
    exit 1
fi

codesign --force --sign - "$APP" || exit 1

# Chiude la versione precedente e azzera i suoi permessi: valgono solo per la vecchia build.
pkill -x NotchVivo && sleep 1
if [ -d "$DEST" ]; then
    tccutil reset AppleEvents "$ID" >/dev/null 2>&1
    tccutil reset AudioCapture "$ID" >/dev/null 2>&1
    tccutil reset Calendar "$ID" >/dev/null 2>&1
    tccutil reset SystemPolicyDownloadsFolder "$ID" >/dev/null 2>&1
fi
mkdir -p "$HOME/Applications"
ditto "$APP" "$DEST.new" && rm -rf "$DEST" && mv "$DEST.new" "$DEST" || exit 1
open "$DEST"
echo "Fatto! NotchVivo è in $DEST"
