# pitwall installer for Windows.
#
#   irm https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1 | iex
#
# Downloads the latest GitHub Release zip, installs to %LOCALAPPDATA%\Programs\pitwall,
# adds Start menu and desktop shortcuts, registers pitwall under Settings > Apps
# (per-user, no admin rights) so it can be uninstalled from there.
# 도구 연결은 앱에서 확인한다. 이전 버전과 로컬 zip은 pitwall init을 사용한다.
#
# Optional environment variables:
#   PITWALL_VERSION      tag to install (e.g. v0.1.0). Default: latest release.
#   PITWALL_INSTALL_DIR  install folder. Default: %LOCALAPPDATA%\Programs\pitwall
#   PITWALL_SKIP_INIT=1  do not run `pitwall init`
#   PITWALL_NO_DESKTOP=1 do not create a desktop shortcut
#   PITWALL_ZIP          install from a local zip instead of downloading (for testing)
#   PITWALL_UPDATE=1     in-app update: skip `pitwall init`, refresh the desktop shortcut only if it
#                        already exists, start the app when done, and wait for Enter on failure

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$repo  = 'lima1016/pitwall'
$asset = 'pitwall-windows-x64.zip'
$dest  = if ($env:PITWALL_INSTALL_DIR) { $env:PITWALL_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\pitwall' }
$dest = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($dest).TrimEnd('\', '/')
if (-not [IO.Path]::IsPathRooted($dest) -or $dest.Length -le 3) { throw 'Invalid installation folder' }
$tagName = $null
$update = $env:PITWALL_UPDATE -eq '1'
$tmp   = Join-Path ([IO.Path]::GetTempPath()) ("pitwall-install-" + [Guid]::NewGuid().ToString('N'))
# The new version is staged next to the install folder (same drive), then swapped in with two renames,
# so an interrupted install leaves either the old version or the new one, never a mix.
$staged = "$dest.new"
$old    = "$dest.old"
$tagName = $null
$stagingStarted = $false
# Top-level names a release puts in the install folder (plus uninstall.ps1 and pitwall-files.txt written below).
# Same list as crates/pitwall-cli/src/release_files.rs and .github/workflows/release.yml (DESIGN.md M6.10).
$releaseNames = @('pitwall.exe', 'pitwall_app.exe', 'pitwall-hook.exe', 'flutter_windows.dll', 'msvcp140.dll',
    'vcruntime140.dll', 'vcruntime140_1.dll', 'conpty.dll', 'OpenConsole.exe', 'LICENSE', 'uninstall.ps1', 'data',
    'pitwall-files.txt')
# Folders this script may replace or delete: missing, empty, or a pitwall install holding nothing else.
# PITWALL_INSTALL_DIR could point at an existing folder of the user's (e.g. Documents, or Downloads with
# the zip unpacked into it); that folder (and its .new/.old siblings) must never be renamed away or deleted.
function Test-PitwallFolder($path) {
    if (-not (Test-Path -LiteralPath $path)) { return $true }
    if (-not (Test-Path -LiteralPath $path -PathType Container)) { return $false }
    if ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
    $items = @(Get-ChildItem -LiteralPath $path -Force)
    if ($items.Count -eq 0) { return $true }
    $manifest = Join-Path $path 'pitwall-files.txt'
    $owned = $releaseNames
    if (Test-Path -LiteralPath $manifest) {
        $owned = @([IO.File]::ReadAllLines($manifest)) + 'pitwall-files.txt'
    }
    foreach ($i in $items) {
        if ($releaseNames -notcontains $i.Name -or $owned -notcontains $i.Name) { return $false }
        if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
        if ($i.PSIsContainer -ne ($i.Name -eq 'data')) { return $false }
    }
    # An in-app update that was cut off takes pitwall_app.exe out first (and may have taken more):
    # reinstalling is how that gets fixed, so one exe or a cut-off update (<path>.update\moving) is enough.
    foreach ($marker in 'pitwall.exe', 'pitwall_app.exe') {
        if (Test-Path -LiteralPath (Join-Path $path $marker) -PathType Leaf) { return $true }
    }
    return (Test-Path -LiteralPath (Join-Path "$path.update" 'moving') -PathType Leaf)
}
function Test-PitwallProcess($dir, $exePath) {
    if (-not $exePath) { return $false }
    return [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($exePath)) -eq $dir
}
function Assert-PitwallStopped {
    $running = Get-Process pitwall_app, pitwall, pitwall-hook, OpenConsole -ErrorAction SilentlyContinue |
        Where-Object { Test-PitwallProcess $dest $_.Path }
    if ($running) { throw 'Quit pitwall with "Stop all sessions too", then run the installer again.' }
}
function Get-PitwallSetupChoice([int]$Code) {
    if ($Code -lt 20 -or $Code -gt 23) { return $null }
    return @{ Desktop = [bool]($Code -band 1); Launch = [bool]($Code -band 2) }
}

# Windows에서도 macOS와 같은 공개 키로 확인한다. 원본 ZIP을 텍스트 파이프로 보내지 않는다.
function Assert-PitwallSignature($ZipPath, $SignaturePath, $Verifier, $PublicKey) {
    $dir = Split-Path -Parent $ZipPath
    if ($SignaturePath.EndsWith('.sshsig')) {
        $signers = Join-Path $dir 'signers'
        [IO.File]::WriteAllText($signers, ('pitwall namespaces="pitwall-release" ssh-ed25519 ' + $PublicKey + [Environment]::NewLine), [Text.Encoding]::ASCII)
        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo.FileName = $Verifier
        $proc.StartInfo.Arguments = '-Y verify -f "' + $signers + '" -I pitwall -n pitwall-release -s "' + $SignaturePath + '"'
        $proc.StartInfo.UseShellExecute = $false
        $proc.StartInfo.RedirectStandardInput = $true
        $proc.StartInfo.CreateNoWindow = $true
        $stream = [IO.File]::OpenRead($ZipPath)
        try {
            # Windows PowerShell은 프로세스 시작 시 표준 입력에 콘솔의 BOM을 먼저 쓸 수 있다.
            $encoding = [Console]::InputEncoding
            $hasBom = $encoding.GetPreamble().Length -gt 0
            try {
                if ($hasBom) { [Console]::InputEncoding = [Text.UTF8Encoding]::new($false) }
                [void]$proc.Start()
            } finally {
                if ($hasBom) { [Console]::InputEncoding = $encoding }
            }
            try { $stream.CopyTo($proc.StandardInput.BaseStream) } finally { $proc.StandardInput.Close() }
            if (-not $proc.WaitForExit(30000) -or $proc.ExitCode -ne 0) { throw 'SSH signature check failed' }
        } finally {
            $stream.Dispose()
            $proc.Dispose()
        }
    } else {
        $pub = Join-Path $dir 'update.pub.pem'
        $raw = Join-Path $dir 'signature.bin'
        $bytes = [Convert]::FromBase64String([IO.File]::ReadAllText($SignaturePath))
        if ($bytes.Length -ne 64) { throw 'Invalid Ed25519 signature' }
        [IO.File]::WriteAllText($pub, $PublicKey, [Text.Encoding]::ASCII)
        [IO.File]::WriteAllBytes($raw, $bytes)
        & $Verifier pkeyutl -verify -pubin -inkey $pub -rawin -in $ZipPath -sigfile $raw
        if ($LASTEXITCODE -ne 0) { throw 'Ed25519 signature check failed' }
    }
}

function Confirm-PitwallRelease($ZipPath, $Assets, $Name) {
    $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keygen.exe'
    $sshAsset = $Assets | Where-Object name -eq "$Name.sshsig" | Select-Object -First 1
    $rawAsset = $Assets | Where-Object name -eq "$Name.sig" | Select-Object -First 1
    $ssl = @("$env:ProgramFiles\Git\usr\bin\openssl.exe", "$env:ProgramFiles\Git\mingw64\bin\openssl.exe") |
        Where-Object { (Test-Path -LiteralPath $_ -PathType Leaf) -and ((& $_ version) -match '^OpenSSL 3\.') } | Select-Object -First 1
    if ($rawAsset -and $ssl) {
        $key = "-----BEGIN PUBLIC KEY-----`nMCowBQYDK2VwAyEACFsLejgqJ3O8rHtf0Q2qCAfq1zKcLHKJDLgx3cCQ5MI=`n-----END PUBLIC KEY-----`n"
        Invoke-WebRequest -Uri $rawAsset.browser_download_url -OutFile "$ZipPath.sig" -UseBasicParsing
        Assert-PitwallSignature $ZipPath "$ZipPath.sig" $ssl $key
    } elseif ($sshAsset -and (Test-Path -LiteralPath $ssh -PathType Leaf)) {
        $signer = 'AAAAC3NzaC1lZDI1NTE5AAAAIAhbC3o4KidzvKx7X9ENqggH6tcynCxyiQy4Md3AkOTC'
        Invoke-WebRequest -Uri $sshAsset.browser_download_url -OutFile "$ZipPath.sshsig" -UseBasicParsing
        Assert-PitwallSignature $ZipPath "$ZipPath.sshsig" $ssh $signer
    } else {
        throw 'Cannot verify this release. Install Git for Windows with OpenSSL 3 or use a release with an OpenSSH signature and Windows OpenSSH Client.'
    }
}

function Restore-PitwallInstall($Backup, $Destination) {
    try {
        Rename-Item -LiteralPath $Backup -NewName (Split-Path -Leaf $Destination) -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $Destination -PathType Container)) { throw 'missing destination' }
    } catch {
        throw "Restore failed. Keep the backup at $Backup and recover it before retrying."
    }
}

