#!/bin/bash
set -euo pipefail
SIGN_MODE=adhoc
case "$#:$*" in
  0:) ;;
  1:--developer-id) SIGN_MODE=developer-id ;;
  *) echo "Usage: $0 [--developer-id] (configure paths via environment)" >&2; exit 2 ;;
esac

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT_DIR="${SNIPPETBAR_OUTPUT_DIR:-$ROOT_DIR/.bounded-output}"
APP="${SNIPPETBAR_APP_PATH:-$OUTPUT_DIR/SnippetBar.app}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Config/Info.plist")"
DMG="${SNIPPETBAR_DMG_PATH:-$OUTPUT_DIR/SnippetBar-${VERSION}.dmg}"
MOUNT="$(mktemp -d "${TMPDIR:-/tmp}/snippetbar-verify.XXXXXX")"
COPY_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/snippetbar-copy.XXXXXX")"
ATTACHED=false
cleanup() {
  if [[ "$ATTACHED" == true ]]; then hdiutil detach "$MOUNT" -quiet; fi
  rmdir "$MOUNT" 2>/dev/null || true
  rm -rf "$COPY_ROOT"
}
trap cleanup EXIT

[[ -d "$APP" ]] || { echo "Missing app: $APP" >&2; exit 1; }
[[ -f "$DMG" ]] || { echo "Missing DMG: $DMG" >&2; exit 1; }
python3 "$ROOT_DIR/scripts/scan_release_privacy.py" --strict --app-bundle "$APP"

plutil -lint "$APP/Contents/Info.plist"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")" = "com.driptothebone.snippetbar"
test "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP/Contents/Info.plist")" = "14.0"
test "$(/usr/libexec/PlistBuddy -c 'Print :NSHumanReadableCopyright' "$APP/Contents/Info.plist")" = "Copyright © 2026 driptothebone. MIT License."
# Query slices explicitly: the host lipo rejects the former -verify_arch
# invocation. Retain fail-closed checks for both app and helper architectures.
require_universal() {
  local architectures architecture
  architectures="$(lipo -archs "$1")" || return $?
  for architecture in arm64 x86_64; do
    case " $architectures " in
      *" $architecture "*) ;;
      *) echo "Missing $architecture slice: $1 ($architectures)" >&2; return 1 ;;
    esac
  done
}
require_universal "$APP/Contents/MacOS/SnippetBar"
require_universal "$APP/Contents/Helpers/snippet-bar"
test -x "$APP/Contents/Helpers/snippet-bar"
cmp "$ROOT_DIR/icon.icns" "$APP/Contents/Resources/icon.icns"
cmp "$ROOT_DIR/Sources/TicToolsTheme/Resources/PressStart2P-Regular.ttf" "$APP/Contents/Resources/PressStart2P-Regular.ttf"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign --verify --verbose=2 "$DMG"
if [[ "$SIGN_MODE" == developer-id ]]; then
  python3 "$ROOT_DIR/scripts/developer_id.py" verify-app --app "$APP"
  python3 "$ROOT_DIR/scripts/developer_id.py" verify-dmg --dmg "$DMG"
else
  SIGNATURE="$(codesign -dv --verbose=4 "$APP" 2>&1)"
  [[ "$SIGNATURE" == *Signature=adhoc* ]]
  SIGNATURE="$(codesign -dv --verbose=4 "$DMG" 2>&1)"
  [[ "$SIGNATURE" == *Signature=adhoc* ]]
fi
hdiutil verify "$DMG" >/dev/null

hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT" "$DMG" >/dev/null
ATTACHED=true
test -d "$MOUNT/Snippet Bar.app"
test -L "$MOUNT/Applications"
test "$(readlink "$MOUNT/Applications")" = "/Applications"
test -f "$MOUNT/INSTALL.txt"
test -f "$MOUNT/README.md"
test -f "$MOUNT/LICENSE"
test -f "$MOUNT/RELEASE.md"
ditto "$MOUNT/Snippet Bar.app" "$COPY_ROOT/Snippet Bar.app"
python3 "$ROOT_DIR/scripts/scan_release_privacy.py" --strict --app-bundle "$COPY_ROOT/Snippet Bar.app"
codesign --verify --deep --strict --verbose=2 "$COPY_ROOT/Snippet Bar.app"
if [[ "$SIGN_MODE" == developer-id ]]; then
  python3 "$ROOT_DIR/scripts/developer_id.py" verify-app --app "$COPY_ROOT/Snippet Bar.app"
fi
# The bundled CLI answers offline (no data read) from the packaged copy.
"$COPY_ROOT/Snippet Bar.app/Contents/Helpers/snippet-bar" --version | grep -F "snippet-bar $VERSION" >/dev/null
cmp "$ROOT_DIR/icon.icns" "$COPY_ROOT/Snippet Bar.app/Contents/Resources/icon.icns"
echo "Release verification passed: $APP and $DMG"
