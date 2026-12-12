<#
.SYNOPSIS
  Сравнение профилей эксперимента (A..F или любые метки) по замерам ARK и Ollama из папок результатов CPULab.

.DESCRIPTION
  Замеры группируются по метке (START.bat -Profile E ... или -Label X). Замеры с записью ETW исключаются.
  Для каждой метрики разница с контролем проверяется против разброса: эффект засчитывается, если он больше
  MinEffect % И больше 2 стандартных ошибок разности (≈ 95 %). Иначе — «неопределённо» (статистически не отличить).
  Вердикт по играм — по приоритетам проекта: стабильность кадра (P99, P99,9, кадры > 50/100 мс, 1% и 0,1% Low)
  важнее среднего FPS. Рост 1%/0,1% Low и P99 при неизменном среднем FPS — самостоятельный положительный результат.
  Порядок прогонов должен чередоваться (A, E, A, E ...), дрейф контроля показывается отдельно.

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
if (-not ('CpuLab.NumaApi' -as [type])) { Add-Type -Path @((Join-Path $PSScriptRoot 'lib\CpuLab.cs'), (Join-Path $PSScriptRoot 'lib\Numa.cs')) -IgnoreWarnings }
. (Join-Path $PSScriptRoot 'lib\Report.ps1')
$runs = @(); $llm = @(); $notes = @()
foreach ($d in $Dirs) {
  $rj = Join-Path (Join-Path $d 'raw') 'results.json'; if (-not (Test-Path $rj)) { Write-Warning "нет $rj"; continue }
  $Res = Get-Content -Raw -Encoding UTF8 $rj | ConvertFrom-Json
  $label = if ($Res.params.label) { [string]$Res.params.label } elseif ($Res.params.profile) { [string]$Res.params.profile } else { 'без_метки' }
  $nodes = if ($Res.topology.numa_api) { @($Res.topology.numa_api).Count } else { @($Res.topology.numa).Count }
  foreach ($c in @($Res.profile.checks)) { if ($c -and -not $c.numa_ok) { $notes += "$(Split-Path $d -Leaf): COD не соответствует профилю ($($c.when))" } }
  foreach ($run in @($Res.ark.runs)) {
    if (-not $run.presentmon_csv) { continue }
    if ($run.etw) { $notes += "$(Split-Path $d -Leaf) замер $($run.index): запись ETW — исключён"; continue }
    $f = [CpuLab.Frames]::Analyze((Join-Path (Join-Path $d 'raw') $run.presentmon_csv), $null, 5, 5)
    if ($f.Error) { Write-Warning "$d $($run.presentmon_csv): $($f.Error)"; continue }
    $runs += [pscustomobject]@{ label = $label; started = $Res.started; dir = (Split-Path $d -Leaf); file = $f.File; numa = $nodes
      avg = $f.AvgFps; low1 = $f.Low1Fps; low01 = $f.Low01Fps; p95 = $f.P95Ms; p99 = $f.P99Ms; p999 = $f.P999Ms; h33 = $f.Hitches33; h50 = $f.Hitches50; h100 = $f.Hitches100; gpu = $f.GpuBusyRatio }
  }
  foreach ($o in @($Res.ollama.runs)) { if ($o -and $o.gen_tok_s -gt 0) { $llm += [pscustomobject]@{ label = $label; dir = (Split-Path $d -Leaf); gen = [double]$o.gen_tok_s; prompt = [double]$o.prompt_tok_s; ttft = [double]$o.ttft_ms; total = [double]$o.total_s } } }
}
if (-not $runs.Count -and -not $llm.Count) { throw 'нет замеров ARK или Ollama' }

function Mean($v) { $a = @($v); if (-not $a.Count) { return [double]::NaN }; ($a | Measure-Object -Average).Average }
function Var($v) { $a = @($v); if ($a.Count -lt 2) { return 0 }; $m = Mean $a; (($a | ForEach-Object { ($_ - $m) * ($_ - $m) }) | Measure-Object -Sum).Sum / ($a.Count - 1) }
# знак: +1 — больше лучше, -1 — меньше лучше; для счётчиков рывков порог — по абсолютной разнице
$gameKeys = [ordered]@{ avg = @(1, 'Средний FPS'); low1 = @(1, '1% Low'); low01 = @(1, '0,1% Low'); p95 = @(-1, 'P95, мс'); p99 = @(-1, 'P99, мс'); p999 = @(-1, 'P99,9, мс'); h33 = @(-1, 'кадров > 33,3 мс'); h50 = @(-1, 'кадров > 50 мс'); h100 = @(-1, 'кадров > 100 мс') }
$llmKeys = [ordered]@{ gen = @(1, 'Генерация, ток/с'); prompt = @(1, 'Промпт, ток/с'); ttft = @(-1, 'Первый токен, мс'); total = @(-1, 'Всего, с') }

