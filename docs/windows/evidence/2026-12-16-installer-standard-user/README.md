# Windows installer as a standard user (2026-12-16)

Checks the fix for the wrong-account risk in
[the signing decision brief](../../SIGNING_DECISION.md): when a standard user ran the old
`Install-OTPeek.ps1` and the certificate was not yet trusted, the script relaunched itself
elevated, and `Add-AppxPackage` registered OTPeek for the approving administrator instead of
the user. The fixed script (`windows/scripts/install-release.ps1`, changed by the commit that added
this evidence on 2026-12-16) elevates only the certificate import and registers the package in
the original session.

- `logs/`: console output as captured, with the machine name replaced by `TESTVM` and the
  administrator account by `tester`. `otpstd` is the temporary standard account made for this
  test. Korean Windows messages were converted from CP949 to UTF-8. `broker.txt` is the
  elevated stand-in's own log (`broker.log` in the VM; see below).
- `scripts/`: the harness. **Run it only on a disposable test VM:** it creates and deletes
  local accounts, certificates, packages, scheduled tasks and autologon settings, and the second
  run also changes UAC settings and a registry ACL for a few seconds.
- `logs/a-run/` and `scripts/a-run/`: the second run (real elevation, below), with the same
  redaction. `otpadm` is a temporary administrator account made for that run.
- Script hashes (SHA-256): the first run (T0 to T7) used an earlier draft of the fix that is
  not in the history (`558D7E44…7B03658`, `logs/s1-build.txt`). The second run used the final script in this
  change (`BBE4EB64…D0A1AAB`, `logs/a-run/a1-build.txt`), which differs only in a comment, the
  wording of the refusal message, and the elevated step writing its exception message to
  stderr before `exit 2`.

## Environment

| Item | Value |
|---|---|
| Machine | Dedicated Windows 11 Pro 26H2 x64 test VM, UAC on (`EnableLUA=1`, `ConsentPromptBehaviorUser=3`, `PromptOnSecureDesktop=1`) |
| Starting state | No OTPeek package or certificate, only the administrator account `tester` (`logs/s0-state-before.txt`) |
| Package | A tiny test MSIX built in the VM (`scripts/s1-build.ps1`): identity `Otpeek`, Publisher `CN=Otpeek`, 2.1.0.0 x64, a no-op `Otpeek.exe`. Same package family as the real app (`Otpeek_w79tjv2bqb53c`) |
| Signature | Throwaway self-signed `CN=Otpeek` certificate `D5E88487D3F04F9C5425E12907B41DD52740EA62`, created in the VM as non-exportable in `LocalMachine\My`, valid 2 days, deleted afterwards. The release key was not used |
| Layout | Signed `.msix`, its public `.cer`, and the installer, as in a release ZIP. `rel-old` holds the script from `main` (`425d8a2`), `rel` the fixed script |
| Standard user | Local account `otpstd`, member of Users only, signed in through temporary autologon. Each test ran in that interactive session from a scheduled task (`LogonType Interactive`, `RunLevel Limited`) |

## Standing in for the UAC approval

A UAC credential prompt is on the secure desktop and cannot be clicked from a script. When
the runner ran in a `mock` mode (`scripts/runner.ps1`), it replaced `Start-Process` with a function. The function
passes the exact argument string that the installer gives to `Start-Process -Verb RunAs` to an
elevated scheduled task running as the administrator (`scripts/broker.ps1`). That task runs
`powershell.exe` with that string and returns the exit code. That is what an approved UAC
prompt does: run the requested command elevated, as the approving administrator. Tests
without a mock call the real `Start-Process`.

## Results: first run (stand-in for the approval)

| Test | Log | Result |
|---|---|---|
| T0: old script, standard user, certificate untrusted, approval given | `T0.txt` | **Bug reproduced.** The script reports success. The elevated process gets the whole script (`-File ...Install-OTPeek.ps1 -PackagePath ... -CertificatePath ...`). Afterwards `Get-AppxPackage -User tester` shows the package and `-User otpstd` shows `(none)` |
| T1: fixed script, same situation | `T1.txt`, `T1-decoded-elevated-command.txt` | **Fixed.** The elevated process gets only `-EncodedCommand`, which adds the embedded certificate after re-checking its thumbprint; no file path is passed. Exit 0. `Get-AppxPackage -User otpstd` shows `Otpeek_2.1.0.0_x64__w79tjv2bqb53c`, `-User tester` shows `(none)`, and the certificate is in `LocalMachine\TrustedPeople` |
| T2, T2b: fixed script, standard user, certificate already trusted | `T2.txt`, `T2b.txt` | No elevation request: the transcript has no "Windows will ask for administrator approval" line. Registered for `otpstd` only |
| T3: fixed script, standard user, real `Start-Process -Verb RunAs`, UAC set to deny standard-user requests (`ConsentPromptBehaviorUser=0`, restored to 3 afterwards) | `T3.txt` | Windows refuses the elevation; this shows only that a refusal is handled. The script (draft wording) stops with "Administrator approval to trust the OTPeek certificate was not given. OTPeek was not installed." No package, no certificate. Rerun with the final script in the second run |
| T4: fixed script, elevated step returns exit code 2 | `T4.txt` | Stops with "Trusting the OTPeek certificate failed (exit code 2)". No package, no certificate |
| T5: fixed script, administrator from a `RunLevel Limited` S4U task | `T5.txt` | The S4U token still held the Administrators role, so this ran the administrator path (direct import), not the split-token path. Registered for `tester` only |
| T6: certificate mismatch, then one byte flipped in the package | `T6.txt` | "The package signature does not match the bundled OTPeek certificate." and "The OTPeek package signature is invalid" (`HashMismatch`), both before any elevation. Nothing installed or trusted |
| T7: fixed script run by the administrator in an elevated session | `T7.txt` | Imports the certificate directly, exit 0, registered for `tester` only |
| Cleanup | `z-cleanup.txt`, `s0-state-after.txt`, `vm-shutdown.txt` | Package, certificate (both stores, with its key), scheduled tasks, `otpstd` and its profile, test folder and autologon removed. The state matches the starting state except for 0.02 GB of free disk. VM shut down |

