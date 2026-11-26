# Developer ID distribution (explicit opt-in)

The default build from source is **ad-hoc signed and unnotarized**. This separate workflow prepares Developer ID–signed releases like the one on GitHub. It does not change the version, install anything or publish a release.

## Local prerequisites — owner only

- A valid **Developer ID Application** certificate with its private key, and its
  exact signing common name and 10-character team identifier. No ad-hoc fallback.
- A readable, nonempty external `TIC_PRIVACY_DENYLIST` (see
  [PUBLIC-EXPORT.md](PUBLIC-EXPORT.md)); distribution never bypasses that gate.
- Current Xcode command-line tools with `notarytool` and `stapler`.
- For submission only: the owner provisions a notarytool Keychain profile locally,
  using Apple's interactive credential setup. The scripts accept **only its
  reference name**. Never put passwords, authentication codes, private keys, or
  API credential values in source, command examples, chat, or captured logs.

The owner sets `SNIPPETBAR_SIGN_IDENTITY` to the exact certificate common name
(`Developer ID Application: … (TEAM)`) and `SNIPPETBAR_SIGN_TEAM` to its team.
These are certificate identifiers, not authentication secrets. Missing/mismatched
values or an unavailable identity stop before compilation. No script imports a
certificate, modifies Keychain settings, or creates a credential profile.

## Build a Developer ID–signed app

From the repository root, after checking disk space:

```sh
python3 scripts/bounded_build.py run --config scripts/bounded-build-developer-id.json
```

This configuration deliberately has the **same registry name and caches** as the
contributor configuration, but a distinct signed output at
`.bounded-output/developer-id/SnippetBar.app`. It cannot bypass a protected candidate. If a
source/ad-hoc candidate is already protected, stop for its owner's normal
accept/reject/reconciliation decision; do not edit the registry, change `--store`,
re-sign that candidate, or invoke a raw builder to evade it. Identity, team, external policy bytes, the selected mode/configuration/output,
and the `NOTARY_PROFILE_NAME` reference (when set) participate in managed identity.
Profile names are references, never credential values. Separate packaging and
notarization have no reuse cache: every invocation requires a fresh output.
This adds no registry or retained build authority; the shared one-current plus
one-candidate limit remains unchanged across source and Developer ID modes.
The preflight runs before the manager records a pending build.

The low-level `build-app.sh --developer-id` is for that managed configuration.
Like the existing raw script, it refuses an existing app output. It strips build
paths, signs `Contents/Helpers/snippet-bar` **before** signing the outer app, with
`--timestamp --options runtime`, then verifies both architectures of each. It
never recursively re-signs with `--deep`. `sign-app` is an internal fresh-build
step, **not** a candidate-conversion or installed-app signing command.

Verification requires an Apple-anchored Developer ID Application certificate
chain, the exact leaf authority and team, secure timestamp, hardened-runtime
flag on both executable slices, universal architectures, bundle identity, and
strict signature/resource verification. `--deep` is used only for verification
in this mode. No runtime exception entitlements are added. A signed build is
still **not notarized** or owner-accepted.

## Separate packaging — no notarization upload

Select the exact app returned by the managed build. Choose a **new absolute
staging directory** under an existing parent, outside every Git worktree,
installed app, managed-output/cache directory, and build registry:

```sh
# Set SNIPPETBAR_APP_PATH to the exact signed candidate, not a guessed latest path.
# Set SNIPPETBAR_DISTRIBUTION_DIR to the new staging directory.
bash scripts/package-dmg.sh --developer-id
```

Unlike the default ad-hoc packager, this mode never implicitly builds, deletes,
overwrites, or re-signs the input app. It copies and hashes the input into new
staging, rechecks signatures/privacy on copied bytes, creates and timestamps a
Developer ID-signed `SnippetBar.dmg`, mounts it read-only, then copies, scans,
verifies and compares the actual contained app. It reserves at least 1 GiB
above the existing 20 GiB floor (six app-sized copies/archives rounded up).
Timestamp signing can contact Apple's timestamp service; this is not a
notarization submission. No `notarytool submit` occurs here.

For the existing comprehensive release verifier, select the same staged app and
DMG using `SNIPPETBAR_APP_PATH` and `SNIPPETBAR_DMG_PATH`, then run:

```sh
bash scripts/verify-release.sh --developer-id
```

That additionally checks project metadata/resources and executes only the copied
helper's offline `--version`. Signature verification alone does not claim a
stapled ticket, Gatekeeper acceptance, or GUI/runtime compatibility.

## Notarization and stapling — separate, default no submission

Use the signed input app at an absolute path and another **new absolute** staging directory. The command
below verifies and copies the input and creates a ZIP, then stops **without
upload, stapling, or Gatekeeper acceptance claims**:

```sh
python3 scripts/developer_id.py notarize \
  --app "$SNIPPETBAR_APP_PATH" --output-dir "$NOTARY_STAGE_DIR"
```

Only after explicit owner submission approval, use a fresh destination and the
locally provisioned profile reference (no authentication values):

```sh
python3 scripts/developer_id.py notarize \
  --app "$SNIPPETBAR_APP_PATH" --output-dir "$NOTARY_SUBMIT_DIR" \
  --keychain-profile "$NOTARY_PROFILE_NAME" --submit
```

This uploads the ZIP and waits for **Accepted**, staples and validates the staged
app, checks its Gatekeeper assessment, then packages that stapled app into a
new signed DMG. It submits the DMG separately, waits for **Accepted**, staples,
validates, re-verifies its signature and assesses the DMG. The app ticket is
therefore inside the final disk image, not merely alongside it. Every nonzero
native-tool result, malformed/unknown notary response, rejection, missing ID,
stapler failure, or failed assessment stops the pipeline. Never treat an app-only
acceptance or a partial DMG as release success.

Only submission UUID/status are retained in `notary-app.json` and
`notary-dmg.json`; raw native/authentication output is not echoed. A rejection's
UUID supports a separate owner-local diagnostic lookup. Failed or interrupted
staging is left for explicit inspection; commands never automatically delete,
resume, overwrite it, or alter the input/installed/protected candidate. Staging
is temporary, not an archive: retain only the final verified deliverable and
compact evidence after separately reviewed cleanup. Publication is still a
separate approval.

## Verification boundary

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s scripts/tests -p test_developer_id.py -v
```

Offline tests execute real Python/shell entrypoints with stub native tools and a
fixture-only disk guard. They exercise signer/team/runtime/timestamp checks on
both slices, inside-out signing, no fallback, candidate/output protection,
privacy/copy/DMG gates, no-submit defaults, accepted submissions, rejection,
stapler and assessment failures. They do **not** prove a real certificate chain,
Apple service response, ticket validity, hardened-runtime functionality,
Accessibility/TCC continuity, or a quarantined-download first launch. Those need
an owner-authorized real signed candidate, notarization receipts, and packaged
runtime/Gatekeeper evidence before release.
