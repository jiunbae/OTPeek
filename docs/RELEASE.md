# Releasing OTPeek

Distribution guide for the App Store, the Microsoft Store, and the CLI. Gitea CI
checks advisories, tests the Rust workspace, and builds the Apple apps on pushes
to `main`. GitHub Actions contains the Windows CI and CLI release workflows.

> **Accounts & secrets you must supply** — none of these live in the repo:
> - Apple Developer Program membership (Team `728FW73BS8`) + App Store Connect app record
> - Apple Distribution and Mac Installer Distribution certificates, plus the four
>   App Store provisioning profiles named in `apple/project.yml` (signing is manual)
> - Microsoft Partner Center registration + a reserved app identity
> - A code-signing certificate for sideloaded MSIX (Store submissions are re-signed by MS)

---

## Versioning

The Apple apps, Windows package, and CLI have independent release versions.
Keep the CLI version and its GitHub release tag in sync.

| Surface | Where | Field |
|---------|-------|-------|
| Apple (app + widget) | `apple/project.yml` | `MARKETING_VERSION`, `CURRENT_PROJECT_VERSION` |
| Windows | `windows/Otpeek.App/Package.appxmanifest` | `<Identity Version="x.y.z.0">` |
| Rust core / CLI | `core/Cargo.toml` (`workspace.package.version`) | `version` |

The App Store rejects a build whose extension `CFBundleShortVersionString` differs
from the parent app — bump the app and widget together.

---

## Apple — App Store (macOS & iOS)

Requires an **Apple Silicon Mac** and **full Xcode 15+**. Install the Rust
targets for universal macOS, iOS device, and arm64 iOS simulator builds.

1. **Build the Rust core & regenerate the project**
   ```bash
   rustup target add aarch64-apple-darwin x86_64-apple-darwin \
     aarch64-apple-ios aarch64-apple-ios-sim
   apple/scripts/build-core.sh --require-all-targets
   (cd apple && xcodegen generate)
   ```

2. **Archive** (repeat per scheme: `Otpeek-macOS`, `Otpeek-iOS`). Signing is manual:
   `apple/project.yml` sets `Apple Distribution` and a named App Store profile for the
   app and widget on each platform, so those profiles must be installed. Run `umask 022`
   first (see pitfalls). If the identity is in a separate keychain, pass
   `OTHER_CODE_SIGN_FLAGS="--keychain <path>"`.
   ```bash
   umask 022
   xcodebuild -project apple/Otpeek.xcodeproj \
     -scheme Otpeek-macOS -configuration Release -destination 'generic/platform=macOS' \
     -archivePath build/Otpeek-macOS.xcarchive archive
   ```
   (For `Otpeek-iOS` use `-destination 'generic/platform=iOS'`.)

3. **Export & upload** with the platform's committed export options,
   [`apple/ExportOptions-macOS.plist`](../apple/ExportOptions-macOS.plist) or
   [`apple/ExportOptions-iOS.plist`](../apple/ExportOptions-iOS.plist). They use the same
   profile names as `project.yml`; the macOS one also signs the `.pkg` with the
   "3rd Party Mac Developer Installer" identity (Apple's portal calls the certificate
   "Mac Installer Distribution").
   ```bash
   xcodebuild -exportArchive \
     -archivePath build/Otpeek-macOS.xcarchive \
     -exportOptionsPlist apple/ExportOptions-macOS.plist \
     -exportPath build/export
   xcrun altool --upload-app -f build/export/*.pkg -t macos \
     --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"   # or use Transporter
   ```
   (iOS exports an `.ipa`; use `-t ios`.)

4. **App Store Connect**: attach the build, fill the listing (below), submit for review.

