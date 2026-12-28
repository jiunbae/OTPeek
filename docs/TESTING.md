# Platform Test Guide (v2 migration)

How to verify the shared-Rust-core migration on each platform. The Rust side is
already fully verified by CI-style tests; the platform shells need the checks
below. Work top-to-bottom per platform — each section starts with build
verification, then a functional pass.

## 0. Rust core & CLI (macOS or Linux — already verified, quick re-check)

```bash
cd core
cargo test --workspace        # expect: 77 tests, 0 failures
cargo build -p otpeek-cli --release
```

Functional smoke (isolated vault; no keyring/prompt needed):

```bash
export OTPEEK_VAULT=/tmp/otp-test/vault.otpvault
export OTPEEK_VAULT_PASSWORD='test-master-pw'
OTP=core/target/release/otpeek

$OTP init
$OTP add 'otpauth://totp/GitHub:me@example.com?secret=JBSWY3DPEHPK3PXP&issuer=GitHub'
$OTP list
$OTP code github            # 6-digit code
$OTP code github --watch    # live countdown; Ctrl-C to exit
OTPEEK_BACKUP_PASSWORD='bk-pw' $OTP export /tmp/otp-test/backup.otpvault
$OTP rm github --yes
OTPEEK_BACKUP_PASSWORD='bk-pw' $OTP import /tmp/otp-test/backup.otpvault --merge   # resurrects
```

Real-world (keyring) mode: unset both env vars, run `otpeek init` — it prompts for
a master password and stores the vault key in the OS keystore (macOS Keychain /
Secret Service). Subsequent commands must NOT prompt.

WebDAV sync (needs a WebDAV server, e.g. Nextcloud):

```bash
$OTP sync setup webdav https://host/remote.php/dav/files/you/otpeek-vault.otpvault --user you
$OTP sync now               # first push
# second machine: otpeek restore <same-url> --user you → enter both passwords → otpeek list
```

## 1. macOS / iOS

Use an Apple Silicon Mac with full Xcode 15+ selected and XcodeGen installed.

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin \
  aarch64-apple-ios aarch64-apple-ios-sim
