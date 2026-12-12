# CPU Optimization Lab 2.2 — обратимые изменения: журнал, схемы питания, привязка процессов.
# Каждое изменение СНАЧАЛА записывается в журнал (Документы\CPULab-backup\journal.json), потом выполняется.
# Если работа прервалась аварийно, Restore-CpuLabChanges (или RESTORE.bat) возвращает всё по журналу.
# BIOS, реестр напрямую, напряжения, лимиты мощности, службы и параметры безопасности не затрагиваются.

$script:DocsDir = [Environment]::GetFolderPath('MyDocuments')
if (-not $script:DocsDir) { $script:DocsDir = $(if ($env:USERPROFILE) { $env:USERPROFILE } elseif ($env:HOME) { $env:HOME } else { [IO.Path]::GetTempPath() }) }
$script:BackupDir = Join-Path $script:DocsDir 'CPULab-backup'
$script:JournalPath = Join-Path $script:BackupDir 'journal.json'
$script:ChangeLog = Join-Path $script:BackupDir 'changes.log'
$script:GuidRe = '([0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})'

function Write-ChangeLog([string]$msg) {
  New-Item -ItemType Directory -Force $script:BackupDir | Out-Null
  Add-Content -Path $script:ChangeLog -Encoding UTF8 -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $msg)
}
function Get-Journal {
  if (Test-Path $script:JournalPath) { try { return @(Get-Content -Raw -Encoding UTF8 $script:JournalPath | ConvertFrom-Json) } catch { Write-ChangeLog ('журнал повреждён: ' + $_.Exception.Message) } }
  @()
}
function Save-Journal($entries) {
  New-Item -ItemType Directory -Force $script:BackupDir | Out-Null
  $tmp = $script:JournalPath + '.tmp'
  ConvertTo-Json -InputObject @($entries) -Depth 6 | Set-Content -Encoding UTF8 $tmp
  Move-Item -Force $tmp $script:JournalPath
}
function Add-JournalEntry($entry) { $j = @(Get-Journal) + @([pscustomobject]$entry); Save-Journal $j; Write-ChangeLog ('журнал + ' + $entry.kind + ': ' + $entry.what) }
function Remove-JournalEntry([string]$id) { $j = @(Get-Journal | Where-Object { $_.id -ne $id }); if ($j.Count) { Save-Journal $j } else { Remove-Item -Force $script:JournalPath -ErrorAction SilentlyContinue } }
function Test-PendingChanges { @(Get-Journal).Count -gt 0 }

# ------------------------------------------------------------------ схемы питания
$script:SchemeBalanced = '381b4222-f694-41f0-9685-ff5bb260df2e'
$script:SchemeHigh = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
# Параметры «Adaptive Performance» (профили E/F). Значения — исследовательские, меняются ключом -Adaptive @{...}.
$script:AdaptiveDefaults = [ordered]@{
  PERFINCTHRESHOLD = 30   # порог загрузки для повышения P-state, % (Balanced: 60)
  PERFDECTHRESHOLD = 10   # порог для понижения, % (Balanced: 20)
  PERFINCPOL       = 2    # политика повышения: 2 = Rocket (сразу к максимуму)
  PERFDECPOL       = 1    # политика понижения: 1 = Single (по шагу)
  PERFINCTIME      = 1    # интервалов проверки до повышения
  PERFDECTIME      = 3    # интервалов проверки до понижения
  PERFCHECK        = 15   # период проверки, мс (Balanced: 30)
  CPMINCORES       = 100  # минимум неприпаркованных ядер, % (без парковки)
}
$script:PowerProfiles = [ordered]@{
  balanced = @{ name = 'Balanced'; source = $script:SchemeBalanced; create = $false }
  high     = @{ name = 'CPULab High Performance'; source = $script:SchemeHigh; create = $true }
  adaptive = @{ name = 'CPULab Adaptive Performance'; source = $script:SchemeBalanced; create = $true }
}
# Профили матрицы экспериментов: ожидаемое число NUMA-узлов (COD в BIOS) и схема питания.
$script:LabProfiles = [ordered]@{
  A = @{ numa = 2; power = 'balanced'; cod = 'Auto' }
  B = @{ numa = 2; power = 'high'; cod = 'Auto' }
  C = @{ numa = 1; power = 'balanced'; cod = 'Disable' }
  D = @{ numa = 1; power = 'high'; cod = 'Disable' }
  E = @{ numa = 2; power = 'adaptive'; cod = 'Auto' }
  F = @{ numa = 1; power = 'adaptive'; cod = 'Disable' }
}

