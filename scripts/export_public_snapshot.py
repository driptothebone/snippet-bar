#!/usr/bin/env python3
"""Export exact allowlisted blobs from one commit, never worktree bytes/history.

Pattern adapted from Voice Hub's public exporter: explicit paths and regular
files only. The allowlist itself is read from the selected commit, not disk.
Only Python's standard library and Git are required. No privacy approval is
implied by export alone: run verify_fresh_snapshot.sh before publication.
"""
from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import subprocess
import sys

ALLOWLIST = "scripts/release-allowlist.txt"


def git(repo, *args):
    # Ambient Git overrides must not redirect the selected repository/index.
    env = {key: value for key, value in os.environ.items()
           if not key.startswith("GIT_")}
    env["GIT_OPTIONAL_LOCKS"] = "0"
    return subprocess.check_output(["git", "-C", str(repo), *args],
                                   env=env, stderr=subprocess.PIPE)


def reviewed_paths(data):
    paths = [line.strip() for line in data.decode("utf-8").splitlines()
             if line.strip() and not line.lstrip().startswith("#")]
    if not paths or len(paths) != len(set(paths)):
        raise ValueError("allowlist must be nonempty and contain unique paths")
    for name in paths:
        path = PurePosixPath(name)
        if (path.is_absolute() or path.as_posix() != name
                or any(part in ("", ".", "..") for part in name.split("/"))
                or any(part.lower() == ".git" for part in path.parts)
                or any(char in name for char in "\\:*?[]\x00\r\n\t")):
            raise ValueError("allowlist contains an unsafe or nonliteral path")
    return paths


def safe_destination(repo, destination):
    destination = destination.absolute()
    if destination.is_symlink():
        raise ValueError("symlink destination refused")
    destination = destination.resolve(strict=False)
    # Protect common metadata even when separate from every worktree.
    protected = {repo}
    for option in ("--absolute-git-dir", "--git-common-dir"):
        protected.add(Path(git(repo, "rev-parse", "--path-format=absolute",
                               option).decode().strip()).resolve())
    for parent in (destination, *destination.parents):
        if parent in protected or os.path.lexists(parent / ".git"):
            raise ValueError("destination is inside a Git repository, worktree or metadata")
        if parent.is_dir():
            try:
                git(parent, "rev-parse", "--git-dir")
            except subprocess.CalledProcessError:
                pass
            else:
                raise ValueError("destination is inside a Git repository, worktree or metadata")
    if destination.exists():
        raise ValueError("destination must not already exist")
    return destination


def export(repo, destination, commit="HEAD"):
    repo = repo.resolve(strict=True)
    destination = safe_destination(repo, destination)
    sha = git(repo, "rev-parse", "--verify", "--end-of-options",
              commit + "^{commit}").decode().strip()
    paths = reviewed_paths(git(repo, "show", sha + ":" + ALLOWLIST))
    entries = {}
    for record in git(repo, "ls-tree", "-rz", sha).split(b"\0"):
        if record:
            metadata, name = record.split(b"\t", 1)
            entries[name.decode("utf-8")] = metadata.decode().split()
    for name in paths:
        if name not in entries:
            raise ValueError("allowlist path missing from commit (files only)")
        mode, kind, _ = entries[name]
        if kind != "blob" or mode not in ("100644", "100755"):
            raise ValueError("allowlist requires regular files; links/submodules refused")
    destination = destination.resolve(strict=False)
    if destination.exists():
        raise ValueError("destination must not already exist")
    destination.mkdir(parents=True)
    digest = hashlib.sha256()
    for name in paths:
        mode, _, oid = entries[name]
        data = git(repo, "cat-file", "blob", oid)
        target = destination / name
        target.parent.mkdir(parents=True, exist_ok=True)
        with target.open("xb") as stream:
            stream.write(data)
        target.chmod(0o755 if mode == "100755" else 0o644)
        digest.update(name.encode() + b"\0" + hashlib.sha256(data).digest())
    actual = {p.relative_to(destination).as_posix()
              for p in destination.rglob("*") if p.is_file()}
    if actual != set(paths):
        raise ValueError("exported path set differs from the allowlist")
    print(f"Exported {len(paths)} committed files; no Git history")
    print(f"Export manifest SHA-256: {digest.hexdigest()}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path, help="new directory outside any Git repository")
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--commit", default="HEAD")
    args = parser.parse_args()
    try:
        export(args.repo, args.destination, args.commit)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        # Never echo Git stderr, which can include private repository paths.
        message = str(error) if isinstance(error, ValueError) else "cannot read commit or write export"
        print("Export refused: " + message, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
