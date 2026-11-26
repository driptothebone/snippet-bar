"""Offline distribution policy tests: every native/Apple tool is a local stub."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
# The fixture's helper and DMG name follow the real bundle version, which
# package-dmg.sh / verify-release.sh read from Config/Info.plist.
VERSION = plistlib.loads((ROOT / 'Config/Info.plist').read_bytes())['CFBundleShortVersionString']
TEAM = "TESTTEAM01"
IDENTITY = f"Developer ID Application: Fixture Publisher ({TEAM})"

# One tiny dispatcher replaces only native tools. Production Python/shell runs.
STUB = r'''
import json, os, pathlib, shutil, sys
p = pathlib.Path
name = p(sys.argv[0]).name
a = sys.argv[1:]
r = p(os.environ['FIXTURE_ROOT'])
case = os.environ.get('FIXTURE_CASE', '')
with (r/'events').open('a') as stream:
    stream.write(json.dumps([name, *a]) + '\n')
if name == 'security':
    if case != 'missing-identity': print('1) 0000000000 "' + os.environ['SNIPPETBAR_SIGN_IDENTITY'] + '"')
elif name == 'codesign':
    if '--sign' in a:
        if case == 'sign-fail': sys.exit(7)
    elif '--verify' in a:
        if case == 'verify-fail': sys.exit(7)
    else:
        arch = a[a.index('--architecture')+1] if '--architecture' in a else ''
        bad = (case != 'bad-x86' or arch == 'x86_64')
        identity = os.environ['SNIPPETBAR_SIGN_IDENTITY']
        if case == 'wrong-signer': identity = identity.replace('Fixture', 'Other')
        print('Authority=' + identity)
        print('Authority=Developer ID Certification Authority')
        print('TeamIdentifier=' + ('OTHERTEAM0' if case == 'wrong-team' else os.environ['SNIPPETBAR_SIGN_TEAM']))
        if case != 'no-timestamp': print('Timestamp=Oct 23, 2026 at 12:00:00')
        print('CodeDirectory v=20500 size=1 flags=0x' + ('0' if case == 'no-runtime' or case == 'bad-x86' and bad else '10000') + '(runtime)')
        if case == 'adhoc': print('Signature=adhoc')
elif name == 'lipo':
    if '-create' in a: shutil.copy2(r/'products/SnippetBar', a[a.index('-output')+1])
    else:
        if p(a[-1]).is_dir(): sys.exit(9)
        print('arm64' if case == 'thin' else 'arm64 x86_64')
elif name == 'ditto':
    if '-c' in a: p(a[-1]).write_text('synthetic zip')
    elif p(a[0]).is_dir(): shutil.copytree(a[0], a[1], symlinks=True)
    else: shutil.copy2(a[0], a[1])
elif name == 'hdiutil':
    if a[0] == 'create':
        p(a[-1]).write_text(json.dumps({'volume': a[a.index('-srcfolder')+1]}) + '\n')
    elif a[0] == 'attach':
        mount = p(a[a.index('-mountpoint')+1])
        volume = p(json.loads(p(a[-1]).read_text().splitlines()[0])['volume'])
        for item in volume.iterdir():
            dest = mount/item.name
            if item.is_symlink(): dest.symlink_to(os.readlink(item))
            elif item.is_dir(): shutil.copytree(item, dest)
            else: shutil.copy2(item, dest)
        if case == 'image-tamper':
            (mount/'Snippet Bar.app/Contents/Resources/leak').write_text('fixture-private-marker')
elif name == 'xcrun':
    if a[:2] == ['notarytool', 'submit']:
        if case == 'notary-exit': sys.exit(7)
        if case == 'malformed': print('not JSON')
        else:
            rejected = case == 'reject-app' and a[2].endswith('.zip') or case == 'reject-dmg' and a[2].endswith('.dmg')
            status = 'Invalid' if rejected else 'Accepted'
            if case == 'unknown-status': status = 'Unknown'
            if case == 'in-progress': status = 'In Progress'
            identifier = '' if case == 'missing-id' else '00000000-0000-4000-8000-000000000001'
            print(json.dumps({'status': status, 'id': identifier}))
    elif a[:2] == ['stapler', 'staple']:
        if case == 'staple-fail' or case == 'dmg-staple-fail' and a[2].endswith('.dmg'): sys.exit(7)
        if p(a[2]).is_dir(): (p(a[2])/'ticket').write_text('synthetic ticket')
    elif a[:2] == ['stapler', 'validate']:
        if case == 'validate-fail': sys.exit(7)
        if p(a[2]).is_dir() and not (p(a[2])/'ticket').exists(): sys.exit(6)
    elif '--show-bin-path' in a: print(r/'products')
elif name == 'spctl':
    if case == 'gatekeeper-fail': sys.exit(7)
'''


class DeveloperIDTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="snippetbar-developer-id-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.repo = self.root / "repo"
        self.scripts = self.repo / "scripts"
        self.scripts.mkdir(parents=True)
        for name in ("developer_id.py", "bounded_build.py", "build-app.sh", "package-dmg.sh",
                     "verify-release.sh", "scan_release_privacy.py"):
            shutil.copy2(ROOT / "scripts" / name, self.scripts / name)
        # Override only disk preflight for tiny fixtures, not inventory/manager policy.
        with (self.scripts / "bounded_build.py").open("a") as stream:
            stream.write('\ndef guard(path, reserve_gib=0):\n'
                         '    import os\n'
                         '    if os.environ.get("FIXTURE_CASE") == "low-space": raise Refused("low space")\n'
                         '    return 100\n')
        (self.repo / ".git").mkdir()
        (self.repo / "Config").mkdir()
        shutil.copy2(ROOT / "Config/Info.plist", self.repo / "Config/Info.plist")
        for relative in ("icon.icns", "README.md", "RELEASE.md", "INSTALL.txt", "LICENSE",
                         "Sources/TicToolsTheme/Resources/PressStart2P-Regular.ttf",
                         "Sources/TicToolsTheme/Resources/PressStart2P-OFL.txt",
                         "Sources/SnippetBar/Resources/snippets.json"):
            target = self.repo / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text("public fixture\n")
        self.app = self.root / "input.app"
        for folder in ("MacOS", "Helpers", "Resources"):
            (self.app / "Contents" / folder).mkdir(parents=True)
        shutil.copy2(self.repo / "Config/Info.plist", self.app / "Contents/Info.plist")
        for path in (self.app / "Contents/MacOS/SnippetBar", self.app / "Contents/Helpers/snippet-bar"):
            path.write_text(f'#!/bin/sh\nprintf "snippet-bar {VERSION}\\n"\n')
            path.chmod(0o755)
        for source, target in (("icon.icns", "icon.icns"),
                               ("Sources/TicToolsTheme/Resources/PressStart2P-Regular.ttf", "PressStart2P-Regular.ttf")):
            shutil.copy2(self.repo / source, self.app / "Contents/Resources" / target)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        for name in ("security", "codesign", "lipo", "ditto", "hdiutil", "xcrun", "spctl", "strip", "plutil", "swift"):
            path = self.bin / name
            path.write_text(f"#!{sys.executable}\n" + STUB)
            path.chmod(0o755)
        # Shell entrypoint's Python executes real code, except its disk-only guard.
        wrapper = self.bin / "python3"
        wrapper.write_text('#!/bin/bash\n'
                           'if [[ "$1" == *bounded_build.py && "$2" == guard ]]; then exit 0; fi\n'
                           'exec "$REAL_PYTHON" "$@"\n')
        wrapper.chmod(0o755)
        policy = self.root / "policy"
        policy.write_text("fixture-private-marker\n")
        self.env = dict(os.environ, PATH=str(self.bin) + ":" + os.environ["PATH"],
                        REAL_PYTHON=sys.executable, FIXTURE_ROOT=str(self.root),
                        SNIPPETBAR_SIGN_IDENTITY=IDENTITY, SNIPPETBAR_SIGN_TEAM=TEAM,
                        TIC_PRIVACY_DENYLIST=str(policy), TMPDIR=str(self.root),
                        PYTHONDONTWRITEBYTECODE="1", SNIPPETBAR_APP_PATH=str(self.app),
                        SNIPPETBAR_BUILD_DIR=str(self.root / "cache"),
                        SNIPPETBAR_OUTPUT_DIR=str(self.root / "build-output"))
        self.output = self.root / "distribution"
        self.before = self.digest(self.app)

    def digest(self, directory):
        return [(p.relative_to(directory).as_posix(), p.stat().st_mode,
                 hashlib.sha256(p.read_bytes()).hexdigest() if p.is_file() else None)
                for p in sorted(directory.rglob("*"))]

    def invoke(self, action, *args):
        return subprocess.run([sys.executable, str(self.scripts / "developer_id.py"), action, *args],
                              env=self.env, cwd=self.repo, capture_output=True, text=True)

    def staged(self, action="package", *args):
        return self.invoke(action, "--app", str(self.app), "--output-dir", str(self.output), *args)

    def shell(self, script, *args):
        return subprocess.run(["bash", str(self.scripts / script), *args], cwd=self.repo,
                              env=self.env, capture_output=True, text=True)

    def events(self):
        path = self.root / "events"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def assert_ok(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.digest(self.app), self.before, "input app mutated")

    def assert_failed(self, result):
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.digest(self.app), self.before, "input app mutated")
        self.assertNotIn("Verified staged DMG:", result.stdout)

    def test_missing_wrong_or_adhoc_identity_refused_before_tools(self):
        for identity, team in (("", TEAM), ("-", TEAM), (IDENTITY, ""), (IDENTITY, "OTHERTEAM0")):
            with self.subTest(identity=identity, team=team):
                self.env.update(SNIPPETBAR_SIGN_IDENTITY=identity, SNIPPETBAR_SIGN_TEAM=team)
                self.assert_failed(self.invoke("preflight"))
                self.assertEqual(self.events(), [])

    def test_missing_valid_identity_stops_before_build(self):
        self.env["FIXTURE_CASE"] = "missing-identity"
        self.assert_failed(self.shell("build-app.sh", "--developer-id"))
        self.assertEqual([e[0] for e in self.events()], ["security"])
        self.assertFalse((self.root / "build-output").exists())

    def test_explicit_build_mode_completes_with_only_production_signatures(self):
        products = self.root / "products"
        products.mkdir()
        shutil.copy2(self.app / "Contents/MacOS/SnippetBar", products / "SnippetBar")
        for name in ("SnippetBar_SnippetBar.bundle", "SnippetBar_TicToolsTheme.bundle"):
            (products / name).mkdir()
        self.assert_ok(self.shell("build-app.sh", "--developer-id"))
        self.assertTrue((self.root / "build-output/SnippetBar.app").is_dir())
        signs = [e for e in self.events() if e[0] == "codesign" and "--sign" in e]
        self.assertEqual(len(signs), 2)
        self.assertTrue(signs[0][-1].endswith("Contents/Helpers/snippet-bar"))
        self.assertTrue(signs[1][-1].endswith("SnippetBar.app"))
        for event in signs:
            self.assertNotIn("--deep", event)
            self.assertIn("--timestamp", event)
            self.assertIn("runtime", event)

    def test_build_refuses_existing_candidate_before_native_build_or_sign(self):
        candidate = self.root / "build-output/SnippetBar.app"
        candidate.parent.mkdir()
        shutil.copytree(self.app, candidate)
        before = self.digest(candidate)
        self.assert_failed(self.shell("build-app.sh", "--developer-id"))
        self.assertEqual(self.digest(candidate), before)
        self.assertEqual([e[0] for e in self.events()], ["security"])

    def test_sign_helper_before_app_with_runtime_timestamp_no_deep_resign(self):
        # A new fixture bundle, never the protected input, models build-app output.
        fresh = self.root / "fresh.app"
        shutil.copytree(self.app, fresh)
        self.assert_ok(self.invoke("sign-app", "--app", str(fresh)))
        signs = [e for e in self.events() if e[0] == "codesign" and "--sign" in e]
        self.assertEqual([e[-1] for e in signs], [str(fresh / "Contents/Helpers/snippet-bar"), str(fresh)])
        for event in signs:
            self.assertIn("--timestamp", event)
            self.assertIn("runtime", event)
            self.assertNotIn("--deep", event)
        checks = [e for e in self.events() if "-R" in e]
        self.assertTrue(checks)
        self.assertIn("anchor apple generic", checks[0][checks[0].index("-R") + 1])
        self.assertTrue(checks[0][checks[0].index("-R") + 1].startswith('='))

    def test_standalone_signer_refuses_installed_and_registered_targets(self):
        for index, folder in enumerate(('Applications', 'applications', '.tic-tools-builds')):
            with self.subTest(folder=folder):
                target = self.root / f'case-{index}' / folder / 'fresh.app'
                target.parent.mkdir(parents=True)
                shutil.copytree(self.app, target)
                before = self.digest(target)
                self.assert_failed(self.invoke('sign-app', '--app', str(target)))
                self.assertEqual(self.digest(target), before)
        self.assertEqual(self.events(), [])

    def test_standalone_signer_refuses_already_sealed_candidate(self):
        target = self.root / 'sealed.app'
        shutil.copytree(self.app, target)
        seal = target / 'Contents/_CodeSignature'
        seal.mkdir()
        (seal / 'CodeResources').write_text('fixture protected seal')
        before = self.digest(target)
        self.assert_failed(self.invoke('sign-app', '--app', str(target)))
        self.assertEqual(self.digest(target), before)
        self.assertEqual(self.events(), [])

    def test_sign_failure_never_falls_back(self):
        fresh = self.root / "fresh.app"
        shutil.copytree(self.app, fresh)
        self.env["FIXTURE_CASE"] = "sign-fail"
        self.assert_failed(self.invoke("sign-app", "--app", str(fresh)))
        signs = [e for e in self.events() if "--sign" in e]
        self.assertEqual(len(signs), 1)
        self.assertNotIn("-", signs[0])

    def test_actual_signature_policy_rejects_each_failure_and_second_slice(self):
        for case in ("wrong-signer", "wrong-team", "no-timestamp", "no-runtime", "bad-x86", "adhoc", "thin", "verify-fail"):
            with self.subTest(case=case):
                self.env["FIXTURE_CASE"] = case
                self.assert_failed(self.invoke("verify-app", "--app", str(self.app)))

    def test_existing_and_protected_output_and_links_refused(self):
        existing = self.root / "existing"
        existing.mkdir()
        (existing / "keep").write_text("protected")
        alias = self.root / "alias"
        alias.symlink_to(existing, target_is_directory=True)
        for output in (existing, alias, self.repo / "output", self.app / "output",
                       self.root / "Applications/output", self.root / ".bounded-output/output",
                       self.root / ".tic-tools-builds/output", alias / "output",
                       self.root / "applications/output", self.root / ".TIC-TOOLS-BUILDS/output",
                       self.root / "Unrelated.APP/output"):
            with self.subTest(output=output):
                self.output = output
                self.assert_failed(self.staged())
        self.assertEqual((existing / "keep").read_text(), "protected")
        self.assertFalse(any(e[0] in ("ditto", "hdiutil") for e in self.events()))

    def test_low_space_stops_before_copy(self):
        self.env["FIXTURE_CASE"] = "low-space"
        self.assert_failed(self.staged())
        self.assertFalse(self.output.exists())
        self.assertFalse(any(e[0] == "ditto" for e in self.events()))

    def test_package_is_signed_verified_and_never_submitted_or_resigns_app(self):
        self.assert_ok(self.staged())
        self.assertTrue((self.output / "SnippetBar.dmg").is_file())
        signs = [e for e in self.events() if e[0] == "codesign" and "--sign" in e]
        self.assertEqual(len(signs), 1)
        self.assertTrue(signs[0][-1].endswith(".dmg"))
        self.assertIn("--timestamp", signs[0])
        self.assertFalse(any(e[0] == "xcrun" for e in self.events()))
        self.assertTrue(any(e[:2] == ["hdiutil", "detach"] for e in self.events()))

    def test_shell_package_routes_to_new_distribution_directory(self):
        self.env["SNIPPETBAR_DISTRIBUTION_DIR"] = str(self.output)
        self.assert_ok(self.shell("package-dmg.sh", "--developer-id"))
        self.env["SNIPPETBAR_APP_PATH"] = str(self.output / "Snippet Bar.app")
        self.env["SNIPPETBAR_DMG_PATH"] = str(self.output / "SnippetBar.dmg")
        self.assert_ok(self.shell("verify-release.sh", "--developer-id"))

    def test_missing_empty_and_matching_policy_never_package(self):
        for content in (None, "# empty\n", "public fixture\n"):
            with self.subTest(content=content):
                path = self.root / "policy"
                if content is None: path.unlink(missing_ok=True)
                else: path.write_text(content)
                self.assert_failed(self.staged())
                self.assertFalse(self.output.exists())
        self.assertFalse(any(e[0] == "hdiutil" for e in self.events()))

    def test_actual_dmg_app_privacy_is_checked_and_detached_on_failure(self):
        self.env["FIXTURE_CASE"] = "image-tamper"
        self.assert_failed(self.staged())
        self.assertTrue(any(e[:2] == ["hdiutil", "detach"] for e in self.events()))

    def test_notarize_defaults_to_no_upload_even_with_profile(self):
        for profile in ((), ("--keychain-profile", "fixture-profile")):
            with self.subTest(profile=profile):
                self.output = self.root / ("with-profile" if profile else "no-profile")
                self.assert_ok(self.staged("notarize", *profile))
                self.assertTrue((self.output / "SnippetBar-notary.zip").exists())
        self.assertFalse(any(e[0] in ("xcrun", "spctl", "hdiutil") for e in self.events()))

    def test_submit_requires_profile_before_staging(self):
        self.assert_failed(self.staged("notarize", "--submit"))
        self.assertFalse(self.output.exists())
        self.assertEqual(self.events(), [])

    def test_notarization_success_staples_app_before_dmg_and_validates_both(self):
        self.assert_ok(self.staged("notarize", "--submit", "--keychain-profile", "fixture-profile"))
        events = self.events()
        submissions = [e for e in events if e[:3] == ["xcrun", "notarytool", "submit"]]
        self.assertEqual(len(submissions), 2)
        self.assertTrue(submissions[0][3].endswith(".zip"))
        self.assertTrue(submissions[1][3].endswith(".dmg"))
        for event in submissions:
            self.assertIn("--wait", event)
            self.assertIn("--keychain-profile", event)
        staples = [e for e in events if e[:3] == ["xcrun", "stapler", "staple"]]
        self.assertEqual(len(staples), 2)
        self.assertLess(events.index(staples[0]), next(i for i, e in enumerate(events) if e[:2] == ["hdiutil", "create"]))
        # Validate/assess the actual extracted app as well as staged app and DMG.
        self.assertEqual(len([e for e in events if e[:3] == ["xcrun", "stapler", "validate"]]), 3)
        self.assertEqual(len([e for e in events if e[0] == "spctl"]), 3)

    def test_app_notary_rejection_and_bad_response_never_staple_or_package(self):
        for case in ("reject-app", "malformed", "notary-exit", "unknown-status", "in-progress", "missing-id"):
            with self.subTest(case=case):
                self.env["FIXTURE_CASE"] = case
                self.output = self.root / case
                (self.root / "events").unlink(missing_ok=True)
                self.assert_failed(self.staged("notarize", "--submit", "--keychain-profile", "fixture-profile"))
                self.assertFalse(any(e[:2] == ["xcrun", "stapler"] or e[0] == "hdiutil" for e in self.events()))

    def test_stapler_and_gatekeeper_failures_stop_pipeline(self):
        for case in ("staple-fail", "validate-fail", "gatekeeper-fail"):
            with self.subTest(case=case):
                self.env["FIXTURE_CASE"] = case
                self.output = self.root / case
                (self.root / "events").unlink(missing_ok=True)
                self.assert_failed(self.staged("notarize", "--submit", "--keychain-profile", "fixture-profile"))
                self.assertFalse(any(e[0] == "hdiutil" for e in self.events()))

    def test_dmg_notary_rejection_and_stapler_failure_are_not_success(self):
        for case in ("reject-dmg", "dmg-staple-fail"):
            with self.subTest(case=case):
                self.env["FIXTURE_CASE"] = case
                self.output = self.root / case
                (self.root / "events").unlink(missing_ok=True)
                self.assert_failed(self.staged("notarize", "--submit", "--keychain-profile", "fixture-profile"))
                if case == "reject-dmg":
                    self.assertFalse(any(e[:3] == ["xcrun", "stapler", "staple"] and e[-1].endswith(".dmg") for e in self.events()))

    def test_config_keeps_same_registry_and_protects_mode_identity(self):
        source = json.loads((ROOT / "scripts/bounded-build.json").read_text())
        release = json.loads((ROOT / "scripts/bounded-build-developer-id.json").read_text())
        self.assertEqual(source["name"], release["name"])
        self.assertNotEqual(source["output"], release["output"])
        self.assertEqual(release["output"], ".bounded-output/developer-id/SnippetBar.app")
        self.assertEqual(source["command"][-1], "--source-build")
        self.assertEqual(release["command"][-1], "--developer-id")
        self.assertEqual(release["inputs"], ["{env:TIC_PRIVACY_DENYLIST}"])
        self.assertIn("SNIPPETBAR_SIGN_IDENTITY", release["environment"])
        self.assertIn("SNIPPETBAR_SIGN_TEAM", release["environment"])
        self.assertIn("NOTARY_PROFILE_NAME", release["environment"])

    def test_real_manager_fingerprints_signer_team_profile_mode_and_blocks_candidate(self):
        # Real manager/source-identity code; sandbox Git and stub toolchain only.
        subprocess.run(["git", "init", "-q", str(self.repo)], check=True)
        subprocess.run(["git", "-C", str(self.repo), "add", "."], check=True)
        subprocess.run(["git", "-C", str(self.repo), "-c", "user.name=Fixture",
                        "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false",
                        "commit", "-qm", "fixture"], check=True)
        spec = importlib.util.spec_from_file_location("distribution_manager_fixture", ROOT / "scripts/bounded_build.py")
        assert spec is not None and spec.loader is not None
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        config = json.loads((ROOT / "scripts/bounded-build-developer-id.json").read_text())
        manager = module.Manager(self.repo, config, self.root / "store")
        production_environment = manager.environment
        # Only stub dispatch needs these non-production fixture coordinates.
        def fixture_environment():
            return dict(production_environment(), REAL_PYTHON=sys.executable, FIXTURE_ROOT=str(self.root))
        with mock.patch.dict(os.environ, self.env), mock.patch.object(manager, "environment", fixture_environment):
            baseline = manager.source_identity([])
            for changes in ({"SNIPPETBAR_SIGN_IDENTITY": IDENTITY.replace("Fixture", "Other")},
                            {"SNIPPETBAR_SIGN_TEAM": "TESTTEAM02", "SNIPPETBAR_SIGN_IDENTITY": IDENTITY.replace(TEAM, "TESTTEAM02")},
                            {"NOTARY_PROFILE_NAME": "different-profile"}):
                with self.subTest(changes=changes), mock.patch.dict(os.environ, changes):
                    self.assertNotEqual(manager.source_identity([]), baseline)
                    manager.state = {"candidate": {"fingerprint": baseline}}
                    with self.assertRaisesRegex(module.Refused, "candidate is protected"):
                        manager.build()
            manager.config = dict(config, command=["bash", "scripts/build-app.sh", "--source-build"])
            self.assertNotEqual(manager.source_identity([]), baseline)
            source = json.loads((ROOT / "scripts/bounded-build.json").read_text())
            self.assertEqual(module.default_registry(manager.common, source["name"]),
                             module.default_registry(manager.common, config["name"]))


if __name__ == "__main__":
    unittest.main()
