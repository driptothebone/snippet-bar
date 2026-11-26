#!/usr/bin/env python3
"""Lean source-export privacy gate, adapted from Visualizer's scanner approach.

Scan filenames and every file's bytes (including binary resources), with no
private terms embedded in source. Report categories and redacted relative paths,
never matched text or policy contents. No suppression list; three narrow,
reviewed email exceptions are fixed in code (see SCALED_ASSET_NAME). Exit 0 clean, 1 for
findings, 2 for invalid/unreadable inputs. Source mode rejects generated
containers. Explicit --app-bundle mode inspects the expanded native app (not
archives), including larger universal Mach-O files and exact-byte font licenses.
"""
from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import pwd
import re
import stat
import sys

DEFAULT_DENYLIST = Path(pwd.getpwuid(os.getuid()).pw_dir) / ".config/tic-tools/privacy-denylist.txt"
MAX_FILE_BYTES = 8 * 1024 * 1024
MAX_BUNDLE_FILE_BYTES = 32 * 1024 * 1024
PRIVATE_NAMES = {"claude.md", "session.md", "ideas.md", ".git", ".claude", ".hermes",
                 ".codex", ".env", ".netrc", "credentials.json", "secrets.json",
                 "privacy-denylist.txt", "id_rsa", "id_ed25519"}
GENERATED_NAMES = {"build", "dist", ".build", ".bounded-output", ".bounded-cache",
                   "__pycache__", ".venv", "venv", ".cache", ".pytest_cache",
                   ".mypy_cache", ".ruff_cache", "xcuserdata", "worktrees", ".ds_store"}
FORBIDDEN_SUFFIXES = (".app", ".dmg", ".zip", ".tar", ".gz", ".bz2", ".xz", ".whl",
                      ".jar", ".pkg", ".pyc", ".pyo", ".log", ".local.json", ".pem",
                      ".key", ".p12", ".pfx", ".sqlite", ".sqlite3", ".db")
PATTERNS = {
    "absolute_home_path": re.compile(
        r"/(?:Users|home)/[^\s/\"']+|/(?:root)/|[a-z]:[\\/]Users[\\/]", re.I),
    "credential_shape": re.compile(
        r"\b(?:gh[pousr]_[a-z0-9]{20,}|github_pat_[a-z0-9_]{20,}|"
        r"sk-(?:ant-|live-)?[a-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|"
        r"AIza[0-9a-z_-]{35}|xox[bpa]-[a-z0-9-]{10,})\b|"
        r"-----BEGIN [A-Z ]*PRIVATE KEY-----|\bBearer [a-z0-9_./+=-]{16,}", re.I),
}
EMAIL = re.compile(r"(?<![\w.+-])[\w.+-]+@[\w.-]+\.[a-z]{2,}(?![\w.-])", re.I)
EXAMPLE_DOMAINS = {"example.com", "example.org", "example.net", "example.invalid", "example.test"}
# Reviewed exceptions: Apple scale-suffixed asset names ("icon_16x16@2x.png")
# are file names, not addresses; the vendored font's OFL licence must keep its
# upstream copyright contact; the vendored font binary is pinned by exact bytes.
SCALED_ASSET_NAME = re.compile(r"@\d+x\.(?:png|jpe?g|pdf|tiff?|heic)$", re.I)
LICENCE_TEXT = "Sources/TicToolsTheme/Resources/PressStart2P-OFL.txt"
PINNED_FONT = ("Sources/TicToolsTheme/Resources/PressStart2P-Regular.ttf",
               "7b939b816f8ce185dd8c2c59e85fb05d3dcd5cde0c0b0de4a1651cb5af9c2c2b")


# Package copies are exempt from email matching only at these exact paths
# and only with the same reviewed upstream bytes. Other rules still apply.
BUNDLED_EXACT = {
    "Contents/Resources/PressStart2P-OFL.txt": "42f069b690469d0a2e534649f435e92371f5ff179e733f0812dec87c737a0e8f",
    "Contents/Resources/PressStart2P-Regular.ttf": PINNED_FONT[1],
    "Contents/Resources/SnippetBar_TicToolsTheme.bundle/Contents/Resources/PressStart2P-OFL.txt": "42f069b690469d0a2e534649f435e92371f5ff179e733f0812dec87c737a0e8f",
    "Contents/Resources/SnippetBar_TicToolsTheme.bundle/Contents/Resources/PressStart2P-Regular.ttf": PINNED_FONT[1],
}


