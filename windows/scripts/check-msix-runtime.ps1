#Requires -Version 5.1
<#
.SYNOPSIS
    Fails when an OTPeek MSIX bundle would need a separately installed .NET runtime.

.DESCRIPTION
    Neither the Microsoft Store nor Add-AppxPackage installs the .NET Desktop Runtime.
    A framework-dependent Otpeek.exe or Otpeek.Widget.exe stops at the
    ".NET Desktop Runtime required" dialog on a clean Windows install, so both
    must be self-contained and the runtime must sit in the package root.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Bundle)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Read-Entry($zip, $name) {
    $entry = $zip.GetEntry($name)
    if (-not $entry) { return $null }
    $reader = [IO.StreamReader]::new($entry.Open())
    try { $reader.ReadToEnd() } finally { $reader.Dispose() }
}

$failures = @()
$bundleZip = [IO.Compression.ZipFile]::OpenRead((Resolve-Path $Bundle))
try {
    $appEntries = @($bundleZip.Entries | Where-Object { $_.Name -match '_(x64|arm64|x86)(_Debug)?\.msix$' })
    if ($appEntries.Count -eq 0) { throw "No architecture package inside $Bundle" }
    foreach ($appEntry in $appEntries) {
        $tmp = [IO.Path]::GetTempFileName()
        try {
            $s = $appEntry.Open(); $f = [IO.File]::Create($tmp)
            try { $s.CopyTo($f) } finally { $f.Dispose(); $s.Dispose() }
            $zip = [IO.Compression.ZipFile]::OpenRead($tmp)
            try {
                foreach ($exe in 'Otpeek', 'Otpeek.Widget') {
                    $json = Read-Entry $zip "$exe.runtimeconfig.json"
                    if (-not $json) { $failures += "$($appEntry.Name): $exe.runtimeconfig.json missing"; continue }
                    $options = ($json | ConvertFrom-Json).runtimeOptions
                    if ($options.framework -or $options.frameworks) {
                        $failures += "$($appEntry.Name): $exe is framework-dependent"
                    }
                    elseif (-not $options.includedFrameworks) {
                        $failures += "$($appEntry.Name): $exe.runtimeconfig.json lists no included runtime"
                    }
                    else {
                        $versions = ($options.includedFrameworks | ForEach-Object { "$($_.name) $($_.version)" }) -join ', '
                        Write-Host "$($appEntry.Name): $exe self-contained ($versions)"
                    }
                }
                foreach ($file in 'hostfxr.dll', 'hostpolicy.dll', 'coreclr.dll', 'System.Private.CoreLib.dll', 'otpeek_ffi.dll') {
                    if (-not $zip.GetEntry($file)) { $failures += "$($appEntry.Name): $file missing from the package root" }
                }
            }
            finally { $zip.Dispose() }
        }
        finally { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    }
}
finally { $bundleZip.Dispose() }

if ($failures.Count) {
    $failures | ForEach-Object { Write-Host "::error::$_" }
    throw "The MSIX bundle needs a separately installed .NET runtime."
}
Write-Host "OK: $Bundle carries its own .NET runtime."
