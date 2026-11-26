# Dashboard integration

Snippet Bar provides an **app-owned, local, stdio-only bridge** for a separately built dashboard. It is not a network API: it opens no socket, starts no service, does not activate the menu-bar UI, and never logs snippet content.

## Executable and privacy boundary

Invoke a packaged app exactly as:

```text
SnippetBar.app/Contents/MacOS/SnippetBar --dashboard-bridge
```

Send exactly one JSON request on standard input and read exactly one JSON response from standard output. The bridge owns repository access; a dashboard must never read or write `snippets.json` directly. `SNIPPETBAR_DATA_DIRECTORY` redirects only that bridge process for automation. Read/runtime actions never create or rewrite a document. The repository rejects symlinks, non-regular files, foreign-owned data, unsafe parent directories, malformed documents, and documents over 16 MiB.

## Protocol v1

Every request is one JSON object with these required fields:

```json
{"schemaVersion":1,"product":"snippet-bar","action":"list"}
```

`schemaVersion` is exactly `1`; `product` is exactly `"snippet-bar"`. Requests and responses are each capped at **1,048,576 bytes**. Unknown fields, unknown actions, unsupported schema/product values, invalid field types, malformed JSON, invalid execute values, and oversized input fail closed. Stderr is intentionally generic and never contains content or command diagnostics.

All snippet references use the exact pair `category` + `name`; there is no name-only synthetic ID. `category`, `name`, `newCategory`, `newName`, `body`, `targetBundleIdentifier`, and `executable` are strings. `confirmed` is a boolean. `arguments` is an array of strings.

| Action | Required extra fields | Successful response |
| --- | --- | --- |
| `list` | none | normalized `snippets` array |
| `add` | `category`, `name`, `body`; optional macro fields below | normalized `snippets` array |
| `update` | `category`, `name`, `newCategory`, `newName`, `body`; optional macro fields below | normalized `snippets` array |
| `delete` | `category`, `name` | normalized `snippets` array |
| `copy` | `category`, `name`, `confirmed:true` | `{ "acknowledged": true }` after app-owned pasteboard write |
| `paste` | `category`, `name`, `confirmed:true`, exact `targetBundleIdentifier` | `{ "acknowledged": true }` after target verification, pasteboard write, and paste event |
| `execute` | `category`, `name`, `confirmed:true` | `{ "acknowledged": true }` after structured launch request |
| `preview-execute` | `category`, `name` | stored `executable` and `arguments` only |

For `add` and `update`, omit `macroAction` for the safe default `copy`, or provide `macroAction: "copy"` / `"paste"`. For `macroAction: "execute"`, provide an absolute non-NUL `executable` and a string `arguments` array. `executable` and `arguments` are forbidden for the other macro actions. Commands use structured `Process.executableURL` + `arguments`, without implicit shell interpolation. Any absolute executable the account can run is eligible, including shells, interpreters and `osascript`; this is not a sandbox. Child stdin/stdout/stderr are redirected to the null device and command output is not returned.

A normalized snippet is always:

```json
{"category":"General","name":"Example","body":"text","macroAction":"copy"}
```

For `macroAction:"execute"` only, it additionally contains `executable` and `arguments`. `list` and every successful CRUD mutation return `snippets`; runtime actions do not return bodies or the complete repository. `preview-execute` returns the exact structured command stored on the selected execute snippet, and rejects any other macro action.

Each `copy`, `paste`, and `execute` call requires `confirmed:true`; none mutates snippets. `copy` runs only a stored `copy` snippet. `execute` runs only a stored `execute` snippet and only through the structured process seam. `paste` runs only a stored `paste` snippet, verifies Accessibility trust, refuses active macOS Secure Input, then verifies that the **current** frontmost bundle identifier exactly equals the supplied target. It fails closed without clipboard write or paste if focus changed, the target is Snippet Bar, or the target is Tic Tools. There is no permanent allow setting or broad target-app allowlist. Paste snapshots only ordinary clipboard representations (at most 4 MiB, 128 items, 128 types per item), marks temporary text concealed/transient and attempts restoration after an asynchronous 500 ms delay, only if its change count still owns the clipboard. Known protected types are refused without payload reads. The bridge waits for this cleanup before acknowledging. Clipboard markers are advisory, and macOS has no paste-consumed acknowledgement; slow targets or abrupt termination can defeat best-effort restoration.

The invoking same-account process is trusted: `confirmed:true` is its assertion, not an independent user-consent prompt. There is no socket or URL scheme exposed to other callers. Requests are bounded during stdin reading, not just after allocation. Invalid requests and oversized responses do not seed or save snippets. A transport failure after a committed write is still ambiguous; re-list before retrying. App/bridge saves take a nonblocking advisory directory lock and compare the loaded document before publishing. A busy writer or changed document fails with exit 65; re-list and reconcile rather than retrying a stale mutation. External editors do not participate in the lock.

Responses always contain `schemaVersion`, `product`, `ok:true`, and `action`, plus only the action-specific fields above. Exit codes are **0** success, **64** rejected request, and **65** repository or operation failure. The bridge sends no telemetry or network traffic. List, add, update and delete responses contain snippet data; it does not emit clipboard snapshots or content-bearing diagnostics.
