# CPU Optimization Lab — построение единого HTML-отчёта из raw\ (результаты, pdh.csv, hwinfo.csv, PresentMon, nvidia-smi).
# Подключается из Run-CPULab.ps1; можно запустить отдельно: Rebuild-Report.ps1 <папка результатов>.

$script:ci = [Globalization.CultureInfo]::InvariantCulture
. (Join-Path $PSScriptRoot 'Report22.ps1')
function N([double]$x, [string]$f = '0.##') { if ([double]::IsNaN($x) -or [double]::IsInfinity($x)) { '' } else { $x.ToString($f, $script:ci) } }
function Esc([object]$s) { [System.Net.WebUtility]::HtmlEncode([string]$s) }
function D([object]$x, [string]$f = 'N0') { if ($x -eq $null -or $x -eq '') { '—' } else { ([double]$x).ToString($f) } }
function Avg($xs) { $a = @($xs | Where-Object { $_ -ne $null -and -not [double]::IsNaN([double]$_) }); if ($a.Count) { ($a | Measure-Object -Average).Average } else { $null } }
function MinOf($xs) { $a = @($xs | Where-Object { $_ -ne $null -and -not [double]::IsNaN([double]$_) }); if ($a.Count) { ($a | Measure-Object -Minimum).Minimum } else { $null } }
function MaxOf($xs) { $a = @($xs | Where-Object { $_ -ne $null -and -not [double]::IsNaN([double]$_) }); if ($a.Count) { ($a | Measure-Object -Maximum).Maximum } else { $null } }
function Median($xs) { $a = @($xs | Where-Object { $_ -ne $null } | Sort-Object); if (-not $a.Count) { return $null }; $m = [int][math]::Floor(($a.Count - 1) / 2); if ($a.Count % 2) { [double]$a[$m] } else { ([double]$a[$m] + [double]$a[$m + 1]) / 2 } }
function ToD($s) { $d = 0.0; if ([double]::TryParse([string]$s, [Globalization.NumberStyles]::Float, $script:ci, [ref]$d)) { $d } else { $null } }

# ------------------------------------------------------------------ CSV по этапам (агрегация в C# — секунды вместо минут)
function Load-StageCsv([string]$path) { [CpuLab.StageCsv]::Load($path) }
function NaNull([double]$v) { if ([double]::IsNaN($v) -or [double]::IsInfinity($v)) { $null } else { $v } }
function S-Avg($S, [string]$stage, [string]$col) { if (-not $S) { return $null }; NaNull $S.Avg($stage, $col) }
function S-Max($S, [string]$stage, [string]$col) { if (-not $S) { return $null }; NaNull $S.Max($stage, $col) }
function Cols($S, [string]$regex) { if (-not $S) { @() } else { @($S.Cols | Where-Object { $_ -match $regex }) } }

# ------------------------------------------------------------------ SVG (одна серия = slot 1; до 3 серий — slots 1–3; подсказки через <title>)
function Svg-Bars($labels, $values, [string]$unit, $refs = @(), [int]$W = 760, [int]$Hh = 260, [string]$xTitle = '', $tips = $null) {
  $n = @($values).Count; if (-not $n) { return '' }
  $l = 56; $r = 16; $t = 16; $b = 44
  $vmax = [double](MaxOf (@($values) + @($refs | ForEach-Object { $_.v }))) * 1.08; if (-not $vmax) { $vmax = 1 }
  $pw = $W - $l - $r; $ph = $Hh - $t - $b; $bw = $pw / $n; $gap = [math]::Min(6, $bw * 0.25)
  $sb = New-Object Text.StringBuilder
  [void]$sb.Append("<svg class='chart' viewBox='0 0 $W $Hh' role='img'>")
  for ($i = 0; $i -le 4; $i++) {
    $v = $vmax * $i / 4; $y = $t + $ph - $ph * $i / 4
    [void]$sb.Append("<line class='grid' x1='$l' x2='$($W - $r)' y1='$(N $y)' y2='$(N $y)'/><text class='tick' x='$($l - 6)' y='$(N ($y + 4))' text-anchor='end'>$(N $v '0')</text>")
  }
  for ($i = 0; $i -lt $n; $i++) {
    $v = [double]@($values)[$i]; $x = $l + $i * $bw + $gap / 2; $h = $ph * $v / $vmax; $y = $t + $ph - $h
    $tip = if ($tips) { @($tips)[$i] } else { "$(@($labels)[$i]): $(N $v '0') $unit" }
    [void]$sb.Append("<g class='hit'><rect x='$(N ($l + $i * $bw))' y='$t' width='$(N $bw)' height='$ph' fill='transparent'/><path class='bar' d='M$(N $x) $(N ($t + $ph)) V$(N ($y + 4)) q0 -4 4 -4 H$(N ($x + $bw - $gap - 4)) q4 0 4 4 V$(N ($t + $ph)) Z'/><title>$(Esc $tip)</title></g>")
    if ($n -le 30) { [void]$sb.Append("<text class='tick' x='$(N ($x + ($bw - $gap) / 2))' y='$($Hh - $b + 16)' text-anchor='middle'>$(Esc @($labels)[$i])</text>") }
  }
  foreach ($rf in $refs) {
    $y = $t + $ph - $ph * $rf.v / $vmax
    [void]$sb.Append("<line class='ref' x1='$l' x2='$($W - $r)' y1='$(N $y)' y2='$(N $y)'/><text class='reflabel' x='$($W - $r - 4)' y='$(N ($y - 4))' text-anchor='end'>$(Esc $rf.label)</text>")
  }
  if ($xTitle) { [void]$sb.Append("<text class='axis' x='$(N ($l + $pw / 2))' y='$($Hh - 6)' text-anchor='middle'>$(Esc $xTitle)</text>") }
  [void]$sb.Append("<text class='axis' x='12' y='$(N ($t + $ph / 2))' transform='rotate(-90 12 $(N ($t + $ph / 2)))' text-anchor='middle'>$(Esc $unit)</text></svg>")
  $sb.ToString()
}

