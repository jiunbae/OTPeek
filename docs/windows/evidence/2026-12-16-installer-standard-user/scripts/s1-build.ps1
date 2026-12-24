# Builds a tiny test MSIX (Name Otpeek, Publisher CN=Otpeek) and signs it with a throwaway
# self-signed CN=Otpeek certificate created in this VM only. Disposable test VM only.
$ErrorActionPreference = 'Stop'
$root = 'C:\otpeek-insttest'
$b = "$root\build"; $rel = "$root\rel"; $old = "$root\rel-old"
New-Item -ItemType Directory -Force $b, "$b\Assets", $rel, $old | Out-Null
Set-Content "$root\Program.cs" 'class P { static void Main() { } }'
& C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /target:winexe /out:$b\Otpeek.exe "$root\Program.cs"
Add-Type -AssemblyName System.Drawing
foreach ($s in @(@('StoreLogo',50),@('Square150x150Logo',150),@('Square44x44Logo',44))) {
  $bmp = New-Object System.Drawing.Bitmap $s[1], $s[1]; $g = [System.Drawing.Graphics]::FromImage($bmp); $g.Clear([System.Drawing.Color]::SteelBlue); $g.Dispose()
  $bmp.Save("$b\Assets\$($s[0]).png", [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose() }
@'
<?xml version="1.0" encoding="utf-8"?>
<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"
  xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10"
  xmlns:rescap="http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities"
  IgnorableNamespaces="uap rescap">
  <Identity Name="Otpeek" Publisher="CN=Otpeek" Version="2.1.0.0" ProcessorArchitecture="x64" />
  <Properties>
    <DisplayName>OTPeek installer test</DisplayName>
    <PublisherDisplayName>OTPeek test</PublisherDisplayName>
    <Logo>Assets\StoreLogo.png</Logo>
  </Properties>
  <Dependencies>
    <TargetDeviceFamily Name="Windows.Desktop" MinVersion="10.0.17763.0" MaxVersionTested="10.0.26100.0" />
  </Dependencies>
  <Resources><Resource Language="en-us" /></Resources>
  <Applications>
    <Application Id="App" Executable="Otpeek.exe" EntryPoint="Windows.FullTrustApplication">
      <uap:VisualElements DisplayName="OTPeek installer test" Description="test" BackgroundColor="transparent"
        Square150x150Logo="Assets\Square150x150Logo.png" Square44x44Logo="Assets\Square44x44Logo.png" />
    </Application>
  </Applications>
  <Capabilities><rescap:Capability Name="runFullTrust" /></Capabilities>
</Package>
'@ | Set-Content -Encoding UTF8 "$b\AppxManifest.xml"
$kit = 'C:\Program Files (x86)\Windows Kits\10\bin\10.0.26100.0\x64'
$msix = "$rel\OTPeek_2.1.0.0_x64.msix"
& "$kit\makeappx.exe" pack /o /d $b /p $msix 2>&1 | Select -Last 1
$cert = New-SelfSignedCertificate -Type Custom -Subject 'CN=Otpeek' -FriendlyName 'OTPeek installer test (throwaway, test VM only)' `
  -KeyUsage DigitalSignature -KeyExportPolicy NonExportable -CertStoreLocation Cert:\LocalMachine\My -NotAfter (Get-Date).AddDays(2) `
  -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3', '2.5.29.19={text}')
"test cert: $($cert.Thumbprint) subject=$($cert.Subject) notAfter=$($cert.NotAfter)"
Export-Certificate -Cert $cert -FilePath "$rel\OTPeek-Test.cer" | Out-Null
& "$kit\signtool.exe" sign /sm /fd SHA256 /sha1 $cert.Thumbprint $msix 2>&1 | Select -Last 1
$s = Get-AuthenticodeSignature $msix
"signed by $($s.SignerCertificate.Thumbprint) status=$($s.Status)"
Copy-Item C:\Users\tester\Install-OTPeek.new.ps1 "$rel\Install-OTPeek.ps1"
Copy-Item $msix, "$rel\OTPeek-Test.cer" $old
Copy-Item C:\Users\tester\Install-OTPeek.old.ps1 "$old\Install-OTPeek.ps1"
"new script sha256 " + (Get-FileHash "$rel\Install-OTPeek.ps1").Hash
"old script sha256 " + (Get-FileHash "$old\Install-OTPeek.ps1").Hash
Get-ChildItem $rel, $old | % { "  $($_.FullName) $($_.Length)" }
