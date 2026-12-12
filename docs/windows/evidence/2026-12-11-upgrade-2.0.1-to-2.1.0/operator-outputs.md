# Outputs captured outside the transcripts

These commands ran over SSH or on the operator's Mac, not inside the transcribed scheduled
tasks, so their output is not in `logs/`. Below is the console output as captured during the
session, with the same name substitutions as the logs. It is a record of what was printed, not
a raw file.

## Starting state of the VM (SSH, before any step)

```
== packages            (none)
== dotnet              10.0.16
== certs               (none matching Otpeek)
== pkgdata             (none)
== unpackaged          False / False
== winlogon            AutoAdminLogon 0, DefaultUserName tester, HasDefaultPassword False
== signtool            C:\Program Files (x86)\Windows Kits\10\bin\10.0.26100.0\x64\signtool.exe
```

## Signing the 2.1.0 bundle (`scripts/g-sign.ps1`, SSH)

The Mac's copy of the downloaded CI artifact had sha256
`6b0ffd92ce3787d4071bfc6c946bbe4777c34aba9f1b310e975b6179c10d16e0`.

```
unsigned sha256=6B0FFD92CE3787D4071BFC6C946BBE4777C34ABA9F1B310E975B6179C10D16E0
test cert: 118A982864DFFFDA77B1E7A4DE6A6D75E74BA4B5 subject=CN=Otpeek notAfter=12/18/2026 22:47:28
Successfully signed: C:\otpeek-test\v210\OTPeek_2.1.0.0_x64.msixbundle
signed by 118A982864DFFFDA77B1E7A4DE6A6D75E74BA4B5 status=UnknownError
Install-OTPeek.ps1                3757
OTPeek-Test.cer                    772
OTPeek_2.1.0.0_x64.msixbundle 89075638
RELEASE-README.txt                 960
```

`UnknownError` is the Authenticode status of a self-signed certificate that is not yet
trusted. The signed bundle's digest was not recorded.

## Why the corrupted bundle installed when added directly (F2)

Mac, Python `zipfile` on the intact bundle: the flipped byte (offset 40,000,000) falls in the
stored entry `Otpeek.App_2.1.0.0_x64.msix`. Inside that package it lands in the deflated data
of `DirectML.dll` (offset 7,423,241 of 9,519,235). Neither the CI bundle nor the inner package
carries its own `AppxSignature.p7x`.

```
intact DirectML.dll sha256 1F898286B8CF623CB2E4A5D7EC0972B5D6026FE1FB6A515C8E56A2C64243DD12
```

VM, over SSH after `h-fail` finished:

```
installed dir: Otpeek_2.1.0.0_x64__w79tjv2bqb53c created 12/11/2026 22:48:01
installed DirectML.dll sha256 1F898286B8CF623CB2E4A5D7EC0972B5D6026FE1FB6A515C8E56A2C64243DD12
```

The `h-fail` task started at 22:47:51 and ran F1 first. The AppXDeploymentServer log shows the
2.1.0 Add operation completing at 22:48:37. The install folder therefore existed from F1, and
the installed `DirectML.dll` is the intact one. Windows reusing the package staged during F1
is the most likely explanation. The staging state itself was not queried between F1 and F2.

## Cleanup (SSH and Proxmox host)

```
removed Otpeek_2.1.0.0_x64__w79tjv2bqb53c
cert removed C8A1591FC2AF937E235321535A34BC688B63BD97 from LocalMachine\TrustedPeople
cert removed 118A982864DFFFDA77B1E7A4DE6A6D75E74BA4B5 from LocalMachine\TrustedPeople
cert removed 118A982864DFFFDA77B1E7A4DE6A6D75E74BA4B5 from CurrentUser\My
packages: 0
otpeek certs: 0
pkg data dir: False
test dir: False
AutoAdminLogon=0 HasPw=False
WindowsApps otpeek dirs: 0
dotnet desktop: 10.0.16,8.0.34
(winget uninstall Microsoft.DotNet.DesktopRuntime.8) Successfully uninstalled
dotnet desktop: 10.0.16
(SSH authorized keys restored from backup) keys now: 1 / temp key present: False
(qm shutdown) status: stopped
```
