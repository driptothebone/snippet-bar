# Public source snapshots

Keep one private repository; publish only a separately reviewed, history-free
snapshot. `.gitignore` covers generated output and machine-local secrets, not
public eligibility. Private notes and draft release notes are excluded. The
allowlist includes the Swift sources, tests, resources and build/export tooling.
Review every future path before adding its exact filename to the list.

From the repository root, commit the reviewed changes first:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s scripts/tests -v
bash scripts/verify_fresh_snapshot.sh # optionally --commit <reviewed-ref>
```

Run any required host storage preflight first. The gate also checks the repository
storage floor, exports committed bytes and the committed allowlist (default HEAD),
scans strictly, then runs the Python unittest suites, `swift build` and `swift test`
in that fresh export. Its temporary directory must be outside every Git checkout
(the exporter fails closed otherwise). It removes the export and build output on
exit, and never installs, launches the app UI, packages a DMG or publishes anything.
Uncommitted files/allowlist edits are not inputs.

This is a source-publication privacy gate, not the ordinary contributor build.
`python3 scripts/bounded_build.py run` explicitly selects `--source-build` and
requires no private policy; it grants no permission to distribute its output.
This fresh-snapshot gate and the separate DMG packaging/verification gates still
require the owner's external policy and never fall back to source-build mode.

Provision the owner's external newline-delimited private-word policy at
`~/.config/tic-tools/privacy-denylist.txt` (OS account home, unaffected by profile
HOME overrides), or set `TIC_PRIVACY_DENYLIST` to an external file. Blank lines and
`#` comments are ignored; matching is case-insensitive and word-bounded. Strict
mode refuses a missing, unreadable, invalid-UTF-8 or empty policy. Never print,
copy into an export, or commit its contents. Findings show categories and redacted
relative paths, never matched values. Fix findings; do not weaken the gate.

To keep a copy of the export, choose a **new** directory outside every Git repository
or worktree, then scan that exact destination before any separate publication:

```sh
python3 scripts/export_public_snapshot.py "$PUBLIC_EXPORT_DIR" --commit HEAD
python3 "$PUBLIC_EXPORT_DIR/scripts/scan_release_privacy.py" --strict "$PUBLIC_EXPORT_DIR"
```

The exporter refuses existing destinations, links/submodules and nonliteral paths;
it preserves committed executable modes and copies no history or extra manifest
files. The scanner inspects filenames and all file bytes (including the icon),
rejects links, private/generated paths, archives and oversized/unreadable inputs,
and checks private terms, concrete home paths, credential shapes and personal
emails. This verifies public source compilation/tests, not app-bundle packaging,
visual appearance, installed-app behavior or release approval.
