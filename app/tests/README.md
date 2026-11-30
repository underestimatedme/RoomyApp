# Roomy tests

The free CLI/core distribution is checked with `python3 app/tests/cli-distribution-test.py` after a CLI build.
The test packages the real binary, verifies checksums, extracts the source without GUI files, rebuilds it,
runs all CLI entry tests, installs the binary into a private prefix (including spaces), and refuses an existing
release, linked source paths, or a binary built from stale source. It never installs into the user's PATH.
`python3 app/tests/run-reliability.py --core-only` runs the native core and CLI without GUI sources or Node.js;
the default still runs the complete headless application regression set. These tests ship in the MPL core source archive.

Run the JavaScript tests from the repository root:

```sh
node --test app/tests/*.test.js
```

The page regression tests execute the shipped inline page script with a minimal DOM and mocked native I/O. They cover cancellation, honest Trash space labels, measured free-space refresh after permanent deletion, visible-only bulk selection, hidden selected items, native protection responses, stale protected selections, and failed/cancelled recovery.

The 腾地儿 (Roomy) UI redesign adds these suites; none of them needs a browser:

- `tiles-core.test.js`: tier tile model, group zoom, deduplicated sizes, selection state, and the folder-view tile mapping.
- `home-page.test.js`: the treemap home (numbers/icons only, click/zoom/right-click/select-all, grey tiles inert), folder view and its demo fixtures, scanning/cache/error/empty states, the kanban (drag to change tier, shared selection), the history drawer and health popover, the four-entry sidebar, and the confirmation sheet's trash/permanent split.
- `maintenance-page.test.js`, `management-page.test.js`, `preferences.test.js`: the five-block settings page, the apps grid, and the space-growth page including demo reports. They also assert that the removed features (application updates, startup items, project archive, the standalone disk page) leave no trace in the page source.
- Native: `FolderTreeTests.swift`, `FolderWalkStoreTests.swift` and `SpaceGrowthStoreTests.swift` cover the folder walk served to the folder view and the growth store.

Real-WebKit drag and drop, the WKWebView `inert` behaviour behind the history drawer, and the native folder walk on a real disk are not exercised by these tests.

The cleanup workflow native tests are `CleanupProtectionTests.swift`, `RecoveryTests.swift`, and `OperationHistoryTests.swift`. Protection tests check restart persistence, ancestor/descendant paths, cached paths, opaque tool execution refusal, and read/write failure. Recovery uses private temporary sample files, exclusive restoration, identity checks, conflicting destinations, missing/symlink parents, and directly encoded old ledger records. History ignores malformed lines and limits results. No real user files are cleaned by these suites.

Build and run the native dialog integration test on macOS:

```sh
bash app/tests/run-dialog-test.sh
app/build/tests/RoomyDialogTests.app/Contents/MacOS/RoomyDialogTests
```

This opens an isolated test window and automatically exercises Continue, Cancel, Return as the default cancellation, and an alert. It uses the real AppDelegate, WKWebView, trusted file policy, and AppKit sheets. Cleanup handlers are not linked; the page only increments a test counter. The test fails after 120 seconds if a sheet or callback stalls.

Build and verify the native window shell separately:

```sh
bash app/tests/build-window-preview.sh
app/build/tests/RoomyPreview.app/Contents/MacOS/RoomyPreview --verify
```

Omit `--verify` to keep the demo window open. `bash app/tests/build-review-preview.sh` also builds an isolated review-export preview at `app/build/tests/RoomyReviewPreview.app`; it uses synthetic data and the real native save panel.

All three GUI hosts compile the production `GUILicense.swift` with CryptoKit, Security and LocalAuthentication because the extracted entry includes the automation-license check. Their test bundles omit release licensing configuration and do not register production scan or cleanup handlers. They target the current Mac architecture by default; set `ROOMY_TEST_ARCH=arm64` or `ROOMY_TEST_ARCH=x86_64` for an explicit build target. Cross-compilation alone does not establish Intel or minimum-system runtime compatibility. CI builds these hosts on its runner matrix; GUI execution still requires a logged-in macOS desktop and remains separate from the headless suite.

