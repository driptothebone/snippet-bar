"""Keep both shipped localization tables complete and packaged."""
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]


class LocalizationTests(unittest.TestCase):
    def test_french_coverage_and_placeholder_parity(self):
        for target in ("SnippetBar", "TicToolsTheme"):
            tables = {}
            for language in ("en", "fr"):
                path = ROOT / "Sources" / target / "Resources" / f"{language}.lproj" / "Localizable.strings"
                self.assertTrue(path.is_file(), str(path))
                result = subprocess.run(["plutil", "-convert", "json", "-o", "-", str(path)],
                                        check=True, capture_output=True, text=True)
                import json
                tables[language] = json.loads(result.stdout)
            self.assertTrue(tables["en"])
            self.assertEqual(tables["en"].keys(), tables["fr"].keys())
            for key, value in tables["en"].items():
                french = tables["fr"][key]
                self.assertTrue(french.strip(), key)
                self.assertEqual(re.findall(r"%(?:\d+\$)?[@d]|%lld", value),
                                 re.findall(r"%(?:\d+\$)?[@d]|%lld", french), key)

    def test_real_packaging_copy_block_copies_both_locales_and_fails_closed(self):
        build = (ROOT / "scripts/build-app.sh").read_text()
        start = build.index("for bundle in SnippetBar_SnippetBar.bundle")
        end = build.index("\ndone", start) + len("\ndone")
        block = build[start:end]
        with tempfile.TemporaryDirectory(prefix="SnippetBarLocalizationCopy-") as directory:
            root = pathlib.Path(directory)
            arch = root / "arch"
            app = root / "Fixture.app"
            (app / "Contents/Resources").mkdir(parents=True)
            for target in ("SnippetBar", "TicToolsTheme"):
                bundle = arch / f"SnippetBar_{target}.bundle"
                for language in ("en", "fr"):
                    source = ROOT / "Sources" / target / "Resources" / f"{language}.lproj"
                    shutil.copytree(source, bundle / source.name)
            env = dict(os.environ, ARM64_DIR=str(arch), APP=str(app))
            result = subprocess.run(["bash", "-euc", block], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            for source in arch.rglob("Localizable.strings"):
                copied = app / "Contents/Resources" / source.relative_to(arch)
                self.assertEqual(copied.read_bytes(), source.read_bytes())
            shutil.rmtree(arch / "SnippetBar_SnippetBar.bundle")
            result = subprocess.run(["bash", "-euc", block], env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0, "Missing resources must refuse packaging")

    def test_app_declares_languages_and_packages_both_bundles(self):
        with (ROOT / "Config/Info.plist").open("rb") as file:
            self.assertEqual(plistlib.load(file)["CFBundleLocalizations"], ["en", "fr"])
        build = (ROOT / "scripts/build-app.sh").read_text()
        for name in ("SnippetBar_SnippetBar.bundle", "SnippetBar_TicToolsTheme.bundle"):
            self.assertIn(name, build)
        self.assertIn('defaultLocalization: "en"', (ROOT / "Package.swift").read_text())