function Svg-Lines($series, [string]$yUnit, [string]$xTitle, [switch]$LogX, $xTicks = $null, [int]$W = 760, [int]$Hh = 280, $xFmt = { param($x) N $x '0' }) {
  $l = 56; $r = 110; $t = 16; $b = 44; $pw = $W - $l - $r; $ph = $Hh - $t - $b
  $allX = @(); $allY = @(); foreach ($s in $series) { foreach ($p in $s.points) { $allX += [double]$p[0]; $allY += [double]$p[1] } }
  if (-not $allX.Count) { return '' }
  $tx = { param($x) if ($LogX) { [math]::Log([double]$x, 2) } else { [double]$x } }
  $x0 = & $tx ($allX | Measure-Object -Minimum).Minimum; $x1 = & $tx ($allX | Measure-Object -Maximum).Maximum; if ($x1 -eq $x0) { $x1 = $x0 + 1 }
  $ymax = ($allY | Measure-Object -Maximum).Maximum * 1.08; if (-not $ymax) { $ymax = 1 }
  $mapX = { param($x) $l + $pw * ((& $tx $x) - $x0) / ($x1 - $x0) }; $mapY = { param($y) $t + $ph - $ph * $y / $ymax }
  $sb = New-Object Text.StringBuilder
  [void]$sb.Append("<svg class='chart' viewBox='0 0 $W $Hh' role='img'>")
  for ($i = 0; $i -le 4; $i++) { $v = $ymax * $i / 4; $y = & $mapY $v; [void]$sb.Append("<line class='grid' x1='$l' x2='$($l + $pw)' y1='$(N $y)' y2='$(N $y)'/><text class='tick' x='$($l - 6)' y='$(N ($y + 4))' text-anchor='end'>$(N $v '0.#')</text>") }
  if ($xTicks) { foreach ($xt in $xTicks) { $x = & $mapX $xt.v; [void]$sb.Append("<text class='tick' x='$(N $x)' y='$($t + $ph + 16)' text-anchor='middle'>$(Esc $xt.label)</text>") } }
  $si = 0
  foreach ($s in $series) {
    $si++; $cls = "s$si"
    $d = ($s.points | ForEach-Object { "$(N (& $mapX $_[0])),$(N (& $mapY $_[1]))" }) -join ' L'
    [void]$sb.Append("<path class='line $cls' d='M$d'/>")
    foreach ($p in $s.points) {
      $cx = & $mapX $p[0]; $cy = & $mapY $p[1]
      [void]$sb.Append("<g class='hit'><circle cx='$(N $cx)' cy='$(N $cy)' r='9' fill='transparent'/><circle class='dot $cls' cx='$(N $cx)' cy='$(N $cy)' r='3'/><title>$(Esc $s.name): $(& $xFmt $p[0]) → $(N $p[1] '0.##') $yUnit</title></g>")
    }
    $last = $s.points[-1]
    [void]$sb.Append("<text class='dlabel' x='$(N ((& $mapX $last[0]) + 8))' y='$(N ((& $mapY $last[1]) + 4 + ($si - 1) * 13))'>$(Esc $s.name)</text>")
  }
  [void]$sb.Append("<text class='axis' x='$(N ($l + $pw / 2))' y='$($Hh - 6)' text-anchor='middle'>$(Esc $xTitle)</text>")
  [void]$sb.Append("<text class='axis' x='12' y='$(N ($t + $ph / 2))' transform='rotate(-90 12 $(N ($t + $ph / 2)))' text-anchor='middle'>$(Esc $yUnit)</text></svg>")
  $sb.ToString()
}

$script:Seq = @('#cce3fd', '#9dc8f7', '#6aabf1', '#338ced', '#257de0', '#2370cd', '#1b64be', '#1757ac', '#0f4a96', '#0e3d7e')
function Svg-Heat($labels, $matrix, [string]$unit) {
  $n = @($labels).Count; if (-not $n) { return '' }
  $cell = [math]::Max(14, [math]::Min(28, [int](640 / $n))); $l = 40; $t = 30
  $W = $l + $cell * $n + 160; $Hh = $t + $cell * $n + 10
  $vals = @(); foreach ($row in $matrix) { foreach ($v in $row) { if ($v -ne $null) { $vals += [double]$v } } }
  $vmin = ($vals | Measure-Object -Minimum).Minimum; $vmax = ($vals | Measure-Object -Maximum).Maximum; if ($vmax -eq $vmin) { $vmax = $vmin + 1 }
  $sb = New-Object Text.StringBuilder
  [void]$sb.Append("<svg class='chart' viewBox='0 0 $W $Hh' role='img'>")
  for ($i = 0; $i -lt $n; $i++) {
    [void]$sb.Append("<text class='tick' x='$($l - 4)' y='$(N ($t + $i * $cell + $cell * 0.7))' text-anchor='end'>$(@($labels)[$i])</text>")
    [void]$sb.Append("<text class='tick' x='$(N ($l + $i * $cell + $cell / 2))' y='$($t - 6)' text-anchor='middle'>$(@($labels)[$i])</text>")
    for ($j = 0; $j -lt $n; $j++) {
      $v = @($matrix[$i])[$j]; if ($v -eq $null) { continue }
      $k = [int][math]::Floor(($script:Seq.Count - 1) * ([double]$v - $vmin) / ($vmax - $vmin))
      [void]$sb.Append("<rect x='$($l + $j * $cell + 1)' y='$($t + $i * $cell + 1)' width='$($cell - 2)' height='$($cell - 2)' rx='2' fill='$($script:Seq[$k])'><title>LP $(@($labels)[$i]) → LP $(@($labels)[$j]): $(N $v '0.#') $unit</title></rect>")
    }
  }
  $lx = $l + $cell * $n + 24
  for ($k = 0; $k -lt $script:Seq.Count; $k++) { [void]$sb.Append("<rect x='$lx' y='$($t + $k * 16)' width='16' height='14' rx='2' fill='$($script:Seq[$k])'/>") }
  [void]$sb.Append("<text class='tick' x='$($lx + 22)' y='$($t + 11)'>$(N $vmin '0') $unit</text><text class='tick' x='$($lx + 22)' y='$($t + ($script:Seq.Count - 1) * 16 + 11)'>$(N $vmax '0') $unit</text></svg>")
  $sb.ToString()
}

function Table($headers, $rows) {
  $sb = New-Object Text.StringBuilder
  [void]$sb.Append('<table><tr>'); foreach ($h in $headers) { [void]$sb.Append("<th>$(Esc $h)</th>") }; [void]$sb.Append('</tr>')
  foreach ($r in $rows) { [void]$sb.Append('<tr>'); foreach ($c in $r) { [void]$sb.Append("<td>$(Esc $c)</td>") }; [void]$sb.Append('</tr>') }
  [void]$sb.Append('</table>'); $sb.ToString()
}
function Details([string]$title, [string]$inner) { "<details><summary>$(Esc $title)</summary>$inner</details>" }

