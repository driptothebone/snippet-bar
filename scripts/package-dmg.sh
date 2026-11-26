#!/bin/bash
set -euo pipefail
case "$#:$*" in
  0:) ;;
  1:--developer-id)
    # Explicit distribution never rebuilds/re-signs an input or overwrites output.
    exec python3 "$(dirname "$0")/developer_id.py" package \
      --app "${SNIPPETBAR_APP_PATH:?explicit input app required}" \
      --output-dir "${SNIPPETBAR_DISTRIBUTION_DIR:?new staging directory required}"
    ;;
  *) echo "Usage: $0 [--developer-id] (configure paths via environment)" >&2; exit 2 ;;
esac
python3 "$(dirname "$0")/bounded_build.py" guard --repo "$(dirname "$0")"

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT_DIR="${SNIPPETBAR_OUTPUT_DIR:-$ROOT_DIR/.bounded-output}"
APP="${SNIPPETBAR_APP_PATH:-$OUTPUT_DIR/SnippetBar.app}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Config/Info.plist")"
DMG="$OUTPUT_DIR/SnippetBar-${VERSION}.dmg"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/snippetbar-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

if [[ ! -d "$APP" ]]; then
  "$ROOT_DIR/scripts/build-app.sh" --release-build
fi

mkdir -p "$OUTPUT_DIR"
cp -R "$APP" "$STAGE/Snippet Bar.app"
# Gate the actual staged bytes, including when reusing a source-build app.
python3 "$ROOT_DIR/scripts/scan_release_privacy.py" --strict --app-bundle "$STAGE/Snippet Bar.app"
ln -s /Applications "$STAGE/Applications"
cp "$ROOT_DIR/INSTALL.txt" "$ROOT_DIR/README.md" "$ROOT_DIR/LICENSE" "$ROOT_DIR/RELEASE.md" "$STAGE/"
rm -f "$DMG"
hdiutil create -ov -format UDZO -volname "Snippet Bar" -srcfolder "$STAGE" "$DMG"
codesign --force --sign - "$DMG"
codesign --verify --verbose=2 "$DMG"
echo "$DMG"