apple/scripts/build-core.sh --require-all-targets
cd apple && xcodegen generate
xcodebuild -project Otpeek.xcodeproj -scheme Otpeek-macOS build CODE_SIGNING_ALLOWED=NO
```

- [x] `build-core.sh` produces `Frameworks/OtpeekCore.xcframework` with universal
      macOS, iOS device, and arm64 iOS simulator libraries, plus Swift bindings.
- [x] The macOS scheme builds. The iOS scheme builds for device and arm64 simulator.
- [x] First launch (fresh): onboarding asks to create a master password; app opens empty
- [ ] First launch (upgrade from v1 data): migration screen appears, all legacy
      accounts survive with correct codes; legacy UserDefaults key renamed `migrated_*`
      (no distributed Apple build had v1 data to migrate; see below)
- [x] Add account by QR image and by manual entry; codes match another authenticator
      (macOS; iOS manual entry too)
- [ ] Add account by QR camera scan (iOS; needs a real QR in front of the test phone)
- [x] Kill & relaunch: NO password prompt (VMK from Keychain)
- [x] Widget shows codes and updates across periods; add/delete in app reflects
      in widget without relaunch (iOS and macOS)
- [x] Menu bar popup works; click-to-copy works
- [x] Backup export → file; import on a clean install restores accounts. Export asks for
      the backup password twice and keeps Export disabled until both match (#42; checked
      on an iOS simulator with a temporary XCUITest, 2026-12-07)
- [x] File association: double-click a `.otpvault` in Finder → app opens the
      import dialog; opening a file on a FRESH install routes to restore; the app
      keeps one main window (#55)
- [ ] AirDrop the file from iPhone → import dialog; export offers the share sheet
      (needs a person with both devices)
- [ ] iCloud sync (needs signing team + CloudKit container `iCloud.com.otpeek.app`
      provisioned in the developer portal): enable on device A, add account,
      sync; device B "Restore from iCloud" with master password → same accounts;
      edit on both sides → newest edit wins after both sync
- [x] Keychain access group matches your team prefix (widget can read the VMK —
      if the widget shows an unlock error, reconcile the access-group string in
      both entitlements files with your Team ID). On macOS this needed the data
      protection keychain; see the macOS run below

Checked on the iOS simulator only (macOS not run) on 2026-12-08 (main fff6bd4, Debug, ad-hoc signed) with a
temporary XCUITest on an erased simulator. Expected codes came from an independent HMAC
implementation at the second the screen was read:

- Fresh launch showed **Welcome** with **Create Master Password**. **Create Vault** stayed
  disabled until both fields held the same 8+ character password, and the vault opened to
  "No Accounts Yet".
- Manual entry with a lowercase, space-separated secret (`jbsw y3dp ehpk 3pxp`) listed
  "Manual / qa-manual" with the right code (164 389). After the app was terminated and
  launched again it opened straight to the list, without a password prompt.
- Opening a CLI backup (`.otpvault`) on a fresh install opened **Restore Vault** with the file
  already selected. With the backup password it restored all three accounts with the right
  codes (TOTP SHA1, TOTP SHA256 with 8 digits, HOTP at counter 7), and a relaunch needed no
  password. The export half of the backup item is the iOS export that the CLI and Windows
  imported (§3).
- Widget: after `widget-archive-check.sh` (both archives within budget), a temporary test in
  the WidgetCheck runner read the medium and large OTP List widgets. All six codes matched the
  expected values, changed at the 30 s boundary while the 60 s Slack code held, and an
  account added in the app ("Aardvark", sorted first) appeared in both widgets, then left
  them when it was deleted from the list's context menu, with no relaunch. Installing a
  different build of the app over the widget-check simulator removes its widgets, so run such
  tests from the WidgetCheck project, which does not reinstall OTPeek.
- Not run: the QR camera (the iOS scanner is camera-only, so it needs a real QR in front of
  the test phone). The macOS items ran later in a VM (below).

The macOS app was checked on 2026-12-08 in the shared `macos-test` VM (tart on a separate Mac,
macOS 26.6.2), not on a Mac with a real vault. Debug builds were signed in the VM with a Mac
Development certificate and profiles for the VM's device ID, so the keychain access group
and App Group entitlements were the real ones:

- Finder: opening a CLI backup on a fresh install opened **Restore Vault** with the file
  selected and restored the right codes. With a vault, revealing a Windows backup in Finder
  and pressing ⌘O opened **Import Backup**; a wrong password showed "Incorrect password.
  Please try again.", the right one imported 8 accounts (folder and favorite kept).
- Every `otpeek://` link or `.otpvault` file opened while the app ran added another main
  window (four after three opens, all restored on the next launch). Fixed in #55: the window
  count stayed at one for links, files, a cold launch by file, and a file opened after the
  last window was closed.
- Menu bar: the popup listed favorites and all accounts with the same codes as the main
  window; clicking Dropbox showed a check mark and `pbpaste` returned the code shown
  (659580); search narrowed the list to Slack; right-click offered Open OTPeek, Settings and
  Quit.
- Desktop widget: with the shipped key storage the widget showed "No Account", or asked for
  the login keychain password on every refresh after the app had been re-signed. macOS put the
  VMK in the file-based login keychain, whose items only the creating app reads freely. The
  key now lives in the data protection keychain under the shared access group, and the app
  moves an existing login keychain item on first launch. After that move both OTP Quick
  sizes showed Microsoft's code without a prompt, changed at the 30 s boundary
  (820 331 → 921 202), and matched the menu bar popup; a relaunch opened without a password.
- A test build that deleted the old item by service and account lost the key: that delete
  also removes the data protection copy. The shipped migration deletes the old item by its
  persistent reference only after the new copy is written.
- Running the app binary straight from SSH cannot write the login keychain
  (`errSecInteractionNotAllowed`), so start the app with `open` when testing key storage.

A second macOS run on 2026-12-08 (main 814ca04, same VM recloned from golden, Debug signed
with the VM profile) closed the remaining checks that need no person. Expected codes came from
an independent HMAC implementation at the second each screen was read:

- Builds: `build-core.sh --require-all-targets` produced the XCFramework with macOS
  (arm64 + x86_64), iOS device (arm64) and iOS simulator (arm64) slices and the Swift
  bindings; Otpeek-macOS, Otpeek-iOS (device) and Otpeek-iOS (simulator) built with
  `CODE_SIGNING_ALLOWED=NO`.