foreach ($d in $dest, $staged, $old) {
    if (-not (Test-PitwallFolder $d)) {
        throw "$d already exists and is not a pitwall install (or holds other files); refusing to replace it. Set PITWALL_INSTALL_DIR to an empty or new folder."
    }
}
Assert-PitwallStopped
New-Item -ItemType Directory -Force $tmp | Out-Null

try {
    $zip = Join-Path $tmp $asset
    if ($env:PITWALL_ZIP) {
        Write-Host "pitwall: using local zip $($env:PITWALL_ZIP)"
        Copy-Item -LiteralPath $env:PITWALL_ZIP -Destination $zip
    } else {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $api = if ($env:PITWALL_VERSION) { "https://api.github.com/repos/$repo/releases/tags/$($env:PITWALL_VERSION)" }
               else { "https://api.github.com/repos/$repo/releases/latest" }
        $rel = Invoke-RestMethod -Uri $api -Headers @{ 'User-Agent' = 'pitwall-installer' }
        if ($rel -is [array]) { $rel = $rel[0] }
        if (-not $rel) { throw "no release found for $repo" }
        $a = $rel.assets | Where-Object name -eq $asset | Select-Object -First 1
        if (-not $a) { throw "release $($rel.tag_name) has no $asset" }
        $tagName = $rel.tag_name
        Write-Host "pitwall: downloading $($rel.tag_name)..."
        Invoke-WebRequest -Uri $a.browser_download_url -OutFile $zip -UseBasicParsing

        # Fail closed: never install a download that could not be verified.
        $sum = $rel.assets | Where-Object name -eq "$asset.sha256" | Select-Object -First 1
        if (-not $sum) { throw "release $($rel.tag_name) has no $asset.sha256; refusing to install an unverified download" }
        $sumFile = Join-Path $tmp "$asset.sha256"
        Invoke-WebRequest -Uri $sum.browser_download_url -OutFile $sumFile -UseBasicParsing
        $expected = ((Get-Content -Raw $sumFile).Trim() -split '\s+')[0].ToLower()
        if ($expected -notmatch '^[0-9a-f]{64}$') { throw "$asset.sha256 is not a SHA-256 checksum; refusing to install" }
        $actual = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
        if ($expected -ne $actual) { throw "checksum mismatch (expected $expected, got $actual)" }
        Confirm-PitwallRelease $zip $rel.assets $asset
        Write-Host "pitwall: checksum and signature OK"
    }

    $unz = Join-Path $tmp 'unz'
    Expand-Archive -Path $zip -DestinationPath $unz -Force
    foreach ($required in 'pitwall_app.exe', 'pitwall.exe') {
        if (-not (Test-Path -LiteralPath (Join-Path $unz $required) -PathType Leaf)) { throw "zip does not contain $required" }
    }
    $choice = $null
    if (-not $update -and $env:PITWALL_SKIP_INIT -ne '1' -and $tagName -and
        [Environment]::UserInteractive -and (Test-Path -LiteralPath (Join-Path $unz 'data/pitwall-setup-v1') -PathType Leaf)) {
        $setup = Start-Process -FilePath (Join-Path $unz 'pitwall_app.exe') -WorkingDirectory $unz -ArgumentList @('--setup', ('"' + $dest + '"'), $tagName) -Wait -PassThru
        $choice = Get-PitwallSetupChoice $setup.ExitCode
        if (-not $choice) { Write-Host 'pitwall: installation cancelled'; return }
    }
    Assert-PitwallStopped
    if (-not (Test-Path -LiteralPath $dest) -and (Test-Path -LiteralPath $old)) {
        throw "A previous install is still at $old. Restore it before retrying."
    }
    foreach ($d in $staged, $old) {
        if (-not (Test-PitwallFolder $d)) { throw "Cannot replace $d" }
        if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
    }
    $parent = Split-Path -Parent $dest
    if ($parent) { New-Item -ItemType Directory -Force $parent | Out-Null }
    $stagingStarted = $true
    Copy-Item -LiteralPath $unz -Recurse -Destination $staged

    Assert-PitwallStopped
    if (-not (Test-PitwallFolder $dest)) { throw "Cannot replace $dest" }

    # Swap: <dest> -> <dest>.old (retry while a process still holds a file), <dest>.new -> <dest>.
    $hadOld = Test-Path -LiteralPath $dest
    if ($hadOld) {
        $moved = $false
        for ($i = 0; $i -lt 60 -and -not $moved; $i++) {
            try { Rename-Item -LiteralPath $dest -NewName (Split-Path -Leaf $old) -ErrorAction Stop; $moved = $true }
            catch { Start-Sleep -Milliseconds 500 }
        }
        if (-not $moved) { throw "a program is still using $dest; nothing was changed" }
    }
    try {
        Rename-Item -LiteralPath $staged -NewName (Split-Path -Leaf $dest) -ErrorAction Stop
    } catch {
        if ($hadOld) {
            Restore-PitwallInstall $old $dest
            throw "Installation failed. The previous version was restored."
        }
        throw "Could not install pitwall at $dest."
    }
    if ($hadOld -and (Test-PitwallFolder $old)) { Remove-Item -LiteralPath $old -Recurse -Force -ErrorAction SilentlyContinue }

    $app = Join-Path $dest 'pitwall_app.exe'
    $exe = Join-Path $dest 'pitwall.exe'
    # Shell.Application, not WScript.Shell: the latter turns letters outside the system code page into '?',
    # so a Korean desktop folder on an English Windows failed. It only edits existing files, hence the empty one.
    # A missing shortcut must not stop the install halfway: warn and go on.
    function New-PitwallShortcut($path) {
        $made = $false
        try {
            if (-not (Test-Path -LiteralPath $path)) {
                [IO.File]::WriteAllBytes($path, [byte[]]@())
                $made = $true
            }
            $folder = (New-Object -ComObject Shell.Application).NameSpace((Split-Path -Parent $path))
            $s = $folder.ParseName((Split-Path -Leaf $path)).GetLink
            $s.Path = $app
            $s.WorkingDirectory = $dest
            $s.SetIconLocation($app, 0)
            $s.Save()
        } catch {
            if ($made) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
            Write-Warning "pitwall: could not create the shortcut $path ($($_.Exception.Message))"
        }
    }

    # Start menu shortcut (+ desktop unless PITWALL_NO_DESKTOP=1)
    $lnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'pitwall.lnk'
    New-PitwallShortcut $lnk
    $desk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'pitwall.lnk'
    if ($update) {
        if (Test-Path $desk) { New-PitwallShortcut $desk }   # do not bring back a deleted shortcut
    } elseif ($env:PITWALL_NO_DESKTOP -ne '1' -and (-not $choice -or $choice.Desktop)) { New-PitwallShortcut $desk }

    # Windows keeps showing the old icon for the same exe path until its icon cache is refreshed.
    $ie4 = Join-Path $env:WINDIR 'System32\ie4uinit.exe'
    if (Test-Path $ie4) { try { & $ie4 -show } catch { } }

    # Uninstaller next to the app. Settings > Apps > pitwall > Uninstall runs it.
    $uninstall = Join-Path $dest 'uninstall.ps1'
    @'
# pitwall uninstaller (written by install.ps1). Removes only what install.ps1 added;
# keeps your pitwall settings in ~/.pitwall so a reinstall picks them up.
$ErrorActionPreference = 'Continue'
$dest = Split-Path -Parent $MyInvocation.MyCommand.Path
Write-Host "pitwall: uninstalling from $dest"
$exe = Join-Path $dest 'pitwall.exe'
$running = Get-Process pitwall_app, pitwall, pitwall-hook, OpenConsole -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and [IO.Path]::GetDirectoryName($_.Path) -eq $dest }
if ($running) { throw 'Quit pitwall and stop its sessions before uninstalling.' }
if (Test-Path -LiteralPath $exe) {
    & $exe uninstall-app --help *> $null
    if ($LASTEXITCODE -eq 0) {
        & $exe uninstall-app
        return
    }
}
$manifest = Join-Path $dest 'pitwall-files.txt'
if (-not (Test-Path -LiteralPath $manifest -PathType Leaf)) { throw 'Missing install list.' }
$ErrorActionPreference = 'Stop'
$owned = [IO.File]::ReadAllLines($manifest)
if (Test-Path -LiteralPath $exe) {
    # Removes only pitwall's hooks from ~/.claude/settings.json (backup first).
    & $exe init --uninstall --yes
    if ($LASTEXITCODE -ne 0) { throw "Could not disconnect hooks." }
}
foreach ($l in @(
    (Join-Path ([Environment]::GetFolderPath('Programs')) 'pitwall.lnk'),
    (Join-Path ([Environment]::GetFolderPath('Desktop')) 'pitwall.lnk'))) {
    if (Test-Path -LiteralPath $l -PathType Leaf) { Remove-Item -LiteralPath $l -Force -ErrorAction Stop }
}
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\pitwall'
if (Test-Path -LiteralPath $key) { Remove-Item -LiteralPath $key -Recurse -Force -ErrorAction Stop }
if ((Test-Path -LiteralPath (Join-Path $dest 'pitwall.exe')) -and (Test-Path -LiteralPath (Join-Path $dest 'pitwall_app.exe'))) {
    $files = 'pitwall.exe', 'pitwall_app.exe', 'pitwall-hook.exe', 'flutter_windows.dll', 'msvcp140.dll',
        'vcruntime140.dll', 'vcruntime140_1.dll', 'conpty.dll', 'OpenConsole.exe', 'LICENSE', 'uninstall.ps1',
        'pitwall-files.txt'
    $data = Join-Path $dest 'data'
    if ($owned -contains 'data' -and (Test-Path -LiteralPath $data -PathType Container)) {
        if ((Get-Item -LiteralPath $data -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Cannot remove a linked data folder.'
        }
        Remove-Item -LiteralPath $data -Recurse -Force
    }
    foreach ($name in $files) {
        $file = Join-Path $dest $name
        if ($owned -contains $name -and (Test-Path -LiteralPath $file -PathType Leaf)) {
            Remove-Item -LiteralPath $file -Force
        }
    }
    if (-not (Get-ChildItem -LiteralPath $dest -Force)) { [IO.Directory]::Delete($dest) }
    Write-Host "pitwall: removed. Your settings are kept in $env:USERPROFILE\.pitwall"
} else {
    Write-Host "pitwall: $dest does not look like a pitwall install; leaving the folder in place"
}
'@ | Set-Content -Encoding UTF8 -LiteralPath $uninstall

    # Install list (DESIGN.md M6.10): the top-level names pitwall put here, so uninstall and updates leave
    # everything else alone. The folder was just swapped in, so every release name in it is ours.
    $ours = @(Get-ChildItem -LiteralPath $dest -Force | ForEach-Object Name | Where-Object { $releaseNames -contains $_ }) + 'pitwall-files.txt'
    [IO.File]::WriteAllLines((Join-Path $dest 'pitwall-files.txt'), [string[]]($ours | Select-Object -Unique))

    # Register under Settings > Apps (per-user)
    # Version from the release tag; run the new exe only for a local zip.
    $ver = if ($tagName) { $tagName -replace '^v', '' } else { ((& $exe --version) -replace '^pitwall\s+', '').Trim() }
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\pitwall'
    New-Item -Path $key -Force | Out-Null
    $size = [int]((Get-ChildItem -Recurse -File -LiteralPath $dest | Measure-Object Length -Sum).Sum / 1KB)
    # pitwall.exe removes itself with a progress window, without PowerShell (DESIGN.md M6.10).
    # Older releases (PITWALL_VERSION) don't have that command: keep the script for them.
    & $exe uninstall-app --help *> $null
    $cmd = if ($LASTEXITCODE -eq 0) { "`"$exe`" uninstall-app" }
           else { "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$uninstall`"" }
    $props = @{
        DisplayName = 'pitwall'; DisplayVersion = $ver; Publisher = 'pitwall';
        DisplayIcon = "$app,0"; InstallLocation = $dest;
        UninstallString = $cmd;
        URLInfoAbout = "https://github.com/$repo"; HelpLink = "https://github.com/$repo/issues"
    }
    Remove-ItemProperty -Path $key -Name QuietUninstallString -ErrorAction SilentlyContinue
    foreach ($k in $props.Keys) { Set-ItemProperty -Path $key -Name $k -Value $props[$k] }
    foreach ($k in 'NoModify', 'NoRepair') { New-ItemProperty -Path $key -Name $k -Value 1 -PropertyType DWord -Force | Out-Null }
    New-ItemProperty -Path $key -Name EstimatedSize -Value $size -PropertyType DWord -Force | Out-Null

    Write-Host "pitwall: installed $ver to $dest"

    if ($update) {
        Write-Host "pitwall: starting the app"
        Start-Process -FilePath $app -WorkingDirectory $dest
        return
    }

    if ($choice) {
        if ($choice.Launch) { Start-Process -FilePath $app -WorkingDirectory $dest }
    } elseif ($env:PITWALL_SKIP_INIT -ne '1') {
        Write-Host ""
        Write-Host "pitwall: review Claude Code and Codex hooks (when available). Each change requires confirmation."
        & $exe init
        if ($LASTEXITCODE -ne 0) { Write-Warning "pitwall is installed. Hook setup did not finish. Connect from Settings in pitwall." }
    }

    Write-Host ""
    Write-Host "Done. Start 'pitwall' from the Start menu or the desktop shortcut."
    Write-Host "Uninstall: Settings > Apps > pitwall > Uninstall (or run '$uninstall')"
}
catch {
    if ($update) {
        Write-Host ""
        Write-Host "pitwall: update failed: $($_.Exception.Message)" -ForegroundColor Red
        Read-Host "Press Enter to close" | Out-Null
    }
    throw
}
finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    if ($stagingStarted -and (Test-Path -LiteralPath $staged) -and (Test-PitwallFolder $staged)) { Remove-Item -Recurse -Force -LiteralPath $staged -ErrorAction SilentlyContinue }
}
