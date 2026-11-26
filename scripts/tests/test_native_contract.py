"""Keep the native integration and explicit public snapshot in sync."""
import json
from pathlib import Path
import plistlib
import unittest

ROOT = Path(__file__).resolve().parents[2]


class NativeContractTests(unittest.TestCase):
    def test_allowlist_covers_native_sources_tests_resources_and_tooling(self):
        entries = [line.strip() for line in (ROOT / 'scripts/release-allowlist.txt').read_text().splitlines()
                   if line.strip() and not line.lstrip().startswith('#')]
        self.assertEqual(len(entries), len(set(entries)))
        for entry in entries:
            self.assertFalse(any(char in entry for char in '*?[]'))
            self.assertTrue((ROOT / entry).is_file(), entry)
        required = {'Package.swift', 'Config/Info.plist', 'icon.icns',
                    'docs/BUILD-STORAGE.md', 'docs/DASHBOARD-INTEGRATION.md', 'docs/PUBLIC-EXPORT.md'}
        # Draft release notes stay private; the public release guide is reviewed separately.
        self.assertNotIn('docs/RELEASE-NOTES-NEXT.md', entries)
        # Documentation is private until explicitly reviewed, not auto-exported.
        self.assertFalse(any(Path(entry).name.upper().startswith('HARDENING-') for entry in entries))
        for folder in ('Sources', 'Tests', 'scripts'):
            required.update(path.relative_to(ROOT).as_posix() for path in (ROOT / folder).rglob('*')
                            if path.is_file() and '__pycache__' not in path.parts)
        self.assertFalse(required - set(entries), sorted(required - set(entries)))

    def test_only_native_app_and_one_export_mechanism_remain(self):
        for retired in ('snippet_bar.py', 'setup.py', 'generate_icon.py', 'snippets.json',
                        'scripts/build-legacy-py2app.sh', 'scripts/source-export.sh',
                        'scripts/source-export-allowlist.txt'):
            self.assertFalse((ROOT / retired).exists(), retired)
        config = json.loads((ROOT / 'scripts/bounded-build.json').read_text())
        self.assertEqual(config['command'], ['bash', 'scripts/build-app.sh', '--source-build'])
        self.assertEqual(config['name'], 'snippetbar-universal-app')
        self.assertEqual(config['output'], '.bounded-output/SnippetBar.app')
        info = plistlib.loads((ROOT / 'Config/Info.plist').read_bytes())
        self.assertEqual(info['CFBundleShortVersionString'], '1.3.16')
        self.assertEqual(info['CFBundleVersion'], info['CFBundleShortVersionString'])

    def test_version_is_only_in_the_settings_footer(self):
        settings = (ROOT / 'Sources/SnippetBar/SnippetSettingsView.swift').read_text()
        # The footer follows the detail row, rather than the header or menu.
        self.assertIn('            versionFooter\n        }\n        .sheet', settings)
        footer_start = settings.find('    private var versionFooter: some View {')
        self.assertGreaterEqual(footer_start, 0)
        footer = settings[footer_start:settings.index('    private var header:', footer_start)]
        self.assertIn('Text("v\\(version)")', footer)
        self.assertIn('.frame(maxWidth: .infinity, alignment: .leading)', footer)
        self.assertIn('Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")', settings)
        self.assertNotIn('CFBundleShortVersionString', (ROOT / 'Sources/SnippetBar/main.swift').read_text())

    def test_cli_is_built_universal_into_helpers_and_verified(self):
        package = (ROOT / 'Package.swift').read_text()
        self.assertIn('.executable(name: "snippet-bar", targets: ["SnippetBarCLI"])', package)
        build = (ROOT / 'scripts/build-app.sh').read_text()
        self.assertIn('"$ARM64_DIR/snippet-bar"', build)
        self.assertIn('"$X86_64_DIR/snippet-bar"', build)
        self.assertIn('-output "$APP/Contents/Helpers/snippet-bar"', build)
        # Signed after the helper is in place, so the bundle signature covers it.
        self.assertLess(build.index('Contents/Helpers/snippet-bar"\n'), build.index('codesign --force'))
        verify = (ROOT / 'scripts/verify-release.sh').read_text()
        self.assertIn('require_universal "$APP/Contents/Helpers/snippet-bar"', verify)
        self.assertIn('require_universal "$APP/Contents/MacOS/SnippetBar"', verify)
        self.assertIn('Contents/Helpers/snippet-bar" --version', verify)
        launcher = (ROOT / 'Sources/SnippetBarCLI/main.swift').read_text()
        self.assertIn('"/../MacOS/SnippetBar"', launcher)
        self.assertIn('"--cli"', launcher)
        self.assertIn('docs/CLI.md', (ROOT / 'scripts/release-allowlist.txt').read_text())

    def test_release_strips_private_debug_paths_before_signing_and_scans_bundle(self):
        build = (ROOT / 'scripts/build-app.sh').read_text()
        strip = 'strip -S "$APP/Contents/MacOS/SnippetBar" "$APP/Contents/Helpers/snippet-bar"'
        self.assertIn(strip, build)
        self.assertLess(build.index(strip), build.index('codesign --force'))
        self.assertIn('scan_release_privacy.py --strict --app-bundle "$APP"', build)

    def test_bundle_privacy_keeps_only_exact_reviewed_font_license_exception(self):
        import contextlib
        import importlib.util
        import io
        import tempfile
        spec = importlib.util.spec_from_file_location('snippet_privacy_contract', ROOT / 'scripts/scan_release_privacy.py')
        assert spec is not None and spec.loader is not None
        scanner = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(scanner)
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / 'Candidate.app'
            license_path = root / 'Contents/Resources/PressStart2P-OFL.txt'
            license_path.parent.mkdir(parents=True)
            original = (ROOT / 'Sources/TicToolsTheme/Resources/PressStart2P-OFL.txt').read_bytes()
            license_path.write_bytes(original)
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(scanner.scan(root, [], app_bundle=True), 0)
                self.assertEqual(scanner.scan(root, []), 1)
                license_path.write_bytes(original + b'\nChanged license\n')
                self.assertEqual(scanner.scan(root, [], app_bundle=True), 1)

    def test_termination_flush_and_asynchronous_save_errors_are_wired(self):
        main = (ROOT / 'Sources/SnippetBar/main.swift').read_text()
        terminate = main.split('func applicationWillTerminate(', 1)[1].split('    /// Dock on:', 1)[0]
        self.assertIn('AppModel.shared.flushPendingWrites(timeout: 5)', terminate)
        self.assertIn('PasteboardWriter.restorePendingPastes()', terminate)
        # Quit stops the commands but keeps switches left on for the next launch (#11).
        self.assertIn('AppModel.shared.switches.stopAllForQuit()', terminate)
        self.assertNotIn('switches.stopAll()', terminate)
        launched = main.split('func applicationDidFinishLaunching(', 1)[1].split('    /// Finder, Spotlight', 1)[0]
        # Only the copy that stays resumes switches and links the command line (#11, #21).
        guarded = launched.split('if !handingOff {', 1)[1].split('\n        }\n', 1)[0]
        self.assertIn('AppModel.shared.resumeSwitches()', guarded)
        self.assertIn('AppModel.shared.cliLink.ensureAtLaunch()', guarded)
        self.assertEqual(main.count('resumeSwitches()'), 1)
        self.assertEqual(main.count('ensureAtLaunch()'), 1)
        self.assertIn('handingOff = TicToolsSingleInstance.handOffIfAlreadyRunning()', main)
        settings = (ROOT / 'Sources/SnippetBar/SnippetSettingsView.swift').read_text()
        self.assertIn('errorMessage != nil || store.saveError != nil', settings)
        self.assertIn('store.saveError?.localizedDescription', settings)
        self.assertIn('store.clearSaveError()', settings)

    def test_fresh_gate_builds_and_tests_native_export_after_privacy(self):
        script = (ROOT / 'scripts/verify_fresh_snapshot.sh').read_text()
        self.assertIn('(cd "$SRC" && swift build && swift test)', script)
        self.assertLess(script.index('scan_release_privacy.py'), script.index('swift build'))
        self.assertIn('set -euo pipefail', script)


if __name__ == '__main__':
    unittest.main()