function Get-ActiveSchemeGuid { if ((powercfg /getactivescheme | Out-String) -match $script:GuidRe) { $Matches[1].ToLower() } else { $null } }
function Get-SchemeList { $l = @(); foreach ($line in (powercfg /list)) { if ($line -match $script:GuidRe) { $l += [pscustomobject]@{ guid = $Matches[1].ToLower(); text = $line.Trim(); active = $line.TrimEnd().EndsWith('*') } } }; $l }

# Текущее значение параметра (AC и DC) — по последним двум числам 0x… в выводе /qh. $null — параметр недоступен.
function Get-PowerValue([string]$scheme, [string]$alias, [string]$sub = 'SUB_PROCESSOR') {
  $out = @(powercfg /qh $scheme $sub $alias 2>&1 | ForEach-Object { [string]$_ })
  $hex = @($out | ForEach-Object { if ($_ -match ':\s*0x([0-9a-fA-F]+)\s*$') { [Convert]::ToInt64($Matches[1], 16) } })
  if ($hex.Count -lt 2) { return $null }
  [pscustomobject]@{ ac = $hex[-2]; dc = $hex[-1] }
}

function Set-PowerValueChecked([string]$scheme, [string]$alias, [int]$value) {
  powercfg /setacvalueindex $scheme SUB_PROCESSOR $alias $value 2>&1 | Out-Null
  powercfg /setdcvalueindex $scheme SUB_PROCESSOR $alias $value 2>&1 | Out-Null
  $v = Get-PowerValue $scheme $alias
  [ordered]@{ alias = $alias; requested = $value; stored_ac = $(if ($v) { $v.ac } else { $null }); applied = [bool]($v -and $v.ac -eq $value) }
}

# Включить профиль питания. Возвращает описание (что активировано, проверка значений).
function Enable-PowerProfile([string]$profile, $adaptive = $null) {
  $p = $script:PowerProfiles[$profile]; if (-not $p) { throw "неизвестный профиль питания: $profile" }
  New-Item -ItemType Directory -Force $script:BackupDir | Out-Null
  # предыдущий профиль CPULab сначала откатывается полностью: исходная схема снова активна, временные удалены
  foreach ($e in @(Get-Journal | Where-Object { $_.kind -eq 'powerplan' })) { if (-not (Undo-JournalEntry $e)) { throw "не удалось откатить предыдущий профиль: $($e.what)" } }
  $orig = Get-ActiveSchemeGuid
  $pow = Join-Path $script:BackupDir ("scheme-{0}-{1}.pow" -f $orig, (Get-Date -Format 'yyyyMMdd-HHmmss'))
  powercfg /export $pow $orig | Out-Null
  if (-not (Test-Path $pow)) { throw 'резервная копия схемы не создана — ничего не меняю' }
  $id = [guid]::NewGuid().ToString()
  $entry = @{ id = $id; kind = 'powerplan'; what = "схема питания: $profile"; original = $orig; backup = $pow; created = @(); time = (Get-Date).ToString('s') }
  Add-JournalEntry $entry
  $target = $p.source; $checks = @()
  if ($p.create) {
    $out = powercfg /duplicatescheme $p.source 2>&1 | Out-String
    if ($out -notmatch $script:GuidRe) { throw "не удалось создать схему: $out" }
    $target = $Matches[1].ToLower()
    $entry.created = @($target); $j = @(Get-Journal | Where-Object { $_.id -ne $id }) + @([pscustomobject]$entry); Save-Journal $j
    powercfg /changename $target $p.name "CPU Optimization Lab: $profile (временная, удаляется при восстановлении)" | Out-Null
    if ($profile -eq 'adaptive') {
      $vals = [ordered]@{}; foreach ($k in $script:AdaptiveDefaults.Keys) { $vals[$k] = $script:AdaptiveDefaults[$k] }
      if ($adaptive) { foreach ($k in $adaptive.Keys) { $vals[$k.ToUpper()] = [int]$adaptive[$k] } }
      foreach ($k in $vals.Keys) { $checks += Set-PowerValueChecked $target $k $vals[$k] }
    }
  } elseif (-not (Get-SchemeList | Where-Object { $_.guid -eq $target })) {
    throw "схема $($p.name) ($target) отсутствует в системе"
  }
  powercfg /setactive $target | Out-Null
  $active = Get-ActiveSchemeGuid
  Write-ChangeLog ("активирована схема {0} ({1}), исходная {2}" -f $p.name, $target, $orig)
  [ordered]@{ profile = $profile; scheme = $target; name = $p.name; original = $orig; backup = $pow; active_ok = ($active -eq $target); settings = @($checks); processor = (Get-ProcessorPowerSettings $target) }
}