# ================================================================== отчёт
function Build-Report($R, [string]$Raw, [string]$HtmlPath) {
  $nom = [double]$R.topology.nominal_mhz
  $lpCount = [int]$R.topology.logical_processors
  $P = Load-StageCsv (Join-Path $Raw 'pdh.csv')
  $HW = Load-StageCsv (Join-Path $Raw 'hwinfo.csv')
  $diagPath = Join-Path $Raw 'diag\diagnostics.json'
  $Diag = if (Test-Path $diagPath) { Get-Content -Raw -Encoding UTF8 $diagPath | ConvertFrom-Json } else { $null }
  $findings = New-Object System.Collections.ArrayList   # @{ level = ok|warn|bad|info; title; text }
  function Add-F([string]$lvl, [string]$title, [string]$text) { [void]$findings.Add(@{ level = $lvl; title = $title; text = $text }) }

  # --- PDH: эффективная частота LP по этапу
  # Экземпляры «Processor Information»: «группа,номер» или (при нескольких NUMA-узлах, напр. Cluster-on-Die) «узел,номер в узле».
  $instOf = @{}
  $insts = @(Cols $P '% Processor Performance\|\d+,\d+$' | ForEach-Object { ($_ -split '\|')[-1] })
  $byFirst = @{}; foreach ($i in $insts) { $a = [int]($i -split ',')[0]; $byFirst[$a] += 1 }
  $numaList = @($R.topology.numa | Sort-Object { [int]$_.node })
  $nodeNaming = ($byFirst.Count -gt 1 -and $byFirst.Count -eq $numaList.Count)
  foreach ($i in $insts) {
    $a = [int]($i -split ',')[0]; $b = [int]($i -split ',')[1]
    $lp = if ($nodeNaming) { $nl = @(@($numaList[$a].lps) | Sort-Object { [int]$_ }); if ($b -lt $nl.Count) { [int]$nl[$b] } else { -1 } } else { $a * 64 + $b }
    if ($lp -ge 0) { $instOf[$lp] = $i }
  }
  $hasTime = (Cols $P '% Processor Time\|').Count -gt 0
  function Pdh-LpMHz([string]$stage, [int]$lp) { if (-not $instOf.ContainsKey($lp)) { return $null }; $v = S-Avg $P $stage ("\Processor Information(*)\% Processor Performance|" + $instOf[$lp]); if ($v -ne $null) { $nom * $v / 100 } else { $null } }
  function Pdh-LpBusy([string]$stage, [int]$lp) {
    if (-not $instOf.ContainsKey($lp)) { return $null }; $i = $instOf[$lp]
    if ($hasTime) { return S-Avg $P $stage ("\Processor Information(*)\% Processor Time|" + $i) }
    # % Processor Utility = занятость x (частота/номинал) => занятость = Utility / Performance
    $u = S-Avg $P $stage ("\Processor Information(*)\% Processor Utility|" + $i); $pf = S-Avg $P $stage ("\Processor Information(*)\% Processor Performance|" + $i)
    if ($u -ne $null -and $pf) { [math]::Min(100, 100 * $u / $pf) } else { $null }
  }

  # --- HWiNFO: нужные столбцы
  $hwCoreClk = Cols $HW '\| Core \d+ Clock.*\[MHz\]$'
  $hwEffClk = Cols $HW '\| Core \d+ (T\d )?Effective Clock \[MHz\]$'
  $hwRing = Cols $HW '\| .*(Uncore|Ring|LLC).*(Clock|Ratio|Frequency)'
  $hwPkgPw = Cols $HW '\| CPU Package Power \[W\]$'
  $hwTemp = Cols $HW '\| (CPU Package|Core Max|Core \d+) \[.?.?C\]$'
  $hwThr = Cols $HW '\| .*(Throttling|Limit Exceeded|PROCHOT|Power Limit Reason)'
  $hwPL = Cols $HW '\| .*(PL1|PL2|Power Limit (1|2)|Long Duration|Short Duration).*\[W\]$'
  $hwVrm = Cols $HW '(VRM|MOS|VR [A-Z]|VR_)'
  function HwStage([string]$stage) {
    if (-not $HW -or -not $HW.Has($stage)) { return $null }
    $ring = $null; $ringRaw = ''
    foreach ($c in $hwRing) { $v = S-Avg $HW $stage $c; if ($v -ne $null) { $ringRaw = $c; $ring = if ($c -match '\[x\]$' -or $c -match 'Ratio') { $v * 100 } else { $v }; break } }
    $cc = if ($stage -eq 'single') {
      Avg (@($R.topology.cores) | ForEach-Object { $k = $_.core; $col = $hwCoreClk | Where-Object { $_ -match ("\| Core " + $k + " Clock") } | Select-Object -First 1; if ($col) { S-Avg $HW ("single-core" + $k) $col } })
    } else { Avg ($hwCoreClk | ForEach-Object { S-Avg $HW $stage $_ }) }
    [ordered]@{
      core_clock = $cc
      core_clock_max = MaxOf ($hwCoreClk | ForEach-Object { S-Max $HW $stage $_ })
      eff_clock = Avg ($hwEffClk | ForEach-Object { S-Avg $HW $stage $_ })
      ring_mhz = $ring; ring_col = $ringRaw
      pkg_w = Avg ($hwPkgPw | ForEach-Object { S-Avg $HW $stage $_ }); pkg_w_max = MaxOf ($hwPkgPw | ForEach-Object { S-Max $HW $stage $_ })
      temp_max = MaxOf ($hwTemp | ForEach-Object { S-Max $HW $stage $_ })
      throttle = @($hwThr | Where-Object { (S-Max $HW $stage $_) -gt 0 } | ForEach-Object { ($_ -split '\| ')[-1] })
      vrm_max = MaxOf ($hwVrm | ForEach-Object { S-Max $HW $stage $_ })
      # Показания не менялись весь этап (HWiNFO не успевал опрашивать датчики) — значения недостоверны
      stale = ($HW.Rows($stage) -ge 5 -and $hwPkgPw.Count -and (S-Max $HW $stage $hwPkgPw[0]) -eq (S-Avg $HW $stage $hwPkgPw[0]))
    }
  }

  # ================= Проба турбо
  $pr = $R.probe
  $turboHtml = ''
  $single = @(); $multi = @()
  if ($pr -and $pr.single) { $single = @($pr.single) }
  if ($pr -and $pr.multi) { $multi = @($pr.multi) }
  $maxT = [double]$R.params.max_turbo_mhz; $allT = [double]$R.params.all_core_turbo_mhz
  $f1 = Median ($single | ForEach-Object { $_.mhz }); if ($f1 -eq $null -and $multi.Count) { $f1 = [double]$multi[0].avg_mhz }
  $fAll = if ($multi.Count) { [double]$multi[-1].avg_mhz } else { $null }
  if ($f1 -ne $null) {
    $tol = 0.03
    if ($fAll -ne $null -and $fAll -ge $maxT * (1 - $tol)) {
      Add-F 'ok' 'Turbo Boost Unlock: АКТИВЕН' ("Все {0} ядер одновременно работают на {1:N0} МГц (максимум турбо {2:N0})." -f $multi[-1].active_cores, $fAll, $maxT)
    } elseif ($f1 -ge $maxT * (1 - $tol)) {
      Add-F 'info' 'Turbo Boost Unlock: не активен (штатный турбо)' ("1 ядро: {0:N0} МГц, все ядра: {1:N0} МГц — штатная таблица ступеней." -f $f1, $fAll)
    } elseif ($f1 -le $allT * (1 + $tol) -and $f1 -ge $nom * 1.05) {
      Add-F 'warn' 'Однопоточный турбо недоступен' ("Даже одно нагруженное ядро получает только {0:N0} МГц (ожидалось ~{1:N0}). Вероятная причина — простаивающие ядра не уходят в C3/C6 (в BIOS отключены «CPU C3/C6 Report») и считаются активными. Проверка — эксперимент Б1 в docs/03-аудит-BIOS.md." -f $f1, $maxT)
    } elseif ($f1 -lt $nom * 1.05) {
      Add-F 'bad' 'Турбо не работает' ("Частота под нагрузкой {0:N0} МГц ≈ номинал {1:N0}. Проверьте Turbo Mode в BIOS, план питания (максимальное состояние процессора) и флаги ограничений." -f $f1, $nom)
    } else {
      Add-F 'info' 'Турбо: промежуточный результат' ("1 ядро {0:N0} МГц, все ядра {1:N0} МГц." -f $f1, $fAll)
    }
    # перекрёстная проверка метода с Windows
    $cross = @()
    foreach ($s in $single) { $w = Pdh-LpMHz ("single-core" + $s.core) $s.lp; if ($w) { $cross += [math]::Abs($w - $s.mhz) / $s.mhz } }
    $crossErr = Avg $cross
    if ($crossErr -ne $null -and $crossErr -gt 0.06) { Add-F 'warn' 'Методы измерения частоты расходятся' ("Проба IMUL и счётчик Windows различаются в среднем на {0:P0}. Доверяйте HWiNFO (Core Clock)." -f $crossErr) }

    $labels = @($multi | ForEach-Object { [string]$_.active_cores })
    $vals = @($multi | ForEach-Object { [double]$_.avg_mhz })
    $turboHtml += "<h3>Частота по числу активных физических ядер</h3>" + (Svg-Bars $labels $vals 'МГц' @(@{ v = $maxT; label = "макс. турбо $maxT" }, @{ v = $allT; label = "штатно все ядра $allT" }) 760 260 'активных ядер (по одному потоку на ядро)')
    $turboHtml += Details 'Таблица' (Table @('Активных ядер', 'Средняя, МГц', 'Минимальная, МГц') ($multi | ForEach-Object { , @($_.active_cores, $_.avg_mhz, $_.min_mhz) }))
    if ($single.Count) {
      $turboHtml += "<h3>Одно ядро: каждое физическое ядро по очереди</h3>" + (Svg-Bars @($single | ForEach-Object { "Я" + $_.core }) @($single | ForEach-Object { [double]$_.mhz }) 'МГц' @(@{ v = $maxT; label = "$maxT" }) 760 220 'физическое ядро' @($single | ForEach-Object { "ядро $($_.core) (LP $($_.lp)): $($_.mhz) МГц" }))
      $turboHtml += Details 'Таблица и сверка со счётчиком Windows' (Table @('Ядро', 'LP', 'Проба IMUL, МГц', 'Счётчик Windows, МГц') ($single | ForEach-Object { , @($_.core, $_.lp, $_.mhz, (D (Pdh-LpMHz ("single-core" + $_.core) $_.lp))) }))
    }
    if ($pr.smt_pair) { $turboHtml += "<p>Два потока на одном ядре (SMT, LP $($pr.smt_pair.lps -join ' и ')): $($pr.smt_pair.mhz_equiv -join ' + ') «экв. МГц» — каждый поток получает эту долю ресурсов ядра.</p>" }
  }

  # ================= Длительная нагрузка / лимиты / Ring
  $hwSus = HwStage 'multi-sustained'; $hwIdle = HwStage 'idle'; $hwSingle = HwStage 'single'; $hwArk = HwStage 'ark'
  $susMHz = $null
  if ($P -and $P.Has('multi-sustained')) { $susMHz = Avg (@($R.topology.cores | ForEach-Object { $_.lps[0] }) | ForEach-Object { Pdh-LpMHz 'multi-sustained' $_ }) }
  if ($pr -and $pr.sustained) {
    $txt = "Все логические процессоры {0} с: частота ядер по Windows ≈ {1} МГц" -f $pr.sustained.seconds, (D $susMHz)
    if ($hwSus -and $hwSus.stale) { $txt += '; показания HWiNFO за этап «замёрзли» (опрос датчиков вытеснялся нагрузкой) — мощность и температура недостоверны, повторите прогон версией 2.1+' }
    elseif ($hwSus) { $txt += "; HWiNFO: Core Clock {0} МГц, пакет {1} Вт (макс. {2}), макс. температура {3} °C" -f (D $hwSus.core_clock), (D $hwSus.pkg_w 'N1'), (D $hwSus.pkg_w_max 'N1'), (D $hwSus.temp_max) }
    $lvl = 'info'
    if ($hwSus -and $hwSus.throttle.Count) { $lvl = 'warn'; $txt += ". Сработали ограничения: " + ($hwSus.throttle -join ', ') }
    elseif ($hwSus -and -not $hwSus.stale) { $txt += '. Флагов троттлинга нет.' }
    Add-F $lvl 'Длительная многопоточная нагрузка' $txt
  }
  # Ring/LLC
  $ringRows = @()
  foreach ($st in @('idle', 'single', 'multi-sustained', 'ark')) { $h = HwStage $st; if ($h -and $h.ring_mhz) { $ringRows += , @($st, (D $h.ring_mhz), $h.ring_col) } }
  if ($ringRows.Count) { Add-F 'info' 'Частота Ring/LLC (Uncore)' (($ringRows | ForEach-Object { "$($_[0]): $($_[1]) МГц" }) -join '; ') }
  else { Add-F 'warn' 'Частота Ring/LLC не измерена' 'Нужен HWiNFO с включённой общей памятью (Shared Memory Support): без драйвера Windows эту частоту не сообщает.' }
  # PL1/PL2
  if ($hwPL.Count) {
    $plTxt = ($hwPL | ForEach-Object { "{0} = {1} Вт" -f (($_ -split '\| ')[-1] -replace ' \[W\]', ''), (D (S-Max $HW 'idle' $_) 'N1') }) -join '; '
    Add-F 'info' 'Лимиты мощности (HWiNFO)' $plTxt
  } else {
    Add-F 'warn' 'PL1/PL2 не прочитаны' ('HWiNFO не публикует значения лимитов для этого процессора в датчиках (или HWiNFO не был запущен). Посмотрите HWiNFO → окно сводки CPU → «Power Limits», сделайте снимок. ' +
      $(if ($hwSus -and $hwSus.pkg_w_max) { "Косвенно: под полной нагрузкой пакет потреблял до {0} Вт; флаги ограничения мощности: {1}." -f (D $hwSus.pkg_w_max 'N1'), $(if ($hwSus.throttle.Count) { $hwSus.throttle -join ', ' } else { 'не срабатывали' }) } else { '' }))
  }

  # ================= Схема питания (ключевые параметры процессора, питание от сети)
  if ($Diag -and $Diag.power -and $Diag.power.processor_settings) {
    $pv = @{}; $alias = $null
    foreach ($ln in ($Diag.power.processor_settings -split "`n")) {
      $t = $ln.Trim()
      if ($t -match '^(GUID|Power Setting GUID|GUID настройки)') { $alias = $null }
      if ($t -match '^(Псевдоним GUID|GUID Alias):\s*(\S+)') { $alias = $Matches[2] }
      elseif ($alias -and $t -match '(от сети|AC Power Setting Index):\s*0x([0-9a-fA-F]+)') { $pv[$alias] = [Convert]::ToInt32($Matches[2], 16); $alias = $null }
    }
    $want = [ordered]@{ PROCTHROTTLEMIN = 'Минимальное состояние процессора, %'; PROCTHROTTLEMAX = 'Максимальное состояние, %'; PERFINCTHRESHOLD = 'Порог повышения частоты (загрузка), %'; PERFDECTHRESHOLD = 'Порог понижения частоты, %'; PERFCHECK = 'Интервал проверки, мс'; PERFBOOSTMODE = 'Режим усиления (2 = агрессивный)'; CPMINCORES = 'Минимум незапаркованных ядер, %'; IDLEDISABLE = 'Отключение простоя (1 = отключён)' }
    $prow = @(); foreach ($k in $want.Keys) { if ($pv.ContainsKey($k)) { $prow += , @($k, $want[$k], $pv[$k]) } }
    $script:powerHtml = if ($prow.Count) { Table @('Параметр', 'Смысл', 'Значение') $prow } else { '' }
    if ($pv.ContainsKey('PROCTHROTTLEMIN')) { Add-F 'info' 'Схема питания' ("{0}; минимальное состояние процессора {1}%, порог повышения частоты {2}%. При минимуме ниже 100% Windows снижает частоту частично загруженных ядер (у Haswell нет аппаратного управления частотой HWP)." -f (($Diag.power.active_scheme -replace '^.*\(', '(') -replace '\s+', ' '), $pv['PROCTHROTTLEMIN'], $pv['PERFINCTHRESHOLD']) }
  }

  # ================= Микрокод, память, NUMA, питание
  $mc = if ($Diag) { $Diag.microcode } else { $null }
  if ($mc) {
    $biosRev = $mc.previous_update_revision; $runRev = $mc.update_revision_running
    $t = "BIOS передал: {0}; работает сейчас: {1}; Windows-загрузчик микрокода (mcupdate_GenuineIntel.dll): {2}." -f $(if ($biosRev) { $biosRev } else { 'нет данных' }), $(if ($runRev) { $runRev } else { 'нет данных' }), $(if ($mc.windows_mcupdate_dll_present) { 'есть' } else { 'нет' })
    $lvl = 'info'
    if ($runRev -eq '0x0' -or (-not $runRev)) { $lvl = 'warn'; $t += ' Процессор работает без обновлений микрокода: нет аппаратных исправлений уязвимостей (Spectre/MDS и др.).' }
    elseif ($biosRev -eq '0x0' -or -not $biosRev) {
      $unlocked = ($fAll -ne $null -and $fAll -ge $maxT * 0.97)
      if ($unlocked) { $t += ' BIOS микрокод не загружает (unlock-прошивка); Windows загружает свой, но Turbo Unlock при этом работает (подтверждено пробой) — исправления уязвимостей из микрокода Windows активны.' }
      else { $t += ' BIOS микрокод не загружает (как в unlock-прошивках), его загружает Windows — по отчётам сообщества это может отменять Turbo Unlock.' }
    }
    Add-F $lvl 'Микрокод' $t
  }
  $memHtml = ''
  if ($Diag -and $Diag.memory -and $Diag.memory.modules) {
    $mods = @($Diag.memory.modules)
    $speeds = @($mods | ForEach-Object { $_.ConfiguredClockSpeed } | Select-Object -Unique)
    Add-F 'info' 'Память' ("{0} модулей, всего {1} ГБ; фактическая скорость: {2} MT/s (номинал модулей: {3})." -f $mods.Count, $Diag.memory.total_gb, ($speeds -join '/'), ((@($mods | ForEach-Object { $_.Speed } | Select-Object -Unique)) -join '/'))
    $memHtml += Details 'Модули памяти' (Table @('Слот', 'Банк', 'ГБ', 'Номинал', 'Факт', 'Производитель', 'Модель') ($mods | ForEach-Object { , @($_.DeviceLocator, $_.BankLabel, [math]::Round($_.Capacity / 1GB), $_.Speed, $_.ConfiguredClockSpeed, $_.Manufacturer, $_.PartNumber) }))
  }
  $numaN = @($R.topology.numa).Count
  Add-F 'info' 'Топология' ("{0} физ. ядер / {1} логических, NUMA-узлов: {2} ({3})." -f $R.topology.physical_cores, $lpCount, $numaN, $(if ($numaN -ge 2) { 'Cluster-on-Die включён' } else { 'Cluster-on-Die выключен или не поддерживается' }))
  $parked = @($R.cpusets_idle | Where-Object { $_.parked }).Count
  if ($R.cpusets_idle) { Add-F 'info' 'Парковка ядер в простое' ("Запарковано логических процессоров: {0} из {1}." -f $parked, $lpCount) }

  # ================= Память и кеш (пробы)
  $latHtml = ''
  if ($pr -and $pr.latency) {
    $lat = @($pr.latency)
    $ticks = @($lat | Where-Object { @(16, 256, 1024, 8192, 32768, 131072, 524288) -contains [int]$_.size_kb } | ForEach-Object { @{ v = $_.size_kb; label = $(if ($_.size_kb -ge 1024) { "$([int]($_.size_kb / 1024)) МБ" } else { "$($_.size_kb) КБ" }) } })
    $latHtml += "<h3>Задержка доступа по размеру блока</h3>" + (Svg-Lines @(@{ name = 'задержка'; points = @($lat | ForEach-Object { , @([double]$_.size_kb, [double]$_.ns) }) }) 'нс' 'размер блока (логарифмическая шкала); L1 32 КБ, L2 256 КБ, L3 30 МБ' -LogX -xTicks $ticks -xFmt { param($x) if ($x -ge 1024) { "$([int]($x / 1024)) МБ" } else { "$x КБ" } })
    $latHtml += Details 'Таблица' (Table @('Блок, КБ', 'нс') ($lat | ForEach-Object { , @($_.size_kb, $_.ns) }))
    $l3 = ($lat | Where-Object { $_.size_kb -ge 4096 -and $_.size_kb -le 16384 } | Select-Object -First 1)
    $dram = $lat[-1]
    Add-F 'info' 'Задержки (проба)' ("L3 (блок {0} МБ): {1} нс; ОЗУ (блок {2} МБ): {3} нс. Сравнивайте между режимами; в .NET к L1/L2 добавляется ~1–2 нс накладных." -f $(if ($l3) { $l3.size_kb / 1024 } else { '?' }), $(if ($l3) { $l3.ns } else { '?' }), ($dram.size_kb / 1024), $dram.ns)
  }
  if ($pr -and $pr.bandwidth) {
    $bw = @($pr.bandwidth)
    $latHtml += "<h3>Пропускная способность чтения</h3>" + (Table @('Потоки', 'ГБ/с') ($bw | ForEach-Object { , @($_.threads, $_.gb_s) }))
    $bmax = MaxOf ($bw | ForEach-Object { $_.gb_s })
    $speed = if ($Diag -and $Diag.memory.modules) { [double](@($Diag.memory.modules)[0].ConfiguredClockSpeed) } else { 2133 }
    $theo4 = 4 * 8 * $speed / 1000
    $lvl = if ($bmax -lt $theo4 * 0.45) { 'warn' } else { 'info' }
    Add-F $lvl 'Пропускная способность ОЗУ' ("Максимум {0} ГБ/с; теоретический предел 4 каналов при {1} MT/s — {2:N1} ГБ/с.{3}" -f $bmax, $speed, $theo4, $(if ($lvl -eq 'warn') { ' Меньше 45% предела: проверьте, что работают все 4 канала (HWiNFO → Memory → Channels).' } else { '' }))
  }
  if ($pr -and $pr.c2c) {
    $lab = @($pr.c2c.lps); $mx = @($pr.c2c.one_way_ns)
    $latHtml += "<h3>Задержка передачи кеш-строки между логическими процессорами (в одну сторону)</h3><p class='note'>Самые светлые клетки вне диагонали — пары SMT одного ядра. Блоки — соседство на кольцевой шине / кластеры COD.</p>" + (Svg-Heat $lab $mx 'нс')
    # проверка пар SMT
    $smtOk = $true; $smtVals = @(); $otherVals = @()
    foreach ($c in $R.topology.cores) { if (@($c.lps).Count -ge 2) { $a = [array]::IndexOf($lab, [int]$c.lps[0]); $b = [array]::IndexOf($lab, [int]$c.lps[1]); if ($a -ge 0 -and $b -ge 0) { $smtVals += [double]@($mx[$a])[$b] } } }
    for ($i = 0; $i -lt $lab.Count; $i++) { for ($j = 0; $j -lt $lab.Count; $j++) { $v = @($mx[$i])[$j]; if ($v -ne $null) { $otherVals += [double]$v } } }
    if ($smtVals.Count) { Add-F 'info' 'Межъядерные задержки' ("Пары SMT (по данным Windows): медиана {0} нс; все пары: медиана {1} нс, максимум {2} нс." -f (N (Median $smtVals) '0.#'), (N (Median $otherVals) '0.#'), (N (MaxOf $otherVals) '0.#')) }
  }

  # ================= ARK
  $arkHtml = ''
  $fs = @()
  if ($R.ark -and $R.ark.runs) {
    foreach ($run in @($R.ark.runs)) {
      if ($run.presentmon_csv) {
        $f = [CpuLab.Frames]::Analyze((Join-Path $Raw $run.presentmon_csv), $null, 5, 5)
        $fs += $f
      }
    }
    $okF = @($fs | Where-Object { -not $_.Error })
    if ($okF.Count) {
      $mean = { param($sel) Avg ($okF | ForEach-Object $sel) }
      $sd = { param($sel) $v = @($okF | ForEach-Object $sel); if ($v.Count -lt 2) { return $null }; $m = Avg $v; [math]::Sqrt((($v | ForEach-Object { ($_ - $m) * ($_ - $m) }) | Measure-Object -Sum).Sum / ($v.Count - 1)) }
      $avgFps = & $mean { $_.AvgFps }; $low1 = & $mean { $_.Low1Fps }; $low01 = & $mean { $_.Low01Fps }; $p99 = & $mean { $_.P99Ms }
      $gb = Avg ($okF | Where-Object { $_.GpuBusyRatio -ge 0 } | ForEach-Object { $_.GpuBusyRatio })
      $bound = if ($gb -eq $null) { 'не определено (нет GPUBusy)' } elseif ($gb -ge 0.9) { 'видеокарта (GPU)' } elseif ($gb -le 0.75) { 'НЕ видеокарта: процессорный поток / синхронизация / ограничитель' } else { 'смешанное' }
      $lvl = if ($gb -ne $null -and $gb -le 0.75) { 'warn' } else { 'info' }
      Add-F $lvl 'ARK: что ограничивает FPS' ("Средний FPS {0:N1} (σ {1}), 1% Low {2:N1}, 0,1% Low {3:N1}, P99 {4:N1} мс. GPUBusy/кадр = {5} → ограничение: {6}." -f $avgFps, (D (& $sd { $_.AvgFps }) 'N1'), $low1, $low01, $p99, (N $gb '0.00'), $bound)
      $slow = Avg ($okF | Where-Object { $_.SlowGpuBusyRatio -ge 0 } | ForEach-Object { $_.SlowGpuBusyRatio })
      $cpuB = Avg ($okF | Where-Object { $_.CpuBusyRatio -ge 0 } | ForEach-Object { $_.CpuBusyRatio })
      if ($slow -ne $null) {
        Add-F $(if ($slow -lt 0.8) { 'warn' } else { 'info' }) 'ARK: рывки (1% самых долгих кадров)' ("В самых долгих кадрах GPU занят лишь {0:P0} времени кадра{1}. Кадров длиннее 50 мс: {2}." -f $slow, $(if ($slow -lt 0.8) { ' — их задерживает не видеокарта, а процессорная сторона (игровой поток, подгрузка ресурсов, компиляция шейдеров, синхронизация)' } else { '' }), (($okF | ForEach-Object { "{0}: {1}{2}" -f $_.File, $_.Hitches50, $(if ($_.Hitches50) { " (с {0:N0} по {1:N0} с)" -f $_.FirstHitchS, $_.LastHitchS } else { '' }) }) -join '; '))
      }
      $pmodes = @($okF | ForEach-Object { $_.PresentModes } | Select-Object -Unique)
      if ($pmodes -match 'Composed') { Add-F 'warn' 'ARK: режим вывода кадров' ("PresentMon: " + ($pmodes -join ' | ') + ". «Composed: Flip» — кадры проходят через композицию рабочего стола (DWM): добавляет задержку, VSync-подобную синхронизацию и может снижать плавность. Обычно причина — оконный режим, оверлей поверх игры (Steam/NVIDIA/Xbox Game Bar/HWiNFO OSD) или «Отключить оптимизацию во весь экран». Цель — «Hardware: Independent Flip».") }
      $arkHtml += "<h3>Замеры кадров</h3>" + (Table @('Файл', 'Кадров', 'с', 'Средний FPS', '1% Low', '0,1% Low', 'P50, мс', 'P99, мс', 'P99.9, мс', 'Рывки >2×медианы, %', 'GPUBusy/кадр', 'CPUBusy/кадр', 'Ограничение') ($okF | ForEach-Object { , @($_.File, $_.Frames, (N $_.DurationS '0'), (N $_.AvgFps '0.0'), (N $_.Low1Fps '0.0'), (N $_.Low01Fps '0.0'), (N $_.P50Ms '0.00'), (N $_.P99Ms '0.00'), (N $_.P999Ms '0.00'), (N $_.StutterPct '0.00'), $(if ($_.GpuBusyRatio -ge 0) { N $_.GpuBusyRatio '0.00' } else { '—' }), $(if ($_.CpuBusyRatio -ge 0) { N $_.CpuBusyRatio '0.00' } else { '—' }), $_.Bound) }))
      $qs = [CpuLab.FrameStats]::Quantiles
      $series = @(); $k = 0
      foreach ($f in $okF | Select-Object -First 3) { $k++; $series += @{ name = "замер $k"; points = @(0..($qs.Count - 1) | ForEach-Object { , @([double]$_, [double]$f.PercentileMs[$_]) }) } }
      $qt = @(0..($qs.Count - 1) | ForEach-Object { @{ v = $_; label = ('P' + (N $qs[$_] '0.#')) } })
      $arkHtml += "<h3>Время кадра по перцентилям (хвост справа — рывки)</h3>" + (Svg-Lines $series 'мс' 'перцентиль времени кадра (неравномерная шкала)' -xTicks $qt -xFmt { param($x) 'P' + (N $qs[[int]$x] '0.#') })
    }
    foreach ($f in @($fs | Where-Object { $_.Error })) { Add-F 'warn' "PresentMon: $($f.File)" $f.Error }

    # Потоки игры
    $runs = @($R.ark.runs)
    $top = @($runs[0].top_threads)
    if ($top.Count) {
      $t1 = [double]$top[0].core_pct
      $tAll = Avg ($runs | ForEach-Object { if ($_.top_threads) { [double]@($_.top_threads)[0].core_pct } })
      $lvl = if ($tAll -ge 92) { 'warn' } else { 'info' }
      $ceil = if ($avgFps -and $tAll -gt 0) { $avgFps * 100 / $tAll } else { $null }
      Add-F $lvl 'ARK: самый нагруженный поток' ("Поток {0} занимает в среднем {1:N1}% одного логического процессора{2}. Игра в целом — {3}% всего процессора.{4}" -f $top[0].tid, $tAll, $(if ($tAll -ge 92) { ' — поток почти насыщен: вероятен упор в производительность одного ядра' } else { ' — у потока есть запас' }), $runs[0].game_cpu_pct_of_system, $(if ($ceil -and $gb -ge 0.9) { " Грубая оценка потолка процессора в этой сцене: ~{0:N0} FPS (если бы видеокарта не ограничивала и поток загрузился до 100%)." -f $ceil } else { '' }))
      $arkHtml += "<h3>Потоки игры (замер 1)</h3>" + (Table @('ID потока', '% одного LP') ($top | ForEach-Object { , @($_.tid, $_.core_pct) }))
    }
    # Загрузка и частота LP во время игры
    if ($P -and $P.Has('ark')) {
      $lpLab = @(); $lpBusy = @(); $tips = @()
      foreach ($c in $R.topology.cores) { foreach ($lp in $c.lps) { $b = Pdh-LpBusy 'ark' $lp; $m = Pdh-LpMHz 'ark' $lp; $lpLab += "$lp"; $lpBusy += [double]$(if ($b -ne $null) { $b } else { 0 }); $tips += "LP $lp (ядро $($c.core)): загрузка $(D $b 'N1')%, эфф. частота $(D $m) МГц" } }
      $arkHtml += "<h3>Загрузка логических процессоров во время игры (по ядрам: соседние столбцы — SMT-пары)</h3>" + (Svg-Bars $lpLab $lpBusy '% загрузки' @() 760 220 'логический процессор' $tips)
      # частота, взвешенная по занятости (счётчик Performance усредняется по времени активности LP)
      $wSum = 0.0; $wf = 0.0; foreach ($lp in $lpLab) { $b = Pdh-LpBusy 'ark' ([int]$lp); $m = Pdh-LpMHz 'ark' ([int]$lp); if ($b -gt 0 -and $m) { $wSum += $b; $wf += $b * $m } }
      $busyFreq = if ($wSum -gt 0) { @($wf / $wSum) } else { @() }
      $dpc = S-Avg $P 'ark' '\Processor(_Total)\% DPC Time|_Total'; $isr = S-Avg $P 'ark' '\Processor(_Total)\% Interrupt Time|_Total'
      $cs = S-Avg $P 'ark' '\System\Context Switches/sec|'
      $shared = MaxOf (Cols $P 'GPU Adapter Memory.*Shared Usage' | ForEach-Object { S-Max $P 'ark' $_ })
      $ded = MaxOf (Cols $P 'GPU Adapter Memory.*Dedicated Usage' | ForEach-Object { S-Max $P 'ark' $_ })
      $lpF = @(); foreach ($lp in $lpLab) { $b = Pdh-LpBusy 'ark' ([int]$lp); $m = Pdh-LpMHz 'ark' ([int]$lp); if ($b -ge 5 -and $m) { $lpF += , @([int]$lp, $m, $b) } }
      if ($lpF.Count) {
        $fmax = MaxOf ($lpF | ForEach-Object { $_[1] }); $slowLp = @($lpF | Where-Object { $_[1] -lt 0.8 * $fmax })
        if ($slowLp.Count) {
          Add-F 'warn' 'ARK: часть ядер работает на пониженной частоте' ("{0} из {1} логических процессоров с загрузкой ≥5% работали в среднем на {2:N0}–{3:N0} МГц при максимуме {4:N0} (LP {5}). Это частично загруженные ядра: схема питания повышает частоту только выше порога загрузки, а потоки игры, попавшие на такие ядра, выполняются медленнее. Проверка — профили B (High Performance) и E (Adaptive) против A (Balanced)." -f $slowLp.Count, $lpF.Count, (MinOf ($slowLp | ForEach-Object { $_[1] })), (MaxOf ($slowLp | ForEach-Object { $_[1] })), $fmax, (($slowLp | ForEach-Object { $_[0] }) -join ','))
        }
        $arkHtml += "<h3>Частота логических процессоров во время игры (по счётчику Windows, усреднено по времени работы)</h3>" + (Svg-Bars @($lpF | ForEach-Object { "$($_[0])" }) @($lpF | ForEach-Object { [double]$_[1] }) 'МГц' @() 760 220 'логический процессор' @($lpF | ForEach-Object { "LP $($_[0]): $(D $_[1]) МГц при загрузке $(D $_[2] 'N1')%" }))
      }
      Add-F 'info' 'ARK: процессор во время игры' ("Частота ядер во время работы (взвешенно по загрузке): {0} МГц; DPC {1}%, прерывания {2}%, переключений контекста {3}/с." -f (D (Avg $busyFreq)), (D $dpc 'N2'), (D $isr 'N2'), (D $cs))
      if ($ded) {
        $lvl = if ($shared -gt 512MB) { 'warn' } else { 'info' }
        Add-F $lvl 'ARK: видеопамять' ("Выделенная VRAM до {0:N0} МБ; общая (системная) память GPU до {1:N0} МБ.{2}" -f ($ded / 1MB), ($shared / 1MB), $(if ($lvl -eq 'warn') { ' Видеопамяти не хватает — данные идут по PCIe (у 4060 Ti x8, на X99 — PCIe 3.0). Проверьте модели Ollama в VRAM и качество текстур.' } else { '' }))
      }
    }
    # nvidia-smi
    $gpuRows = @(); $script:gpuPcap = 0; $script:gpuN = 0; $script:gpuUtil = @()
    foreach ($run in $runs) {
      if (-not $run.gpu_csv) { continue }
      $gpuPath = Join-Path $Raw $run.gpu_csv; if (-not (Test-Path $gpuPath)) { continue }
      $lines = @(Get-Content $gpuPath | Select-Object -Skip 1 | Where-Object { $_ -match ',' })
      $u = @(); $mem = @(); $clk = @(); $pw = @(); $gen = ''; $wid = ''; $pcap = 0; $nr = 0; $plim = ''
      foreach ($l in $lines) {
        $c = $l -split ',\s*'; if ($c.Count -lt 11) { continue }
        $u += ToD $c[1]; $mem += ToD $c[2]; $clk += ToD $c[4]; $pw += ToD $c[6]; $gen = $c[9]; $wid = $c[10]; $nr++
        if ($c.Count -ge 12) { try { $rv = [Convert]::ToInt64(($c[11].Trim() -replace '^0x', ''), 16); if ($rv -band 0x4) { $pcap++ } } catch {} }
        if ($c.Count -ge 14) { $plim = "{0}/{1}" -f $c[12].Trim(), $c[13].Trim() }
      }
      $script:gpuPcap += $pcap; $script:gpuN += $nr; $script:gpuUtil += @($u)
      $gpuRows += , @("замер $($run.index)", (D (Avg $u) 'N0'), (D (MaxOf $mem) 'N0'), (D (Avg $clk) 'N0'), (D (Avg $pw) 'N0'), $(if ($nr) { "{0:P0}" -f ($pcap / $nr) } else { '—' }), $plim, "Gen$gen x$wid")
    }
    if ($gpuRows.Count) { $arkHtml += "<h3>Видеокарта (nvidia-smi)</h3>" + (Table @('Замер', 'Загрузка GPU, %', 'VRAM макс., МиБ', 'Частота, МГц', 'Мощность, Вт', 'Время в лимите мощности', 'Лимит/применённый, Вт', 'PCIe') $gpuRows) }
    if ($script:gpuN) {
      $pc = $script:gpuPcap / $script:gpuN; $gu = Median $script:gpuUtil
      Add-F $(if ($pc -gt 0.5) { 'warn' } else { 'info' }) 'ARK: видеокарта' ("Медианная загрузка GPU {0:N0}%; упирается в лимит мощности (причина SW Power Cap) {1:P0} времени.{2}" -f $gu, $pc, $(if ($pc -gt 0.5) { ' Видеокарта работает на пределе своего лимита мощности — это и есть потолок FPS в этой сцене.' } else { '' }))
    }
    if ($R.ark.ollama_ps) { $arkHtml += "<p class='note'>ollama ps во время замеров:</p><pre>$(Esc $R.ark.ollama_ps)</pre>" }
  } elseif ($R.ark -and $R.ark.skipped) { Add-F 'info' 'ARK' 'Этап мониторинга игры пропущен.' }

  # ================= HWiNFO по этапам
  $hwHtml = ''
  if ($HW) {
    $rows = @()
    foreach ($st in @('idle', 'single', ("multi-{0}" -f $R.topology.physical_cores), 'multi-sustained', 'memory', 'ark')) {
      $h = HwStage $st; if (-not $h) { continue }
      $rows += , @($st, (D $h.core_clock), (D $h.core_clock_max), (D $h.eff_clock), (D $h.ring_mhz), (D $h.pkg_w 'N1'), (D $h.pkg_w_max 'N1'), (D $h.temp_max), (D $h.vrm_max), $(if ($h.throttle.Count) { $h.throttle -join ', ' } else { 'нет' }))
    }
    $hwHtml = Table @('Этап', 'Core Clock сред., МГц', 'Core Clock макс.', 'Effective Clock', 'Ring/LLC, МГц', 'Пакет, Вт', 'Пакет макс., Вт', 'Темп. макс., °C', 'VRM макс.', 'Ограничения') $rows
    if (-not $hwVrm.Count) { $hwHtml += "<p class='note'>Датчик VRM в HWiNFO не найден: температуру цепей питания нужно измерить пирометром/термопарой.</p>" }
  } else { $hwHtml = "<p class='note'>HWiNFO не был доступен — частота Ring/LLC, мощность, температуры и флаги ограничений не записаны.</p>" }

  # ================= Накладные расходы
  $ovRows = @($R.overhead | ForEach-Object { , @($_.stage, $_.seconds, $_.tool_cpu_pct_of_one_lp, $_.tool_cpu_pct_of_system, $_.hwinfo_cpu_pct_of_one_lp, $_.note) })
  $ovArk = @($R.overhead | Where-Object { $_.stage -like 'ark-*' })
  if ($ovArk.Count) {
    $mx = MaxOf ($ovArk | ForEach-Object { $_.tool_cpu_pct_of_system })
    Add-F $(if ($mx -gt 1) { 'warn' } else { 'ok' }) 'Накладные расходы инструмента во время игры' ("До {0}% всего процессора (сборщик + PresentMon + nvidia-smi + PowerShell){1}." -f $mx, $(if ($mx -gt 1) { ' — выше порога 1%' } else { ' — в пределах порога 1%' }))
  }

  # ================= Разделы 2.2 (NUMA, частоты, рывки, потоки, Ollama, проверка телеметрии)
  $r22 = ''
  try { $r22 = Build-Sections22 $R $Raw } catch { $r22 = "<p class='note'>Ошибка формирования разделов 2.2: $(Esc $_.Exception.Message) (строка $($_.InvocationInfo.ScriptLineNumber))</p>" }

  # ================= Сборка HTML
  $icon = @{ ok = '✔'; info = 'ℹ'; warn = '⚠'; bad = '✖' }
  $word = @{ ok = 'норма'; info = 'сведения'; warn = 'внимание'; bad = 'проблема' }
  $fHtml = ($findings | ForEach-Object { "<div class='f $($_.level)'><div class='fh'><span class='badge'>$($icon[$_.level]) $($word[$_.level])</span> $(Esc $_.title)</div><div>$(Esc $_.text)</div></div>" }) -join "`n"
  $warnHtml = if ($R.warnings) { '<ul>' + (($R.warnings | ForEach-Object { "<li>$(Esc $_)</li>" }) -join '') + '</ul>' } else { '<p>Нет.</p>' }
  $sysRows = @()
  if ($Diag) {
    $sysRows += , @('Процессор', $Diag.cpu.Name)
    $sysRows += , @('Плата', "$($Diag.board.Manufacturer) $($Diag.board.Product) $($Diag.board.Version)")
    $sysRows += , @('BIOS', "$($Diag.bios.Manufacturer) $($Diag.bios.SMBIOSBIOSVersion) от $($Diag.bios.ReleaseDate)")
    $sysRows += , @('ОС', "$($Diag.os.caption) $($Diag.os.display_version) (сборка $($Diag.os.version).$($Diag.os.ubr))")
    if ($Diag.gpu) { $sysRows += , @('GPU', (($Diag.gpu.video_controllers | ForEach-Object { "$($_.Name), драйвер $($_.DriverVersion)" }) -join '; ')) }
    if ($Diag.power) { $sysRows += , @('План питания', ($Diag.power.active_scheme -replace '\s+', ' ')) }
  }
  $toolsRows = @(); foreach ($k in @('admin', 'powershell', 'presentmon', 'nvidia_smi', 'hwinfo_shm', 'ollama')) { if ($R.tools -and $R.tools.$k -ne $null) { $toolsRows += , @($k, [string]$R.tools.$k) } }

  $css = @'
.viz-root{color-scheme:light;--surface-1:#fff;--surface-2:#f6f7f8;--border:#d9dcdf;--text-primary:#191919;--text-secondary:#666;--series-1:#257de0;--series-2:#f47230;--series-3:#00b894;--grid:#e6e8ea;--ref:#8a8f94;
 --ok:#0aac23;--warn:#fbb315;--bad:#dc3c3d;--info:#257de0}
@media (prefers-color-scheme:dark){:root:where(:not([data-theme="light"])) .viz-root{color-scheme:dark;--surface-1:#191919;--surface-2:#222;--border:#3a3a3a;--text-primary:#efefef;--text-secondary:#9c9c9c;--series-1:#338ced;--series-2:#e76624;--series-3:#00a888;--grid:#2e2e2e;--ref:#8a8f94;--info:#338ced}}
body{margin:0}.viz-root{background:var(--surface-1);color:var(--text-primary);font:14px/1.45 system-ui,"Segoe UI",sans-serif;padding:24px 32px;max-width:1100px}
h1{font-size:22px;margin:0 0 4px}h2{font-size:18px;margin:28px 0 8px;border-bottom:1px solid var(--border);padding-bottom:4px}h3{font-size:15px;margin:18px 0 6px}
.note,.sub{color:var(--text-secondary)}table{border-collapse:collapse;margin:8px 0;font-size:13px}td,th{border:1px solid var(--border);padding:3px 8px;text-align:left;vertical-align:top}th{background:var(--surface-2)}
.f{border:1px solid var(--border);border-left:4px solid var(--info);border-radius:6px;padding:8px 12px;margin:8px 0;background:var(--surface-2)}.f.ok{border-left-color:var(--ok)}.f.warn{border-left-color:var(--warn)}.f.bad{border-left-color:var(--bad)}
.fh{font-weight:600;margin-bottom:2px}.badge{font-weight:500;font-size:12px;color:var(--text-secondary);margin-right:6px}
svg.chart{width:100%;max-width:820px;height:auto;display:block;margin:6px 0}.grid{stroke:var(--grid);stroke-width:1}.tick{fill:var(--text-secondary);font-size:11px}.axis{fill:var(--text-secondary);font-size:12px}
.bar{fill:var(--series-1)}.hit:hover .bar{opacity:.8}.ref{stroke:var(--ref);stroke-width:1.5;stroke-dasharray:5 4}.reflabel{fill:var(--text-secondary);font-size:11px}
.line{fill:none;stroke-width:2}.line.s1{stroke:var(--series-1)}.line.s2{stroke:var(--series-2)}.line.s3{stroke:var(--series-3)}.dot{stroke:var(--surface-1);stroke-width:2}.dot.s1{fill:var(--series-1)}.dot.s2{fill:var(--series-2)}.dot.s3{fill:var(--series-3)}
.dlabel{fill:var(--text-primary);font-size:12px}details{margin:4px 0 12px}summary{cursor:pointer;color:var(--text-secondary)}pre{background:var(--surface-2);padding:8px;overflow:auto;font-size:12px}
'@
  $html = @"
<!DOCTYPE html><html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>CPU Optimization Lab — отчёт</title><style>$css</style></head>
<body><div class="viz-root">
<h1>CPU Optimization Lab — диагностический отчёт</h1>
<div class="sub">$(if ($R.params.label) { 'Режим: <b>' + (Esc $R.params.label) + '</b>. ' })$(Esc $R.started) — $(Esc $R.finished). Версия $(Esc $R.version). BIOS, реестр, напряжения, лимиты мощности, службы и безопасность не изменялись$(if ($R.profile) { '; схема питания профиля включалась временно и восстановлена' } else { '' }).</div>
<h2>Ключевые выводы</h2>
$fHtml
<h2>Частоты ядер и Turbo Boost</h2>$turboHtml
<h2>HWiNFO по этапам (частоты, Ring/LLC, мощность, температуры, ограничения)</h2>$hwHtml
<h2>Кеш и память</h2>$latHtml $memHtml
<h2>ARK: Survival Ascended</h2>$(if ($arkHtml) { $arkHtml } else { "<p class='note'>Нет данных.</p>" })
$r22
<h2>Система</h2>$(Table @('Параметр', 'Значение') $sysRows)
<h3>Схема питания: параметры процессора</h3>$($script:powerHtml)
<h2>Инструменты</h2>$(Table @('Проверка', 'Результат') $toolsRows)
<h2>Накладные расходы инструмента</h2><p class='note'>В синтетических этапах нагрузку создаёт сам инструмент, поэтому учитывается только сборщик показаний. В этапе ARK весь процесс инструмента и помощники считаются накладными.</p>
$(Table @('Этап', 'с', '% одного LP', '% всего CPU', 'HWiNFO, % одного LP', 'Что учтено') $ovRows)
<h2>Предупреждения</h2>$warnHtml
<p class='note'>Исходные данные — в папке raw (results.json, pdh.csv, hwinfo.csv, ark_*.csv, diag\diagnostics.json, console.log).</p>
</div></body></html>
"@
  [IO.File]::WriteAllText($HtmlPath, $html, (New-Object Text.UTF8Encoding($true)))
  $fl = @($findings | ForEach-Object { [ordered]@{ level = $_.level; title = $_.title; text = $_.text } })
  if ($R -is [System.Collections.IDictionary]) { $R.findings = $fl } else { $R | Add-Member -NotePropertyName findings -NotePropertyValue $fl -Force }
}