- Manual entry with a lowercase, space-separated secret (`gezd gnbv gy3t qojq`) listed
  "Beta / mac-manual" with the right code (423 634).
- **Import QR Image → Paste from Clipboard** with a generated QR for an SHA256, 8-digit
  `otpauth://` URI showed "QR Code Detected", and **Add Account** listed "Alpha / mac-qr" with
  the right code (9571 3860).
- OTP Quick (medium) widget, with the app running in the background: it showed Alpha with the
  right code; marking Beta a favorite switched it to Beta and deleting Beta switched it to
  Aardvark, each within 10 s; an account added by `otpeek://` link (AAA) appeared within
  12 s with the right code (131 308). The first link-added account (Aardvark) did not appear
  within 12 s and only showed after the next change, so WidgetKit may hold an early reload.

Update from 1.1.1 to 1.1.2 on macOS, checked on 2026-12-08 in the macos-test VM. TestFlight
builds need an Apple ID, so the VM ran Debug builds of the same sources (e3ac4b4 as 1.1.1 (31),
4cb990f as 1.1.2 (32)) signed with its development profile:

- 1.1.1: a new vault with two accounts reopened without a password after a relaunch, with the
  key in the login keychain. Adding the OTP Quick widget raised "OTPeek Widget wants to use your
  confidential information stored in com.otpeek" again and again; after Deny the widget showed
  "No Account".
- After replacing the app with 1.1.2 and launching it once, the login keychain item was gone
  and the second launch opened without a password. One more prompt appeared during the swap,
  opened before the 1.1.2 widget process started, so it came from the 1.1.1 widget. After it
  was dismissed and an account was added, the widget showed the new account's code
  (848 270, then 571 275 after the 30 s boundary, both matching an independent HMAC
  implementation) and no further prompt appeared.
- Widget locked state, checked the same way on 2026-12-08 with a Debug build of
  `fix/apple-widget-locked-state`: after replacing a 1.1.1 vault (key in the login keychain)
  with the new build and not launching the app, a newly added OTP Quick widget showed
  "Locked / Open OTPeek to unlock" and raised no keychain prompt. One app launch moved the key
  and the widget then showed QA Second's code. The 1.1.1 widget's keychain dialog ignores
  synthetic clicks; ending SecurityAgent (`sudo kill -9`) dismissed it.
- OTP Code widget account choice across a locked period, checked on 2026-12-09 on the iOS
  simulator (iOS 26, main 760945e, Debug) with a temporary XCUITest. The widget's Account
  picker listed all six accounts and Twitter was chosen. After `simctl keychain reset` and an
  app launch, the OTP Code and OTP List widgets showed the locked state, and the picker still
  read Twitter. After unlocking with the master password, the widget showed Twitter's code
  again, so the choice survives.
- While locked, tapping the Account value opens nothing. Throwing an error from
  `suggestedEntities` and returning an empty titled `IntentItemSection` were both tried, and
  iOS 26 showed neither, so the code was left as is. A placeholder "locked" entry would show
  up but, if chosen, would leave the widget without an account after unlocking.

The v1 upgrade item has no distributed users to protect. The Apple apps before the Rust
core (a .NET MAUI app from 2026-01-01, then the native `com.otpauthenticator.app` from
2026-01-03) have no signing team, release tooling or tags in the history; TestFlight and the
App Store started in July with the Rust-core app under `com.otpeek.app`, released as 1.0. The
native v1 kept accounts in the `group.com.otpauthenticator` defaults domain without an App
Group entitlement, which the sandboxed current apps cannot read (on iOS it belongs to another
app's container; on macOS a sandboxed app's suite resolves inside its own container), so
`createVaultAndMigrate` only finds v1-format data in the current app's own domains. Data from
a locally built v1 would have to be moved by hand, for example by re-adding the accounts.

### Widget timeline archive size

