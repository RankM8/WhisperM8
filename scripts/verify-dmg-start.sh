#!/bin/bash
# Startet die App aus dem fertigen DMG so, wie ein fremder Mac sie bekommt: ohne
# Build-Ordner, mit leeren Daten. Startet sie nicht, bricht der Release-Weg ab.
#
#   scripts/verify-dmg-start.sh dist/WhisperM8-X.Y.Z.dmg [sekunden]
#
# Läuft als getrennte Test-Instanz (eigene Bundle-ID, eigene Wurzel, siehe
# scripts/test-instance.sh) neben der installierten App und rührt sie nicht an.
# Während der Prüfung ist .build beiseitegelegt: Der einkompilierte Pfad dorthin
# ließ 2.29.0 und 2.30.0 auf dem Build-Rechner starten und nur dort.
set -euo pipefail

DMG="${1:?DMG angeben}"
SECONDS_UP="${2:-20}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
ENTITLEMENTS="$REPO/WhisperM8/WhisperM8.entitlements"
BUNDLE_ID="com.whisperm8.app.test"
# Kurz halten: Ein Unix-Socket-Pfad fasst nur 104 Zeichen.
WORK="$(mktemp -d /tmp/wm8dmg.XXXXXX)"
APP="$WORK/WhisperM8Test.app"
BIN="$APP/Contents/MacOS/WhisperM8"
SUPPORT="$WORK/r/home/Library/Application Support/WhisperM8"
SOCKET="$SUPPORT/control/control.sock"
HIDDEN=""

pids() { ps -axww -o pid=,args= | awk '$2 ~ /\/WhisperM8Test\.app\/Contents\/MacOS\/WhisperM8$/ && NF == 2 {print $1}'; }
own_pids() { ps -axww -o pid=,args= | grep -F "$WORK/WhisperM8Test.app/" | grep -v grep | awk '{print $1}'; }

cleanup() {
    local p
    p=$(own_pids || true)
    [[ -n "$p" ]] && kill -TERM $p 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -z "$(own_pids || true)" ]] && break; sleep 0.5; done
    p=$(own_pids || true)
    [[ -n "$p" ]] && kill -KILL $p 2>/dev/null || true
    [[ -d "$WORK/m" ]] && hdiutil detach "$WORK/m" >/dev/null 2>&1 || true
    [[ -n "$HIDDEN" && -d "$HIDDEN" ]] && mv "$HIDDEN" "$REPO/.build"
    rm -rf "$WORK"
}
trap cleanup EXIT

fail() {
    echo "❌ Die App aus dem DMG startet ohne Build-Ordner nicht: $1" >&2
    [[ -f "$WORK/log" ]] && tail -5 "$WORK/log" >&2
    echo "   Dieses Paket nicht veröffentlichen." >&2
    exit 1
}

[[ -z "$(pids)" ]] || { echo "❌ Es läuft schon eine Test-Instanz, erst beenden (scripts/test-instance.sh stop)." >&2; exit 1; }

mkdir -p "$WORK/m" "$WORK/r/home/.claude"
hdiutil attach -nobrowse -readonly -mountpoint "$WORK/m" "$DMG" >/dev/null 2>&1
ditto "$WORK/m/WhisperM8.app" "$APP"
hdiutil detach "$WORK/m" >/dev/null 2>&1

plist() { /usr/libexec/PlistBuddy -c "$1" "$APP/Contents/Info.plist" 2>/dev/null; }
plist "Set :CFBundleIdentifier $BUNDLE_ID"
plist "Set :CFBundleName WhisperM8 Test" || plist "Add :CFBundleName string 'WhisperM8 Test'"
plist "Add :CFBundleExecutable string WhisperM8" || true
plist "Delete :UTExportedTypeDeclarations" || true
codesign --force --deep --sign - --entitlements "$ENTITLEMENTS" --timestamp=none "$APP" >/dev/null 2>&1

if [[ -d "$REPO/.build" ]]; then
    HIDDEN="$REPO/.build-verborgen-$$"
    mv "$REPO/.build" "$HIDDEN"
fi

env -i HOME="$HOME" USER="${USER:-}" LOGNAME="${LOGNAME:-}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    TMPDIR="${TMPDIR:-/tmp}" LANG="${LANG:-en_US.UTF-8}" SHELL="${SHELL:-/bin/zsh}" \
    /usr/bin/open -n -g -j --env "WHISPERM8_INSTANCE_ROOT=$WORK/r" --stdout "$WORK/log" --stderr "$WORK/log" "$APP"

for _ in $(seq 1 90); do
    [[ -S "$SOCKET" ]] && break
    if grep -q "Fatal error" "$WORK/log" 2>/dev/null; then fail "beim Start abgestürzt"; fi
    sleep 0.5
done
[[ -S "$SOCKET" ]] || fail "kein Lebenszeichen nach 45 s"
pid="$(pids)"
sleep "$SECONDS_UP"
[[ -n "$pid" && "$(pids)" == "$pid" ]] || fail "nach dem Start abgestürzt"
if grep -q "Fatal error" "$WORK/log"; then fail "Fatal error im Log"; fi
# Die Skills kommen aus dem Ressourcen-Bundle: Sind sie da, wurde es gefunden.
[[ -s "$SUPPORT/claude-plugin/whisperm8/skills/whisperm8-chats/SKILL.md" ]] || fail "Skills fehlen, Ressourcen-Bundle nicht gefunden"
env -u WHISPERM8_SESSION_ID -u WHISPERM8_SESSION_TOKEN WHISPERM8_INSTANCE_ROOT="$WORK/r" \
    "$BIN" chats window list >/dev/null || fail "antwortet nicht auf der Kommandozeile"
echo "✅ Startet ohne Build-Ordner, läuft nach ${SECONDS_UP} s noch, Skills und Kommandozeile sind da."