# Developer ID scope (owner decision 2026-11-02): an individual Developer ID
# certificate must carry the account holder's legal name. Only the CMS signature
# blob (code-signature slot 0x10000, which holds the certificate chain) is
# excluded from scanning. Everything else, including entitlements, requirements
# and the rest of every Mach-O, is still scanned. Anything that does not parse
# exactly as a Mach-O signature is scanned in full (fail closed).
LC_CODE_SIGNATURE = 0x1D
CS_SUPERBLOB = 0xFADE0CC0
CS_CMS_BLOB = 0xFADE0B01
CS_SLOT_CMS = 0x10000


def _cms_ranges_in_slice(data, base, end):
    if end - base < 32:
        return []
    magic = int.from_bytes(data[base:base + 4], "little")
    if magic == 0xFEEDFACF:
        header = 32
    elif magic == 0xFEEDFACE:
        header = 28
    else:
        return []
    ncmds = int.from_bytes(data[base + 16:base + 20], "little")
    offset = base + header
    for _ in range(min(ncmds, 4096)):
        if offset + 16 > end:
            return []
        cmd = int.from_bytes(data[offset:offset + 4], "little")
        size = int.from_bytes(data[offset + 4:offset + 8], "little")
        if size < 8:
            return []
        if cmd == LC_CODE_SIGNATURE:
            start = base + int.from_bytes(data[offset + 8:offset + 12], "little")
            length = int.from_bytes(data[offset + 12:offset + 16], "little")
            if start + 12 > end or start + length > end:
                return []
            if int.from_bytes(data[start:start + 4], "big") != CS_SUPERBLOB:
                return []
            count = int.from_bytes(data[start + 8:start + 12], "big")
            for index in range(min(count, 64)):
                entry = start + 12 + index * 8
                if entry + 8 > start + length:
                    return []
                slot = int.from_bytes(data[entry:entry + 4], "big")
                blob = start + int.from_bytes(data[entry + 4:entry + 8], "big")
                if slot != CS_SLOT_CMS:
                    continue
                if blob + 8 > start + length or int.from_bytes(data[blob:blob + 4], "big") != CS_CMS_BLOB:
                    return []
                blob_length = int.from_bytes(data[blob + 4:blob + 8], "big")
                if blob + blob_length > start + length:
                    return []
                return [(blob, blob + blob_length)]
            return []
        offset += size
    return []


def cms_signature_ranges(data):
    """Byte ranges of Developer ID certificate blobs in a thin or universal Mach-O."""
    if data[:4] in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
        wide = data[3] == 0xBF
        count = int.from_bytes(data[4:8], "big")
        if not 0 < count <= 16:
            return []
        ranges = []
        step = 32 if wide else 20
        for index in range(count):
            entry = 8 + index * step
            if wide:
                start = int.from_bytes(data[entry + 8:entry + 16], "big")
                size = int.from_bytes(data[entry + 16:entry + 24], "big")
            else:
                start = int.from_bytes(data[entry + 8:entry + 12], "big")
                size = int.from_bytes(data[entry + 12:entry + 16], "big")
            if start + size > len(data):
                return []
            ranges += _cms_ranges_in_slice(data, start, start + size)
        return ranges
    return _cms_ranges_in_slice(data, 0, len(data))


def without_cms_signature(data):
    ranges = cms_signature_ranges(data)
    if not ranges:
        return data
    buffer = bytearray(data)
    for start, end in ranges:
        buffer[start:end] = b"\0" * (end - start)
    return bytes(buffer)

def load_policy(path, root, strict):
    path = path.expanduser().resolve()
    if path == root or root in path.parents:
        raise ValueError("privacy denylist must remain outside the export")
    try:
        terms = [line.strip() for line in path.read_text(encoding="utf-8").splitlines()
                 if line.strip() and not line.lstrip().startswith("#")]
    except (OSError, UnicodeError):
        terms = []
    if not terms:
        if strict:
            raise ValueError("external privacy denylist unavailable or empty")
        print("WARNING: external privacy denylist unavailable or empty", file=sys.stderr)
    return [re.compile(r"(?<!\w)" + re.escape(term) + r"(?!\w)", re.I) for term in terms]


