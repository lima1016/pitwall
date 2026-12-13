# 설치 스크립트에서 검사 함수만 꺼내 임시 폴더를 대상으로 실행한다.
$ErrorActionPreference = 'Stop'
$source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '../install.ps1'))
$start = $source.IndexOf('$releaseNames = @(')
$end = $source.IndexOf('foreach ($d in $dest, $staged, $old)')
. ([scriptblock]::Create($source.Substring($start, $end - $start)))
$root = Join-Path ([IO.Path]::GetTempPath()) ('pitwall-check-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
try {
    $pinned = [IO.File]::ReadAllLines((Join-Path $PSScriptRoot '../.github/update-signing-key.pub.pem'))[1]
    $signer = [IO.File]::ReadAllLines((Join-Path $PSScriptRoot '../install.sh')) | Where-Object { $_.StartsWith("signer=") }
    if (-not $source.Contains($pinned) -or -not $source.Contains($signer.Split("'")[1])) { throw 'wrong public key' }
    $backup = Join-Path $root 'previous'
    $restored = Join-Path $root 'restored'
    New-Item -ItemType Directory -Path $backup | Out-Null
    Restore-PitwallInstall $backup $restored
    if (-not (Test-Path -LiteralPath $restored)) { throw 'restore missing' }
    $failed = $false
    try { Restore-PitwallInstall $backup $restored } catch { $failed = $_.Exception.Message.Contains($backup) }
    if (-not $failed) { throw 'missing recovery instructions' }
    $ssl = "$env:ProgramFiles\Git\usr\bin\openssl.exe"
    if (-not (Test-Path -LiteralPath $ssl)) { $ssl = "$env:ProgramFiles\Git\mingw64\bin\openssl.exe" }
    $key = Join-Path $root 'key.pem'
    $pub = Join-Path $root 'test.pub'
    $sample = Join-Path $root 'test file.zip'
    [IO.File]::WriteAllBytes($sample, [byte[]](0,255,13,10,128,65))
    & $ssl genpkey -algorithm Ed25519 -out $key
    & $ssl pkey -in $key -pubout -out $pub
    & $ssl pkeyutl -sign -rawin -inkey $key -in $sample -out "$sample.raw"
    [IO.File]::WriteAllText("$sample.sig", [Convert]::ToBase64String([IO.File]::ReadAllBytes("$sample.raw")))
    $public = [IO.File]::ReadAllText($pub)
    Assert-PitwallSignature $sample "$sample.sig" $ssl $public
    $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keygen.exe'
    $python = if (Get-Command py -ErrorAction SilentlyContinue) { 'py' } else { 'python' }
    & $python (Join-Path $PSScriptRoot '../.github/sshsig.py') $ssl $key $sample
    if ($LASTEXITCODE) { throw 'ssh signing failed' }
    $der = [Convert]::FromBase64String(($public -replace '-----[A-Z ]+-----',''))
    $sshKey = [Convert]::ToBase64String([byte[]](@(0,0,0,11) + [Text.Encoding]::ASCII.GetBytes('ssh-ed25519') + @(0,0,0,32) + $der[12..43]))
    $originalEncoding = [Console]::InputEncoding
    try {
        foreach ($withBom in $false, $true) {
            [Console]::InputEncoding = [Text.UTF8Encoding]::new($withBom)
            Assert-PitwallSignature $sample "$sample.sshsig" $ssh $sshKey
            if ([Console]::InputEncoding.GetPreamble().Length -ne (3 * [int]$withBom)) { throw 'console encoding changed' }
        }
    } finally { [Console]::InputEncoding = $originalEncoding }
    [IO.File]::AppendAllText($sample, 'changed')
    foreach ($ext in 'sig','sshsig') {
        $failed = $false
        try {
            if ($ext -eq 'sig') { Assert-PitwallSignature $sample "$sample.sig" $ssl $public }
            else { Assert-PitwallSignature $sample "$sample.sshsig" $ssh $sshKey }
        } catch { $failed = $true }
        if (-not $failed) { throw 'changed zip accepted' }
    }
    if ($source.IndexOf('Confirm-PitwallRelease $zip') -lt 0 -or $source.IndexOf('Confirm-PitwallRelease $zip') -gt $source.IndexOf('Expand-Archive')) { throw 'signature verification order' }
    foreach ($code in 0, 1, 19, 24, -1) {
        if (Get-PitwallSetupChoice $code) { throw 'unexpected setup approval' }
    }
    foreach ($code in 20..23) {
        $choice = Get-PitwallSetupChoice $code
        if ($choice.Desktop -ne ($code -in 21,23) -or $choice.Launch -ne ($code -in 22,23)) { throw 'setup options' }
    }
    $dir = Join-Path $root 'pitwall'
    New-Item -ItemType Directory -Path "$dir/data" | Out-Null
    [IO.File]::WriteAllText("$dir/pitwall.exe", 'fake')
    [IO.File]::WriteAllText("$dir/data/notes.txt", 'user')
    [IO.File]::WriteAllText("$dir/pitwall-files.txt", 'pitwall.exe')
    if (Test-PitwallFolder $dir) { throw 'unlisted data accepted' }
    [IO.File]::AppendAllText("$dir/pitwall-files.txt", "`ndata`n")
    if (-not (Test-PitwallFolder $dir)) { throw 'valid install rejected' }
    if (Test-PitwallFolder "$dir/data") { throw 'user folder accepted' }
    if (Test-PitwallProcess $dir "$dir-beta/pitwall.exe") { throw 'sibling matched' }
    if (-not (Test-PitwallProcess $dir "$dir/pitwall.exe")) { throw 'running server missed' }
    if ($source.Contains('Stop-Process')) { throw 'forced stop' }
    $errorsFound = $null
    [void][System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$errorsFound)
    if ($errorsFound) { throw $errorsFound[0] }
    $standalone = $source.Split([string[]]@("@'"), [StringSplitOptions]::None)[1].Split([string[]]@("'@ | Set-Content"), [StringSplitOptions]::None)[0]
    [void][System.Management.Automation.Language.Parser]::ParseInput($standalone, [ref]$null, [ref]$errorsFound)
    if ($errorsFound) { throw $errorsFound[0] }
    $start = $standalone.IndexOf('$files = ')
    $end = $standalone.IndexOf('Write-Host "pitwall: removed.')
    if ($start -lt 0 -or $end -lt $start) { throw 'missing fallback cleanup' }
    $cleanup = [scriptblock]::Create($standalone.Substring($start, $end - $start))
    $dest = $dir
    $owned = @('pitwall.exe')
    . $cleanup
    if (Test-Path -LiteralPath "$dir/pitwall.exe") { throw 'owned file left' }
    if (-not (Test-Path -LiteralPath "$dir/data/notes.txt")) { throw 'user data removed' }
    [IO.File]::WriteAllBytes($sample, [byte[]](0,255,13,10,128,65))
    Assert-PitwallSignature $sample "$sample.sig" $ssl $public
    'OK'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
