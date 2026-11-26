#!/bin/bash
set -euo pipefail
# Raw/release callers retain strict distribution gating. Source builds must opt in.
BUILD_MODE=release
case "$#:$*" in
  0:|1:--release-build) ;;
  1:--source-build) BUILD_MODE=source ;;
  1:--developer-id) BUILD_MODE=developer-id ;;
  *) echo "Usage: $0 [--source-build|--release-build|--developer-id]" >&2; exit 2 ;;
esac
python3 "$(dirname "$0")/bounded_build.py" guard --repo "$(dirname "$0")"
if [[ "$BUILD_MODE" == developer-id ]]; then
  python3 "$(dirname "$0")/developer_id.py" preflight
fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${SNIPPETBAR_BUILD_DIR:-$ROOT_DIR/.bounded-cache}"
OUTPUT_DIR="${SNIPPETBAR_OUTPUT_DIR:-$ROOT_DIR/.bounded-output}"
APP="$OUTPUT_DIR/SnippetBar.app"

# The managed controller owns reuse. A raw invocation must not erase a candidate.
[[ ! -e "$APP" && ! -L "$APP" ]] || { echo "Existing app output refused; use the managed build route." >&2; exit 1; }
mkdir -p "$OUTPUT_DIR"
cd "$ROOT_DIR"

build_arch() {
  local arch="$1"
  local scratch="$BUILD_DIR/$arch"
  # Bash command substitution clears errexit: check the real build explicitly,
  # or a successful --show-bin-path can hide failure and package stale caches.
  if ! xcrun swift build -c release \
    --triple "${arch}-apple-macosx14.0" \
    --scratch-path "$scratch" >&2; then
    printf 'Build failed for %s; refusing packaging.\n' "$arch" >&2
    return 1
  fi
  xcrun swift build -c release \
    --triple "${arch}-apple-macosx14.0" \
    --scratch-path "$scratch" \
    --show-bin-path
}

ARM64_DIR="$(build_arch arm64)"
X86_64_DIR="$(build_arch x86_64)"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
lipo -create \
  "$ARM64_DIR/SnippetBar" \
  "$X86_64_DIR/SnippetBar" \
  -output "$APP/Contents/MacOS/SnippetBar"
# The command-line tool for people and agents (docs/CLI.md): a small launcher
# that runs ../MacOS/SnippetBar in command-line mode.
lipo -create \
  "$ARM64_DIR/snippet-bar" \
  "$X86_64_DIR/snippet-bar" \
  -output "$APP/Contents/Helpers/snippet-bar"
cp "$ROOT_DIR/Config/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT_DIR/icon.icns" "$APP/Contents/Resources/icon.icns"
cp "$ROOT_DIR/Sources/SnippetBar/Resources/snippets.json" "$APP/Contents/Resources/snippets.json"
# SwiftPM localization bundles must travel with the packaged executable.
for bundle in SnippetBar_SnippetBar.bundle SnippetBar_TicToolsTheme.bundle; do
  test -d "$ARM64_DIR/$bundle"
  cp -R "$ARM64_DIR/$bundle" "$APP/Contents/Resources/$bundle"
done
# The theme kit looks for its pixel font in the app's own Resources first.
cp "$ROOT_DIR/Sources/TicToolsTheme/Resources/PressStart2P-Regular.ttf" "$APP/Contents/Resources/PressStart2P-Regular.ttf"
cp "$ROOT_DIR/Sources/TicToolsTheme/Resources/PressStart2P-OFL.txt" "$APP/Contents/Resources/PressStart2P-OFL.txt"
chmod 755 "$APP/Contents/MacOS/SnippetBar" "$APP/Contents/Helpers/snippet-bar"

# SwiftPM Release products retain Mach-O debug maps with private build paths.
# Strip them before signing; keep public/runtime symbols and both architectures.
strip -S "$APP/Contents/MacOS/SnippetBar" "$APP/Contents/Helpers/snippet-bar"
plutil -lint "$APP/Contents/Info.plist"
if [[ "$BUILD_MODE" == developer-id ]]; then
  python3 scripts/developer_id.py sign-app --app "$APP"
else
  codesign --force --deep --sign - "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"
if [[ "$BUILD_MODE" != source ]]; then
  python3 scripts/scan_release_privacy.py --strict --app-bundle "$APP"
else
  echo "Source build only: private distribution privacy approval not performed." >&2
fi
lipo -archs "$APP/Contents/MacOS/SnippetBar"
lipo -archs "$APP/Contents/Helpers/snippet-bar"
echo "$APP"
