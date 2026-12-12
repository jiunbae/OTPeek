. C:\otpeek-test\uia.ps1
# RFC 6238 SHA1 / SHA256 vectors at T=59 (8 digits).
"sha1=" + (Totp 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ' 59 30 8 'SHA1') + " expect 94287082"
"sha256=" + (Totp 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA' 59 30 8 'SHA256') + " expect 46119246"
"session=" + [Environment]::UserInteractive + " desktop ok"
