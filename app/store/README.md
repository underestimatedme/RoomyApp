# Roomy — Mac App Store target

Independent native SwiftUI application, macOS 14+, universal Apple Silicon and Intel. Bundle ID `com.atlaspaces.roomy.store`, version 1.0.0 (2). Free, no account, no networking or analytics. Roomy’s first-party source for this target and the direct-download GUI is licensed under GPL-3.0-only. The shared core and CLI also have a standalone [source repository](https://github.com/underestimatedme/Roomy).

Users grant a folder using the system open panel. A security-scoped bookmark restores that authorization across launches. The native walk measures allocated bytes, deduplicates hard links, skips symbolic links and other volumes, reports unreadable contents, and shows up to 1,000 large files and 300 folders. Users can select regular files and confirm moving them to Trash. Application and library bundles cannot be selected for deletion. Files and parents are rechecked immediately before each action. Local recovery records support restore when macOS grants a bookmark to the trashed item; Finder Trash remains the fallback.

No CLI, Sparkle, shell command cleanup, implicit home scan, privileged helper, temporary sandbox exception, login item or unattended deletion is included. The direct-download application retains its own distribution and features.

## Build and validate

```sh
bash app/store/build.sh
python3 app/store/package.py --check
swiftc -Onone -parse-as-library app/store/Sources/StoreScanner.swift app/store/tests/StoreScannerTests.swift -o app/build/app-store/StoreScannerTests
app/build/app-store/StoreScannerTests
```

`app/build/app-store/Roomy.app` is a sandboxed ad-hoc local candidate. It is not a distribution-signed App Store package. Test folder authorization, persistence, cancellation, English/Chinese, Trash and recovery on generated samples before distribution.

## Distribution

Register the bundle identifier and a macOS App Store record in the intended Apple Developer team. Obtain an App Store provisioning profile, an application distribution identity and a Mac Installer Distribution identity. The existing Developer ID direct-download certificates cannot replace App Store distribution signing.

```sh
python3 app/store/package.py \
  --profile /absolute/path/RoomyStore.provisionprofile \
  --identity 'Apple Distribution: Your Organization (TEAMID)' \
  --installer-identity 'Mac Installer Distribution: Your Organization (TEAMID)' \
  --output app/build/releases/roomy-mac-app-store-1.0.0-b1
```

The packager refuses an existing output, another bundle's profile, expired or development profiles, missing sandbox, unexpected external helpers/updaters, or a single-architecture binary. It verifies both app and installer signatures. Upload the resulting `.pkg` using Apple's buildUploads API, Transporter or `xcrun altool`; verify Apple's processing status before associating it with the version.

The API tools read `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_PATH` from the environment. Keep the `.p8` outside the repository. `asc-status.rb` only reads inventory. `prepare-signing.rb` previews changes unless `--apply` is supplied; it registers this target's bundle/profile and can create an installer certificate, without revoking existing resources. It also reads `ROOMY_STORE_TEAM_ID`.

```sh
# Offline package/hash inspection; no upload occurs.
ruby app/store/upload.rb upload app/build/releases/roomy-mac-app-store-1.0.0-b1
# After creating the macOS app record in App Store Connect:
ruby app/store/upload.rb upload app/build/releases/roomy-mac-app-store-1.0.0-b1 --apply
ruby app/store/upload.rb status app/build/releases/roomy-mac-app-store-1.0.0-b1
```

`upload.rb` verifies the signed manifest and package SHA-256, reserves the exact version/build, sends only the requested byte ranges to Apple's HTTPS asset endpoints, and commits the checksum. A local `apple-upload.json` stores non-secret reservation IDs so the same package can resume. Tokens and presigned asset URLs are not logged or persisted. API tokens use the HTTPS server Date to tolerate local clock skew. The uploader does not publish metadata, associate a version, or submit review; a successful byte transfer still requires Apple's build processing to finish.

Bilingual metadata and review text are in `metadata/`. The published Mac App Store privacy policy and support pages are https://www.atlaspaces.com/roomy/privacy.html and https://www.atlaspaces.com/roomy/support.html. The sidebar opens these pages in the user’s browser; the app itself has no network entitlement. Publishing compliance answers and formally submitting App Review require the user's confirmation. Local build/signature checks do not imply Apple accepted or reviewed the app.