Scanner tests use the existing runner, for example:

```sh
bash app/tests/run-scanner-test.sh tests/CleanupRunnerTests.swift
```

In a restricted workspace, point Swift's module caches at an allowed temporary directory when building.


Disk and application management are covered by `DiskExplorerTests.swift`, `ApplicationManagementTests.swift`, and `UninstallRunnerTests.swift`. The disk fixtures check allocated/hard-link accounting, read-only directory IDs, breadcrumbs, search, diagnostics and pagination. Catalog/plan fixtures check nested bundles, self/system/running blocks, unreadable sizes, exact bundle IDs, similar names, shared owners and symlinks. Execution rechecks current metadata and ownership before association mutations, including a late installed copy, mid-run copy, changed nested plist and incomplete/depth-limited inventory. Successful earlier outcomes survive later process-check failures.

The uninstall/recovery integration fixture moves only a generated app and generated cache into a private temporary sample Trash, persists and reloads the real TrashLedger, restores both and compares their bytes. It never uses the user's actual Trash or terminates an application. `management-page.test.js` exercises the shipped controller's late preview, confirmation cancellation, failed execution retention, protected selections, and native scan completion arriving before its start reply or after cancellation/restart.

`app/tools/management-inspect.swift` is an optional read-only acceptance probe against /Applications and the current user's application metadata. It reports whether process inspection was available, inventory warnings, Sublime Text association preview (if installed), and actual DiskExplorer browse/search/large-file results. It never calls uninstall or cleanup, so its preview cannot authorize browser execution.

Final catalog regressions also cover Mac-installed iOS Wrapper bundles, ambiguous wrappers, symlink metadata/parents, known-ID protected system XPC packages, and invalid bundle-ID dot components. All association paths are constructed only after the shared identifier validator succeeds.


Run the complete headless reliability set (JavaScript plus all native scanner/security suites) on the current Mac:

```sh
python3 app/tests/run-reliability.py --output app/build/reliability
```

The runner builds one production scanner library with test visibility and compiles each test against that exact library. It also compiles the existing correctness-fixture generator and creates a fresh uniquely named sample per run, recording the current filesystem device; `ROOMY_CORRECTNESS_ROOT` points only that suite to its sample. Previously generated build fixtures are not reused or deleted. Native tests retain the original `app/` working directory so recorded fixtures are available. Logs and `summary.json` retain nonzero exits; a timeout fails. Missing tools and launch permission errors produce failed stages with exception logs; each run replaces the previous summary and records running/complete/failed status. `reliability-harness-test.py` checks real missing/nonexecutable temporary files and replacement of an old passing summary. The live FSEvents integration explicitly exits 77 when the host cannot start its stream; this is reported as skipped, never passed. CachedStartupTests separately asserts that event service failure discards cache trust and completes a full scan. The live test allows genuine root-creation events that can arrive after its checkpoint, while checking HistoryDone filtering and requested-root confinement.

ApplicationAssociationTests covers 12 **generated** common-app metadata/name formats, precise name/cache and CrashReporter matches, diagnostic ID conflict/EACCES, non-report extensions, shared names and symlinks. AssociationExecutionTests checks late/mid-run same-name owners and preserved-leaf parent replacement. AssociationPermissionTests uses actual chmod permission denial and retry and checks legacy records. TemporaryAssociationTests uses only private C/T and Trash samples, reloads the real ledger and restores bytes. These fixtures are distinct from live-app acceptance.

JetBrainsAssociationTests exercises versioned IntelliJ cache/log associations using generated `product-info.json` and app metadata. Only the exact current stable version/edition directory is included; vendor roots, other versions, settings and shared plugins stay protected. Tests reject shared/unknown IDE owners, changed or linked product metadata and linked vendor directories. The real native runner moves a selected cache into a private test Trash, then a reloaded ledger restores its bytes while preserving the IDE, settings and other versions. This is not evidence of complete JetBrains-product coverage or a Mole comparison.

