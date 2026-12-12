# CPU Optimization Lab 2.2 — разделы отчёта: NUMA, частоты, рывки, потоки, Ollama, проверка телеметрии.
# Вызывается из Build-Report (Report.ps1): использует его функции (Add-F, Pdh-LpMHz, Pdh-LpBusy, $instOf) и помощники (N, Esc, Table...).

function R22-HwCoreCols($T) {
  # «… | Core k Clock [MHz]» → префикс датчика и номера ядер HWiNFO
  $res = @{}
  foreach ($c in $T.Cols) { if ($c -match '^(.*\| )Core (\d+) Clock \[MHz\]$') { $res[[int]$Matches[2]] = $Matches[1] } }
  $res
}

# Проверка телеметрии: нагрузка на известный LP → какой экземпляр PDH и какой «Core k Tt» HWiNFO показали нагрузку.
function R22-Validate($R, $HT, $PT) {
  $rows = @(); $map = @{}
  if (-not $R.numa -or -not $R.numa.validate_lps) { return @{ rows = @(); hwmap = $map; ok = $null } }
  $cores = @($R.topology.cores)
  foreach ($lp in @($R.numa.validate_lps)) {
    $stage = 'validate-lp' + $lp
    $exp = @($cores | Where-Object { @($_.lps) -contains $lp })[0]; $expCore = $exp.core; $expT = [array]::IndexOf(@($exp.lps), $lp)
    $hwBest = ''; $pdBest = ''
    if ($HT) {
      $rr = $HT.RowsWhere('^' + $stage + '$'); $best = -1
      foreach ($c in $HT.Cols) { if ($c -match '\| Core (\d+) T(\d+) Usage \[%\]$') { $v = $HT.Mean($rr, $c); if ($v -gt $best) { $best = $v; $hwBest = "Core $($Matches[1]) T$($Matches[2])"; $map["$lp"] = @([int]$Matches[1], [int]$Matches[2]) } } }
    }
    if ($PT) {
      $rr = $PT.RowsWhere('^' + $stage + '$'); $best = -1
      foreach ($c in $PT.Cols) { if ($c -match '% Processor Utility\|(\d+,\d+)$') { $v = $PT.Mean($rr, $c); if ($v -gt $best) { $best = $v; $pdBest = $Matches[1] } } }
    }
    $expPdh = if ($instOf.ContainsKey([int]$lp)) { $instOf[[int]$lp] } else { '?' }
    $hwOk = $(if ($hwBest) { $hwBest -eq "Core $expCore T$expT" } else { $null })
    $pdOk = $(if ($pdBest) { $pdBest -eq $expPdh } else { $null })
    $rows += [ordered]@{ lp = $lp; core = $expCore; t = $expT; hw = $hwBest; hw_ok = $hwOk; pdh_expected = $expPdh; pdh = $pdBest; pdh_ok = $pdOk }
  }
  $ok = -not (@($rows | Where-Object { $_.hw_ok -eq $false -or $_.pdh_ok -eq $false }).Count)
  @{ rows = $rows; hwmap = $map; ok = $ok }
}