Between tests, `scripts/reset.ps1` removed the package for all users while `otpstd` stayed
signed in. After that, later installs for `otpstd` showed `Installed(pending removal)` in the
all-users view. `Get-AppxPackage -User otpstd` and the user's own `Get-AppxPackage` still
listed the package. T1 ran first after the account was created and shows plain `Installed`.

## Results: second run (real elevation, final script)

Same VM and test package, with a new throwaway `CN=Otpeek` certificate
(`648C3E08ADBE0780CAF1C41A3EF9CE5D871199C3`, created non-exportable in `LocalMachine\My`, deleted
with its key afterwards). No mock: the runner prints that `Start-Process` is the real cmdlet.
The test steps ran through the QEMU guest agent as SYSTEM (`scripts/a-run/vmx.sh`); nobody
clicked anything.

To get a real split token without a person signing in, a temporary administrator `otpadm`
(member of Administrators) was signed in through autologon and the installer ran from an
`Interactive`, `RunLevel Limited` scheduled task in that session. For A1 and A2, UAC was set to
elevate administrators without prompting (`ConsentPromptBehaviorAdmin=0`, restored to 5 after
each test), so `Start-Process -Verb RunAs` produced a real elevated child with no dialog.
`job.ps1` recorded each `powershell.exe` started during the test (WMI process-start trace) and,
when it was still running, its owner and token type.
A1 and the first A2 attempt ran with an earlier, uncommitted harness that found the child only by
polling `Win32_Process` (its logs have no process-start trace lines; output header
`elevated powershell children seen:`), and that
first A2 `a-run.ps1` removed the ACE with `Set-Acl`. The committed `job.ps1`, `check.ps1` and
`a-run.ps1` are the versions used for the A2 rerun and the final T3.

| Test | Log | Result |
|---|---|---|
| A1: administrator in a split-token session, certificate untrusted | `a-run/A1.txt` | Runner token `adminRoleInToken=False`, token type `Limited`. The installer's real `Start-Process -Verb RunAs` started a child `powershell.exe ... -EncodedCommand` (4340 characters) whose parent is the runner, owned by `otpadm`, token `elevated=True type=Full`. Exit 0, the certificate is in `LocalMachine\TrustedPeople`, and the package is registered in the non-elevated session: `Get-AppxPackage -User otpadm` shows it, the runner's own `Get-AppxPackage` shows it, `otpstd` and `tester` show `(none)` |
| A2: as A1, but the elevated child's store write fails | `a-run/A2.txt`, `a-run/A2-acl-restore.txt`, `a-run/A2-rerun.txt` | For the test only, a Deny ACE for Administrators (`CreateSubKey,SetValue`) was put on `HKLM\SOFTWARE\Microsoft\SystemCertificates\TrustedPeople`; a precheck showed an elevated store write then fails with "access denied". The installer was not modified. The real child failed, and the script stopped with "Trusting the OTPeek certificate failed (exit code 2). OTPeek was not installed." No package for any user, no certificate. In the first attempt the child exited before the process list was read, and removing the ACE with `Set-Acl` was refused; it was removed right away with the .NET registry API (`A2-acl-restore.txt`, SDDL equal to the starting value). The rerun used that API for both steps, its process-start trace shows the child (`parent=` the runner), and the SDDL was restored (`matches before: True`) |
| T3 again: standard user `otpstd`, real `Start-Process -Verb RunAs`, `ConsentPromptBehaviorUser=0` (restored to 3) | `a-run/T3-final.txt` | Windows refuses the elevation and no child starts. The script stops with "Administrator approval was not given or elevation failed, so the OTPeek certificate was not trusted. OTPeek was not installed." No package, no certificate |
| Cleanup | `a-run/z-cleanup.txt`, `a-run/a0-state-before.txt`, `a-run/a0-state-after.txt`, `a-run/vm-shutdown.txt` | Tasks, package, certificate (with its key), `otpadm` and `otpstd` with their profiles, the test folder and autologon removed; UAC values and the `TrustedPeople` key ACL equal to the starting state (`a0-state-before.txt` was taken after the harness folder `C:\otpeek-insttest` had been created, hence its `dirs:` line). The VM's SSH keys were not touched. VM shut down |

The administrator account `tester` itself was not used for A1/A2 because signing it in through
autologon needs its password, which was not available to the test; `otpadm` has the same
group membership and UAC settings.

## Not covered

- A real UAC prompt answered by a person: neither the credential prompt a standard user sees
  nor the consent prompt an administrator sees. In the first run a stand-in did the elevated
  step. In the second run Windows elevated without a prompt (A1, A2) or refused without one
  (T3). So the real `Start-Process -Verb RunAs` call, the long `-EncodedCommand`, the exit code
  of the real child and the split-token path are covered; what Windows does between showing a
  prompt and getting an answer is not.
- A standard user who gets approval from a real administrator through the credential prompt,
  with the real elevated child (T1 covers this with the stand-in only).
- The stderr message the elevated step writes before `exit 2`: the window is hidden and
  `Start-Process -Verb RunAs` cannot redirect output, so nothing captured it; A2 only shows the
  exit code still comes through.
- The real OTPeek bundle and the release key, launching the app, Windows 10, and physical PCs.
