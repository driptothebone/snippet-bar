# Releases and local builds

The [GitHub release](https://github.com/driptothebone/snippet-bar/releases/latest) provides a universal macOS 14+ disk image for Apple Silicon and Intel. The app and disk image are Developer ID signed, notarized and stapled. A local source build is ad-hoc signed and is not notarized.

## First run / Gatekeeper

Download the DMG from GitHub Releases, drag **Snippet Bar.app** to Applications, eject the image, then open the app from Applications. If macOS asks whether to open the app you downloaded, click **Open**. You should not need **Open Anyway** for the GitHub release.

If macOS blocks the GitHub release, compare the downloaded image to the SHA-256 checksum published with that release. In the directory containing the download, run:

```sh
shasum -a 256 Snippet-Bar-1.3.16.dmg
```

If you cannot find the published checksum or it does not match, stop and do not open the app. If it matches and macOS only says it could not verify the developer or check the app for malware, you can use **System Settings → Privacy & Security → Open Anyway** for this copy. Do not override an explicit warning that the app is damaged or harmful, and do not disable Gatekeeper or remove quarantine.

## Build from source

From a checkout with Xcode (Swift 6 and the macOS SDK) and Python 3:

```sh
python3 scripts/bounded_build.py run
```

This builds `.bounded-output/SnippetBar.app` using `scripts/build-app.sh --source-build`. It does not install or launch the app or need a private privacy policy. The result is for local testing, not a substitute for the notarized download. See [build and artifact storage](docs/BUILD-STORAGE.md) for output and reuse rules.

## Package and verify

The published download uses the separate [Developer ID distribution workflow](docs/DEVELOPER-ID.md). For a local ad-hoc test image, after the source build:

```sh
SNIPPETBAR_APP_PATH="$PWD/.bounded-output/SnippetBar.app" bash scripts/package-dmg.sh
SNIPPETBAR_APP_PATH="$PWD/.bounded-output/SnippetBar.app" bash scripts/verify-release.sh
```

The local packager uses `SnippetBar-<version>.dmg` (no hyphen between `Snippet` and `Bar`). If macOS blocks the ad-hoc app or image, use **System Settings → Privacy & Security → Open Anyway** only for a build you made yourself. Stop if macOS says the app is damaged or harmful. If the selected bundle does not exist, the packager first runs `build-app.sh` in release mode. The verifier checks the app and CLI architectures and signatures, the disk image, and a copy of the app from the mounted image. It runs only the copied CLI's offline `--version`, not the app UI. Packaging and release verification both require a nonempty external policy and a strict privacy scan of the packaged bytes; see [public export and privacy checks](docs/PUBLIC-EXPORT.md).

## Data behavior and isolated test seam

Normal releases preserve the legacy data path:

```text
~/Library/Application Support/SnippetBar/snippets.json
```

For tests or automation only, set `SNIPPETBAR_DATA_DIRECTORY` to an empty, private test directory before launching. That process will use `<directory>/snippets.json`; it does not read, move, or alter live user data.
