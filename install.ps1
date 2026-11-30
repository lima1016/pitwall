# pitwall installer for Windows.
#
#   irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
#
# Downloads the latest GitHub Release zip, installs to %LOCALAPPDATA%\Programs\pitwall,
# adds a Start menu shortcut, and runs `pitwall init` (shows a diff and asks before
# touching ~/.claude/settings.json).
#
# Optional environment variables:
#   PITWALL_VERSION      tag to install (e.g. v0.1.0). Default: latest release.
#   PITWALL_INSTALL_DIR  install folder. Default: %LOCALAPPDATA%\Programs\pitwall
#   PITWALL_SKIP_INIT=1  do not run `pitwall init`
#   PITWALL_ZIP          install from a local zip instead of downloading (for testing)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$repo  = 'lima1016/pitwall'
$asset = 'pitwall-windows-x64.zip'
$dest  = if ($env:PITWALL_INSTALL_DIR) { $env:PITWALL_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\pitwall' }
$tmp   = Join-Path ([IO.Path]::GetTempPath()) ("pitwall-install-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force $tmp | Out-Null

try {
    $zip = Join-Path $tmp $asset
    if ($env:PITWALL_ZIP) {
        Write-Host "pitwall: using local zip $($env:PITWALL_ZIP)"
        Copy-Item $env:PITWALL_ZIP $zip
    } else {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $api = if ($env:PITWALL_VERSION) { "https://api.github.com/repos/$repo/releases/tags/$($env:PITWALL_VERSION)" }
               else { "https://api.github.com/repos/$repo/releases?per_page=1" }
        $rel = Invoke-RestMethod -Uri $api -Headers @{ 'User-Agent' = 'pitwall-installer' }
        if ($rel -is [array]) { $rel = $rel[0] }
        if (-not $rel) { throw "no release found for $repo" }
        $a = $rel.assets | Where-Object name -eq $asset | Select-Object -First 1
        if (-not $a) { throw "release $($rel.tag_name) has no $asset" }
        Write-Host "pitwall: downloading $($rel.tag_name)..."
        Invoke-WebRequest -Uri $a.browser_download_url -OutFile $zip -UseBasicParsing

        $sum = $rel.assets | Where-Object name -eq "$asset.sha256" | Select-Object -First 1
        if ($sum) {
            $sumFile = Join-Path $tmp "$asset.sha256"
            Invoke-WebRequest -Uri $sum.browser_download_url -OutFile $sumFile -UseBasicParsing
            $expected = ((Get-Content -Raw $sumFile).Trim() -split '\s+')[0].ToLower()
            $actual = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
            if ($expected -ne $actual) { throw "checksum mismatch (expected $expected, got $actual)" }
            Write-Host "pitwall: checksum OK"
        }
    }

    # Close a running pitwall from this install folder so files can be replaced.
    $running = Get-Process pitwall_app, pitwall -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith($dest, [StringComparison]::OrdinalIgnoreCase) }
    if ($running) {
        Write-Host "pitwall: closing the running app/server in $dest"
        $running | Stop-Process -Force
        Start-Sleep -Milliseconds 800
    }

    $unz = Join-Path $tmp 'unz'
    Expand-Archive -Path $zip -DestinationPath $unz -Force
    if (-not (Test-Path (Join-Path $unz 'pitwall_app.exe'))) { throw "zip does not contain pitwall_app.exe" }
    New-Item -ItemType Directory -Force $dest | Out-Null
    $data = Join-Path $dest 'data'
    if (Test-Path $data) { Remove-Item -Recurse -Force $data }   # drop stale Flutter assets
    Copy-Item -Recurse -Force (Join-Path $unz '*') $dest

    # Start menu shortcut
    $lnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'pitwall.lnk'
    $sh = New-Object -ComObject WScript.Shell
    $s = $sh.CreateShortcut($lnk)
    $s.TargetPath = Join-Path $dest 'pitwall_app.exe'
    $s.WorkingDirectory = $dest
    $s.Save()

    $exe = Join-Path $dest 'pitwall.exe'
    Write-Host "pitwall: installed to $dest ($(& $exe --version))"

    if ($env:PITWALL_SKIP_INIT -ne '1') {
        Write-Host ""
        Write-Host "pitwall: installing Claude Code hooks (you will see a diff and be asked to confirm)"
        & $exe init
    }

    Write-Host ""
    Write-Host "Done. Start 'pitwall' from the Start menu, or run:"
    Write-Host "  & '$(Join-Path $dest 'pitwall_app.exe')'"
    Write-Host "Uninstall: & '$exe' init --uninstall; Remove-Item -Recurse '$dest'; Remove-Item '$lnk'"
}
finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