def scan(root, policy, *, app_bundle=False):
    findings = set()
    files = 0

    def report(relative, rule):
        # A filename can itself be a private term. Mask those too, not just values.
        for pattern in policy:
            relative = pattern.sub("<redacted>", relative)
        findings.add((relative, rule))

    def inspect_text(text, relative, emails=True):
        if any(pattern.search(text) for pattern in policy):
            report(relative, "private_identity_denylist")
        for rule, pattern in PATTERNS.items():
            if pattern.search(text):
                report(relative, rule)
        for match in (EMAIL.finditer(text) if emails else ()):
            address = match.group().lower()
            if SCALED_ASSET_NAME.search(address):
                continue
            if (address.rsplit("@", 1)[1] not in EXAMPLE_DOMAINS
                    and not address.endswith("@users.noreply.github.com")):
                report(relative, "personal_email")

    def walk(directory):
        nonlocal files
        for path in sorted(directory.iterdir()):
            relative = path.relative_to(root).as_posix()
            inspect_text(relative, relative)
            name = path.name.lower()
            if (name in PRIVATE_NAMES or name in GENERATED_NAMES
                    or (name.startswith("hardening-") and name.endswith(".md"))
                    or (name.startswith(".env.") and name != ".env.example")
                    or name.endswith(FORBIDDEN_SUFFIXES)):
                report(relative, "private_or_generated_path")
            metadata = path.lstat()
            if stat.S_ISLNK(metadata.st_mode):
                report(relative, "symlink_refused")
            elif stat.S_ISDIR(metadata.st_mode):
                walk(path)
            elif not stat.S_ISREG(metadata.st_mode):
                report(relative, "special_file_refused")
            elif metadata.st_size > (MAX_BUNDLE_FILE_BYTES if app_bundle else MAX_FILE_BYTES):
                report(relative, "uninspectable_oversize_file")
            else:
                files += 1
                data = without_cms_signature(path.read_bytes()) if app_bundle else path.read_bytes()
                emails = not (relative == LICENCE_TEXT or
                              (relative == PINNED_FONT[0]
                               and hashlib.sha256(data).hexdigest() == PINNED_FONT[1]))
                if app_bundle and relative in BUNDLED_EXACT:
                    emails = hashlib.sha256(data).hexdigest() != BUNDLED_EXACT[relative]
                inspect_text(data.decode("utf-8", "replace"), relative, emails)
                # Wide-character identifiers can occur in binary resources too.
                if b"\0" in data:
                    for encoding in ("utf-16-le", "utf-16-be"):
                        inspect_text(data.decode(encoding, "replace"), relative, emails)

    walk(root)
    for relative, rule in sorted(findings):
        print(f"FAIL {relative}: {rule}")
    print(f"Privacy scan: {files} files, {len(findings)} findings")
    return 1 if findings else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--strict", action="store_true", help="require readable nonempty external policy")
    parser.add_argument("--app-bundle", action="store_true", help="inspect an expanded native .app; 32 MiB per-file cap and exact-byte bundled font exceptions")
    parser.add_argument("--denylist", type=Path, help="external policy; otherwise TIC_PRIVACY_DENYLIST or user config")
    args = parser.parse_args()
    try:
        if args.root.is_symlink() or not args.root.is_dir():
            raise ValueError("scan target must be a directory, not a symlink")
        root = args.root.resolve(strict=True)
        if args.app_bundle and (root.suffix != ".app" or not (root / "Contents/Info.plist").is_file()):
            raise ValueError("app-bundle mode requires an expanded native app")
        policy = load_policy(args.denylist or Path(os.environ.get(
            "TIC_PRIVACY_DENYLIST", str(DEFAULT_DENYLIST))), root, args.strict)
        return scan(root, policy, app_bundle=args.app_bundle)
    except (OSError, ValueError):
        # No exception repr: it could disclose policy contents or private paths.
        print("Privacy scan could not run: target unreadable/invalid, policy inside export, "
              "or external privacy denylist unavailable or empty", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