# Ключевые параметры процессора в схеме (для отчёта и проверки применения).
function Get-ProcessorPowerSettings([string]$scheme = 'SCHEME_CURRENT') {
  $r = [ordered]@{}
  foreach ($a in @('PROCTHROTTLEMIN', 'PROCTHROTTLEMAX', 'PERFBOOSTMODE', 'PERFINCTHRESHOLD', 'PERFDECTHRESHOLD', 'PERFINCPOL', 'PERFDECPOL', 'PERFINCTIME', 'PERFDECTIME', 'PERFCHECK', 'CPMINCORES', 'CPMAXCORES', 'IDLEDISABLE')) {
    $v = Get-PowerValue $scheme $a; $r[$a] = $(if ($v) { $v.ac } else { $null })
  }
  $r
}

# ------------------------------------------------------------------ привязка процессов
# Наборы LP строятся только по данным API (CpuLab.Topology / NumaApi), а не по номерам LP.
function Get-LpSet([string]$mode) {
  $cores = @([CpuLab.Topology]::Cores)
  $nodes = @([CpuLab.NumaApi]::Nodes())
  $phys = @($cores | ForEach-Object { $_.Lps[0] })
  switch -Regex ($mode) {
    '^all$' { return @($cores | ForEach-Object { $_.Lps } | Sort-Object) }
    '^phys$' { return @($phys | Sort-Object) }
    '^node(\d+)$' { $n = [int]$Matches[1]; $x = @($nodes | Where-Object { $_.Node -eq $n }); if (-not $x) { throw "NUMA-узла $n нет (узлов: $($nodes.Count))" }; return @($x[0].Lps) }
    '^node(\d+)-phys$' { $n = [int]$Matches[1]; $x = @($nodes | Where-Object { $_.Node -eq $n }); if (-not $x) { throw "NUMA-узла $n нет" }; return @($phys | Where-Object { $x[0].Lps -contains $_ } | Sort-Object) }
    '^lps:([\d,]+)$' { return @($Matches[1] -split ',' | ForEach-Object { [int]$_ }) }
    default { throw "неизвестный режим: $mode (all, phys, node0, node1, node0-phys, node1-phys, lps:0,2,4)" }
  }
}
function LpsToCpuSetIds([int[]]$lps) { $sets = @([CpuLab.Topology]::CpuSets()); @($sets | Where-Object { $lps -contains $_.Lp } | ForEach-Object { [uint32]$_.Id }) }
function LpsToMask([int[]]$lps) { [uint64]$m = 0; foreach ($l in $lps) { if ($l -lt 64) { $m = $m -bor ([uint64]1 -shl $l) } }; $m }

