#!/usr/bin/env python3
"""Explicit Developer ID policy, isolated packaging and opt-in notarization.

No credential values are accepted. Apple authentication uses a locally provisioned
notarytool Keychain profile reference only. Native tool output is not echoed.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
from bounded_build import guard, inventory, Refused as StorageRefused

ROOT = Path(__file__).resolve().parents[1]


class Refused(Exception):
    pass


def require(condition, message):
    if not condition:
        raise Refused(message)


def run(*args):
    result = subprocess.run([str(a) for a in args], capture_output=True, text=True)
    require(result.returncode == 0, str(args[0]) + " failed; distribution stopped")
    return result.stdout + result.stderr


def policy(identity, team):
    require(bool(re.fullmatch(r"[A-Z0-9]{10}", team)), "explicit 10-character team required")
    require(bool(re.fullmatch(r"Developer ID Application: [^\r\n]+ \(" + team + r"\)", identity)),
            "explicit Developer ID Application identity matching team required")


def preflight(identity, team):
    policy(identity, team)
    identities = run("security", "find-identity", "-v", "-p", "codesigning")
    require(('"' + identity + '"') in identities, "requested valid signing identity unavailable")


def requirement(team):
    return ('=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists '
            'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists '
            'and certificate leaf[subject.OU] = "' + team + '"')


def verify_target(target, identity, team, executable=False):
    policy(identity, team)
    run("codesign", "--verify", "--strict", "--all-architectures", "-R", requirement(team), target)
    architectures = ("arm64", "x86_64") if executable else (None,)
    if executable:
        binary = target / "Contents/MacOS/SnippetBar" if target.is_dir() else target
        slices = run("lipo", "-archs", binary).split()
        require(set(architectures).issubset(slices), "universal executable required")
    for architecture in architectures:
        args = ["codesign", "--display", "--verbose=4"]
        if architecture:
            args += ["--architecture", architecture]
        details = run(*args, target)
        authorities = re.findall(r"^Authority=(.+)$", details, re.M)
        require(bool(authorities) and authorities[0] == identity, "actual signer mismatch")
        require(re.findall(r"^TeamIdentifier=(.+)$", details, re.M) == [team], "actual team mismatch")
        timestamps = re.findall(r"^Timestamp=(.+)$", details, re.M)
        require(len(timestamps) == 1 and timestamps[0].strip().lower() not in ("", "none", "not set"),
                "secure signing timestamp missing")
        require("Signature=adhoc" not in details, "ad-hoc signature refused")
        if executable:
            flags = re.search(r"\bflags=0x([0-9a-fA-F]+)\(", details)
            require(flags is not None and int(flags[1], 16) & 0x10000 != 0,
                    "hardened runtime missing")


def verify_app(app, identity, team):
    require(app.is_dir() and not app.is_symlink(), "regular app bundle required")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == "com.driptothebone.snippetbar"
            and info.get("CFBundleExecutable") == "SnippetBar"
            and info.get("LSMinimumSystemVersion") == "14.0", "unexpected app bundle metadata")
    verify_target(app / "Contents/Helpers/snippet-bar", identity, team, executable=True)
    verify_target(app, identity, team, executable=True)
    # --deep is verification only, never recursive re-signing.
    run("codesign", "--verify", "--deep", "--strict", "--all-architectures", app)


def sign_app(app, identity, team):
    # Builder-only fresh assembly: never re-sign an installed, registered or
    # already sealed candidate supplied through the standalone CLI.
    safe_source(app)
    require(not any(part.casefold() in ('applications', '.tic-tools-builds') for part in app.parts),
            "installed/registered signing target refused")
    require(not (app / "Contents/_CodeSignature").exists(), "already sealed input refused; stage a fresh build")
    preflight(identity, team)
    require(app.is_dir() and not app.is_symlink(), "regular app bundle required")
    for target in (app / "Contents/Helpers/snippet-bar", app):
        run("codesign", "--force", "--sign", identity, "--timestamp", "--options", "runtime", target)
    verify_app(app, identity, team)


def privacy(app):
    # Preserve the scanner's masked findings and fail-closed external policy contract.
    result = subprocess.run([sys.executable, str(ROOT / "scripts/scan_release_privacy.py"),
                             "--strict", "--app-bundle", str(app)])
    require(result.returncode == 0, "strict distribution privacy gate failed")


def safe_source(app):
    require(app.is_absolute() and app.is_dir() and app.suffix == ".app", "absolute input app required")
    require(Path(os.path.abspath(app)) == app, "noncanonical input path refused")
    require(not any(p.is_symlink() for p in (app, *app.parents)), "input path links refused")
    require(not any(p.is_symlink() for p in app.rglob("*")), "input bundle links refused")


def new_output(destination, app):
    require(destination.is_absolute(), "absolute new output directory required")
    require(Path(os.path.abspath(destination)) == destination, "noncanonical output path refused")
    require(not os.path.lexists(destination), "existing output refused; no overwrite or reuse")
    require(app not in destination.parents and destination not in app.parents,
            "input/output overlap refused")
    for parent in (destination, *destination.parents):
        require(not parent.is_symlink(), "output path links refused")
        require(parent.suffix.casefold() != ".app" and parent.name.casefold() not in
                ("applications", ".bounded-output", ".bounded-cache", ".tic-tools-builds"),
                "installed/managed output location refused")
        require(not os.path.lexists(parent / ".git"), "output inside Git worktree refused")
    require(destination.parent.is_dir(), "output parent must already exist")
    destination.mkdir()  # Exclusive creation; all later writes confined here.


def stage(app, output, identity, team):
    policy(identity, team)
    safe_source(app)
    before = inventory(app)
    verify_app(app, identity, team)
    privacy(app)
    # Shared repository floor plus six app-sized copies/archives, at least 1 GiB.
    size = sum(p.stat().st_size for p in app.rglob("*") if p.is_file())
    require(output.parent.is_dir(), "output parent must already exist")
    guard(output.parent, reserve_gib=max(1, (size * 6 + 2**30 - 1) // 2**30))
    new_output(output, app)
    copied = output / "Snippet Bar.app"
    run("ditto", app, copied)
    verify_app(copied, identity, team)
    privacy(copied)
    require(inventory(app) == before == inventory(copied), "input moved or staging copy differs")
    return copied


def make_dmg(app, output, identity, team, require_ticket=False):
    # app and output are exclusively owned staging, never an input/candidate path.
    volume = output / "volume"
    volume.mkdir()
    run("ditto", app, volume / "Snippet Bar.app")
    privacy(volume / "Snippet Bar.app")
    verify_app(volume / "Snippet Bar.app", identity, team)
    (volume / "Applications").symlink_to("/Applications")
    for name in ("INSTALL.txt", "README.md", "LICENSE", "RELEASE.md"):
        run("ditto", ROOT / name, volume / name)
    dmg = output / "SnippetBar.dmg"
    require(not os.path.lexists(dmg), "existing DMG refused")
    run("hdiutil", "create", "-format", "UDZO", "-volname", "Snippet Bar", "-srcfolder", volume, dmg)
    run("codesign", "--sign", identity, "--timestamp", dmg)
    verify_target(dmg, identity, team)
    run("hdiutil", "verify", dmg)
    verify_image(dmg, app, output, identity, team, require_ticket)
    return dmg


def verify_image(dmg, app, output, identity, team, require_ticket=False):
    mount = output / "mount"
    mount.mkdir()
    run("hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mount, dmg)
    try:
        copied = output / "image-app.app"
        run("ditto", mount / "Snippet Bar.app", copied)
        privacy(copied)
        verify_app(copied, identity, team)
        require(inventory(app) == inventory(copied), "app extracted from DMG differs")
        if require_ticket:
            run("xcrun", "stapler", "validate", copied)
            run("spctl", "--assess", "--type", "execute", copied)
    finally:
        run("hdiutil", "detach", mount)


def submit(artifact, profile, receipt):
    text = run("xcrun", "notarytool", "submit", artifact, "--keychain-profile", profile,
               "--wait", "--output-format", "json")
    try:
        result = json.loads(text)
    except ValueError:
        raise Refused("notarytool returned invalid JSON") from None
    require(isinstance(result, dict) and isinstance(result.get("id"), str)
            and bool(re.fullmatch(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", result["id"])),
            "notarization response missing valid submission ID")
    status = result.get("status")
    require(status in ("Accepted", "Invalid", "Rejected", "In Progress"), "unknown notarization status")
    # Retain only safe request metadata, never raw Apple/authentication output.
    with receipt.open("x") as stream:
        json.dump({"id": result["id"], "status": status}, stream)
        stream.write("\n")
    require(status == "Accepted",
            "notarization not Accepted; no stapling or publication")


def staple(artifact):
    run("xcrun", "stapler", "staple", artifact)
    run("xcrun", "stapler", "validate", artifact)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("preflight", "sign-app", "verify-app", "verify-dmg", "package", "notarize"))
    parser.add_argument("--identity", default=os.environ.get("SNIPPETBAR_SIGN_IDENTITY", ""))
    parser.add_argument("--team", default=os.environ.get("SNIPPETBAR_SIGN_TEAM", ""))
    parser.add_argument("--app", type=Path)
    parser.add_argument("--dmg", type=Path)
    parser.add_argument("--output-dir", type=Path)
    parser.add_argument("--keychain-profile")
    parser.add_argument("--submit", action="store_true", help="explicitly authorize Apple uploads")
    args = parser.parse_args()
    policy(args.identity, args.team)
    require(not args.submit or args.action == "notarize", "--submit is only for notarize")
    require(not args.keychain_profile or args.action == "notarize", "profile is only for notarize")
    if args.action == "preflight":
        preflight(args.identity, args.team)
    elif args.action == "verify-dmg":
        require(args.dmg is not None, "--dmg required")
        verify_target(args.dmg, args.identity, args.team)
    else:
        require(args.app is not None, "--app required")
        if args.action == "sign-app":
            sign_app(args.app, args.identity, args.team)
        elif args.action == "verify-app":
            verify_app(args.app, args.identity, args.team)
        else:
            require(args.output_dir is not None, "--output-dir required")
            if args.submit:
                require(bool(args.keychain_profile) and bool(re.fullmatch(r"[A-Za-z0-9_.-]+", args.keychain_profile)),
                        "local Keychain profile reference required for submission")
            # Packaging signs a new DMG, so fail before staging if identity is absent.
            preflight(args.identity, args.team)
            app = stage(args.app, args.output_dir, args.identity, args.team)
            if args.action == "notarize":
                archive = args.output_dir / "SnippetBar-notary.zip"
                run("ditto", "-c", "-k", "--keepParent", app, archive)
                if not args.submit:
                    print("STAGED ONLY: no upload, stapling or Gatekeeper acceptance claimed")
                    return
                submit(archive, args.keychain_profile, args.output_dir / "notary-app.json")
                staple(app)
                verify_app(app, args.identity, args.team)
                run("spctl", "--assess", "--type", "execute", app)
            dmg = make_dmg(app, args.output_dir, args.identity, args.team, require_ticket=args.action == "notarize")
            if args.action == "notarize":
                submit(dmg, args.keychain_profile, args.output_dir / "notary-dmg.json")
                staple(dmg)
                verify_target(dmg, args.identity, args.team)
                run("spctl", "--assess", "--type", "open", "--context", "context:primary-signature", dmg)
            print("Verified staged DMG: " + str(dmg))


if __name__ == "__main__":
    try:
        main()
    except (Refused, StorageRefused, OSError, ValueError, subprocess.SubprocessError) as error:
        print("REFUSED: " + (str(error) if isinstance(error, Refused) else "cannot execute distribution stage"), file=sys.stderr)
        sys.exit(1)
