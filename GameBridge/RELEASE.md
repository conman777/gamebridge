# Building and preparing GameBridge releases

These commands are tooling for the final validation phase. They have not been
run as part of the implementation stage. None starts GameBridge, Wine, Steam or
a game. Runtime/game execution remains a separate acceptance step.

## Local and clean builds

```sh
bash build.sh --release
bash build.sh --development
```

The default is a clean release candidate in `dist/release/`. It contains the
arm64 GUI, `Contents/MacOS/gamebridge-check`, an original generated controller
icon, configuration and dependency notices. It never copies a Wine runtime,
prepared prefix, Steam account data, games or cached game artwork. Development
mode writes `dist/GameBridge.app` and retains the prior prepared local paths
when that development environment exists; only this mode may include
`Development.plist`.

Clean release builds pass SwiftPM `-debug-info-format none`. This omits debug
symbols and their local source paths and avoids the `dsymutil` step, which the
workspace sandbox can reject. Development mode retains its previous compiler
debug-information behavior. Both modes keep build outputs in the configured
workspace scratch directory; no SDK or external cache directories are changed.

Scratch/cache/config/security directories default to `.build-artifacts/<mode>`.
The existing `.build`/`work` symlinks are not output locations. Override with
`--scratch-dir`, `--output-dir` and `--developer-dir`; `DEVELOPER_DIR`, `SDKROOT`
and `SWIFT_EXECUTABLE` are also respected. Symlinked destination ancestors are
rejected (the system's `/tmp` and `/var` aliases are allowed). Builds are ad-hoc
signed for local use unless `--unsigned` is passed. This is not Developer ID
signing or public distribution readiness.

`GameBridge.zip` contains the app and its companion
`GameBridge.manifest.json`. The companion hashes every packaged file, including
signed executable bytes, without placing a circular hash inside the signed app.
Archive entry ordering, timestamps and modes are deterministic for identical
input bytes; `SOURCE_DATE_EPOCH` sets the timestamp. This does not claim identical
Swift binaries across compiler/SDK versions or deterministic Developer ID
timestamps. Existing app/archive/manifest output is restored if promotion fails;
an incomplete rollback retains `.previous-*` for recovery.

## Artifact verification

```sh
python3 Release/validate_artifact.py dist/release/GameBridge.app \
  --manifest dist/release/GameBridge.manifest.json --verify-signature
```

Checks cover native arm64 executable headers, identity/version, required files,
explicit resource allowlists, notice hashes, development-path leakage and exact
companion manifest contents. `--verify-signature` calls `codesign --verify` on
both GUI and CLI. Without it, the report explicitly says signatures were not
verified. Structural/file validation does not establish gameplay compatibility,
notarization or completeness of the source/license inventory.

The current identifier is `org.gamebridge.GameBridge`, version `0.3.0`, build `3`.
Review identity/branding and increment build numbers deliberately before public
release. App data is independent of the app bundle and release directory.

## Provider package contract

Start from a curated directory containing runtime files only. Finish any
necessary native/JIT signing and portable load-path corrections before hashing
and packaging. The provider must not contain Steam, games, prefixes or account
files. This tool reads its source directory and writes a new output directory;
it never installs or runs the provider.

```sh
python3 Release/package_provider.py --source /path/to/curated-provider \
  --output /path/to/new-package --id wine-arm64 --name "Native Wine candidate" \
  --version 11.18 --architecture arm64 --min-os 14.0 \
  --wine wine/bin/wine --wineserver wine/bin/wineserver --experimental \
  --source-url https://gitlab.winehq.org/wine/wine \
  --license licenses/Wine-LGPL.txt --metadata-json /path/to/native-metadata.json
```

Output: a flat `<id>-<version>.tar.xz`, `provider.json` and
`package-receipt.json`. Every file is inventoried by relative path, SHA-256 and
executable status, excluding `provider.json` itself. Internal file symlinks are
validated and emitted as ordinary files; directory/absolute/escaping symlinks are
rejected. Tar headers use consistent ownership, timestamps and executable modes.
The receipt records `runtimeExecuted: false` and does not claim source inventory
verification or engine usability.

The manifest matches `EngineProviderManifest`: `schemaVersion`, `id`, `name`,
`version`, `architecture`, `minOS`, `rosettaRequired`, `wineRelativePath`,
`wineserverRelativePath`, `components`, and optional `sourceURL`,
`licenseRelativePaths`, `experimental`, `environment`, `relativeEnvironment`,
`graphicsCapabilities`, `prefixComponents`, `registryEntries`.
`--metadata-json` supplies only those five native integration collections;
environment keys and prefix/registry mappings are validated. Full licenses,
dependency/source metadata and build patches must already be curated into the
provider or separately prepared source distribution. A provider checksum is not
a substitute for those materials.

The offline [native source materials recipe](Release/NATIVE-SOURCE-PROVENANCE.md)
captures available notices, inline attributions, pinned host source archives,
actual isolated sources and build/provider receipt hashes. It explicitly retains
unresolved compiler-runtime/source/license owner gates and never marks source
closure or public release ready.

## Authenticated runtime updates

Supply an independently trusted **raw 32-byte Ed25519 public key**. Private keys
are never generated by this workflow and are not read by the default signing
plan. Do not add them to this repository. On macOS, signing and CLI verification
default to the system CryptoKit implementation through a small Swift helper.
It uses the installed Apple Swift toolchain and needs no installed Python or
OpenSSL dependencies. The helper compiles only during executed signing or
verification, inside temporary scratch with explicit Swift/Clang module caches;
that scratch is removed afterward. Default signing plans perform no compilation,
external commands, private-key reads or writes. They read the explicitly supplied
public key to compute the planned keyID.

CryptoKit signing accepts an unencrypted Ed25519 PKCS8 `PRIVATE KEY` PEM (or
its exact RFC8410 DER form), with a version-0 structure and nested 32-byte seed.
Encrypted keys, other algorithms, optional/trailing DER fields and raw private
seeds are rejected. Public keys remain **exactly 32 raw bytes**; PEM/SPKI public
keys are rejected. The derived public key must match the supplied trusted key
before a signature is written. No Keychain access, key generation or credentials
are part of this helper. See [Apple's signing key API](https://developer.apple.com/documentation/cryptokit/curve25519/signing/privatekey)
and [signature verification API](https://developer.apple.com/documentation/cryptokit/curve25519/signing/publickey/isvalidsignature(_:for:)).

An explicit `--openssl /path/to/openssl` selects the prior OpenSSL backend;
`--backend openssl` selects `openssl` on PATH. Non-macOS hosts default to that
backend. It requires Ed25519 `pkeyutl -rawin` support, which this host's system
LibreSSL lacks. `--backend cryptokit` can also select the macOS backend explicitly.
The key/envelope formats are unchanged across backends.

```sh
python3 Release/update_metadata.py prepare --provider /path/to/package/provider.json \
  --archive /path/to/package/wine-arm64-11.18.tar.xz \
  --url https://updates.example.org/wine-arm64-11.18.tar.xz \
  --issued-at 2026-10-11T12:00:00Z --expires-at 2026-11-11T12:00:00Z \
  --output /path/to/runtime-update-payload.json
python3 Release/update_metadata.py sign --payload /path/to/runtime-update-payload.json \
  --key /path/to/private-key.pem --public-key /path/to/trusted-public-key.raw \
  --output /path/to/runtime-update.json
```

The first command verifies the archive's exact manifest/files/modes and prepares
the unsigned payload. It accepts one complete checksummed gzip or XZ stream,
detected by its bytes, including the native builder's `provider.tar.gz`. Decoding
uses private scratch with a 4 GiB compressed/decoded ceiling, a 512 MiB file
ceiling, bounded extension metadata and a 128 MiB XZ memory ceiling. Sparse
records, global PAX size overrides, trailing compressed data and invalid tar
padding are rejected. Nothing is extracted or executed. The second command
prints a signing plan; only adding `--execute` reads the private key, checks the
key pair, signs and writes the envelope.

The envelope is `{payload, signature, keyID}`. Payload and 64-byte signature are
base64; keyID is SHA-256 of the raw public key. Signed payload fields are exactly
`schemaVersion: 1`, `issuedAt`, `expiresAt`, `provider`, `archiveURL` and
`archiveSHA256`. The app's verifier checks the pinned key, signature and temporal
validity before producing an install request. The metadata's keyID is not itself
a trust source. Configure trusted keys through a deliberate release decision;
do not trust keys downloaded alongside the update. Selecting a previous provider
must remain an explicit rollback operation.

```sh
python3 Release/update_metadata.py verify --metadata /path/to/runtime-update.json \
  --public-key /path/to/trusted-public-key.raw
```

This verifies metadata and its validity window; the installer separately verifies
downloaded archive/component hashes. None of these commands publishes an update.
Automatic application replacement, release hosting and distribution trust-key
provisioning are separate integration and release tasks; do not present them as
verified here.

## Authenticated application candidates

Application updates use the same Ed25519 envelope with a separate application
payload. Prepare it from the final candidate **after** any signing or stapling,
because those steps change the bundle's exact bytes. The metadata binds
`org.gamebridge.GameBridge`, version, numeric build, arm64 architecture, minimum
macOS version, complete companion bundle manifest, archive SHA-256, HTTPS URL,
issue time and expiry. Runtime metadata cannot be used as application metadata.
Unknown fields, including unsubstantiated notarization/signing claims, are
rejected. Preparing and verifying archives checks ZIP paths, ordinary-file modes,
exact inventory and streamed file hashes without extraction or app launch.

```sh
python3 Release/application_update.py prepare \
  --app dist/release/GameBridge.app --archive dist/release/GameBridge.zip \
  --url https://updates.example.org/GameBridge-0.3.0-3.zip \
  --issued-at 2026-10-11T12:00:00Z --expires-at 2026-11-11T12:00:00Z \
  --output /path/to/application-update-payload.json
python3 Release/application_update.py sign \
  --payload /path/to/application-update-payload.json \
  --key /path/to/private-key.pem --public-key /path/to/trusted-app-public-key.raw \
  --output /path/to/application-update.json
python3 Release/application_update.py verify \
  --metadata /path/to/application-update.json \
  --public-key /path/to/trusted-app-public-key.raw \
  --archive /path/to/downloaded/GameBridge-0.3.0-3.zip
```

Signing defaults to a plan; `--execute` is required to access the private key and
create the signed envelope. Verification requires an independently pinned raw
32-byte public key and checks signature, identity and validity window. With
`--archive`, it additionally binds the downloaded ZIP and exact bundle contents
to that authenticated metadata; without it, `archiveVerified` remains false.
Application metadata is limited to ordinary release packages under 1 GiB total
expanded size and 512 MiB per file. It carries no Developer ID/notarization
status and does not verify Apple signing during archive inspection.

The manual candidate route is: verify metadata and downloaded ZIP with the
independently trusted key, compare version/build against the installed version
and reject an unintended downgrade, then extract to a new review directory.
Run `validate_artifact.py` there with the companion and `--verify-signature`.
Inspect Developer ID identity and Gatekeeper/notarization evidence separately
when required for distribution; an Ed25519 update signature or ad-hoc code
signature does not establish those properties. App replacement happens only as
an explicit manual decision after that review. These tools do not download,
extract, install, replace the running app or publish any candidate. Automatic
rollback/replay persistence for application replacement remains outside this
manual route; expiry alone does not prevent installing an older signed version.

Synthetic tooling tests cover wrong application identity/version, stale and
future metadata, altered bundle/ZIP contents, extra traversal members, default
signing plans and Ed25519 payload tampering with a public RFC test-vector key.
On macOS, the real signing fixtures use CryptoKit without an OpenSSL availability
skip. Coverage includes verification of the published RFC8032 empty-message
signature and validity of newly generated signatures, runtime and
application envelope round trips, payload tampering, wrong trusted/signing keys,
strict key encoding and plans with no private-key or compiler/scratch access.
The test key is fixture data and must never be configured as a release trust key.
During local validation, two CryptoKit signatures of the same empty message and
test key differed, and both verified. This is an observation of this host, not a
claim about the algorithm's implementation. The workflow does not promise
deterministic signature/envelope bytes.
The OpenSSL override is tested as a side-effect-free plan here; actual OpenSSL
signing interoperability still requires a capable OpenSSL host. Synthetic
CryptoKit signing does not establish release-key custody, Developer ID signing,
notarization, hosting or publication readiness.

## Developer ID and notarization

```sh
python3 Release/sign_release.py --app dist/release/GameBridge.app \
  --output dist/developer-id --identity "Developer ID Application: OWNER (TEAM)"
```

The default prints the proposed commands without using the signing identity or
contacting Apple. Adding `--execute` signs a copy with Developer ID, timestamp and
hardened runtime, verifies both executables, then packages/promotes the candidate.
Adding `--notary-profile EXISTING_KEYCHAIN_PROFILE` includes Apple's submission,
stapling/validation and Gatekeeper assessment in that same explicit execute step.
It repackages the stapled app so the final companion inventory matches the actual
bytes. No credentials are embedded in arguments or files and no publication is
performed. Source/output paths are canonicalized before any writes. Output
directories inside the source app and output app paths containing the source
are rejected, preventing recursive staging or replacement of the input.
Source input remains untouched on failure.

The GUI does not require JIT or restricted cross-architecture entitlements.
Native runtime binaries need their own reviewed signing/entitlement policy,
appropriate Apple capability approval when required, and post-signing component
hashes. The GUI pipeline deliberately does not silently apply prototype native
entitlements to runtime binaries. Its signing/notarization success would not
establish native runtime eligibility.

See [Apple's notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).
The installed Xcode `stapler(1)` manual confirms that re-signing invalidates an
existing ticket and that stapling occurs after Developer ID notarization.

## Remaining release decisions

`Release/distribution-inventory.json` intentionally has `releaseReady: false`.
The app owner must choose its license, and the exact native runtime dependency
closure requires full licenses/notices, source/build/patch inventory and real
validation. Existing prototype notice snippets are incomplete for runtime
redistribution. Developer ID/Keychain credentials, native signing capability,
supported-Mac acceptance and release hosting/trust keys are external dependencies.
These tools prepare concrete candidates; they do not assert that those decisions
or external operations have been completed. Public release requires a separate
explicit instruction after final acceptance.
