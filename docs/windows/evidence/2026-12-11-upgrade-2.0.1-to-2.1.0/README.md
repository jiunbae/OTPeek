# Windows upgrade check: v2.0.1 → 2.1.0 (2026-12-11)

Raw evidence for the in-place upgrade check behind
[the signing decision brief](../../SIGNING_DECISION.md). The OTP accounts, passwords and backups
are synthetic test fixtures.

- `logs/`: PowerShell transcripts from the VM, as captured, except that the test machine's name
  and local account are replaced with `TESTVM` and `tester`. They are UTF-8 with BOM and mostly
  CRLF line endings (multi-line error messages contain a few bare LFs). `SHA256SUMS` lists the
  hashes of these published copies, and `.gitattributes` keeps Git from changing them. The
  unredacted originals are kept outside the repository.
- `operator-outputs.md`: output that was printed over SSH or on the operator's Mac rather than in
  a transcript. This covers the starting state, signing, the F2 analysis and cleanup.
- `scripts/`: the test scripts that produced the logs. `uia.ps1` holds the UI Automation and
  TOTP helpers, `common.ps1` the state and code checks, and `run-int.ps1` runs a script as an
  interactive scheduled task (its account now comes from `$env:USERNAME`). The scripts that set
  up SSH access and autologon are not included. **Run them only on a disposable test VM:** they
  install and remove OTPeek packages and certificates, and `z-cleanup.ps1` removes every OTPeek
  package and changes Winlogon settings.

## Environment

| Item | Value |
|---|---|
| Machine | Dedicated Windows 11 Pro 26H2 x64 test VM ("VM 220" in `docs/TESTING.md`), local administrator account |
| Starting state | No OTPeek package, certificate or data. .NET 10 only (no .NET 8) |
| v2.0.1 | Public GitHub release `OTPeek-Windows-x64-v2.0.1.zip`, sha256 `486FB8D3…20DE`, signed by the release key `C8A1591FC2AF937E235321535A34BC688B63BD97` |
| 2.1.0 | CI artifact `OTPeek-Windows-x64-unsigned` from PR #68 head `a8b1934` (same tree as main `9d689d9`), self-contained, unsigned sha256 `6B0FFD92…16E0` (see `operator-outputs.md`) |
| 2.1.0 signature | Throwaway self-signed `CN=Otpeek` certificate `118A982864DFFFDA77B1E7A4DE6A6D75E74BA4B5`, created inside the VM as non-exportable, valid 7 days, deleted afterwards |
| 2.1.0 layout | Same as a release ZIP: signed bundle, public `.cer`, `Install-OTPeek.ps1` from main, `RELEASE-README.txt` |
| Test data | RFC 6238 test keys: `alice` SHA1/30 s/6 digits, `bob` SHA256/60 s/8 digits, later `carol`. Codes are compared with an independent HMAC in `uia.ps1` (checked against the RFC vectors in `selftest`) |

The .NET 8 Desktop Runtime 8.0.34 was installed with winget for v2.0.1 and removed at the end.

## Steps and results

| Step | Log | Result |
|---|---|---|
| Self-test | `selftest-*` | RFC 6238 SHA1 and SHA256 vectors match |
| Install v2.0.1 with its bundled script | `a-install201-*` | exit 0, certificate trusted, `Otpeek_w79tjv2bqb53c` 2.0.1.0 |
| First run | `b-explore-*` | coreclr and WinUI load; the create-password dialog appears |
| Vault and accounts | `c-setup-*` | First run: vault created, but otpauth deep links are ignored while v2.0.1 runs (fixed in #31). Second run: added through Paste from Clipboard; codes match |
| Settings | `d-settings-*`, `d2-*` | Clipboard 30 s→1 min, theme System→Dark, website icons On→Off; `settings.dat` written |
| Backup from v2.0.1 | `e-export-*`, `e2-*` | 997-byte backup exported |
| Pre-upgrade state | `f-pre-*` | `settings.dat D9830FE9`, `vault.otpvault AE89B249`, `vmk.bin 593A2652`; codes match |
| F1: untrusted signature | `h-fail-*` | `Add-AppxPackage` fails with 0x800B0109; package, data and running app unchanged |
| F2: one byte changed | `h-fail-*` | The install script refuses (`HashMismatch`) before installing; nothing changed |
| (F2, direct install) | `h-fail-*`, `operator-outputs.md` | Succeeded. The 2.1.0 install folder already existed from F1, and the installed `DirectML.dll` matches the intact original, so the corrupted bytes were not installed. Most likely Windows reused the package staged during F1; the staging state itself was not queried. The script's check is what stops a corrupted download |
| R1: rollback | `i-rollback-*` | Plain downgrade refused (0x80073D06). `-ForceUpdateFromAnyVersion` returns to 2.0.1 with data, settings and codes intact |
| U1: upgrade | `j-upgrade-*` | Before the upgrade, no 2.1.0 package or install folder remained (the forced downgrade in R1 had removed it). With v2.0.1 running, the 2.1.0 script exits 0: version 2.1.0.0, same package family, the three data hashes unchanged. First launch unlocks with the DPAPI `vmk.bin`, codes match, settings kept, "Version 2.1.0.0" |
| Core features | `k-core-*` | Add account, copy (clipboard equals the expected code), export with confirmation (1303 bytes), and restart persistence pass. Merging the v2.0.1 backup leaves 3 accounts and rewrites the vault; no success message was captured, so this one is indirect |
| R2: rollback after 2.1.0 wrote | `l-r2-*` | v2.0.1 opens the vault saved by core 2.1.1: 3 accounts, codes and settings match. Upgrading again with the script also works |
| R3: total loss | `m-r3-*` | Removing the package deletes its data. A fresh 2.1.0 restores from the v2.0.1 backup ("Restore from this backup"); alice and bob codes match. No `settings.dat` exists afterwards; settings are not part of backups, so the app should fall back to defaults (the settings page was not checked) |
| Cleanup | `scripts/z-cleanup.ps1`, `operator-outputs.md` | Packages, both certificates (test key included), test folder, scheduled task and autologon removed; the .NET 8 runtime uninstalled; SSH keys restored; VM shut down |

## Not covered

- 2.1.0 signed with the release key.
- A standard (non-administrator) user. The tests ran elevated, so no UAC prompt appeared. See
  the installer risk noted in the brief.
- Widgets, tray and WebDAV after the upgrade; Windows 10; physical PCs.