function Build-Sections22($R, [string]$Raw) {
  $out = New-Object Text.StringBuilder
  $HT = [CpuLab.CsvTable]::Load((Join-Path $Raw 'hwinfo.csv'))
  $PT = [CpuLab.CsvTable]::Load((Join-Path $Raw 'pdh.csv'))
  $cores = @($R.topology.cores)
  $lpNode = @{}
  if ($R.topology.numa_api) { foreach ($n in $R.topology.numa_api) { foreach ($l in $n.lps) { $lpNode[[int]$l] = [int]$n.node } } }
  elseif ($R.topology.numa) { foreach ($n in $R.topology.numa) { foreach ($l in $n.lps) { $lpNode[[int]$l] = [int]$n.node } } }
  $script:R22Unreliable = New-Object System.Collections.ArrayList
  function Unrel([string]$what, [string]$why) { [void]$script:R22Unreliable.Add(@($what, $why)) }

  # ---------------- проверка телеметрии
  $val = R22-Validate $R $HT $PT
  $vHtml = ''
  if ($val.rows.Count) {
    $vHtml += Table @('Нагружен LP', 'Ожидается (API)', 'HWiNFO показал', 'Совпадает', 'PDH ожидается', 'PDH показал', 'Совпадает') ($val.rows | ForEach-Object { , @($_.lp, "ядро $($_.core) T$($_.t)", $_.hw, $(if ($_.hw_ok -eq $null) { '—' } elseif ($_.hw_ok) { 'да' } else { 'НЕТ' }), $_.pdh_expected, $_.pdh, $(if ($_.pdh_ok -eq $null) { '—' } elseif ($_.pdh_ok) { 'да' } else { 'НЕТ' })) })
    if ($val.ok) { Add-F 'ok' 'Телеметрия: нумерация ядер проверена нагрузкой' 'Нагрузка на известные логические процессоры отразилась ровно в тех экземплярах PDH и датчиках HWiNFO, которые им сопоставлены по API Windows — карты частот и загрузки в отчёте достоверны.' }
    else { Add-F 'warn' 'Телеметрия: нумерация не совпала' 'Нагрузка на известный LP отразилась в другом экземпляре PDH или датчике HWiNFO — сопоставление по ядрам в отчёте может быть сдвинуто (см. «Проверка телеметрии»).'; Unrel 'Сопоставление LP ↔ PDH/HWiNFO' 'проверка нагрузкой не совпала' }
  }
  $frozen = @()
  if ($HT) {
    $pk = @($HT.Cols | Where-Object { $_ -match 'CPU Package Power \[W\]$' } | Select-Object -First 1)
    if ($pk.Count) {
      $groups = @($HT.Stage | Where-Object { $_ } | ForEach-Object { [CpuLab.StageCsv]::Group($_) } | Select-Object -Unique)
      foreach ($g in $groups) { $rr = $HT.RowsWhere('^' + [regex]::Escape($g) + '($|-|\d)'); if ($rr.Count -ge 5) { $fs = $HT.FrozenShare($rr, $pk[0]); $frozen += [ordered]@{ stage = $g; rows = $rr.Count; frozen = $fs }; if ($fs -gt 0.8) { Unrel ("HWiNFO на этапе «$g»") ("{0:P0} показаний мощности не менялись между опросами — датчики «замёрзли»; это не доказывает отсутствие троттлинга" -f $fs) } } }
    }
  }
  $gapInfo = ''
  if ($PT -and $PT.RowCount -gt 3) {
    $d = @(); for ($i = 1; $i -lt $PT.RowCount; $i++) { if ($PT.Time[$i] -gt [datetime]::MinValue) { $d += ($PT.Time[$i] - $PT.Time[$i - 1]).TotalSeconds } }
    $mx = ($d | Measure-Object -Maximum).Maximum; $gaps = @($d | Where-Object { $_ -gt 2.5 }).Count
    $gapInfo = "Интервал опроса: медиана $(N (Median $d) '0.00') с, максимум $(N $mx '0.0') с, пропусков (> 2,5 с): $gaps."
    if ($gaps -gt 0) { Unrel 'Сборщик телеметрии' "$gaps пропусков опроса дольше 2,5 с" }
    if (-not (@($PT.Cols | Where-Object { $_ -match '% Processor Time\|' }).Count)) { Unrel 'PDH «% Processor Time»' 'счётчик не добавился (локализация Windows) — загрузка LP рассчитана по «% Processor Utility»' }
  }
  [void]$out.Append("<h2>Проверка телеметрии</h2><p class='note'>Перед выводами по ядрам инструмент нагружает известные логические процессоры и проверяет, что нагрузку показали именно сопоставленные им датчики. $gapInfo</p>$vHtml")
  if ($frozen.Count) { [void]$out.Append((Details 'HWiNFO: доля неизменных показаний мощности по этапам' (Table @('Этап', 'Строк', 'Неизменных') ($frozen | ForEach-Object { , @($_.stage, $_.rows, ('{0:P0}' -f $_.frozen)) })))) }

  # ---------------- перепроверка частот в ARK: запрошенная, активная, эффективная
  $hwCore = R22-HwCoreCols $HT
  if ($HT -and $hwCore.Count) {
    $ark = $HT.RowsWhere('^ark-\d+$')
    if ($ark.Count -ge 5) {
      $rows = @(); $perNode = @{}
      foreach ($k in ($hwCore.Keys | Sort-Object)) {
        $pre = $hwCore[$k]
        $req = $HT.Mean($ark, "${pre}Core $k Clock [MHz]"); $ratio = $HT.Mean($ark, "${pre}Core $k Ratio [x]")
        $lps = $(if ($k -lt $cores.Count) { @($cores[$k].lps) } else { @() })
        $node = $(if ($lps.Count -and $lpNode.ContainsKey([int]$lps[0])) { $lpNode[[int]$lps[0]] } else { '?' })
        foreach ($t in 0, 1) {
          $eff = $HT.Mean($ark, "${pre}Core $k T$t Effective Clock [MHz]"); if ([double]::IsNaN($eff)) { continue }
          $use = $HT.Mean($ark, "${pre}Core $k T$t Usage [%]")
          $act = $HT.MedianRatio($ark, "${pre}Core $k T$t Effective Clock [MHz]", "${pre}Core $k T$t Usage [%]", 100, 10)
          $lp = $(if ($t -lt $lps.Count) { [int]$lps[$t] } else { -1 })
          $pdh = $(if ($lp -ge 0) { Pdh-LpMHz 'ark' $lp } else { $null })
          $rows += , @("$k", "T$t", $(if ($lp -ge 0) { $lp } else { '?' }), $node, (N $req '0'), (N $ratio '0.0'), (N $eff '0'), (N $use '0'), (N (100 - $use) '0'), (N $act '0'), $(if ($pdh) { N $pdh '0' } else { '—' }))
          if ($node -ne '?') { if (-not $perNode.ContainsKey($node)) { $perNode[$node] = @{ req = @(); act = @(); use = @() } }; $perNode[$node].req += $req; if (-not [double]::IsNaN($act)) { $perNode[$node].act += $act }; $perNode[$node].use += $use }
        }
      }
      $sumRows = @(); foreach ($nd in ($perNode.Keys | Sort-Object)) { $sumRows += , @("узел $nd", (N (Avg $perNode[$nd].req) '0'), (N (Avg $perNode[$nd].act) '0'), (N (Avg $perNode[$nd].use) '0')) }
      [void]$out.Append("<h2>ARK: частоты ядер — запрошенная, активная и эффективная</h2>")
      [void]$out.Append("<p class='note'><b>Запрошенная</b> — Core Clock / Ratio в HWiNFO (P-state, выставленный Windows; на Haswell-EP без HWP его выбирает планировщик питания). <b>Эффективная</b> — Effective Clock: среднее за интервал с учётом простоя. <b>Активная (оценка)</b> — медиана Effective Clock ÷ доля активного времени по строкам с загрузкой > 10 %: частота, на которой поток реально исполнялся. <b>PDH</b> — «% Processor Performance» × номинал (APERF/MPERF за время C0). Низкая эффективная частота сама по себе не означает медленного исполнения.</p>")
      [void]$out.Append((Table @('NUMA-узел', 'Запрошенная, МГц', 'Активная (оценка), МГц', 'Загрузка, %') $sumRows))
      [void]$out.Append((Details 'По каждому потоку ядра' (Table @('Ядро HWiNFO', 'Поток', 'LP', 'Узел', 'Запрошенная', 'Множитель', 'Эффективная', 'Активно, %', 'Простой, %', 'Активная (оценка)', 'PDH, МГц') $rows)))
      $nodesK = @($perNode.Keys | Sort-Object)
      if ($nodesK.Count -ge 2) {
        $a = @($nodesK | ForEach-Object { [pscustomobject]@{ n = $_; req = (Avg $perNode[$_].req); act = (Avg $perNode[$_].act); use = (Avg $perNode[$_].use) } } | Sort-Object req)
        $lo = $a[0]; $hi = $a[-1]
        if ($hi.req -gt 0 -and $lo.req -lt 0.8 * $hi.req) {
          Add-F 'warn' 'Частота: разные NUMA-узлы работают на разных P-state' ("Во время игры запрошенная частота ядер узла {0} — {1:N0} МГц (загрузка {2:N0} %), узла {3} — {4:N0} МГц (загрузка {5:N0} %). Активная частота (оценка по Effective Clock ÷ активное время) узла {0}: {6:N0} МГц — поток на этих ядрах исполняется медленнее, а не просто чаще простаивает. Причина — гипотеза: правила повышения P-state схемы питания при частичной загрузке ядра; проверяется профилями B/E и пробой отклика P-state." -f $lo.n, $lo.req, $lo.use, $hi.n, $hi.req, $hi.use, $lo.act)
        } else { Add-F 'ok' 'Частота: узлы NUMA на сопоставимых P-state' ("Запрошенная частота узлов: " + (($a | ForEach-Object { "узел $($_.n) — $(N $_.req '0') МГц" }) -join ', ') + '.') }
      }
    }
  }

  # ---------------- топология (карта)
  if ($R.numa -and $R.numa.lp_map) {
    $mrows = @($R.numa.lp_map | ForEach-Object {
        $lp = [int]$_.lp
        , @($_.core, $lp, $_.smt_sibling, $_.numa_api, $_.numa_cpuset, $_.l3_group, $(if ($_.l3_kb) { "$([math]::Round($_.l3_kb / 1024)) МБ" } else { '' }), $_.cpuset_id, $(if ($_.parked) { 'да' } else { '' }),
          $(if ($PT) { $v = Pdh-LpBusy 'ark' $lp; if ($v -ne $null) { N $v '0' } else { '—' } } else { '—' }), $(if ($PT) { $v = Pdh-LpMHz 'ark' $lp; if ($v -ne $null) { N $v '0' } else { '—' } } else { '—' }))
      })
    $l3 = @($R.topology.l3)
    [void]$out.Append("<h2>Топология процессора (по API Windows)</h2><p class='note'>Источник — GetLogicalProcessorInformationEx, GetNumaNodeProcessorMaskEx / GetNumaProcessorNodeEx, GetSystemCpuSetInformation; номера LP не используются для выводов о принадлежности. NUMA-узлов: $(@($R.topology.numa_api).Count); L3-доменов: $($l3.Count) ($((@($l3 | ForEach-Object { '' + [math]::Round($_.size_kb / 1024) + ' МБ' })) -join ', ')); источники согласованы: $(if ($R.numa.sources_agree) { 'да' } else { 'НЕТ' }). Свободная память по узлам: $((@($R.topology.numa_api | ForEach-Object { 'узел ' + $_.node + ' — ' + (N $_.available_mb '0') + ' МБ' })) -join ', '). Распределение потоков игры по ядрам доступно только из трассы ETW (WPA): ядро Windows переносит потоки между LP чаще, чем раз в секунду.</p>")
    [void]$out.Append((Table @('Ядро', 'LP', 'SMT-сосед', 'NUMA (API)', 'NUMA (CPU Set)', 'L3', 'L3, объём', 'CPU Set', 'Припарковано', 'Загрузка в ARK, %', 'Активная частота в ARK (PDH), МГц') $mrows))
    if ($R.numa.memory_modules) { [void]$out.Append((Details ("Модули памяти: " + @($R.numa.memory_modules).Count) (Table @('Слот', 'Банк', 'ГБ', 'МГц', 'Настроено, МГц', 'Модель') ($R.numa.memory_modules | ForEach-Object { , @($_.locator, $_.bank, $_.gb, $_.mhz, $_.configured_mhz, $_.part) })))) }
    $ciPath = Join-Path $Raw 'coreinfo.txt'
    if (Test-Path $ciPath) { [void]$out.Append((Details 'Coreinfo (Sysinternals): карта ядер, кешей, NUMA и цена доступа' ("<pre>" + (Esc (Get-Content -Raw $ciPath)) + "</pre>"))) }
  }

  # ---------------- межъядерные задержки
  if ($R.numa -and $R.numa.c2c_phys) {
    $c = $R.numa.c2c_phys; $lpsC = @($c.lps); $mtx = @($c.one_way_ns)
    $same = @(); $cross = @()
    for ($i = 0; $i -lt $lpsC.Count; $i++) { for ($j = $i + 1; $j -lt $lpsC.Count; $j++) { $v = @($mtx[$i])[$j]; if ($v -eq $null) { continue }; if ($lpNode[[int]$lpsC[$i]] -eq $lpNode[[int]$lpsC[$j]]) { $same += [double]$v } else { $cross += [double]$v } } }
    $smtV = @($R.numa.c2c_smt | ForEach-Object { [double]$_.one_way_ns })
    $sum = @(); $sum += , @('SMT-потоки одного ядра', (N (Median $smtV) '0.0'), $smtV.Count)
    $sum += , @('разные ядра одного NUMA-узла', (N (Median $same) '0.0'), $same.Count)
    if ($cross.Count) { $sum += , @('ядра разных NUMA-узлов', (N (Median $cross) '0.0'), $cross.Count) }
    [void]$out.Append("<h2>Межъядерные задержки</h2><p class='note'>Когерентная передача кеш-строки (опрос в цикле, задержка в одну сторону, медиана из 3), по одному потоку на физическое ядро; поток сборщика телеметрии не используется. Отдельно — синхронизация через планировщик Windows (пробуждение ожидающего потока событием) и доступ к памяти узлов.</p>")
    if ($R.numa.c2c_home) {
      $hrows = @()
      foreach ($h in @($R.numa.c2c_home)) {
        $hs = @(); $hc = @(); $hm = @($h.one_way_ns)
        for ($i = 0; $i -lt $lpsC.Count; $i++) { for ($j = $i + 1; $j -lt $lpsC.Count; $j++) { $v = @($hm[$i])[$j]; if ($v -eq $null) { continue }
            $ni = $lpNode[[int]$lpsC[$i]]; $nj = $lpNode[[int]$lpsC[$j]]
            if ($ni -eq $nj) { $hs += [pscustomobject]@{ v = [double]$v; local = ($ni -eq [int]$h.home_node) } } else { $hc += [double]$v } } }
        $hrows += , @("узел $($h.home_node)", (N (Median @($hs | Where-Object { $_.local } | ForEach-Object { $_.v })) '0.0'), (N (Median @($hs | Where-Object { -not $_.local } | ForEach-Object { $_.v })) '0.0'), (N (Median $hc) '0.0'))
      }
      $sum2 = Table @('Строка в памяти', 'Пара ядер на узле строки', 'Пара ядер на другом узле', 'Ядра на разных узлах') $hrows
    }
    [void]$out.Append((Table @('Пара', 'Медиана, нс', 'Пар') $sum))
    if ($R.numa.c2c_home) { [void]$out.Append("<p class='note'>Контроль домашнего агента: та же передача, но кеш-строка размещена в памяти заданного узла. В режиме COD задержку определяет не только расстояние между ядрами, но и то, какой домашний агент (половина кристалла) обслуживает строку; логические NUMA-узлы не обязаны совпадать с физическими кольцами кристалла.</p>" + $sum2) }
    [void]$out.Append((Svg-Heat @($c.cores | ForEach-Object { "Я$_" }) $mtx 'нс'))
    if ($R.numa.wake) { [void]$out.Append("<h3>Синхронизация через планировщик</h3>" + (Table @('Пара', 'LP', 'В одну сторону, нс') ($R.numa.wake | ForEach-Object { , @($_.kind, ($_.lps -join ' ↔ '), (N $_.one_way_ns '0')) }))) }
    if ($cross.Count -and $same.Count) {
      $pen = (Median $cross) - (Median $same)
      Add-F 'info' 'Межъядерные задержки: цена перехода между NUMA-узлами' ("Передача кеш-строки внутри узла — {0:N0} нс, между узлами — {1:N0} нс (разница {2:N0} нс, {3:+0;-0} %). Это цена каждой синхронизации данных между потоками игры, оказавшимися на разных узлах." -f (Median $same), (Median $cross), $pen, (100 * $pen / (Median $same)))
    }
  }

  # ---------------- память узлов
  if ($R.numa -and $R.numa.memory) {
    $mm = @($R.numa.memory)
    [void]$out.Append("<h2>Память NUMA-узлов: локальный и удалённый доступ</h2><p class='note'>Память выделяется на заданном узле (VirtualAllocExNuma), фактическое размещение страниц проверяется (QueryWorkingSetEx). «Накладные вызова» — та же процедура обхода в блоке 16 КБ (L1): разница с ней — задержка памяти без программных накладных.</p>")
    [void]$out.Append((Table @('Память узла', 'Ядра узла', 'Задержка, нс', 'Накладные вызова, нс', 'Чтение, ГБ/с', 'Потоков', 'Страницы фактически', 'Ошибка') ($mm | ForEach-Object { , @($_.mem_node, $_.cpu_node, (N $_.latency_ns '0.0'), (N $_.latency_l1_ns '0.0'), (N $_.bandwidth_gbs '0.0'), $_.threads, $_.pages_latency, $_.error) })))
    if ($R.numa.bandwidth_all_local) { [void]$out.Append("<p>Суммарная пропускная способность (все физические ядра, локальная память): <b>$($R.numa.bandwidth_all_local) ГБ/с</b>.</p>") }
    $loc = @($mm | Where-Object { $_.mem_node -eq $_.cpu_node }); $rem = @($mm | Where-Object { $_.mem_node -ne $_.cpu_node })
    if ($loc.Count -and $rem.Count) {
      $ll = Avg ($loc | ForEach-Object { $_.latency_ns - $_.latency_l1_ns }); $rl = Avg ($rem | ForEach-Object { $_.latency_ns - $_.latency_l1_ns })
      $lb = Avg ($loc | ForEach-Object { $_.bandwidth_gbs }); $rb = Avg ($rem | ForEach-Object { $_.bandwidth_gbs })
      Add-F 'info' 'Память: локальный и удалённый узел' ("Задержка памяти своего узла ≈ {0:N0} нс, чужого ≈ {1:N0} нс ({2:+0;-0} %); чтение узлом своей памяти {3:N1} ГБ/с, чужой {4:N1} ГБ/с." -f $ll, $rl, (100 * ($rl - $ll) / $ll), $lb, $rb)
    }
  }

  # ---------------- отклик P-state
  if ($R.numa -and $R.numa.ppm) {
    $pp = @($R.numa.ppm)
    [void]$out.Append("<h2>Отклик P-state на прерывистую нагрузку</h2><p class='note'>Поток работает N мс и спит M мс, как типичный рабочий поток игры; частота измеряется внутри каждого рабочего окна. Если при частичной загрузке частота исполнения заметно ниже, чем при непрерывной, — Windows не успевает или не хочет поднимать P-state: это и проверяют профили B/E.</p>")
    [void]$out.Append((Table @('LP', 'NUMA', 'Работа/простой, мс', 'Загрузка, %', 'Медиана, МГц', '10-й перцентиль, МГц', 'Первая мс окна, МГц', 'Окон') ($pp | ForEach-Object { , @($_.lp, $_.node, "$($_.busy_ms)/$($_.idle_ms)", $_.duty_pct, (N $_.median_mhz '0'), (N $_.p10_mhz '0'), (N $_.first_ms_mhz '0'), $_.windows) })))
    $full = @($pp | Where-Object { $_.duty_pct -ge 90 }); $part = @($pp | Where-Object { $_.duty_pct -le 25 })
    if ($full.Count -and $part.Count) {
      $fAvg = Avg ($full | ForEach-Object { $_.median_mhz }); $pAvg = Avg ($part | ForEach-Object { $_.median_mhz })
      $lvl = $(if ($pAvg -lt 0.85 * $fAvg) { 'warn' } else { 'ok' })
      Add-F $lvl 'Отклик P-state при частичной загрузке' ("При загрузке ядра ~20 % поток исполняется на {0:N0} МГц, при непрерывной — на {1:N0} МГц ({2:P0}). {3}" -f $pAvg, $fAvg, ($pAvg / $fAvg), $(if ($lvl -eq 'warn') { 'Частично загруженные ядра работают медленнее — кандидат на профили B (High Performance) и E (Adaptive).' } else { 'Схема питания поднимает частоту и при частичной загрузке.' }))
    }
  }
  if ($R.profile -or $R.power_settings_start) {
    $ps = $R.power_settings_start; $pe = $R.power_settings_end
    $keys = @(); if ($ps) { $keys = @($ps.PSObject.Properties | ForEach-Object { $_.Name }); if ($ps -is [System.Collections.IDictionary]) { $keys = @($ps.Keys) } }
    $prow = @($keys | ForEach-Object { , @($_, $(if ($ps.$_ -ne $null) { $ps.$_ } else { 'недоступен' }), $(if ($pe -and $pe.$_ -ne $null) { $pe.$_ } else { '' })) })
    [void]$out.Append("<h2>Профиль эксперимента и схема питания</h2>")
    if ($R.profile) {
      $pf = $R.profile
      [void]$out.Append("<p>Профиль <b>$(Esc $pf.profile)</b>: COD $(Esc $pf.cod) (ожидается NUMA-узлов: $($pf.expected_numa)), схема «$(Esc $pf.power.name)». Исходная схема $(Esc $pf.power.original), резервная копия: $(Esc $pf.power.backup).</p>")
      if ($pf.checks) { [void]$out.Append((Table @('Проверка', 'NUMA-узлов', 'COD совпадает', 'Схема активна') ($pf.checks | ForEach-Object { , @($_.when, $_.numa_nodes, $(if ($_.numa_ok) { 'да' } else { 'НЕТ' }), $(if ($_.scheme_ok) { 'да' } elseif ($_.reapplied) { 'нет → включена повторно' } else { 'НЕТ' })) }))) }
      foreach ($c in @($pf.checks)) { if (-not $c.numa_ok) { Unrel ("Профиль {0}, {1}" -f $pf.profile, $c.when) 'число NUMA-узлов не соответствует COD профиля' } }
      if ($pf.power.settings) { [void]$out.Append((Table @('Параметр', 'Запрошено', 'В схеме', 'Применено') ($pf.power.settings | ForEach-Object { , @($_.alias, $_.requested, $_.stored_ac, $(if ($_.applied) { 'да' } else { 'НЕТ' })) }))) }
      if ($R.restored) { [void]$out.Append("<p class='note'>Восстановление по окончании: " + (Esc ((@($R.restored | ForEach-Object { $_.what + ' — ' + $(if ($_.ok) { 'OK' } else { 'НЕ УДАЛОСЬ' }) })) -join '; ')) + '</p>') }
    }
    if ($prow.Count) { [void]$out.Append((Details 'Параметры процессора в активной схеме (в начале / в конце запуска)' (Table @('Параметр', 'Начало', 'Конец') $prow))) }
  }

  # ---------------- ARK: тяжёлые кадры и сопоставление с телеметрией
  if ($R.ark -and $R.ark.runs) {
    $runRows = @(); $hitchRows = @(); $cls = @{ 'CPU/поток игры' = 0; 'GPU' = 0; 'диск/подкачка' = 0; 'не определено' = 0 }
    $gpuNames = @{}
    foreach ($run in @($R.ark.runs)) {
      if (-not $run.presentmon_csv) { continue }
      $f = [CpuLab.Frames]::Analyze((Join-Path $Raw $run.presentmon_csv), $null, 5, 5)
      if ($f.Error) { continue }
      $runRows += , @($run.index, $(if ($run.etw) { 'ETW (вне статистики)' } else { '' }), (N $f.AvgFps '0.0'), (N $f.Low1Fps '0.0'), (N $f.Low01Fps '0.0'), (N $f.P95Ms '0.00'), (N $f.P99Ms '0.00'), (N $f.P999Ms '0.0'), $f.Hitches33, $f.Hitches50, $f.Hitches100)
      if ($run.etw) { Unrel ("ARK, замер {0}" -f $run.index) 'во время замера шла запись ETW — накладные расходы трассировки; в сравнение режимов не входит' }
      # потоки: окно ±0,5 с вокруг тяжёлого кадра
      $thr = @(); $tp = $(if ($run.threads_csv) { Join-Path $Raw $run.threads_csv } else { '' })
      if ($tp -and (Test-Path $tp)) { $thr = @(Import-Csv $tp | ForEach-Object { [pscustomobject]@{ t = [double]$_.t_ms; tid = $_.tid; cpu = [double]$_.cpu_ms; ctx = [double]$_.ctx } }) }
      $names = @{}; foreach ($t in @($run.top_threads)) { if ($t.name) { $names[[string]$t.tid] = $t.name } }
      $gpuT = @(); $gp = $(if ($run.gpu_csv) { Join-Path $Raw $run.gpu_csv } else { '' })
      if ($gp -and (Test-Path $gp)) { $gpuT = @(Import-Csv $gp | ForEach-Object { $pv = $_.PSObject.Properties | ForEach-Object { $_.Value }; $tt = [datetime]::MinValue; [void][datetime]::TryParseExact(([string]@($pv)[0]).Trim(), 'yyyy/MM/dd HH:mm:ss.fff', [Globalization.CultureInfo]::InvariantCulture, 'AssumeLocal', [ref]$tt); [pscustomobject]@{ t = $tt.ToUniversalTime(); util = (ToD @($pv)[1]); mem = (ToD @($pv)[2]) } }) }
      $start = $null; if ($run.start_time) { $start = ([datetimeoffset]::Parse($run.start_time, [Globalization.CultureInfo]::InvariantCulture)).UtcDateTime }
      $idx = @(0..($f.HitchMs.Length - 1) | Where-Object { $f.HitchMs.Length -and $f.HitchMs[$_] -gt 50 })
      foreach ($i in $idx) {
        $at = $f.HitchAtS[$i]; $ms = $f.HitchMs[$i]; $gr = $f.HitchGpuRatio[$i]
        $topTxt = ''; $win = @($thr | Where-Object { [math]::Abs($_.t / 1000 - $at) -le 0.75 })
        if ($win.Count) { $agg = @($win | Group-Object tid | ForEach-Object { [pscustomobject]@{ tid = $_.Name; cpu = ($_.Group | Measure-Object cpu -Sum).Sum; ctx = ($_.Group | Measure-Object ctx -Sum).Sum } } | Sort-Object cpu -Descending | Select-Object -First 3)
          $topTxt = (@($agg | ForEach-Object { $nm = $(if ($names.ContainsKey($_.tid)) { $names[$_.tid] } else { 'TID ' + $_.tid }); "$nm $(N $_.cpu '0') мс/$(N $_.ctx '0') пер." })) -join '; ' }
        $disk = $null; $pin = $null; $vram = $null; $gu = $null
        if ($start -and $PT) {
          $nr = $PT.Nearest($start.AddSeconds($at), 1.5)
          if ($nr -ge 0) { $disk = $PT.At('\PhysicalDisk(_Total)\Avg. Disk sec/Transfer|', $nr); $pin = $PT.At('\Memory\Pages Input/sec|', $nr) }
        }
        if ($start -and $gpuT.Count) { $tt = $start.AddSeconds($at); $g = @($gpuT | Sort-Object { [math]::Abs(($_.t - $tt).TotalSeconds) } | Select-Object -First 1); if ($g.Count -and [math]::Abs(($g[0].t - $tt).TotalSeconds) -lt 1.5) { $gu = $g[0].util; $vram = $g[0].mem } }
        $c = $(if ($disk -ne $null -and -not [double]::IsNaN($disk) -and ($disk -gt 0.02 -or ($pin -ne $null -and $pin -gt 500))) { 'диск/подкачка' } elseif ($gr -ge 0 -and $gr -lt 0.6) { 'CPU/поток игры' } elseif ($gr -ge 0.9) { 'GPU' } else { 'не определено' })
        $cls[$c]++
        $hitchRows += [pscustomobject]@{ run = $run.index; at = $at; ms = $ms; gr = $gr; cpu = $f.HitchCpuBusyMs[$i]; top = $topTxt; disk = $disk; pin = $pin; gu = $gu; vram = $vram; cls = $c }
      }
    }
    [void]$out.Append("<h2>ARK: тяжёлые кадры и их контекст</h2>")
    if ($runRows.Count) { [void]$out.Append((Table @('Замер', '', 'FPS', '1% Low', '0,1% Low', 'P95, мс', 'P99, мс', 'P99,9, мс', '> 33,3 мс', '> 50 мс', '> 100 мс') $runRows)) }
    if ($hitchRows.Count) {
      $tot = $hitchRows.Count
      [void]$out.Append("<p class='note'>Каждый кадр длиннее 50 мс сопоставлен с данными того же момента (±0,75 с): доля времени кадра, когда GPU был занят (по PresentMon), процессорное время потоков игры (общесистемный снимок, без открытия процесса), задержка диска и подкачка (PDH), загрузка GPU и видеопамять (nvidia-smi). Классификация предварительная: точная причина — по трассе ETW в WPA (Critical Path, Ready Time).</p>")
      [void]$out.Append((Table @('Замер', 'Время, с', 'Кадр, мс', 'GPU занят, доля', 'CPUBusy, мс', 'Самые активные потоки (CPU/переключения за 1,5 с)', 'Диск, мс/операцию', 'Подкачка, стр/с', 'GPU, %', 'VRAM, МБ', 'Предварительно') ($hitchRows | Sort-Object ms -Descending | Select-Object -First 30 | ForEach-Object { , @($_.run, (N $_.at '0.0'), (N $_.ms '0'), $(if ($_.gr -ge 0) { N $_.gr '0.00' } else { '—' }), $(if ($_.cpu -ge 0) { N $_.cpu '0.0' } else { '—' }), $_.top, $(if ($_.disk -ne $null -and -not [double]::IsNaN($_.disk)) { N (1000 * $_.disk) '0.0' } else { '—' }), $(if ($_.pin -ne $null -and -not [double]::IsNaN($_.pin)) { N $_.pin '0' } else { '—' }), $(if ($_.gu -ne $null) { N $_.gu '0' } else { '—' }), $(if ($_.vram -ne $null) { N $_.vram '0' } else { '—' }), $_.cls) })))
      $first = @($hitchRows | Where-Object { $_.at -le 20 }).Count
      Add-F $(if ($tot -gt 3) { 'warn' } else { 'info' }) 'ARK: тяжёлые кадры (> 50 мс)' ("Всего {0}: предварительно CPU/поток игры — {1}, GPU — {2}, диск/подкачка — {3}, не определено — {4}. В первые 20 с замера — {5} (подгрузка ресурсов/компиляция шейдеров после начала сцены — проверить по ETW: DiskIO, FileIO)." -f $tot, $cls['CPU/поток игры'], $cls['GPU'], $cls['диск/подкачка'], $cls['не определено'], $first)
    }
    # потоки игры
    $allThr = @()
    foreach ($run in @($R.ark.runs)) { foreach ($t in @($run.top_threads)) { $allThr += [pscustomobject]@{ run = $run.index; tid = $t.tid; name = $t.name; pct = [double]$t.core_pct } } }
    if ($allThr.Count) {
      $named = @($allThr | Where-Object { $_.name }).Count
      $tr = @($allThr | Group-Object tid | ForEach-Object { $g = $_.Group; [pscustomobject]@{ tid = $_.Name; name = (@($g | Where-Object { $_.name } | Select-Object -First 1 -ExpandProperty name) -join ''); pct = (($g | Measure-Object pct -Average).Average); runs = $g.Count } } | Sort-Object pct -Descending | Select-Object -First 16)
      $role = { param($n) if (-not $n) { 'имя недоступно' } elseif ($n -match 'GameThread') { 'Game Thread' } elseif ($n -match 'RHI') { 'RHI Thread' } elseif ($n -match 'Render') { 'Render Thread' } elseif ($n -match 'Foreground|TaskGraph|Worker') { 'рабочий поток' } elseif ($n -match 'Audio') { 'звук' } else { 'другое' } }
      [void]$out.Append("<h3>Потоки игры</h3><p class='note'>Роль определяется по имени потока, заданному игрой (GetThreadDescription), а не по загрузке. Имена получены для $named из $($allThr.Count) записей.</p>")
      [void]$out.Append((Table @('TID', 'Имя', 'Роль', '% одного LP (среднее)', 'В замерах') ($tr | ForEach-Object { , @($_.tid, $_.name, (& $role $_.name), (N $_.pct '0.0'), $_.runs) })))
      $gt = @($tr | Where-Object { $_.name -match 'GameThread' } | Select-Object -First 1)
      if ($gt.Count) { Add-F 'info' 'ARK: Game Thread (по имени потока)' ("Поток «{0}» загружает одно LP в среднем на {1:N0} %." -f $gt[0].name, $gt[0].pct) }
    }
  }

  # ---------------- Ollama
  if ($R.ollama -and $R.ollama.runs) {
    $or = @($R.ollama.runs)
    [void]$out.Append("<h2>Локальная модель (Ollama)</h2><p>Модель <b>$(Esc $R.ollama.model)</b>, контекст $($R.ollama.num_ctx), генерация $($R.ollama.num_predict) токенов, потоков: $(if ($R.ollama.num_thread -gt 0) { $R.ollama.num_thread } else { 'по умолчанию Ollama' }); seed 42, temperature 0. Загрузка модели: $(N $R.ollama.load.load_s '0.0') с.</p>")
    [void]$out.Append((Table @('Прогон', 'Промпт, ток/с', 'Генерация, ток/с', 'Первый токен, мс', 'Всего, с', 'Токенов промпта', 'Токенов ответа', 'Ошибка') ($or | ForEach-Object { , @($_.index, (N $_.prompt_tok_s '0.0'), (N $_.gen_tok_s '0.00'), (N $_.ttft_ms '0'), (N $_.total_s '0.0'), $_.prompt_tokens, $_.gen_tokens, $_.error) })))
    if ($R.ollama.ps) { [void]$out.Append((Details 'ollama ps (размещение модели CPU/GPU)' ("<pre>" + (Esc $R.ollama.ps) + "</pre>"))) }
    $g = @($or | Where-Object { $_.gen_tok_s -gt 0 } | ForEach-Object { $_.gen_tok_s })
    if ($g.Count) { Add-F 'info' 'Ollama: скорость модели' ("Генерация {0:N2} ток/с (разброс {1} %), обработка промпта {2:N0} ток/с, первый токен {3:N0} мс." -f (Avg $g), $(if ($R.ollama.gen_cv_pct -ne $null) { $R.ollama.gen_cv_pct } else { '—' }), (Avg ($or | ForEach-Object { $_.prompt_tok_s })), (Avg ($or | ForEach-Object { $_.ttft_ms }))) }
  }

  # ---------------- недостоверные измерения
  if ($R.background_total_pct -gt 3) { Unrel 'Синтетические этапы' ("фоновая нагрузка {0} % системы" -f $R.background_total_pct) }
  if ($R.ollama_ps_preflight -and (@($R.ollama_ps_preflight -split "`n" | Select-Object -Skip 1 | Where-Object { $_.Trim() }).Count)) { Unrel 'ARK' 'Ollama держала модели в памяти во время замеров' }
  $uHtml = if ($script:R22Unreliable.Count) { Table @('Измерение', 'Почему недостоверно') @($script:R22Unreliable) } else { "<p>Не обнаружено.</p>" }
  [void]$out.Append("<h2>Перечень недостоверных измерений</h2>$uHtml")
  $out.ToString()
}
