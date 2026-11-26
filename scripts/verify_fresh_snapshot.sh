#!/usr/bin/env bash
# Export one committed allowlist, scan it strictly, then test those exact bytes.
# Usage: bash scripts/verify_fresh_snapshot.sh [--commit REF]
# Builds/tests only: no installation, publication or Git initialization in the export.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMMIT=HEAD
if [[ $# -eq 2 && "$1" == --commit ]]; then
  COMMIT="$2"
elif [[ $# -ne 0 ]]; then
  printf 'usage: bash scripts/verify_fresh_snapshot.sh [--commit REF]\n' >&2
  exit 2
fi
export PYTHONDONTWRITEBYTECODE=1
# Portable repository preflight; also run any owner-required host guard first.
python3 "$ROOT/scripts/bounded_build.py" guard --repo "$ROOT"
SCRATCH_ROOT="${TMPDIR:-${HOME}/.cache/snippetbar}"
mkdir -p "$SCRATCH_ROOT"
TMP="$(mktemp -d "$SCRATCH_ROOT/snippetbar-fresh-snapshot.XXXXXX")"
cleanup() { rm -rf -- "$TMP"; }
trap cleanup EXIT
SRC="$TMP/src"
python3 "$ROOT/scripts/export_public_snapshot.py" "$SRC" --repo "$ROOT" --commit "$COMMIT"
printf '==> Strict privacy scan of fresh export\n'
python3 "$SRC/scripts/scan_release_privacy.py" --strict "$SRC"
printf '==> Python unittest suites in fresh export\n'
(cd "$SRC" && python3 -m unittest discover -s scripts/tests -v)
printf '==> Native build and tests in fresh export\n'
(cd "$SRC" && swift build && swift test)
printf 'Fresh-snapshot gate PASSED (temporary export removed on exit)\n'
