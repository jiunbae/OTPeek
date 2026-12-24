#Requires -Version 5.1
<#
.SYNOPSIS
    Installs the signed OTPeek GitHub release for the current Windows user.

.DESCRIPTION
    Verifies that the MSIX bundle is signed by the certificate shipped beside this
    script, trusts only that public certificate in the local-machine TrustedPeople
    store, and installs the package for the user who runs this script.

    When the certificate is not yet trusted and this session is not elevated, only the
    certificate import runs elevated: Windows asks for administrator approval (UAC), a
    separate PowerShell process adds the certificate, and this script then registers
    the package in the original session. A standard user who approves with another
    administrator's credentials therefore still gets OTPeek installed for themselves.
#>
[CmdletBinding()]
param(
    [string]$PackagePath,
    [string]$CertificatePath
)

$ErrorActionPreference = 'Stop'
$releaseDir = Split-Path -Parent $MyInvocation.MyCommand.Path

if (-not $PackagePath) {
    $PackagePath = Get-ChildItem -Path $releaseDir -File |
        Where-Object { $_.Extension -in @('.msix', '.msixbundle') } |
        Select-Object -First 1 -ExpandProperty FullName
}
if (-not $CertificatePath) {
    $CertificatePath = Get-ChildItem -Path $releaseDir -Filter '*.cer' -File |
        Select-Object -First 1 -ExpandProperty FullName
}
if (-not $PackagePath -or -not (Test-Path $PackagePath)) {
    throw 'The OTPeek .msix or .msixbundle file was not found beside this script.'
}
if (-not $CertificatePath -or -not (Test-Path $CertificatePath)) {
    throw 'The OTPeek public signing certificate (.cer) was not found beside this script.'
}

$package = (Resolve-Path $PackagePath).Path
$certificateFile = (Resolve-Path $CertificatePath).Path
$releaseCertificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($certificateFile)
$signature = Get-AuthenticodeSignature -FilePath $package

if (-not $signature.SignerCertificate) {
    throw 'The OTPeek package is not signed.'
}
if ($signature.SignerCertificate.Thumbprint -ne $releaseCertificate.Thumbprint) {
    throw 'The package signature does not match the bundled OTPeek certificate.'
}
if ($signature.Status -in @('HashMismatch', 'NotSigned')) {
    throw "The OTPeek package signature is invalid: $($signature.StatusMessage)"
}

function Test-ReleaseCertificateTrusted {
    param([Parameter(Mandatory = $true)][string]$Thumbprint)

    $match = Get-ChildItem Cert:\LocalMachine\TrustedPeople |
        Where-Object Thumbprint -eq $Thumbprint |
        Select-Object -First 1
    return [bool]$match
}

if (-not (Test-ReleaseCertificateTrusted -Thumbprint $releaseCertificate.Thumbprint)) {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    $isAdministrator = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

    if ($isAdministrator) {
        Write-Host 'Trusting the OTPeek release certificate for this Windows installation...'
        Import-Certificate -FilePath $certificateFile `
            -CertStoreLocation Cert:\LocalMachine\TrustedPeople | Out-Null
    } else {
        Write-Host 'Windows will ask for administrator approval to trust the OTPeek release certificate...'
        Write-Host 'Only the certificate is added with that approval; OTPeek is then installed for this account.'

        # The elevated process may run as a different administrator account, so it does only
        # the certificate import. The certificate travels as base64 inside the encoded command
        # (no file path reaches the elevated process). The elevated side checks the thumbprint
        # again before adding it; that is an integrity check against a corrupted hand-off, not a
        # security boundary (the expected thumbprint travels in the same command).
        $certificateBase64 = [Convert]::ToBase64String($releaseCertificate.RawData)
        $expectedThumbprint = $releaseCertificate.Thumbprint
        $elevatedScript = @"
`$ErrorActionPreference = 'Stop'
try {
    `$certificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String('$certificateBase64'))
    if (`$certificate.Thumbprint -ne '$expectedThumbprint') { exit 3 }
    `$store = [System.Security.Cryptography.X509Certificates.X509Store]::new('TrustedPeople', 'LocalMachine')
    `$store.Open('ReadWrite')
    try { `$store.Add(`$certificate) } finally { `$store.Close() }
    exit 0
} catch {
    [Console]::Error.WriteLine(`$_.Exception.Message)
    exit 2
}
"@
        $encodedScript = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($elevatedScript))
        $arguments = @(
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy', 'Bypass',
            '-WindowStyle', 'Hidden',
            '-EncodedCommand', $encodedScript
        )
        try {
            $elevated = Start-Process -FilePath powershell.exe -Verb RunAs `
                -ArgumentList $arguments -Wait -PassThru
        } catch {
            throw "Administrator approval was not given or elevation failed, so the OTPeek certificate was not trusted. OTPeek was not installed. ($($_.Exception.Message))"
        }
        if ($elevated.ExitCode -ne 0) {
            throw "Trusting the OTPeek certificate failed (exit code $($elevated.ExitCode)). OTPeek was not installed."
        }
    }

    if (-not (Test-ReleaseCertificateTrusted -Thumbprint $releaseCertificate.Thumbprint)) {
        throw 'The OTPeek certificate is still not trusted. OTPeek was not installed.'
    }
}

Write-Host 'Installing OTPeek...'
$developmentPackage = Get-AppxPackage -Name Otpeek -ErrorAction SilentlyContinue |
    Where-Object SignatureKind -eq 'None' |
    Select-Object -First 1
if ($developmentPackage) {
    Write-Host 'Replacing the existing OTPeek development registration...'
    # Removing a package also deletes its data, and the vault is part of that.
    $packageData = Join-Path $env:LOCALAPPDATA "Packages\$($developmentPackage.PackageFamilyName)\LocalCache\Local\Otpeek"
    if (Test-Path -LiteralPath (Join-Path $packageData 'vault.otpvault')) {
        $backup = Join-Path $env:LOCALAPPDATA "Otpeek.Backup-$(Get-Date -Format yyyyMMdd-HHmmss)"
        Copy-Item -LiteralPath $packageData -Destination $backup -Recurse -ErrorAction Stop
        Write-Warning "The vault of the replaced package was copied to $backup. To restore it, open vault.otpvault from that folder in OTPeek and enter your master password."
    }
    Remove-AppxPackage -Package $developmentPackage.PackageFullName
}
Add-AppxPackage -Path $package -ForceApplicationShutdown
Write-Host 'OTPeek is installed. Open it from the Start menu.' -ForegroundColor Green
