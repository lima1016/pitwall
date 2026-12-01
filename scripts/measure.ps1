# pitwall 오래 켜 두기 측정 (DESIGN.md M6.7 "측정").
# pitwall(서버)·pitwall_app(앱) 프로세스의 CPU(쓴 코어 수), working set, private bytes를
# 정한 간격마다 CSV로 남긴다. 프로세스를 건드리지 않고 읽기만 한다.
#
#   powershell -ExecutionPolicy Bypass -File scripts\measure.ps1 -Minutes 60 -IntervalSeconds 10 -Out measure.csv
#
# 결과 CSV: time, process, pid, cpu_cores, working_set_mb, private_mb

param(
    [double]$Minutes = 60,
    [int]$IntervalSeconds = 10,
    [string]$Out = "pitwall-measure-$(Get-Date -Format yyyyMMdd-HHmmss).csv",
    [string[]]$Names = @("pitwall", "pitwall_app")
)

$ErrorActionPreference = "Stop"
"time,process,pid,cpu_cores,working_set_mb,private_mb" | Set-Content -Encoding ascii $Out

# pid → 직전 CPU 시간(초)
$last = @{}
$end = (Get-Date).AddMinutes($Minutes)
$prevTime = Get-Date
while ((Get-Date) -lt $end) {
    $now = Get-Date
    $elapsed = ($now - $prevTime).TotalSeconds
    $prevTime = $now
    foreach ($p in Get-Process -Name $Names -ErrorAction SilentlyContinue) {
        $cpu = $p.TotalProcessorTime.TotalSeconds
        $inv = [System.Globalization.CultureInfo]::InvariantCulture
        $cores = ""
        if ($last.ContainsKey($p.Id) -and $elapsed -gt 0) {
            $cores = [string]::Format($inv, "{0:F3}", ($cpu - $last[$p.Id]) / $elapsed)
        }
        $last[$p.Id] = $cpu
        $line = [string]::Format($inv, "{0},{1},{2},{3},{4:F1},{5:F1}", $now.ToString("s"), $p.ProcessName, $p.Id,
            $cores, ($p.WorkingSet64 / 1MB), ($p.PrivateMemorySize64 / 1MB))
        Add-Content -Encoding ascii $Out $line
        Write-Host $line
    }
    Start-Sleep -Seconds $IntervalSeconds
}
Write-Host "saved: $Out"