### Pre-submission checklist
- [ ] `PrivacyInfo.xcprivacy` is accurate — we ship it declaring **no data collection**,
      no tracking, and the UserDefaults + file-timestamp required-reason APIs. Re-audit
      against the [Apple required-reason API list](https://developer.apple.com/documentation/bundleresources/privacy_manifest_files)
      if you add dependencies. A matching manifest should also cover the widget extension.
- [ ] Entitlements: App Sandbox + Hardened Runtime are on; keychain group, app group
      `group.com.otpeek.app`, and the `iCloud.com.otpeek.app` CloudKit container exist on the team.
- [ ] `ITSAppUsesNonExemptEncryption = false` is set (it is) — standard crypto only.
- [ ] Screenshots for every required device class.
- [ ] `CURRENT_PROJECT_VERSION` is higher than every build already uploaded for this
      version. App Store Connect rejects a duplicate build number. Once a version is
      released, its train is closed, so the next upload also needs a new `MARKETING_VERSION`.
- [ ] Widget changes pass `apple/scripts/widget-archive-check.sh` (docs/TESTING.md).
      An oversized timeline leaves the widget as a placeholder, and the Mac fails first.

### Signing from a temporary keychain

To keep release identities out of the login keychain, import them into a
temporary keychain for the release and delete it afterwards. Export finds
identities only through the keychain search list.
```bash
security create-keychain -p "$KC_PW" "$KC"
security unlock-keychain -p "$KC_PW" "$KC"
security import dist.p12 -k "$KC" -P "$P12_PW" -T /usr/bin/codesign -T /usr/bin/productbuild
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PW" "$KC"
# right before archive and export: put it first, keep the existing entries
# (word splitting assumes keychain paths without spaces, which is the usual case)
security list-keychains -d user -s "$KC" $(security list-keychains -d user | tr -d ' "')
# afterwards: remove only this keychain from the list, then delete it
security list-keychains -d user -s $(security list-keychains -d user | tr -d ' "' | grep -vxF "$KC")
security delete-keychain "$KC"
```
The installer identity can live in a second temporary keychain handled the same way.

### Known pitfalls

| Symptom | Cause | Fix |
|---|---|---|
| macOS upload rejected with error 90255 (invalid file permissions) | In the 1.1.1 release the archive was built under `umask 077`, so the `.pkg` held files only their owner could read | Run `umask 022` before building and exporting |
| Export fails with `errSecInternalComponent` | Common causes: a locked keychain, a missing partition list, or (in the 1.1.1 release) another process rewriting the search list mid-build | Unlock and set the partition list as above; re-add the keychain right before export |
| Submission refused: `ageRatingDeclarations` missing `socialMedia` | Apple added required age-rating questions | Answer them on the editable app info (App Store Connect → App Information → Age Rating, or the `appInfos/{id}/ageRatingDeclaration` API). OTPeek has no social features, so "No" |
| Submission needs "What's New" | A new version starts with empty release notes in each locale | Fill `whatsNew` for every locale (en-US, ko) before submitting |
| Mac widget asks for keychain access, or shows "No Account" | Builds before the data protection keychain change kept the vault master key (VMK) in the file-based login keychain, whose per-item access list names only the app that wrote it | Fixed: the key now lives in the data protection keychain under the shared access group, and the app moves an old item on first launch. Until the app has run once after the update, the widget shows no codes; from 1.1.3 it says "Locked / Open OTPeek to unlock" instead of "No Account" |
| Archive or export fails with an ambiguous "Apple Distribution" identity | The Mac Installer keychain kept in Vault (from the Calex release) also holds an older Apple Distribution certificate. The OTPeek App Store profiles name the certificate in the Vault item "Apple Distribution (Jiun Bae)" | Archive with only that certificate's keychain on the search list, and for the macOS export pass its SHA-1 as `signingCertificate` in a copy of the export options (1.1.2). On 2026-12-09 the older identity (SHA-1 EA17201F…) was removed from the Vault keychain attachment; the previous attachment stays in the item as its backup |
| Mac desktop widget stays a placeholder on a development Mac, NotificationCenter logs `bundleStubNotSupported` | LaunchServices still registers old or deleted development copies of OTPeek.app | `lsregister -u` each stale app and `.appex` path, `lsregister -f /Applications/OTPeek.app`, then `pluginkit -e use -i com.otpeek.app.widget` (see below) |

`lsregister` lives at
`/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister`;
`lsregister -dump | grep -iE 'path:.*OTPeek\.app'` lists the registered copies. Leave
`/Applications/OTPeek.app` and the App Store placeholder under `Daemon Containers` alone.

---

## Windows — Microsoft Store (MSIX)

Requires VS 2022 (.NET Desktop + Windows App SDK), .NET 8 SDK, Rust + MSVC target.

1. **Reserve the identity** in Partner Center, then paste the values it gives you into
   `windows/Otpeek.App/Package.appxmanifest` (the committed values are placeholders):
   ```xml
   <Identity Name="<PartnerCenter-Name>" Publisher="<PartnerCenter-Publisher-CN>" Version="1.0.1.0" />
   <Properties><PublisherDisplayName><Your seller name></PublisherDisplayName></Properties>
   ```
   Also replace the placeholder `mp:PhoneIdentity PhoneProductId` GUID.

2. **Package for the Store** (unsigned upload bundle; the Store re-signs):
   ```powershell
   ./windows/scripts/package-msix.ps1 -Mode Store -Platforms x64,arm64
   ```
   → produces a `.msixupload` under `windows/Otpeek.App/AppPackages/`.

3. **Submit** the `.msixupload` in Partner Center → fill the listing (below) → submit.

MSIX packages are self-contained: the app and the widget host run on the .NET runtime
in the package root, because neither the Store nor `Add-AppxPackage` installs the
.NET Desktop Runtime. Before signing, run
`./windows/scripts/check-msix-runtime.ps1 -Bundle <path>.msixbundle`. It fails on a
framework-dependent bundle, such as the 2.0.1 release and the first 2.1.0 staging
build, which stop at the ".NET Desktop Runtime required" dialog on a clean Windows install.

### Sideload / direct-install build
```powershell
./windows/scripts/package-msix.ps1 -Mode Sideload -Platforms x64 `
    -CertPath .\otpeek.pfx -CertPassword (Read-Host -AsSecureString)
```
To keep a non-exportable private key in the current-user certificate store, pass
`-CertThumbprint <thumbprint>` instead of `-CertPath`.

Install the resulting `.msix` with `Add-AppxPackage`. The `.otpvault` file
association and the widget provider register only from an installed MSIX, not from
an unpackaged `dotnet run`.

GitHub sideload releases include the signed bundle, its public `.cer`, and
`Install-OTPeek.ps1`. The installer verifies that the package signer matches that
certificate before requesting UAC approval to trust it under
`Cert:\LocalMachine\TrustedPeople`. Only that certificate import runs elevated; the package
is then registered in the original session, so a standard user who gets an administrator's
approval still installs OTPeek for their own account. The signing private key must never be
included in release artifacts.

Windows 2.1.0 is signed with the v2.0.1 key and an RFC 3161 timestamp; see
[the signing decision brief](windows/SIGNING_DECISION.md). Windows releases use `windows-v*` tags,
because `v*` tags build the CLI, and must be published with `--latest=false`: the CLI installer
downloads from the latest release.

For local widget and shell-integration testing without creating a signing certificate,
enable Windows Developer Mode and register the loose package:

```powershell
./windows/scripts/package-msix.ps1 -Mode Dev -Platforms x64
```

This mode is for development only. Store and sideload releases still use the signing and
identity flows above.

---

## CLI (Linux / macOS)

Prebuilt binaries are published to **GitHub Releases** by
[`.github/workflows/release-cli.yml`](../.github/workflows/release-cli.yml), which
builds `otpeek` on native runners for four targets — `x86_64`/`aarch64` ×
`unknown-linux-gnu`/`apple-darwin` — and attaches a `.tar.gz` + `.sha256` for each,
plus `install.sh`.

**Cut a release:**

```bash
# 1. bump core/Cargo.toml workspace.package.version to match the tag, land it on main
# 2. tag and push — this triggers the release workflow
git tag v2.0.0
git push origin v2.0.0
```

The workflow stops if the tag does not match the workspace version, runs the Rust
tests, builds every target, and only then publishes the `v2.0.0` Release with all of
its assets. Any `v*` tag starts it, so give a Windows release another tag prefix, such
as `windows-v2.1.0`, and publish it with `--latest=false`: `install.sh` reads the
latest release. If a run fails before publishing, run it again from the Actions tab
("Run workflow" → enter the tag). For a release that is already public, a run only adds
the files that are missing and never replaces one; to change a public build, release a
new version. Once assets exist, the one-liner works:

```bash
curl -fsSL https://raw.githubusercontent.com/jiunbae/OTPeek/main/install.sh | sh
```

Linux runtime deps: `libdbus-1` (keystore), `libgcc_s` and glibc 2.34 or newer.
Headless boxes may need `libdbus-1-3`.

**Build from source** instead:

```bash
cd core
cargo build -p otpeek-cli --release
# distribute target/release/otpeek — or `cargo install --path crates/otpeek-cli`
```

---

## Deep links (`otpeek://`)

Both apps register the custom scheme (Apple `CFBundleURLTypes`, Windows
`windows.protocol`). Supported forms:

| URL | Action |
|-----|--------|
| `otpeek://` | Open / foreground the app |
| `otpeek://totp/GitHub:me?secret=…&issuer=GitHub` | Add an account (an `otpauth://` URI with the scheme swapped) |
| `otpeek://hotp/…` | Add a counter-based account |
| `otpeek://add?uri=<url-encoded otpauth:// URI>` | Add the wrapped account |

The Apple and Windows apps show the account and ask before adding it, because any web page
can open such a link. `add?uri=` accepts only a single `otpauth://` account.

The account is added only when the vault is unlocked. The **standard `otpauth://`
scheme is deliberately NOT re-branded** — it is the industry Key URI format emitted
by every 2FA provider's QR code and must keep working across all apps.

---

## Store listing copy

Reuse verbatim across stores; trim to each store's length limits.

**Name:** `OTPeek`
**Subtitle / short description:** `2FA codes at a glance — copy in one tap`

**Description:**
> OTPeek keeps your two-factor codes one glance away. A native widget on your Home
> Screen, desktop, and menu bar shows your OTP codes without opening the app — glance,
> tap, copy, done.
>
> • TOTP & HOTP (RFC 6238 / 4226), 6–8 digits, SHA-1/256/512
> • Home-screen / desktop widgets on every platform
> • End-to-end-encrypted vault (AES-256-GCM); your secrets never leave your devices in the clear
> • Sync via iCloud or any WebDAV server — the server only ever stores ciphertext
> • Import by QR scan, screenshot, image, or Google Authenticator export
> • Encrypted `.otpvault` backup & restore
>
> No accounts. No ads. No tracking. Your codes are yours.

**Keywords:** `2FA, OTP, authenticator, TOTP, two-factor, verification code, widget, MFA`

**Privacy:** Collects no data. Link a privacy policy stating the same before submission.
