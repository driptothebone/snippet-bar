"""Prove direct entrypoints stop before invoking builders when preflight refuses."""
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
# The fixture's helper and DMG name follow the real bundle version, which
# package-dmg.sh / verify-release.sh read from Config/Info.plist.
VERSION = plistlib.loads((ROOT / 'Config/Info.plist').read_bytes())['CFBundleShortVersionString']
ENTRYPOINTS = ['scripts/build-app.sh', 'scripts/package-dmg.sh', 'scripts/verify_fresh_snapshot.sh']


class EntrypointGuardTests(unittest.TestCase):
    def test_failed_architecture_build_cannot_package_stale_cache(self):
        for architecture in ('arm64', 'x86_64'):
            with self.subTest(architecture=architecture), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                scripts = root / 'scripts'
                scripts.mkdir()
                shutil.copy2(ROOT / 'scripts/build-app.sh', scripts / 'build-app.sh')
                fakebin = root / 'bin'
                fakebin.mkdir()
                stubs = {
                    'python3': '#!/bin/sh\nexit 0\n',  # Isolated guard fixture; no real build.
                    'xcrun': '#!/bin/sh\ncase "$*" in\n*--show-bin-path*) printf "%s\\n" "$FIXTURE_ROOT/stale";;\n*"$FAIL_ARCH-apple"*) exit 7;;\n*) exit 0;;\nesac\n',
                    'lipo': '#!/bin/sh\ntouch "$FIXTURE_ROOT/packaging-started"\nexit 99\n',
                }
                for name, content in stubs.items():
                    tool = fakebin / name
                    tool.write_text(content)
                    tool.chmod(0o755)
                env = dict(os.environ, PATH=str(fakebin) + ':' + os.environ['PATH'],
                           FIXTURE_ROOT=str(root), FAIL_ARCH=architecture,
                           SNIPPETBAR_BUILD_DIR=str(root / 'cache'),
                           SNIPPETBAR_OUTPUT_DIR=str(root / 'output'))
                result = subprocess.run(['bash', str(scripts / 'build-app.sh')],
                                        cwd=root, env=env, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse((root / 'packaging-started').exists(), result.stdout + result.stderr)
                self.assertFalse((root / 'output/SnippetBar.app').exists())

    def test_direct_entrypoints_refuse_before_build(self):
        for relative in ENTRYPOINTS:
            with self.subTest(entrypoint=relative), tempfile.TemporaryDirectory() as directory:
                root=Path(directory)
                target=root/relative
                target.parent.mkdir(parents=True,exist_ok=True)
                shutil.copy2(ROOT/relative,target)
                (root/'scripts').mkdir(exist_ok=True)
                fakebin=root/'bin'
                fakebin.mkdir()
                stub=fakebin/'python3'
                stub.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$GUARD_MARKER"\nexit 2\n')
                stub.chmod(0o755)
                marker=root/'guard-called'
                env=dict(os.environ,PATH=str(fakebin)+':'+os.environ['PATH'],GUARD_MARKER=str(marker))
                result=subprocess.run(['bash',str(target)],cwd=root,env=env,capture_output=True,text=True)
                self.assertEqual(result.returncode,2,result.stdout+result.stderr)
                self.assertIn('guard',marker.read_text())
                self.assertFalse((root/'.bounded-output').exists())
                self.assertFalse((root/'VoiceHub/dist').exists())


class SourceBuildSeparationTests(unittest.TestCase):
    """Exercise real shell entrypoints/scanner; stub only native tools and guard."""

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='snippetbar-build-policy-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.scripts = self.root / 'scripts'
        self.scripts.mkdir()
        for name in ('build-app.sh', 'package-dmg.sh', 'verify-release.sh', 'scan_release_privacy.py'):
            shutil.copy2(ROOT / 'scripts' / name, self.scripts / name)
        (self.root / 'Config').mkdir()
        shutil.copy2(ROOT / 'Config/Info.plist', self.root / 'Config/Info.plist')
        for relative in ('icon.icns', 'Sources/SnippetBar/Resources/snippets.json',
                         'Sources/TicToolsTheme/Resources/PressStart2P-Regular.ttf',
                         'Sources/TicToolsTheme/Resources/PressStart2P-OFL.txt',
                         'README.md', 'RELEASE.md', 'INSTALL.txt', 'LICENSE'):
            path = self.root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('synthetic public fixture\n')
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        # Native commands only record control flow or assemble tiny fixture files.
        stubs = {
            'python3': '#!/bin/bash\nif [[ "$1" == *bounded_build.py ]]; then exit 0; fi\nprintf "scan\\n" >> "$FIXTURE_ROOT/events"\nexec "$REAL_PYTHON" "$@"\n',
            'xcrun': '#!/bin/bash\nprintf "build\\n" >> "$FIXTURE_ROOT/events"\nif [[ "$*" == *--show-bin-path* ]]; then printf "%s\\n" "$FIXTURE_ROOT/products"; fi\n',
            'lipo': '#!/bin/bash\nif [[ "$1" == -create ]]; then\n while [[ "$1" != -output ]]; do shift; done\n cp "$FIXTURE_ROOT/products/SnippetBar" "$2"\nelse printf "arm64 x86_64\\n"; fi\n',
            'strip': '#!/bin/sh\nprintf "strip\\n" >> "$FIXTURE_ROOT/events"\n',
            'codesign': '#!/bin/sh\nprintf "sign\\n" >> "$FIXTURE_ROOT/events"\nprintf "Signature=adhoc\\n" >&2\n',
            'plutil': '#!/bin/sh\nexit 0\n',
            'hdiutil': '#!/bin/bash\nprintf "hdiutil %s\\n" "$1" >> "$FIXTURE_ROOT/events"\ncase "$1" in\ncreate) for last in "$@"; do :; done; touch "$last";;\nattach) while [[ "$1" != -mountpoint ]]; do shift; done; mount="$2"; cp -R "$FIXTURE_ROOT/output/SnippetBar.app" "$mount/Snippet Bar.app"; ln -s /Applications "$mount/Applications"; for name in INSTALL.txt README.md LICENSE RELEASE.md; do cp "$FIXTURE_ROOT/$name" "$mount/"; done; if [[ "${LEAK_PACKAGED_COPY:-0}" == 1 ]]; then printf "fixture-private-marker\\n" > "$mount/Snippet Bar.app/Contents/Resources/leak.txt"; fi;;\ndetach) rm -rf "$2"/*;;\nesac\n',
            'ditto': '#!/bin/sh\ncp -R "$1" "$2"\n',
        }
        for name, content in stubs.items():
            path = self.bin / name
            path.write_text(content)
            path.chmod(0o755)
        products = self.root / 'products'
        products.mkdir()
        (products / 'SnippetBar').write_text('synthetic executable\n')
        for name in ('SnippetBar_SnippetBar.bundle', 'SnippetBar_TicToolsTheme.bundle'):
            (products / name).mkdir()
            (products / name / 'resource.txt').write_text('public fixture\n')
        import sys
        self.env = dict(os.environ, PATH=str(self.bin) + ':' + os.environ['PATH'],
                        FIXTURE_ROOT=str(self.root), REAL_PYTHON=sys.executable,
                        TIC_PRIVACY_DENYLIST=str(self.root / 'absent-policy.txt'),
                        SNIPPETBAR_BUILD_DIR=str(self.root / 'cache'),
                        SNIPPETBAR_OUTPUT_DIR=str(self.root / 'output'),
                        TMPDIR=str(self.root))

    def run_script(self, name, *arguments):
        return subprocess.run(['bash', str(self.scripts / name), *arguments],
                              cwd=self.root, env=self.env, capture_output=True, text=True)

    def events(self):
        path = self.root / 'events'
        return path.read_text().splitlines() if path.exists() else []

    def seed_app(self):
        app = self.root / 'output/SnippetBar.app'
        for folder in ('MacOS', 'Helpers', 'Resources'):
            (app / 'Contents' / folder).mkdir(parents=True, exist_ok=True)
        shutil.copy2(self.root / 'Config/Info.plist', app / 'Contents/Info.plist')
        shutil.copy2(self.root / 'icon.icns', app / 'Contents/Resources/icon.icns')
        shutil.copy2(self.root / 'Sources/TicToolsTheme/Resources/PressStart2P-Regular.ttf',
                     app / 'Contents/Resources/PressStart2P-Regular.ttf')
        (app / 'Contents/MacOS/SnippetBar').write_text('synthetic public executable\n')
        helper = app / 'Contents/Helpers/snippet-bar'
        helper.write_text(f'#!/bin/sh\nprintf "snippet-bar {VERSION}\\n"\n')
        helper.chmod(0o755)
        self.env['SNIPPETBAR_APP_PATH'] = str(app)
        return app

    def policy(self, content):
        path = self.root / 'policy.txt'
        path.write_text(content)
        self.env['TIC_PRIVACY_DENYLIST'] = str(path)

    def test_managed_command_completes_without_private_policy(self):
        import json
        command = json.loads((ROOT / 'scripts/bounded-build.json').read_text())['command']
        result = subprocess.run(command, cwd=self.root, env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn('scan', self.events())

    def test_release_build_requires_nonempty_policy_in_both_modes(self):
        for arguments in ((), ('--release-build',)):
            for content in (None, '# comments only\n\n'):
                with self.subTest(arguments=arguments, policy=content):
                    if content is not None:
                        self.policy(content)
                    result = self.run_script('build-app.sh', *arguments)
                    self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                    self.assertIn('external privacy denylist unavailable or empty', result.stderr)
                    self.assertIn('scan', self.events())
                    shutil.rmtree(self.root / 'output')
                    self.env['TIC_PRIVACY_DENYLIST'] = str(self.root / 'absent-policy.txt')

    def test_unknown_or_conflicting_build_arguments_stop_before_build(self):
        for arguments in (('--bogus',), ('--source-build', '--bogus'),
                          ('--source-build', '--release-build'), ('--source-build', '--source-build')):
            with self.subTest(arguments=arguments):
                result = self.run_script('build-app.sh', *arguments)
                self.assertEqual(result.returncode, 2)
                self.assertIn('Usage:', result.stderr)
                self.assertEqual(self.events(), [])

    def test_distribution_entrypoints_reject_arguments_before_side_effects(self):
        for script in ('package-dmg.sh', 'verify-release.sh'):
            with self.subTest(script=script):
                result = self.run_script(script, '--source-build')
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertIn('Usage:', result.stderr)
                self.assertEqual(self.events(), [])
                self.assertFalse((self.root / 'output').exists())

    def test_packager_build_fallback_retains_release_policy_gate(self):
        result = self.run_script('package-dmg.sh')
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn('build', self.events())
        self.assertIn('scan', self.events())
        self.assertFalse(any(e.startswith('hdiutil') for e in self.events()))

    def test_source_build_does_not_overwrite_existing_candidate(self):
        app = self.seed_app()
        before = (app / 'Contents/MacOS/SnippetBar').read_bytes()
        result = self.run_script('build-app.sh', '--source-build')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((app / 'Contents/MacOS/SnippetBar').read_bytes(), before)
        self.assertEqual(self.events(), [])

    def test_distribution_entrypoints_reject_missing_empty_and_matching_policy(self):
        app = self.seed_app()
        for script in ('package-dmg.sh', 'verify-release.sh'):
            for content, expected in ((None, 2), ('# empty\n', 2), ('synthetic\n', 1)):
                with self.subTest(script=script, policy=content):
                    (self.root / f'output/SnippetBar-{VERSION}.dmg').write_text('synthetic dmg\n')
                    self.env['TIC_PRIVACY_DENYLIST'] = str(self.root / 'absent-policy.txt')
                    if content is not None:
                        self.policy(content)
                    (self.root / 'events').unlink(missing_ok=True)
                    result = self.run_script(script)
                    self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
                    self.assertIn('scan', self.events())
                    self.assertFalse(any(e.startswith('hdiutil') for e in self.events()))
        self.assertTrue(app.exists())

    def test_distribution_accepts_clean_app_with_nonempty_external_policy(self):
        self.seed_app()
        self.policy('fixture-private-marker\n')
        packaged = self.run_script('package-dmg.sh')
        self.assertEqual(packaged.returncode, 0, packaged.stdout + packaged.stderr)
        self.assertIn('scan', self.events())
        self.assertLess(self.events().index('scan'), self.events().index('hdiutil create'))
        (self.root / 'events').unlink()
        verified = self.run_script('verify-release.sh')
        self.assertEqual(verified.returncode, 0, verified.stdout + verified.stderr)
        self.assertEqual(self.events().count('scan'), 2)

    def test_release_verification_uses_supported_architecture_query(self):
        self.seed_app()
        (self.root / f'output/SnippetBar-{VERSION}.dmg').write_text('synthetic dmg\n')
        self.policy('fixture-private-marker\n')
        # Reproduce the native tool contract: the old -verify_arch invocation
        # fails on the supported host. Other native packaging tools stay stubbed.
        (self.bin / 'lipo').write_text(
            '#!/bin/bash\n'
            '[[ $# == 2 && "$1" == -archs ]] || { echo "unsupported lipo invocation" >&2; exit 7; }\n'
            'printf "x86_64 arm64\\n"\n')
        result = self.run_script('verify-release.sh')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('Release verification passed', result.stdout)

    def test_release_verification_rejects_missing_or_unreadable_slices(self):
        app = self.seed_app()
        (self.root / f'output/SnippetBar-{VERSION}.dmg').write_text('synthetic dmg\n')
        self.policy('fixture-private-marker\n')
        (self.bin / 'lipo').write_text(
            '#!/bin/bash\n'
            '[[ $# == 2 && "$1" == -archs ]] || exit 7\n'
            'if [[ "$2" == */Helpers/* ]]; then\n'
            ' printf "%s\\n" "$HELPER_ARCHS"; exit "$HELPER_LIPO_EXIT"\n'
            'else\n'
            ' printf "%s\\n" "$APP_ARCHS"; exit "$APP_LIPO_EXIT"\n'
            'fi\n')
        cases = (
            ('thin app', 'arm64', 'arm64 x86_64', '0', '0'),
            ('thin helper', 'arm64 x86_64', 'x86_64', '0', '0'),
            ('different arm variant', 'arm64e x86_64', 'arm64 x86_64', '0', '0'),
            ('empty result', '', 'arm64 x86_64', '0', '0'),
            ('failed app tool', 'arm64 x86_64', 'arm64 x86_64', '4', '0'),
            ('failed helper tool', 'arm64 x86_64', 'arm64 x86_64', '0', '4'),
        )
        for name, main, helper, main_exit, helper_exit in cases:
            with self.subTest(case=name):
                self.env.update(APP_ARCHS=main, HELPER_ARCHS=helper,
                                APP_LIPO_EXIT=main_exit, HELPER_LIPO_EXIT=helper_exit)
                (self.root / 'events').unlink(missing_ok=True)
                result = self.run_script('verify-release.sh')
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertNotIn('Release verification passed', result.stdout)
                self.assertFalse(any(e.startswith('hdiutil') for e in self.events()))
                self.assertTrue(app.exists())

    def test_verification_scans_actual_packaged_copy_not_only_source_app(self):
        self.seed_app()
        (self.root / f'output/SnippetBar-{VERSION}.dmg').write_text('synthetic dmg\n')
        self.policy('fixture-private-marker\n')
        self.env['LEAK_PACKAGED_COPY'] = '1'
        result = self.run_script('verify-release.sh')
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn('private_identity_denylist', result.stdout)
        self.assertEqual(self.events().count('scan'), 2)
        self.assertIn('hdiutil detach', self.events())
        self.assertNotIn('Release verification passed', result.stdout)

    def test_source_build_completes_without_private_policy(self):
        result = self.run_script('build-app.sh', '--source-build')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        app = self.root / 'output/SnippetBar.app'
        self.assertTrue((app / 'Contents/Helpers/snippet-bar').is_file())
        self.assertTrue((app / 'Contents/Resources/SnippetBar_SnippetBar.bundle/resource.txt').is_file())
        self.assertIn('strip', self.events())
        self.assertIn('sign', self.events())
        self.assertNotIn('scan', self.events())
        self.assertIn('not performed', result.stderr)


if __name__=='__main__':
    unittest.main()