ApplicationCacheBoundaryTests rejects generic planning of entire browser cache roots. ApplicationCacheProbeTests uses generated Chrome/Firefox/Edge/Brave and Electron app/cache layouts to check exact cache leaves, explicit review, app grouping, shared owners, late process-start and process-inspection failure. A generated cache moves through the real cleanup runner to private test Trash and restores after ledger reload; cookie, database, session, site-storage and other application files stay untouched. Locked discovery placeholders must become measured sizes, and missing measurements remain explicit notices. SandboxCacheProbeTests separately covers generated WeChat/WhatsApp/new Teams containers, URL cache families, WebKit network cache and Teams container/group WebView profiles. It verifies exact leaves, media/chat/Office/shared-data retention, mixed family rejection, late permission loss, an external Teams WebView helper, symlink parents and real private Trash/ledger reload/byte-exact restore for all three apps. Actual protected sandbox layouts and sizes still require host permission acceptance. These are fixture tests, not vendor-wide compatibility claims.

InstalledAppDataProbeTests covers caches and logs of installed apps matched by bundle ID or app name, Sparkle and ShipIt update downloads, JetBrains/Android Studio data directories named by `product-info.json`, and Android Studio folders left after uninstall (A only when Spotlight also finds no Android Studio). It checks tiers, running-app and running-updater locks, Apple/own/claimed folders staying out, the empty result when the process list is unreadable, and the pre-execution re-check; none of these rows use the background-automation rule.

The workflow `.github/workflows/reliability.yml` configures macOS 14/15/26 and macOS 15 Intel checks. `run-scanner-test.sh` and `build.sh` choose the host architecture; `ROOMY_TEST_ARCH` and `ROOMY_BUILD_ARCH` support explicit compile targets. Configuration is not evidence of completed remote runs. Native GUI dialog tests and real-user installation/permission acceptance remain separate.

`build.sh probe` now validates the returned bridge assertions before exiting successfully. Transport success, a `PROBE-ERR` string, failed safety/state checks, missing fields, page errors and malformed payloads cannot pass. `ProbeVerificationTests.swift` includes fresh-install success (no cached scan), each failed flag, numeric impostors for booleans, invalid page/state fields and missing results.

The headless runner also builds the CLI entry against the same production library and runs `cli-integration-test.py` using private generated directories. Tests cover help without scan, invalid arguments, JSON stdout/dash, root errors, real file search/paging, escaped terminal control characters, exclusive export and legacy flags. Run it separately against a production binary with `ROOMY_CLI_PATH=app/build/roomy python3 app/tests/cli-integration-test.py`.

CLISelectionTests checks file/parent replacement, application context binding and honest disabled irreversible actions. CLIWorkflowTests uses only private test Trash to verify persistent protection, rejection of unknown/irreversible selections, durable ledger reload and byte-exact restore. CLIUninstallRecoveryTests injects a mid-run process inspection failure and requires the completed association to be recorded before the next item starts. OperationLeaseTests launches a child test process to check cross-process exclusion and symlink refusal; LedgerReadIsolationTests verifies that GUI/CLI polling cannot overwrite mutation records. These tests never call the real user's Trash or execute CLI mutations against the user's state.

Read-only common-app inspection: compile `app/tools/management-inspect.swift` with the scanner sources. It checks 20 literal candidate IDs, reports which are installed, and previews their native associations. `executionAuthorized=false`; process availability is reported explicitly. It never invokes cleanup or uninstall. Repeated disk indexing: compile `app/tools/management-benchmark.swift` and invoke it with `ROOT OUTPUT.json`. It records five scans at four workers, allocated size/counts/diagnostics, timing range/median, hardware/OS/filesystem and process peak RSS. Cache state is uncontrolled; GUI timing, cleanup free-space and competitor comparisons are not measured.
