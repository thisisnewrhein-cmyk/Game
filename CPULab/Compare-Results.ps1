<#
.SYNOPSIS
  Сравнение режимов эксперимента по замерам ARK из нескольких папок результатов CPULab.

.DESCRIPTION
  Каждая папка — прогон с меткой (START.bat -Stages ark -Label H). Замеры группируются по метке.
  Улучшение признаётся только если средний FPS И 1% Low выросли больше чем на MinEffect %
  и больше 2 стандартных ошибок разности, а P99 не ухудшился; при < 3 замерах на режим вердикта нет.
  Порядок прогонов должен чередоваться: A, H, A, H, A, H (контроль дрейфа).

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\Compare-Results.ps1 -Baseline A (Get-ChildItem $env:USERPROFILE\Desktop -Directory -Filter 'CPULab-*').FullName
#>
[CmdletBinding(PositionalBinding = $false)]
param(
  [Parameter(Mandatory = $true, ValueFromRemainingArguments = $true)][string[]]$Dirs,
  [string]$Baseline = 'A',
  [double]$MinEffect = 2.0,
  [string]$Out = ''
)
$ErrorActionPreference = 'Stop'
Add-Type -Path (Join-Path $PSScriptRoot 'lib\CpuLab.cs')
. (Join-Path $PSScriptRoot 'lib\Report.ps1')
$runs = @()
foreach ($d in $Dirs) {
  $rj = Join-Path $d 'raw\results.json'; if (-not (Test-Path $rj)) { Write-Warning "нет $rj"; continue }
  $R = Get-Content -Raw -Encoding UTF8 $rj | ConvertFrom-Json
  $label = if ($R.params.label) { [string]$R.params.label } else { 'без_метки' }
  foreach ($run in @($R.ark.runs)) {
    if (-not $run.presentmon_csv) { continue }
    $f = [CpuLab.Frames]::Analyze((Join-Path $d ('raw\' + $run.presentmon_csv)), $null, 5, 5)
    if ($f.Error) { Write-Warning "$d $($run.presentmon_csv): $($f.Error)"; continue }
    $runs += [pscustomobject]@{ label = $label; started = $R.started; dir = (Split-Path $d -Leaf); file = $f.File; avg = $f.AvgFps; low1 = $f.Low1Fps; low01 = $f.Low01Fps; p99 = $f.P99Ms; gpu = $f.GpuBusyRatio; hitches = $f.Hitches50 }
  }
}
if (-not $runs.Count) { throw 'нет замеров ARK' }
function Mean($v) { ($v | Measure-Object -Average).Average }
function Var($v) { $m = Mean $v; if ($v.Count -lt 2) { return 0 }; (($v | ForEach-Object { ($_ - $m) * ($_ - $m) }) | Measure-Object -Sum).Sum / ($v.Count - 1) }
$keys = [ordered]@{ avg = 1; low1 = 1; low01 = 1; p99 = -1 }
$base = @($runs | Where-Object { $_.label -eq $Baseline })
$rows = @()
foreach ($g in ($runs | Group-Object label | Sort-Object Name)) {
  $rs = @($g.Group); $row = [ordered]@{ label = $g.Name; n = $rs.Count }
  foreach ($k in $keys.Keys) { $v = @($rs | ForEach-Object { $_.$k }); $row[$k] = Mean $v; $row[$k + '_sd'] = [math]::Sqrt((Var $v)) }
  $sig = @{}; $delta = @{}
  if ($g.Name -ne $Baseline -and $base.Count) {
    foreach ($k in $keys.Keys) {
      $a = @($base | ForEach-Object { $_.$k }); $b = @($rs | ForEach-Object { $_.$k })
      $se = [math]::Sqrt((Var $a) / $a.Count + (Var $b) / $b.Count)
      $diff = ((Mean $b) - (Mean $a)) * $keys[$k]; $pct = 100 * $diff / (Mean $a); $delta[$k] = $pct
      $sig[$k] = if ($diff -gt 0 -and $pct -ge $MinEffect -and $diff -gt 2 * $se) { 'лучше' } elseif ($diff -lt 0 -and -$pct -ge $MinEffect -and -$diff -gt 2 * $se) { 'хуже' } else { 'шум' }
    }
    $row.verdict = if ($rs.Count -lt 3 -or $base.Count -lt 3) { 'мало замеров (<3)' } elseif ($sig.avg -eq 'лучше' -and $sig.low1 -eq 'лучше' -and $sig.p99 -ne 'хуже') { 'ПОДТВЕРЖДЁННОЕ УЛУЧШЕНИЕ' } elseif ($sig.Values -contains 'хуже') { 'УХУДШЕНИЕ' } else { 'нет значимого эффекта' }
  } else { $row.verdict = $(if ($g.Name -eq $Baseline) { 'контроль' } else { "нет контроля $Baseline" }) }
  $row.delta = $delta; $row.sig = $sig; $rows += [pscustomobject]$row
}
# дрейф контроля по времени
$bs = @($base | Sort-Object started)
$drift = if ($bs.Count -ge 2) { 100 * ($bs[-1].avg - $bs[0].avg) / $bs[0].avg } else { $null }
foreach ($r in $rows) { "{0,-6} n={1}  FPS {2,6:N1}±{3:N1}  1%Low {4,6:N1}  0,1%Low {5,6:N1}  P99 {6,5:N1} мс  ΔFPS {7}  Δ1% {8}  {9}" -f $r.label, $r.n, $r.avg, $r.avg_sd, $r.low1, $r.low01, $r.p99, $(if ($r.delta.avg -ne $null) { '{0:+0.0;-0.0}%' -f $r.delta.avg } else { '' }), $(if ($r.delta.low1 -ne $null) { '{0:+0.0;-0.0}%' -f $r.delta.low1 } else { '' }), $r.verdict }
if ($drift -ne $null) { "Дрейф контроля {0}: {1:+0.0;-0.0}%{2}" -f $Baseline, $drift, $(if ([math]::Abs($drift) -gt $MinEffect) { ' — БОЛЬШЕ порога, сравнение ненадёжно' } else { '' }) }
if (-not $Out) { $Out = Join-Path ([Environment]::GetFolderPath('Desktop')) ('CPULab-сравнение-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.html') }
$tbl = Table @('Режим', 'n', 'Средний FPS', '±σ', '1% Low', '0,1% Low', 'P99, мс', 'Δ FPS', 'Δ 1% Low', 'Δ P99 (+ лучше)', 'Вердикт') ($rows | ForEach-Object { , @($_.label, $_.n, (N $_.avg '0.0'), (N $_.avg_sd '0.0'), (N $_.low1 '0.0'), (N $_.low01 '0.0'), (N $_.p99 '0.00'), $(if ($_.delta.avg -ne $null) { (N $_.delta.avg '+0.0;-0.0') + '%' }), $(if ($_.delta.low1 -ne $null) { (N $_.delta.low1 '+0.0;-0.0') + '%' }), $(if ($_.delta.p99 -ne $null) { (N $_.delta.p99 '+0.0;-0.0') + '%' }), $_.verdict) })
$rt = Table @('Папка', 'Режим', 'Файл', 'FPS', '1% Low', '0,1% Low', 'P99', 'GPUBusy/кадр', 'Кадров >50 мс') ($runs | ForEach-Object { , @($_.dir, $_.label, $_.file, (N $_.avg '0.0'), (N $_.low1 '0.0'), (N $_.low01 '0.0'), (N $_.p99 '0.00'), (N $_.gpu '0.00'), $_.hitches) })
$html = "<!DOCTYPE html><html lang='ru'><head><meta charset='utf-8'><title>CPULab — сравнение режимов</title><style>body{font:14px system-ui,'Segoe UI',sans-serif;margin:24px}table{border-collapse:collapse}td,th{border:1px solid #ccc;padding:3px 8px}th{background:#f4f4f4}</style></head><body><h1>Сравнение режимов (контроль: $(Esc $Baseline))</h1>$tbl<p>Дрейф контроля: $(if ($drift -ne $null) { (N $drift '+0.0;-0.0') + '%' } else { '—' }). Улучшение = рост среднего FPS и 1% Low больше $MinEffect% и больше 2 стандартных ошибок без ухудшения P99.</p><h2>Замеры</h2>$rt</body></html>"
[IO.File]::WriteAllText($Out, $html, (New-Object Text.UTF8Encoding($true)))
"Отчёт: $Out"
