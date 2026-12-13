# 설치 스크립트에서 검사 함수만 꺼내 임시 폴더를 대상으로 실행한다.
$ErrorActionPreference = 'Stop'
$source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '../install.ps1'))
$start = $source.IndexOf('$releaseNames = @(')
$end = $source.IndexOf('foreach ($d in $dest, $staged, $old)')
. ([scriptblock]::Create($source.Substring($start, $end - $start)))
$root = Join-Path ([IO.Path]::GetTempPath()) ('pitwall-check-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
try {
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
    'OK'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
