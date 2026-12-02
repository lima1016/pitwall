# 측정: 빌드(렌더러) × 펫 끔/켬, 매번 새로 실행. 실제 pitwall과 섞이지 않게 APPDATA·PITWALL_HOME·포트를 임시로 둔다.
param([int]$Warm = 60, [int]$Sample = 60, [string[]]$Variants = @('Default', 'Enabled', 'Disabled'), [int]$Repeat = 1)
$base = "$PSScriptRoot\memprobe"  # 빌드 3벌(Default/Enabled/Disabled 폴더)을 여기에 둔다
$realApp = "$env:APPDATA\pitwall"
$realHome = "$env:USERPROFILE\.pitwall"
$inv = [Globalization.CultureInfo]::InvariantCulture
$csv = "$base\result.csv"
if (-not (Test-Path $csv)) { 'variant,pet,run,ws_avg,ws_max,priv_avg,priv_max,gpu_shared_avg,gpu_ded_avg,threads,cpu_avg' | Out-File $csv -Encoding utf8 }

function Get-GpuMem([int]$procId) {
  $sh = 0.0; $de = 0.0
  try {
    $s = (Get-Counter "\GPU Process Memory(pid_${procId}_*)\Shared Usage", "\GPU Process Memory(pid_${procId}_*)\Dedicated Usage" -ErrorAction Stop).CounterSamples
    $sh = [double](($s | Where-Object { $_.Path -like '*shared usage' } | Measure-Object CookedValue -Sum).Sum)
    $de = [double](($s | Where-Object { $_.Path -like '*dedicated usage' } | Measure-Object CookedValue -Sum).Sum)
  } catch {}
  @(($sh / 1MB), ($de / 1MB))
}

foreach ($r in 1..$Repeat) {
  foreach ($v in $Variants) {
    foreach ($pet in $false, $true) {
      $tag = "$v-pet$([int]$pet)-r$r"
      $tmp = "$base\run\$tag"
      if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
      New-Item -ItemType Directory -Force "$tmp\appdata\pitwall", "$tmp\home" | Out-Null
      # 앱 설정: 실제 것을 복사하고 펫만 바꾼다
      $j = Get-Content "$realApp\app_settings.json" -Raw | ConvertFrom-Json
      $j.pet.enabled = $pet
      $j | ConvertTo-Json -Depth 10 | Out-File "$tmp\appdata\pitwall\app_settings.json" -Encoding utf8
      if (Test-Path "$realApp\pets") { Copy-Item -Recurse "$realApp\pets" "$tmp\appdata\pitwall\pets" }
      # 서버 설정: 프로젝트 목록은 그대로, 포트만 다르게
      (Get-Content "$realHome\config.toml" -Raw) -replace '(?m)^port\s*=.*$', 'port = 18690' | Out-File "$tmp\home\config.toml" -Encoding utf8

      $psi = [Diagnostics.ProcessStartInfo]::new("$base\$v\pitwall_app.exe")
      $psi.WorkingDirectory = "$base\$v"
      $psi.UseShellExecute = $false
      $psi.EnvironmentVariables['APPDATA'] = "$tmp\appdata"
      $psi.EnvironmentVariables['PITWALL_HOME'] = "$tmp\home"
      $app = [Diagnostics.Process]::Start($psi)
      Start-Sleep $Warm
      $ws = @(); $pv = @(); $gs = @(); $gd = @()
      $c0 = $app.TotalProcessorTime; $t0 = Get-Date
      for ($i = 0; $i -lt $Sample; $i += 2) {
        $app.Refresh()
        $ws += $app.WorkingSet64 / 1MB; $pv += $app.PrivateMemorySize64 / 1MB
        $g = Get-GpuMem $app.Id; $gs += $g[0]; $gd += $g[1]
        Start-Sleep 2
      }
      $app.Refresh()
      $cpu = ($app.TotalProcessorTime - $c0).TotalSeconds / ((Get-Date) - $t0).TotalSeconds * 100
      $th = $app.Threads.Count
      # 끄기: 앱과, 이 실행이 띄운 서버(임시 runtime.json의 pid)
      $srvPid = $null
      try { $srvPid = (Get-Content "$tmp\home\runtime.json" -Raw | ConvertFrom-Json).pid } catch {}
      Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue
      if ($srvPid) { $sp = Get-Process -Id $srvPid -ErrorAction SilentlyContinue; if ($sp -and $sp.Path -like "$base*") { Stop-Process -Id $srvPid -Force } }
      Start-Sleep 3
      $line = [string]::Format($inv, '{0},{1},{2},{3:F0},{4:F0},{5:F0},{6:F0},{7:F0},{8:F0},{9},{10:F1}', $v, [int]$pet, $r,
        ($ws | Measure-Object -Average).Average, ($ws | Measure-Object -Maximum).Maximum,
        ($pv | Measure-Object -Average).Average, ($pv | Measure-Object -Maximum).Maximum,
        ($gs | Measure-Object -Average).Average, ($gd | Measure-Object -Average).Average, $th, $cpu)
      $line | Out-File $csv -Append -Encoding utf8
      $line
    }
  }
}
