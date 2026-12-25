OTPeek for Windows v2.1.0 (x64)
================================

Requirements
------------
- Windows 11, x64
- Nothing else to install; the .NET runtime is included

Update from v2.0.1
------------------
Follow the install steps below without uninstalling v2.0.1 first. Your accounts
and settings stay. The signing certificate is the same, so Windows does not ask
for approval again.

Install
-------
1. Extract every file from this ZIP into one folder.
2. Open PowerShell in that folder.
3. Run:

   powershell -ExecutionPolicy Bypass -File .\Install-OTPeek.ps1

The installer verifies that the MSIX signature matches the included public
certificate before trusting it in Windows. The first installation shows a UAC
approval prompt so the certificate can be added to LocalMachine/TrustedPeople.
Only that step runs as administrator. On a standard account, an administrator
can approve it, and OTPeek is still installed for the account that ran the
installer. The certificate private key is never included.

If an unsigned OTPeek development registration is present, the installer replaces
that registration and first copies its vault to %LOCALAPPDATA%\Otpeek.Backup-*.

Uninstall
---------
Uninstalling OTPeek deletes its data, including the vault with all your accounts.
Before you uninstall, export a backup in OTPeek (Backup > Export) or make sure
another synced device has every account.

Widget
------
Open the Windows Widgets board, choose Add widgets, and add OTPeek. Widget and
file/protocol integration are available only from this installed MSIX build.

Source and updates
------------------
https://github.com/jiunbae/OTPeek
