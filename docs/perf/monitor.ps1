param([int]$Seconds = 360, [string]$Out = "$PSScriptRoot\monitor.csv")
# pitwall_app + pitwall(server) 1초 샘플: CPU(코어 %), 메모리, GPU 3D %, GPU 메모리, 펫 켜짐, 창 상태.
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class W { [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
 [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow(); }
"@
$inv = [Globalization.CultureInfo]::InvariantCulture
$settings = "$env:APPDATA\pitwall\app_settings.json"
$app = Get-Process pitwall_app | Select-Object -First 1
$srv = Get-Process pitwall | Select-Object -First 1
$prevA = $app.TotalProcessorTime; $prevS = $srv.TotalProcessorTime; $prevT = Get-Date
"ts,sec,app_cpu,srv_cpu,app_ws_mb,app_priv_mb,srv_ws_mb,gpu3d,gpu_shared_mb,gpu_ded_mb,pet,pet_size,minimized,foreground,claude_procs" | Out-File $Out -Encoding utf8
$pfx = "pid_$($app.Id)_"
$eng = [Diagnostics.PerformanceCounterCategory]::new('GPU Engine').GetInstanceNames() | ? { $_ -like "$pfx*" -and $_ -match 'engtype_3d$' } |
  % { [Diagnostics.PerformanceCounter]::new('GPU Engine', 'Utilization Percentage', $_, $true) }
$mem = [Diagnostics.PerformanceCounterCategory]::new('GPU Process Memory').GetInstanceNames() | ? { $_.StartsWith($pfx) }
$shc = $mem | % { [Diagnostics.PerformanceCounter]::new('GPU Process Memory', 'Shared Usage', $_, $true) }
$dec = $mem | % { [Diagnostics.PerformanceCounter]::new('GPU Process Memory', 'Dedicated Usage', $_, $true) }
$eng | % { [void]$_.NextValue() }
$t0 = Get-Date
while (((Get-Date) - $t0).TotalSeconds -lt $Seconds) {
  Start-Sleep -Milliseconds 1000
  $c = [pscustomobject]@{ CounterSamples = @(
    $eng | % { [pscustomobject]@{ Path = 'utilization'; CookedValue = $_.NextValue() } }
    $shc | % { [pscustomobject]@{ Path = 'shared'; CookedValue = $_.NextValue() } }
    $dec | % { [pscustomobject]@{ Path = 'dedicated'; CookedValue = $_.NextValue() } }) }
  $app.Refresh(); $srv.Refresh(); $now = Get-Date; $dt = ($now - $prevT).TotalSeconds
  $ac = ($app.TotalProcessorTime - $prevA).TotalSeconds / $dt * 100; $sc = ($srv.TotalProcessorTime - $prevS).TotalSeconds / $dt * 100
  $prevA = $app.TotalProcessorTime; $prevS = $srv.TotalProcessorTime; $prevT = $now
  $g = ($c.CounterSamples | ? { $_.Path -match 'utilization' } | Measure-Object CookedValue -Sum).Sum
  $sh = ($c.CounterSamples | ? { $_.Path -match 'shared' } | Measure-Object CookedValue -Sum).Sum / 1MB
  $de = ($c.CounterSamples | ? { $_.Path -match 'dedicated' } | Measure-Object CookedValue -Sum).Sum / 1MB
  $pet = ''; $ps = ''
  try { $j = Get-Content $settings -Raw | ConvertFrom-Json; $pet = [int][bool]$j.pet.enabled; $ps = $j.pet.size } catch {}
  $h = $app.MainWindowHandle
  $min = [int][W]::IsIconic($h); $fg = [int]([W]::GetForegroundWindow() -eq $h)
  $cl = @(Get-Process claude -ErrorAction SilentlyContinue).Count
  [string]::Format($inv, "{0:HH:mm:ss},{1:F0},{2:F1},{3:F1},{4},{5},{6},{7:F1},{8:F0},{9:F0},{10},{11},{12},{13},{14}",
    $now, ($now - $t0).TotalSeconds, $ac, $sc, [int]($app.WorkingSet64 / 1MB), [int]($app.PrivateMemorySize64 / 1MB),
    [int]($srv.WorkingSet64 / 1MB), $g, $sh, $de, $pet, $ps, $min, $fg, $cl) | Out-File $Out -Append -Encoding utf8
}