function Compare-Set($rows, $keys, [string]$base) {
  $res = @()
  $b = @($rows | Where-Object { $_.label -eq $base })
  foreach ($g in ($rows | Group-Object label | Sort-Object Name)) {
    $rs = @($g.Group); $row = [ordered]@{ label = $g.Name; n = $rs.Count; m = @{}; sd = @{}; d = @{}; s = @{} }
    foreach ($k in $keys.Keys) {
      $v = @($rs | ForEach-Object { [double]$_.$k }); $row.m[$k] = Mean $v; $row.sd[$k] = [math]::Sqrt((Var $v))
      if ($g.Name -ne $base -and $b.Count) {
        $a = @($b | ForEach-Object { [double]$_.$k }); $se = [math]::Sqrt((Var $a) / $a.Count + (Var $v) / $v.Count)
        $diff = ((Mean $v) - (Mean $a)) * $keys[$k][0]
        $ma = Mean $a; $pct = if ([math]::Abs($ma) -gt 1e-9) { 100 * $diff / [math]::Abs($ma) } else { $(if ($diff -ne 0) { 100 * [math]::Sign($diff) } else { 0 }) }
        if ([math]::Abs($pct) -lt 1e-9) { $pct = 0.0 }
        $row.d[$k] = $pct
        $isCount = $k -match '^h\d+$'
        $big = if ($isCount) { [math]::Abs($diff) -ge 1 } else { [math]::Abs($pct) -ge $MinEffect }
        $row.s[$k] = if ($a.Count -lt 3 -or $v.Count -lt 3) { 'мало замеров' } elseif ($big -and [math]::Abs($diff) -gt 2 * $se) { $(if ($diff -gt 0) { 'лучше' } else { 'хуже' }) } else { 'неопределённо' }
      }
    }
    $res += [pscustomobject]$row
  }
  $res
}

$game = if ($runs.Count) { Compare-Set $runs $gameKeys $Baseline } else { @() }
foreach ($r in $game) {
  if ($r.label -eq $Baseline) { $r | Add-Member verdict 'контроль'; continue }
  if (-not $r.s.Count) { $r | Add-Member verdict "нет контроля $Baseline"; continue }
  $s = $r.s
  $stab = @('low1', 'low01', 'p99', 'p999', 'h50', 'h100')
  $better = @($stab | Where-Object { $s[$_] -eq 'лучше' }); $worse = @($gameKeys.Keys | Where-Object { $s[$_] -eq 'хуже' })
  $v = if (@($s.Values | Where-Object { $_ -eq 'мало замеров' }).Count) { 'мало замеров (< 3 на режим)' }
       elseif ($worse.Count -and $better.Count) { 'смешанный: ' + (($better | ForEach-Object { $gameKeys[$_][1] }) -join ', ') + ' лучше; ' + (($worse | ForEach-Object { $gameKeys[$_][1] }) -join ', ') + ' хуже' }
       elseif ($worse.Count) { 'УХУДШЕНИЕ: ' + (($worse | ForEach-Object { $gameKeys[$_][1] }) -join ', ') }
       elseif ($better.Count) { 'ПОДТВЕРЖДЁННОЕ УЛУЧШЕНИЕ стабильности: ' + (($better | ForEach-Object { $gameKeys[$_][1] }) -join ', ') + $(if ($s.avg -eq 'лучше') { ' и среднего FPS' } else { '' }) }
       elseif ($s.avg -eq 'лучше') { 'улучшение среднего FPS (стабильность без значимых изменений)' }
       else { 'статистически неопределённо: отличия в пределах разброса' }
  $r | Add-Member verdict $v
}
$llmRes = if ($llm.Count) { Compare-Set $llm $llmKeys $Baseline } else { @() }
foreach ($r in $llmRes) { $r | Add-Member verdict $(if ($r.label -eq $Baseline) { 'контроль' } elseif (@($r.s.Values | Where-Object { $_ -eq 'хуже' }).Count) { 'ХУЖЕ: ' + ((@($r.s.Keys | Where-Object { $r.s[$_] -eq 'хуже' } | ForEach-Object { $llmKeys[$_][1] })) -join ', ') } elseif (@($r.s.Values | Where-Object { $_ -eq 'лучше' }).Count) { 'лучше: ' + ((@($r.s.Keys | Where-Object { $r.s[$_] -eq 'лучше' } | ForEach-Object { $llmKeys[$_][1] })) -join ', ') } elseif (@($r.s.Values | Where-Object { $_ -eq 'мало замеров' }).Count) { 'мало замеров' } else { 'неопределённо' }) }

# дрейф контроля
$bs = @($runs | Where-Object { $_.label -eq $Baseline } | Sort-Object started)
$drift = if ($bs.Count -ge 2) { 100 * ($bs[-1].avg - $bs[0].avg) / $bs[0].avg } else { $null }
$drift1 = if ($bs.Count -ge 2) { 100 * ($bs[-1].low1 - $bs[0].low1) / $bs[0].low1 } else { $null }

