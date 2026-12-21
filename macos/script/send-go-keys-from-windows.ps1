# Run on the Windows PC (PowerShell 7 or Windows PowerShell), as the user who saved the keys.
# Unlocks the Windows overlay's OpenCode Go key files (DPAPI, CurrentUser) and hands each key over ssh to the
# Mac app, which stores it in the Mac keychain. The key goes only through the ssh pipe: it is never printed,
# written to a file or put on a command line. Needs the "macmini" ssh host (PC ~/.ssh/config).
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security
$app = '~/Applications/TokenOverlay.app/Contents/MacOS/TokenOverlay'
$files = [ordered]@{
    'opencode-go-key.dpapi'   = 'OpenCode Go'
    'opencode-go-key-2.dpapi' = 'OpenCode Go 2'
    'opencode-go-key-3.dpapi' = 'OpenCode Go 3'
}
$sent = 0
$failed = 0
foreach ($file in $files.Keys) {
    $path = Join-Path $env:APPDATA "TokenOverlay\$file"
    if (-not (Test-Path $path)) { Write-Output "$($files[$file]): no key file ($file)"; continue }
    $bytes = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($path), $null, 'CurrentUser')
    $key = [Text.Encoding]::UTF8.GetString($bytes).Trim()
    [Array]::Clear($bytes, 0, $bytes.Length)
    # Success = the Mac app's "[saved]" marker. Windows OpenSSH here often exits 0xC0000374 after the remote
    # command has finished (seen 2026-12-05), so its exit code says nothing about the save.
    $out = @($key | ssh -o BatchMode=yes macmini "$app --import-go-key '$($files[$file])'" 2>$null)
    $key = $null
    $out | Write-Output
    if (($out -join "`n") -match '\[saved\]') { $sent++ } else { Write-Output "$($files[$file]): not saved"; $failed++ }
}
Write-Output "done: $sent key(s) saved, $([int]$failed) failed"
