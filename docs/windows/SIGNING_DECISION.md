# Decision brief: signing the Windows 2.1.0 sideload release

Status: **decided on 2026-12-25: option A**, the existing v2.0.1 key, with a timestamp. The rest of
this brief is kept as written before the decision. Written 2026-12-12 from the upgrade check on 2026-12-11
([evidence](evidence/2026-12-11-upgrade-2.0.1-to-2.1.0/README.md)).

## The question

Windows 2.1.0 (self-contained, current `main`) is ready as an unsigned CI bundle. The public
v2.0.1 sideload release was signed with the self-signed `CN=Otpeek` certificate
`C8A1591FC2AF937E235321535A34BC688B63BD97`. Its private key exists only on the Windows PC
that built v2.0.1 (not in Vault, CI secrets or the repository). Which key should sign 2.1.0?

## What the check established

- **Updates follow the package family, not a particular certificate.** The package family comes
  from the package name plus the Publisher string `CN=Otpeek` (the full identity also includes
  version, architecture and resource ID). An update must be signed by a trusted certificate whose
  subject matches that Publisher, but it need not be the same certificate. 2.1.0 signed with a
  different key under the same subject upgraded the real-key v2.0.1 in place. The package family `Otpeek_w79tjv2bqb53c`,
  the vault, the DPAPI device key and the settings were all kept, and the app unlocked and
  showed the right codes on first launch.
- **A failed install leaves v2.0.1 alone.** An untrusted signature (0x800B0109) and a corrupted
  bundle (stopped by `Install-OTPeek.ps1` with `HashMismatch`) changed nothing.
- **Rollback and recovery work.** A forced downgrade (`-ForceUpdateFromAnyVersion`) returns to
  v2.0.1, which still opens a vault saved by 2.1.0. A fresh 2.1.0 restores a v2.0.1 backup.
  Settings are not part of backups.
- **Trust prompt.** `Install-OTPeek.ps1` adds the bundled `.cer` to
  `LocalMachine\TrustedPeople` only when it is not already trusted. That step needs
  administrator approval (UAC). When the certificate was already trusted, the upgrade ran with
  no trust step.

Not covered: a 2.1.0 build signed with the release key, a standard (non-administrator) user,
and widgets, tray or WebDAV after the upgrade.

## Risks that apply to both options

- **Standard users may get the package installed for the wrong account (fixed by the installer
  change that added the 2026-12-16 evidence).** On a standard-user session, UAC asks
  for another administrator's credentials. The `Install-OTPeek.ps1` before that change relaunched
  itself elevated as that administrator and ran the per-user `Add-AppxPackage` there, so it
  reported success while the intended user got nothing. With the fix, only the certificate
  import runs elevated, and the package is registered in the original session. The
  [2026-12-16 check](evidence/2026-12-16-installer-standard-user/README.md) reproduced the bug with
  the old script (package registered for the administrator only) and showed the fixed script
  registering it for the standard user only (a test stand-in did the elevated step there). A
  second run used real elevation without a prompt: a non-elevated administrator got the
  certificate trusted by the real elevated child and the package registered for themselves, a
  failing child stopped the install, and a refused elevation was handled. No UAC prompt was
  answered by a person.
- **No timestamp.** The v2.0.1 signature carries no timestamp (its PKCS#7 has no
  countersignature). Without one, Windows will most likely refuse new installs of a bundle once
  its certificate expires, although installed copies keep working. Sign 2.1.0 with a timestamp
  (`signtool /tr <RFC 3161 server> /td SHA256`), or accept that each release can only be
  installed until its certificate expires.

## Options

### A. Sign with the existing release key

| | |
|---|---|
| Existing users | No new trust step on devices that still trust the v2.0.1 certificate: `Install-OTPeek.ps1` upgrades with no new trust prompt (shown when the test certificate was already trusted). Installing the bundle directly should work too, but that was not tested |
| New users | Same as v2.0.1: the certificate must be trusted once, with administrator approval. For an administrator that is one UAC prompt; for a standard user see the wrong-account risk above |
| Needs | Access to the PC that holds the key, approved for this signing. Its presence was confirmed in that user's `Cert:\CurrentUser\My` on 2026-12-08; whether it is exportable (and so could be backed up) is unknown. `signtool` with `/sha1 C8A1591F…` there, or the bundle copied in and signed in place. The key does not leave that PC |
| Ongoing cost | Every future release depends on that PC being online and on separate approval to use it. The key has no backup unless one is approved separately |
| Certificate expiry | 2029-07-18 |

### B. Sign with a new key under the same subject (`CN=Otpeek`)

| | |
|---|---|
| Existing users | The upgrade and data preservation work (shown in the check). The new `.cer` must be trusted once with administrator approval, as on a first install (one UAC prompt for an administrator; for a standard user see the wrong-account risk above). Installing the bundle directly without the script (`Add-AppxPackage`) fails with 0x800B0109 until then. The old certificate stays trusted on their machines and keeps authorizing anything signed with the old key. That is acceptable when rotating for continuity, and it keeps a v2.0.1 rollback installable. If the old key were ever compromised, users would need to remove that trust |
| New users | Same as option A |
| Needs | Approval to create the key, decide whether it is exportable, and choose where to keep it (Vault, and optionally a CI secret). Replace the published `.cer`. Add a release-notes line explaining the one-time trust prompt |
| Ongoing cost | Releases no longer depend on one PC. The key can be backed up and rotated like the Apple signing material |
| Certificate expiry | Chosen at creation |

### Not considered

- A certificate from a public CA would avoid the trust step, but it costs money.
- Shipping only through the Microsoft Store would also avoid it, but Store submission is out
  of scope. Store builds are re-signed by Microsoft and do not affect the sideload release.
- Shipping unsigned: Windows 11 can install unsigned packages for testing (`-AllowUnsigned`), but
  only under a different publisher identity, so such a package cannot update the signed
  `Otpeek_w79tjv2bqb53c` family in place.

## Recommendation

**A** for 2.1.0 if access to the key-holding PC can be approved: existing users upgrade without
any new prompt. **B** is the proven fallback if that access is not available, and the better
long-term setup because it removes the single-PC dependency. A middle path is A now, then a
separately approved backup of the existing key (or a move to B) before the next release.

Whichever is chosen, before publishing:

- rerun the upgrade step (U1 in the evidence) with the actually signed bundle;
- click through one real UAC credential prompt as a standard user (the 2026-12-16 check did not answer a real prompt; see its
  [Not covered](evidence/2026-12-16-installer-standard-user/README.md#not-covered) list);
- decide on timestamping.

## Decisions needed

1. A or B.
2. For A: approve one session on the key-holding PC for signing only.
3. For B: approve creating the key, where it is stored, and replacing the public `.cer`.
4. Timestamping, and the timestamp server to use (free public RFC 3161 servers exist).
5. Whether to fix the standard-user installer path before 2.1.0 ships.
6. After signing: approve the GitHub release and the README/website link change to 2.1.0.