function Cell($r, $k, $fmt) { $t = (N $r.m[$k] $fmt) + ' ± ' + (N $r.sd[$k] $fmt); if ($r.d.ContainsKey($k)) { $t += ' (' + (N $r.d[$k] '+0.0;-0.0') + ' %, ' + $r.s[$k] + ')' }; $t }
foreach ($r in $game) { "{0,-4} n={1}  FPS {2}  1%Low {3}  0,1%Low {4}  P99 {5}  >50мс {6}  → {7}" -f $r.label, $r.n, (Cell $r 'avg' '0.0'), (Cell $r 'low1' '0.0'), (Cell $r 'low01' '0.0'), (Cell $r 'p99' '0.00'), (Cell $r 'h50' '0.0'), $r.verdict }
foreach ($r in $llmRes) { "Ollama {0,-4} n={1}  генерация {2}  первый токен {3}  → {4}" -f $r.label, $r.n, (Cell $r 'gen' '0.00'), (Cell $r 'ttft' '0'), $r.verdict }
if ($drift -ne $null) { "Дрейф контроля {0}: средний FPS {1:+0.0;-0.0} %, 1% Low {2:+0.0;-0.0} %{3}" -f $Baseline, $drift, $drift1, $(if ([math]::Abs($drift) -gt $MinEffect -or [math]::Abs($drift1) -gt 2 * $MinEffect) { ' — БОЛЬШЕ порога, сравнение ненадёжно' } else { '' }) }
foreach ($n in $notes) { "Примечание: $n" }

if (-not $Out) { $Out = Join-Path ([Environment]::GetFolderPath('Desktop')) ('CPULab-сравнение-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.html') }
$gHead = @('Профиль', 'n') + @($gameKeys.Values | ForEach-Object { $_[1] }) + @('Вердикт')
$gRows = @($game | ForEach-Object { $r = $_; , (@($r.label, $r.n) + @($gameKeys.Keys | ForEach-Object { Cell $r $_ $(if ($_ -match '^h') { '0.0' } elseif ($_ -match '^p') { '0.00' } else { '0.0' }) }) + @($r.verdict)) })
$lHead = @('Профиль', 'n') + @($llmKeys.Values | ForEach-Object { $_[1] }) + @('Вердикт')
$lRows = @($llmRes | ForEach-Object { $r = $_; , (@($r.label, $r.n) + @($llmKeys.Keys | ForEach-Object { Cell $r $_ $(if ($_ -eq 'gen') { '0.00' } else { '0.0' }) }) + @($r.verdict)) })
$rt = Table @('Папка', 'Профиль', 'NUMA', 'Файл', 'FPS', '1% Low', '0,1% Low', 'P99', 'P99,9', '>33', '>50', '>100') ($runs | ForEach-Object { , @($_.dir, $_.label, $_.numa, $_.file, (N $_.avg '0.0'), (N $_.low1 '0.0'), (N $_.low01 '0.0'), (N $_.p99 '0.00'), (N $_.p999 '0.0'), $_.h33, $_.h50, $_.h100) })
$html = "<!DOCTYPE html><html lang='ru'><head><meta charset='utf-8'><title>CPULab — сравнение профилей</title><style>body{font:14px system-ui,'Segoe UI',sans-serif;margin:24px;max-width:1300px}table{border-collapse:collapse;margin:8px 0}td,th{border:1px solid #ccc;padding:3px 8px;vertical-align:top}th{background:#f4f4f4}.note{color:#666}</style></head><body>" +
  "<h1>Сравнение профилей (контроль: $(Esc $Baseline))</h1><p class='note'>Значение ± стандартное отклонение; в скобках — изменение относительно контроля (+ — лучше) и статистический вывод: «лучше/хуже» — эффект больше $MinEffect % (для счётчиков рывков — хотя бы на 1 кадр) и больше 2 стандартных ошибок разности; «неопределённо» — в пределах разброса. Замеры с записью ETW исключены.</p>" +
  "<h2>ARK</h2>" + $(if ($gRows.Count) { Table $gHead $gRows } else { '<p>Нет замеров.</p>' }) +
  "<p>Дрейф контроля: $(if ($drift -ne $null) { 'средний FPS ' + (N $drift '+0.0;-0.0') + ' %, 1% Low ' + (N $drift1 '+0.0;-0.0') + ' %' } else { '—' }).</p>" +
  "<h2>Ollama</h2>" + $(if ($lRows.Count) { Table $lHead $lRows } else { '<p>Нет замеров.</p>' }) +
  $(if ($notes.Count) { '<h2>Примечания</h2><ul>' + (($notes | ForEach-Object { '<li>' + (Esc $_) + '</li>' }) -join '') + '</ul>' } else { '' }) +
  "<h2>Замеры</h2>$rt</body></html>"
[IO.File]::WriteAllText($Out, $html, (New-Object Text.UTF8Encoding($true)))
"Отчёт: $Out"