# Применить привязку к процессам по имени. -Hard — жёсткая маска (SetProcessAffinityMask), иначе CPU Sets (мягко).
function Set-ProcessPlacement([string[]]$names, [string]$mode, [switch]$Hard) {
  $lps = Get-LpSet $mode; $res = @()
  foreach ($name in $names) {
    foreach ($p in @(Get-Process -Name $name -ErrorAction SilentlyContinue)) {
      $origSets = [CpuLab.ProcAffinity]::GetCpuSets($p.Id); $origMask = [CpuLab.ProcAffinity]::GetMask($p.Id)
      $id = [guid]::NewGuid().ToString()
      $start = $(try { $p.StartTime.ToString('o') } catch { '' })
      Add-JournalEntry @{ id = $id; kind = 'affinity'; what = "$($p.ProcessName) PID $($p.Id) -> $mode$(if ($Hard) { ' (affinity)' } else { ' (CPU Sets)' })"; pid = $p.Id; name = $p.ProcessName; start = $start; hard = [bool]$Hard; orig_sets = @($origSets); orig_mask = [string]$origMask; time = (Get-Date).ToString('s') }
      $ok = if ($Hard) { [CpuLab.ProcAffinity]::SetMask($p.Id, (LpsToMask $lps)) } else { [CpuLab.ProcAffinity]::SetCpuSets($p.Id, [uint32[]](LpsToCpuSetIds $lps)) }
      if (-not $ok) { Remove-JournalEntry $id }
      Write-ChangeLog ("привязка {0} PID {1} -> {2}: {3}" -f $p.ProcessName, $p.Id, $mode, $(if ($ok) { 'OK' } else { [CpuLab.ProcAffinity]::LastError }))
      $res += [ordered]@{ name = $p.ProcessName; pid = $p.Id; mode = $mode; lps = ($lps -join ','); method = $(if ($Hard) { 'affinity' } else { 'cpusets' }); ok = $ok; error = $(if ($ok) { '' } else { [CpuLab.ProcAffinity]::LastError }) }
    }
  }
  $res
}

# ------------------------------------------------------------------ откат
function Undo-JournalEntry($e) {
  $ok = $true
  switch ($e.kind) {
    'powerplan' {
      powercfg /setactive $e.original 2>&1 | Out-Null
      if ((Get-ActiveSchemeGuid) -ne $e.original) {
        # исходной схемы нет — импортируем из резервной копии
        if ($e.backup -and (Test-Path $e.backup)) { powercfg /import $e.backup $e.original 2>&1 | Out-Null; powercfg /setactive $e.original 2>&1 | Out-Null }
        $ok = ((Get-ActiveSchemeGuid) -eq $e.original)
      }
      foreach ($g in @($e.created)) { if ($g -and (Get-ActiveSchemeGuid) -ne $g) { powercfg /delete $g 2>&1 | Out-Null } }
    }
    'affinity' {
      $p = Get-Process -Id $e.pid -ErrorAction SilentlyContinue
      $same = $p -and $p.ProcessName -eq $e.name -and ((-not $e.start) -or ($(try { $p.StartTime.ToString('o') } catch { '' }) -eq $e.start))
      if ($same) {
        if ($e.hard) { $ok = [CpuLab.ProcAffinity]::SetMask($e.pid, [uint64]$e.orig_mask) }
        else { $ok = [CpuLab.ProcAffinity]::SetCpuSets($e.pid, [uint32[]]@($e.orig_sets)) }
      } # процесс завершён — привязка исчезла вместе с ним
    }
    'wpr' { $w = Get-Command wpr.exe -ErrorAction SilentlyContinue; if ($w) { & $w.Source -cancel 2>&1 | Out-Null } }
  }
  Write-ChangeLog ("откат {0}: {1} — {2}" -f $e.kind, $e.what, $(if ($ok) { 'OK' } else { 'НЕ УДАЛОСЬ' }))
  if ($ok) { Remove-JournalEntry $e.id }
  $ok
}

function Restore-CpuLabChanges {
  $j = @(Get-Journal); if (-not $j.Count) { return @() }
  [array]::Reverse($j)
  $res = @(); foreach ($e in $j) { $res += [ordered]@{ kind = $e.kind; what = $e.what; ok = (Undo-JournalEntry $e) } }
  $res
}