WidgetKit rejects a timeline whose archive is too large ("too large timeline
archive" in the `chronod` log), and the widget stays a redacted placeholder. The
Mac desktop archives the same timeline about 3x larger than iOS, and it
rejected 12.8MB while 5.6MB passed (#25), so iOS archives are held to a 3.5MB
budget. Run this after any change to widget views, entry counts, or icons:

```bash
apple/scripts/widget-archive-check.sh
```

It erases and reuses one simulator (`otpeek-widget-check`), installs a Debug
build, creates a vault with six accounts, adds the OTP List widget in medium
and large sizes, restarts the simulator, and fails if an archive is over budget
or rejected. It shuts the simulator down at the end. Reference sizes (iOS 27 simulator, 2026-12):
medium 1.90MB, large 2.46MB.

Options: `WIDGET_ARCHIVE_BUDGET_BYTES`, `WIDGET_CHECK_SIZES` (`medium,large`),
`WIDGET_CHECK_DEVICE_TYPE` (`iPhone 17`, used only when the simulator is first
created), and `WIDGET_CHECK_KEEP=1` to leave the simulator booted.

While the widget gallery shows a live preview of a size that is already on the
Home Screen, that size's archive temporarily doubles (medium 3.72MB, large
4.83MB on iOS) until a reload about five minutes later. The script restarts the
simulator after adding the widgets so it measures the steady state. macOS keeps
gallery previews as separate snapshots, so its archive does not grow (#26), and
the doubled iOS sizes stay below the 6.4MB that iOS accepted in steady state.

### Add and edit forms

`AddAccountUITests` and `EditAccountUITests` in `apple/WidgetCheck` check that the forms say why
"Add" or "Save" is disabled. They need OTPeek installed on a simulator with no vault yet, or one
whose vault is unlocked:

```bash
cd apple/WidgetCheck && xcodegen generate
xcodebuild test -project WidgetCheck.xcodeproj -scheme WidgetCheckUITests \
  -only-testing:WidgetCheckUITests/AddAccountUITests \
  -only-testing:WidgetCheckUITests/EditAccountUITests -destination 'id=<simulator>'
```

`OnboardingUITests` checks the same for "Create Vault" on the first screen, and that the button can
be reached with the largest text size. It needs a simulator with **no** vault, so run it before the
two above, which create one.

Three of the add tests check that iOS does not offer to save the secret as a password. They look
for the system's "Not Now" button, so they mean something only on a simulator in English that
makes the offer at all. When you change how the form closes, first run them against `7f77c4e`,
from before the fix, on the same simulator: all three must fail there.

## 2. Windows

Prereqs: VS 2022 (.NET Desktop + Windows App SDK), .NET 8 SDK, Rust MSVC:

```powershell
rustup target add x86_64-pc-windows-msvc
dotnet restore Otpeek.Windows.sln
dotnet build windows/Otpeek.App/Otpeek.App.csproj -p:Platform=x64
```

The unpackaged x64 app is also compiled on every pull request by the Windows CI job.
MSIX packaging, Widget COM registration, and runtime behavior still require a Windows
11 machine and the manual checks below.

Before testing Start-menu identity, protocols, file associations, or the widget, register
the development package (Developer Mode must be enabled):

```powershell
./windows/scripts/package-msix.ps1 -Mode Dev -Platforms x64
Get-AppxPackage -Name Otpeek
```

Launching `Otpeek.exe` directly is not a substitute: the Widget Host discovers the COM
provider only from the installed package manifest. If registration fails with `0x80070005`
against an orphan below `WindowsApps\Deleted`, restart Windows and retry before changing
the OTPeek manifest or certificate identity.

Verified on a Windows 11 x64 workstation on 2026-07-18:

- `dotnet build windows/Otpeek.App/Otpeek.App.csproj -c Release -p:Platform=x64`
  completed with 0 errors and staged `otpeek_ffi.dll` beside the app.
- `dotnet build windows/Otpeek.Widget/Otpeek.Widget.csproj -c Release -p:Platform=x64`
  completed with 0 errors and staged the same native library beside the widget provider.
- The final unsigned x64 MSIX bundle completed with 0 errors. Unpacking it confirmed the
  app and widget executables, native Rust DLL, responsive widget template, COM/widget
  manifest registration, and light/dark icon and preview assets.
- `Otpeek.Widget.exe --diagnostics` exited 0, and cross-process COM activation returned
  the WinRT provider while the server remained alive. The installed provider read the real
  20-account vault and reported `visibleEntryCount=8, iconEntryCount=7`; the unsupported or
  missing icon used the initial fallback.
- All 6 `Otpeek.Core.Tests` tests and all 77 shared Rust workspace tests passed on Windows.
- The Release app reached its main window and remained responsive in the logged-in desktop
  session; the startup smoke test covered account-editor XAML construction, first-page
  navigation, title-bar branding, initial empty/locked state, and the first-run password
  dialog.
- The orphaned legacy `OtpAuthenticator` directory was removed and the Dev package was
  registered from `%LOCALAPPDATA%\Otpeek.DevPackage`. `Get-AppxPackage -Name Otpeek`
  reports `Status=Ok`; the installed manifest contains the widget extension and matching
  COM class, and the WidgetService process was restarted. Complete the visual Widget Board
  checks below in the logged-in desktop session.
- After replacing or re-registering the loose Dev package, restart both `Widgets.exe` and
  `WidgetService.exe` before reopening the board. A host process that predates registration
  can retain a stale app-extension catalog and hide OTPeek even though the package reports
  `Status=Ok`.
- The branded multi-resolution `app.ico` is used by the tray icon. Left-click opens the rich
  WinUI surface with cached favicons and a one-second countdown. Right-click uses the native
  Win32 menu for immediate response; it is rebuilt from the already-open vault on every open,
  displays an ellipsized label plus right-aligned OTP and remaining time, and does not create a
  Window or timer. Selecting an account forces one final fresh generation before copying.
- Three non-fatal `MSB3277` reference warnings remain because
  `ZXing.Net.Bindings.Windows.Compatibility 0.16.14` requires
  `System.Drawing.Common 9.0.10` while the application targets .NET 8.

- [x] Interop project's MSBuild target runs cargo and stages `otpeek_ffi.dll` into
      the App output dir (check `bin/x64/Debug/.../otpeek_ffi.dll` exists)
- [ ] If bindings drift from otpeek-ffi: re-run `windows/scripts/generate-bindings.ps1`
- [x] App launches; `[DllImport("otpeek_ffi")]` resolves (no DllNotFoundException)
- [x] Fresh start: master-password creation dialog → empty list (a mismatched confirmation
      shows "Passwords do not match.")
- [x] Upgrade path: with a v1 (OtpAuthenticator) profile (`%LOCALAPPDATA%\OtpAuthenticator\`
      `accounts.dat` + `folders.dat`, secrets in PasswordVault `OtpAuthenticator`), creating the
      master password migrates the accounts into their folders and renames the files `.migrated`
- [x] Add via QR (screen capture + image file) and manual entry; codes correct
- [x] Restart: no password prompt (VMK via DPAPI `vmk.bin`)
- [x] Tray popup, click-to-copy, folders, favorites
- [x] Backup export/import (v2), legacy v1 `.otpbackup` import
- [x] `otpeek://totp/…` adds the account both when OTPeek is closed and when it is already
      running (20 links in a row while running, all added, one process)
- [x] File association (after MSIX deploy): double-click a `.otpvault` in
      Explorer → app opens the import dialog (wrong password → friendly retry);
      opening a file on a FRESH install routes to restore; double-click while
      the app is already running doesn't spawn a broken second instance
- [x] WebDAV settings section: configure server → Sync Now → vault file appears
      on the server; second machine syncs the same accounts
- [x] Foreign-trait check: WebDAV sync with a WRONG password shows an auth error
      (exception marshalling through the FFI, not a crash)
- [x] Widget (Win11 widgets board) can be added after the Dev/MSIX package is registered
- [x] Widget small size shows one compact code; tapping it copies (green "Copied" for 2 s) and
      a `< Prev · n / m · Next >` row inside the card switches accounts, with no clipped progress
      or Refresh footer; medium shows up to five and large shows up to eight live codes;
      clicking any row copies that account's fresh code
- [x] Widget rows show cached issuer favicons when available and fall back to initials only
      for missing or unsupported images; no instructional/count summary consumes row space
- [x] Tray uses the branded shield icon; left-click opens the rich live surface with favicon
      fallbacks and a one-second countdown, while right-click immediately opens a native menu
      with ellipsized labels and right-aligned OTP plus remaining time; reopening refreshes the
      displayed values, and selecting a row after a TOTP boundary copies the fresh code
- [x] Widget empty/error states remain visible instead of terminating the provider; inspect
      `%LOCALAPPDATA%\Otpeek\widget.log` for COM activation and refresh diagnostics (a vault
      the widget cannot open logs `Vault could not be opened: …` and asks to open OTPeek)
- [ ] Known intentional drops: OneDrive/Google Drive sync, account Notes field,
      last-used ordering — confirm nothing else went missing

Verified on VM 220 (clean Windows 11 x64, no .NET installed) on 2026-12-07 with the CI
x64 bundle, signed with a VM-only test certificate. The checks were driven by UI Automation from
a scheduled task in the logged-in session:

- Fresh start, restart without a password prompt, and `otpeek://` deep links (cold and
  while running) behaved as listed above.
- Double-clicking a `.otpvault` while the app ran opened the import dialog in the running
  instance. A wrong password showed "The password is incorrect. Please try again." and the
  correct one merged the account.
- `Otpeek.Widget.exe --diagnostics`, run in the package context, read the real vault
  (`codeCount=2`, DPAPI probe passed).
- Once, on the 2.1.0 candidate, a deep link sent while the app was running was dropped.
  `startup.log` showed `0x800706BE` from `AppActivationArguments.Data`, read after the
  redirecting instance had exited. It did not reproduce in 23 later attempts. The handler
  now reads the arguments synchronously (#31).

Fresh-install restore, the tray, and the Widget Board were checked on VM 220 later on
2026-12-07 (main 8f2d3e2, then #33 and #34 builds), again driven by UI Automation and real
mouse input:

- Fresh install, then double-clicking a CLI-made `.otpvault` offered "Restore from this backup".
  A wrong password showed "The master password is incorrect. Please try again."; the right one
  restored both accounts (6- and 8-digit) and wrote `vmk.bin`, and a restart asked for nothing.
- Tray: the icon starts in the overflow area; it was promoted for the test. Left-click opened the
  popup with live codes, a per-second countdown, red under 10 s, and initial fallbacks; clicking
  a row copied that code. Right-click opened the native menu (`Restore-A (a@exam… 810 955 · 5s`);
  selecting a row copied its code and reopening showed new values. Double-click opened the main
  window. Closing the main window kept the process in the tray.
- Widget Board: the VM had no Windows Web Experience Pack, so it was installed from the Store for
  the test and removed afterwards. OTPeek appears in the picker; medium and large list both
  accounts and clicking a row copies its code with "Copied" feedback. In the small size the
  card-level Copy/Previous/Next actions were clipped to zero size (the card is 300×146 px);
  #33 moved them into the card body and the fixed build passed the small checks above.
- UI Automation named every account row `Otpeek.App.ViewModels.AccountItemViewModel`; since
  #34 rows read as `Issuer, account` in both the main list and the tray popup.
- Not covered: medium/large with more than two accounts (five/eight limits), favicon images
  (only the initial fallback appeared), folders and favorites in the tray popup.

Adding accounts and backups were checked on VM 220 the same evening (main a896c45, then the
#37 build on top of #36/#38). Expected codes came from an independent HMAC TOTP/HOTP
implementation checked against the RFC 4226/6238 vectors:

- Manual entry with a lowercase, space-separated secret (`jbsw y3dp ehpk 3pxp`) produced the
  right code. A QR **image file** (SHA512, 8 digits) was recognised as `QR-Issuer`, and its
  codes matched. Screen capture and area selection were not exercised.
- A legacy v1 `.otpbackup` (2 accounts, 1 folder) imported after a wrong password showed
  "Invalid Password"; the TOTP and HOTP (counter 5) codes and the folder were right. It used
  to report "Imported 3 accounts" because the core counted folders; #36 counts accounts only.
  v1 backups have no account ids, so importing the same v1 file twice used to add the accounts
  twice; since #43 a v1 merge skips accounts the vault already has.
  Since #45 the ids are derived from the file's key and each account's fields, so two devices
  that import the same file before syncing get the same ids and merge into one copy. Two
  different exports of the same accounts still have different ids and can duplicate.
  If one device already had a folder with the v1 folder's name and another did not, the first
  folds the import into its own folder and the second keeps the import's folder, so after sync
  one of the two same-name folders can be left empty (no accounts are lost; delete it by hand).
  #47 tried two automatic cleanups and dropped both: removing emptied duplicates during the
  merge depended on sync order and removed folders a user emptied on purpose, and recording
  the import's folder as deleted at import time removed a folder another device was still
  filing accounts into, leaving them pointing at a deleted folder.
  A Windows PC that migrated its v1 profile (#48) keeps that profile's original ids, so it and
  a device that imported a v1 backup of the same accounts still show both copies after sync;
  delete one by hand. (No distributed Apple build had v1 data to migrate; see §1.)
- A v2 export from Windows imported into the 2.1.0 CLI with all four accounts, the folder, and
  identical codes. Since #37 the export asks for the password twice and keeps Export disabled
  until both match.
- #36 also changed the `import_backup` doc comment, which UniFFI hashes into the API
  checksum, so main briefly opened with "Vault error: The type initializer for
  'Uniffi.Otpeek._UniFFILib' threw an exception". #38 restored the text and added
  `windows/scripts/check-binding-checksums.py` to both CI pipelines.
- Clicking Export while that error dialog was open crashed the app with
  "Only a single ContentDialog can be open at any time"; opening a `.otpvault` while the
  export dialog was open did the same. Since #40 dialogs queue: the import dialog appears
  after the open one closes, and the app keeps running.

WebDAV was checked on VM 220 on 2026-12-07 against a localhost-only `rclone serve webdav`
(HTTPS, strong ETags), with the 2.1.0 CLI acting as the second client:

- The CLI created a vault with one account. On first run, Windows joined it with
  **Join WebDAV vault** and showed the account. A wrong server password first showed
  "The WebDAV server rejected the username or password." (#32; it used to read
  `@msg=WebDAV auth failed: 401 Unauthorized`).
- An account added on Windows reached the server through **Sync Now**, and the CLI listed it.
  An account the CLI added came back to Windows on the next sync (`changes=1`).
- A vault with a different key on the server made sync fail with a readable message and
  left the remote file untouched.
- Replacing the served file on disk behind rclone's back made the next GET return the
  stale cached size, so the truncated vault failed to decrypt. Change the remote through
  WebDAV, or restart the server, when simulating a second client this way.

The v1 migration was checked on VM 220 on 2026-12-08 (#48) with the CI x64 bundle. The v1
profile was written from an unpackaged PowerShell, the way the unpackaged v1 app stored it:
two secrets in PasswordVault, one only in the DPAPI fallback file, and one with no secret.

- The MSIX app read the unpackaged PasswordVault entries and the fallback file. It reported
  "3 account(s) were migrated … 2 folder(s) came with them. 1 account(s) could not be migrated
  because their secret key was missing or invalid." under **Migration incomplete**.
- The codes matched values computed independently: TOTP SHA1, TOTP SHA256 with 8 digits, and
  HOTP at counter 5. Work and Personal each held their one account.
- The real `%LOCALAPPDATA%\OtpAuthenticator` files were renamed `.migrated`; nothing was
  redirected into the package. Relaunching showed no dialog and no password prompt.
- An unreadable `accounts.dat` showed **Migration failed** with its path, stayed in place, and
  was retried at the next start. Putting the real v1 files back migrated nothing twice: the
  v1 ids are kept and ids already in the vault are skipped.
- Before #48 the migration looked in `%LOCALAPPDATA%\Otpeek` and PasswordVault `Otpeek`. The
  2.0 rebrand renamed those paths by mistake, so a real v1 profile was never found.

The remaining Windows items were checked on VM 220 on 2026-12-08 with the CI bundle, first
from main ed8b10c and then from #50:

- QR **screen capture**: a QR shown in a window on screen was recognised by **Scan Screen**
  and added as `ScreenQR`. **Select Area** only captured the first monitor, a subset of
  Scan Screen, so #50 removed it.
- Folders and favorites: a folder created from **New Folder** took an account through
  **Move to Folder…** (Edit view, folder box, **Save Account**). The Work, Favorites and
  Uncategorized filters showed the right accounts. The tray popup ("Favorites first · click
  an account to copy") and the right-click menu both listed the favorite first.
- Widget icons: GitHub, Microsoft and AWS showed cached favicons and QA Internal its
  initial. A cache file in a format the widget cannot draw (WebP bytes) fell back to the
  initial. Before #50 an unknown issuer borrowed a logo from the account name: "Bank" with
  account "apple-hotp" got Apple's and "ScreenQR" with "screen@example.com" got
  example.com's. Now the account name is used only when there is no issuer, so neither
  logo was fetched again.
- Widget states: no vault, and a vault without `vmk.bin` ("Open OTPeek to unlock the
  vault"), stayed visible. A damaged vault with the key present used to show the empty
  "Add or favorite…" text with nothing logged. Since #50 it shows the unlock message and logs
  `Vault could not be opened: Corrupt: @msg=bad magic`, and restoring the file brought the
  rows back in the same provider process.
- Tray crash, fixed in #52: Otpeek.exe ended with 0xc000027b (a stowed exception reported in
  combase/CoreMessagingXP) on the second tray left-click. The popup closes itself when it
  loses focus, but it only told the app so from `AppWindow.Closing`, which fires for a close
  the user starts. The next click called `Activate()` on the closed window inside H.NotifyIcon's
  DispatcherQueue callback, so nothing reached `startup.log`. It first looked tied to changing
  `IsPromoted`, but that was the click that followed. Before #52, every way of closing the
  popup crashed the next open in 2 of 4 runs. After it, 16 runs and 10 opens in a row
  left the app running, with no crash events.

## 3. Cross-platform compatibility (the point of v2)

- [x] Export a backup on macOS → import on Windows and via CLI → identical codes
      at the same instant (and vice versa). Checked with the iOS app, which shares the
      export/import code; see below.
- [x] Two CLI devices using the same WebDAV vault converge after `otpeek sync now`.
- [x] HOTP account: `code` keeps the current counter. `code --advance` saves the
      next counter before printing. Syncing keeps the higher counter.

On 2026-12-08 the 2.1.0 CLI (main) used a temporary vault and the RFC 4226 secret.
`code` printed 755224 twice (count 0), and `code --advance` printed 755224 and then 287082.
The next `code` showed 359152 (count 2). The sync merge keeps the higher counter
(`hotp_counter_is_max_regardless_of_lww`).

Two CLI devices over WebDAV were checked on 2026-12-08 (#49). The server was a localhost
HTTPS server with GET and conditional PUT and ETags, signed by a throwaway private CA, and
each device had its own `HOME`. The CA was passed with `SSL_CERT_FILE`, and the keychain was
not used.
- Before #49 the CLI trusted only its bundled public roots, so it failed with `UnknownIssuer`
  even when `SSL_CERT_FILE` named the CA. The apps already trusted the OS store. Now the CLI
  adds the OS store, or `SSL_CERT_FILE`/`SSL_CERT_DIR` instead when either is set. Without
  the CA it still fails with `UnknownIssuer`.
- A pushed a HOTP account, and B joined with `restore <url>`. Before syncing, B added GitHub
  and A added AWS. A advanced the HOTP counter twice and B once.
- After the syncs B → A → B, both devices listed AWS, Bank and GitHub with identical codes.
  The next HOTP code on both was 359152 (count 2), so the higher counter won.

Apple backups were checked against Windows and the CLI on 2026-12-08 (main ed8b10c). The
Apple side was the iOS app on the simulator, driven by XCUITest; it uses the same
`apple/Shared` export and import as macOS, which would have needed automation permission
on this Mac. Windows was VM 220 with the CI bundle, and the CLI used a temporary vault.
- An iOS export with GitHub (SHA1), AWS (SHA256, 8 digits, 60 s), Bank (HOTP, counter 5)
  and Example (SHA512) imported into the CLI and into Windows with all four accounts. The
  codes matched each other and an independent HMAC implementation at the same second.
- A CLI export (Dropbox, Slack with 8 digits, a HOTP at counter 7) imported into iOS with
  matching codes. A Windows export imported into iOS with matching codes, its favorite and
  its Work folder.

## Where to report

Anything failing on Windows/Xcode is expected to be small integration breakage
(WS-D/WS-E were built without those toolchains). Paste the exact compiler or
runtime error back into a Claude Code session in this repo — `docs/ARCHITECTURE.md`
has the full contract to fix against.
