"""Disposable Git repositories only; no app builds or real private terms."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]


class PublicSnapshotTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name).resolve()
        self.repo = self.base / "repo"
        self.repo.mkdir()
        self.git("init", "-q")
        self.git("config", "user.name", "Snapshot Test")
        self.git("config", "user.email", "test@example.invalid")
        self.git("config", "commit.gpgsign", "false")
        (self.repo / "scripts").mkdir()
        (self.repo / "public.txt").write_text("committed public bytes\n")
        (self.repo / "SESSION.md").write_text("private working notes\n")
        self.manifest = self.repo / "scripts/release-allowlist.txt"
        self.manifest.write_text("# Exact files, not prefixes\npublic.txt\n")
        self.commit()
        self.destination = self.base / "export"

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-C", str(self.repo), *args], text=True,
            stderr=subprocess.PIPE)

    def commit(self):
        self.git("add", ".")
        self.git("commit", "-qm", "snapshot fixture")

    def export(self, destination=None, *args):
        return subprocess.run(
            [sys.executable, str(SCRIPTS / "export_public_snapshot.py"),
             str(destination or self.destination), "--repo", str(self.repo), *args],
            capture_output=True, text=True)

    def test_exports_only_allowlisted_committed_bytes_without_history(self):
        (self.repo / "public.txt").write_text("uncommitted bytes\n")
        self.manifest.write_text("SESSION.md\n")
        (self.repo / "untracked.txt").write_text("untracked\n")
        result = self.export()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.destination / "public.txt").read_text(),
                         "committed public bytes\n")
        self.assertEqual(sorted(p.relative_to(self.destination).as_posix()
                                for p in self.destination.rglob("*")), ["public.txt"])
        self.assertFalse((self.destination / "SESSION.md").exists())
        self.assertFalse((self.destination / ".git").exists())

    def test_selected_commit_and_executable_mode_are_preserved(self):
        (self.repo / "public.txt").chmod(0o755)
        self.commit()
        selected = self.git("rev-parse", "HEAD").strip()
        (self.repo / "public.txt").write_text("new commit bytes\n")
        self.commit()
        result = self.export(None, "--commit", selected)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.destination / "public.txt").read_text(),
                         "committed public bytes\n")
        self.assertEqual((self.destination / "public.txt").stat().st_mode & 0o777, 0o755)

    def test_missing_unsafe_duplicate_or_directory_entries_refused(self):
        for entry in ("missing.txt\n", "../escape\n", "/absolute\n", "*.txt\n",
                      ".git/config\n", "public.txt\npublic.txt\n", "scripts\n", ""):
            with self.subTest(entry=entry):
                self.manifest.write_text(entry)
                self.commit()
                result = self.export()
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.destination.exists())

    def test_symlink_source_and_existing_destination_refused(self):
        (self.repo / "link").symlink_to("public.txt")
        self.manifest.write_text("link\n")
        self.commit()
        result = self.export()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.destination.exists())
        self.destination.mkdir()
        sentinel = self.destination / "keep"
        sentinel.write_text("untouched")
        result = self.export()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(sentinel.read_text(), "untouched")

    def test_destinations_in_repositories_worktrees_and_metadata_refused(self):
        other = self.base / "other"
        subprocess.run(["git", "init", "-q", str(other)], check=True)
        bare = self.base / "bare.git"
        subprocess.run(["git", "init", "--bare", "-q", str(bare)], check=True)
        linked = self.base / "linked"
        self.git("worktree", "add", "-q", "--detach", str(linked))
        alias = self.base / "alias"
        alias.symlink_to(self.repo, target_is_directory=True)
        for parent in (self.repo, other, bare, linked, alias, self.repo / ".git"):
            with self.subTest(parent=parent.name):
                destination = parent / "must-not-exist"
                result = self.export(destination)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("inside a Git", result.stderr)
                self.assertFalse(destination.exists())


class PrivacyGateTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name).resolve()
        self.root = self.base / "snapshot"
        self.root.mkdir()
        (self.root / "public.txt").write_text("public bytes\n")
        self.policy = self.base / "denylist.txt"
        self.term = "Quill" + "PrivateMarker"
        self.policy.write_text("# Test-only policy\n" + self.term + "\n")

    def scan(self, policy=None):
        return subprocess.run(
            [sys.executable, str(SCRIPTS / "scan_release_privacy.py"),
             "--strict", str(self.root)], capture_output=True, text=True,
            env=dict(os.environ, TIC_PRIVACY_DENYLIST=str(policy or self.policy)))

    def test_strict_requires_external_nonempty_readable_policy(self):
        result = self.scan()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for content in (None, "# comments only\n", "", b"\xff"):
            with self.subTest(content=content):
                if content is None:
                    self.policy.unlink()
                elif isinstance(content, bytes):
                    self.policy.write_bytes(content)
                else:
                    self.policy.write_text(content)
                result = self.scan()
                self.assertEqual(result.returncode, 2)
                self.assertIn("denylist unavailable or empty", result.stderr)
                self.assertNotIn(str(self.policy), result.stdout + result.stderr)

    def test_scanner_source_is_itself_public_scannable(self):
        (self.root / "scanner.py").write_bytes((SCRIPTS / "scan_release_privacy.py").read_bytes())
        result = self.scan()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_private_words_in_paths_and_binary_bytes_are_never_printed(self):
        target = self.root / (self.term.upper() + ".bin")
        target.write_bytes(b"ordinary content")
        result = self.scan()
        self.assertEqual(result.returncode, 1)
        self.assertIn("private_identity_denylist", result.stdout)
        self.assertNotIn(self.term.lower(), (result.stdout + result.stderr).lower())
        target.unlink()
        target = self.root / "resource.bin"
        for encoding in ("utf-8", "utf-16-le", "utf-16-be"):
            with self.subTest(encoding=encoding):
                target.write_bytes((self.term.lower() + "\0").encode(encoding))
                result = self.scan()
                self.assertEqual(result.returncode, 1)
                self.assertIn("private_identity_denylist", result.stdout)
                self.assertNotIn(self.term.lower(), (result.stdout + result.stderr).lower())

    def test_private_files_git_history_and_symlinks_fail_closed(self):
        for name in ("SESSION.md", "CLAUDE.md", "IDEAS.md", ".claude", ".git", ".env.local", "out.zip", "HARDENING-2026-10-04.md"):
            with self.subTest(name=name):
                target = self.root / name
                target.write_text("not public")
                result = self.scan()
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("private_or_generated_path", result.stdout)
                target.unlink()
        target = self.root / "link"
        target.symlink_to(self.policy)
        result = self.scan()
        self.assertEqual(result.returncode, 1)
        self.assertIn("symlink_refused", result.stdout)

    def test_concrete_home_paths_credentials_and_emails_are_masked(self):
        fixtures = [
            ("/" + "Users/fixture-user/private", "absolute_home_path"),
            ("ghp_" + "Z" * 32, "credential_shape"),
            ("person@" + "private.invalid", "personal_email"),
        ]
        for value, rule in fixtures:
            with self.subTest(rule=rule):
                (self.root / "public.txt").write_text(value)
                result = self.scan()
                self.assertEqual(result.returncode, 1)
                self.assertIn(rule, result.stdout)
                self.assertNotIn(value, result.stdout + result.stderr)

    def test_reviewed_email_exceptions_are_narrow(self):
        res = self.root / "Sources/TicToolsTheme/Resources"
        res.mkdir(parents=True)
        (self.root / "icons.swift").write_text('("icon_16x16@2x.png", 32)\n')
        (res / "PressStart2P-OFL.txt").write_text("Authors (someone@" + "zone38.net)\n")
        self.assertEqual(self.scan().returncode, 0, "scale suffixes and the OFL licence contact pass")
        (res / "PressStart2P-Regular.ttf").write_bytes(b"tampered someone@" + b"zone38.net")
        self.assertEqual(self.scan().returncode, 1, "a font that is not the pinned bytes is still scanned")
        (res / "PressStart2P-Regular.ttf").unlink()
        (self.root / "other.txt").write_text("someone@" + "zone38.net\n")
        self.assertEqual(self.scan().returncode, 1, "a real address elsewhere still fails")

    def test_policy_inside_snapshot_is_refused(self):
        policy = self.root / "policy.txt"
        policy.write_text(self.term)
        result = self.scan(policy)
        self.assertEqual(result.returncode, 2)
        self.assertNotIn(self.term, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
