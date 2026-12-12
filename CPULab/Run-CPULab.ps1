<#
.SYNOPSIS
  CPU Optimization Lab — автоматическая диагностика (только чтение) с единым HTML-отчётом.

.DESCRIPTION
  Запускается из START.bat (от имени администратора). Этапы:
    preflight — проверка инструментов и фоновой нагрузки;
    idle      — сведения о системе (BIOS, микрокод, топология, питание, память, GPU) + 30 с простоя;
    single    — однопоточная нагрузка поочерёдно на каждом физическом ядре (реальная частота турбо);
    multi     — 2..N ядер, все логические процессоры, длительная нагрузка (мощность/температура/лимиты);
    memory    — задержки L1→ОЗУ, пропускная способность, межъядерные задержки;
    ark       — мониторинг ARK без синтетической нагрузки (PresentMon + счётчики + HWiNFO + nvidia-smi).
  Результат: HTML-отчёт + ZIP с исходными данными на Рабочем столе.

  НЕ ИЗМЕНЯЕТ: BIOS, реестр, напряжения, план питания, службы, параметры безопасности, другие процессы.
  Привязывает к ядрам и нагружает только собственные потоки. В процесс игры не обращается
  (только чтение системного списка потоков, как «Диспетчер задач»).
  Единственная запись на диск — папка результатов и (по согласию) PresentMon.exe в папку tools.

.PARAMETER Stages     Этапы через запятую (по умолчанию все).
.PARAMETER Quick      Сокращённые длительности (проверка работоспособности).
.PARAMETER Label      Метка режима эксперимента (A — контроль, H — схема питания и т.д.) для Compare-Results.ps1.
.PARAMETER ArkRuns    Число замеров ARK по ArkSeconds (по методике — 3 по 120 с + 10 с на обрезку краёв).
#>
[CmdletBinding()]
param(
  [string[]]$Stages = @('preflight', 'idle', 'single', 'multi', 'memory', 'ark'),
  [switch]$Quick,
  [int]$ArkSeconds = 130,
  [int]$ArkRuns = 3,
  [int]$ArkWarmupSeconds = 180,
  [int]$ArkWaitMinutes = 30,
  [string]$GameProcess = 'ArkAscended',
  [int]$MaxTurboMHz = 3500,
  [int]$AllCoreTurboMHz = 3100,
  [switch]$NoDownload,
  [switch]$NoPrompt,
  [string]$Label = '',
  [string]$OutRoot = ''
)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$Root = $PSScriptRoot
$ci = [Globalization.CultureInfo]::InvariantCulture
$Stages = @($Stages | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
if ($Stages -notcontains 'preflight') { $Stages = @('preflight') + $Stages }  # проверка инструментов нужна всем этапам
$Version = '2.1'

# ------------------------------------------------------------------ вывод
function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c }
function Head([string]$m) { Write-Host ""; Write-Host ("=== " + $m + " ===") -ForegroundColor Cyan }
function Warn([string]$m) { Write-Host ("  ! " + $m) -ForegroundColor Yellow; $script:Warnings.Add($m) | Out-Null }
function Ok([string]$m) { Write-Host ("  + " + $m) -ForegroundColor Green }
function F([double]$x, [string]$fmt = '0.##') { if ([double]::IsNaN($x)) { 'NaN' } else { $x.ToString($fmt, $ci) } }

function Ask-YesNo([string]$q, [bool]$default = $true, [int]$timeoutS = 30) {
  if ($NoPrompt) { return $default }
  $d = if ($default) { 'Д' } else { 'н' }
  Write-Host ("  ? {0} [Д/н, по умолчанию {1} через {2} с]: " -f $q, $d, $timeoutS) -ForegroundColor White -NoNewline
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt $timeoutS) {
    if ([Console]::KeyAvailable) {
      $k = [Console]::ReadKey($true); Write-Host $k.KeyChar
      if ('y', 'Y', 'д', 'Д', 'l', 'L' -contains [string]$k.KeyChar) { return $true }  # L — клавиша «Д» в английской раскладке
      if ('n', 'N', 'н', 'Н' -contains [string]$k.KeyChar) { return $false }
      if ($k.Key -eq 'Enter') { return $default }
    }
    Start-Sleep -Milliseconds 100
  }
  Write-Host '(по умолчанию)'; return $default
}

# ------------------------------------------------------------------ папки
$ts = Get-Date -Format 'yyyyMMdd-HHmmss'
if (-not $OutRoot) { $OutRoot = [Environment]::GetFolderPath('Desktop') }
$safeLabel = ($Label -replace '[^\w\-]', '')
$Out = Join-Path $OutRoot ("CPULab-" + $(if ($safeLabel) { $safeLabel + '-' } else { '' }) + $ts)
$Raw = Join-Path $Out 'raw'
New-Item -ItemType Directory -Force -Path $Raw | Out-Null
try { Start-Transcript -Path (Join-Path $Raw 'console.log') -Force | Out-Null } catch {}
$Warnings = New-Object System.Collections.ArrayList
$R = [ordered]@{ schema = 'cpulab-run/2'; version = $Version; started = (Get-Date).ToString('o'); params = [ordered]@{
    label = $safeLabel; stages = $Stages; quick = [bool]$Quick; ark_seconds = $ArkSeconds; ark_runs = $ArkRuns; max_turbo_mhz = $MaxTurboMHz; all_core_turbo_mhz = $AllCoreTurboMHz } }
function Save-State { $R | ConvertTo-Json -Depth 10 | Out-File -Encoding utf8 (Join-Path $Raw 'results.json') }

Say ("CPU Optimization Lab {0} — диагностика только чтением" -f $Version) 'White'
Say ("Результаты: " + $Out)

# ------------------------------------------------------------------ библиотека
try {
  Add-Type -Path (Join-Path $Root 'lib\CpuLab.cs') -ErrorAction Stop
} catch {
  Say ("Не удалось скомпилировать lib\CpuLab.cs: " + $_.Exception.Message) 'Red'
  try { Stop-Transcript | Out-Null } catch {}
  exit 1
}
[CpuLab.Topology]::Load()
$Cores = @([CpuLab.Topology]::Cores)
$FirstLp = @($Cores | ForEach-Object { $_.Lps[0] })
$AllLp = @($Cores | ForEach-Object { $_.Lps } | Sort-Object)
$NominalMHz = (Get-CimInstance Win32_Processor | Select-Object -First 1).MaxClockSpeed
$LpCount = $AllLp.Count
$R.topology = [ordered]@{
  packages = [CpuLab.Topology]::Packages; physical_cores = $Cores.Count; logical_processors = $LpCount
  smt = [bool]($Cores | Where-Object { $_.Lps.Count -gt 1 }); nominal_mhz = $NominalMHz
  cores = @($Cores | ForEach-Object { [ordered]@{ core = $_.Index; lps = @($_.Lps) } })
  numa = @([CpuLab.Topology]::Numa | ForEach-Object { [ordered]@{ node = $_.Node; lps = @($_.Lps) } })
  caches = @([CpuLab.Topology]::Caches | Where-Object { $_.Level -ge 2 } | Select-Object -First 3 | ForEach-Object { [ordered]@{ level = $_.Level; size_kb = $_.SizeKb; lps = @($_.Lps) } })
}
Say ("Ядер: {0}, логических процессоров: {1}, NUMA-узлов: {2}, номинал {3} МГц" -f $Cores.Count, $LpCount, [CpuLab.Topology]::Numa.Count, $NominalMHz)

# ------------------------------------------------------------------ накладные расходы
# Учитываем: поток-сборщик (C#), весь процесс PowerShell (в этапе ark — это целиком накладные),
# PresentMon и nvidia-smi. HWiNFO — внешний, его потребление тоже показываем.
$Overhead = New-Object System.Collections.ArrayList
function Get-CpuMs([int]$procId) { try { (Get-Process -Id $procId -ErrorAction Stop).TotalProcessorTime.TotalMilliseconds } catch { $null } }
function Get-NamedCpuMs([string]$name) { $s = 0.0; foreach ($p in @(Get-Process -Name $name -ErrorAction SilentlyContinue)) { try { $s += $p.TotalProcessorTime.TotalMilliseconds } catch {} }; $s }
function Begin-Overhead([string]$stage) {
  @{ stage = $stage; t = [Diagnostics.Stopwatch]::StartNew(); self = (Get-CpuMs $PID); sampler = [CpuLab.Sampler]::ThreadCpuMs
     hw = (Get-NamedCpuMs 'HWiNFO64') + (Get-NamedCpuMs 'HWiNFO32') }
}
function End-Overhead($o, [double]$extraMs = 0, [bool]$selfIsOverhead = $false) {
  $sec = $o.t.Elapsed.TotalSeconds; if ($sec -le 0) { return }
  $selfMs = (Get-CpuMs $PID) - $o.self
  $samplerMs = [CpuLab.Sampler]::ThreadCpuMs - $o.sampler
  $hwMs = (Get-NamedCpuMs 'HWiNFO64') + (Get-NamedCpuMs 'HWiNFO32') - $o.hw
  $toolMs = $samplerMs + $extraMs + $(if ($selfIsOverhead) { $selfMs - $samplerMs } else { 0 })
  $row = [ordered]@{ stage = $o.stage; seconds = [math]::Round($sec, 1)
    tool_cpu_pct_of_one_lp = [math]::Round(100 * $toolMs / 1000 / $sec, 2)
    tool_cpu_pct_of_system = [math]::Round(100 * $toolMs / 1000 / $sec / $LpCount, 3)
    sampler_ms = [math]::Round($samplerMs); helpers_ms = [math]::Round($extraMs)
    hwinfo_cpu_pct_of_one_lp = [math]::Round(100 * $hwMs / 1000 / $sec, 2)
    note = $(if ($selfIsOverhead) { 'весь процесс инструмента + помощники' } else { 'сборщик + помощники (синтетическая нагрузка не считается)' }) }
  $Overhead.Add($row) | Out-Null
  if ($row.tool_cpu_pct_of_system -gt 1) { Warn ("накладные расходы на этапе {0}: {1}% системы" -f $o.stage, $row.tool_cpu_pct_of_system) }
}

# ------------------------------------------------------------------ сборщик
$PdhPaths = @(
  '\Processor Information(*)\% Processor Performance', '\Processor Information(*)\% Processor Time',
  '\Processor Information(*)\% Processor Utility', '\Processor(_Total)\% DPC Time', '\Processor(_Total)\% Interrupt Time',
  '\System\Context Switches/sec', '\System\Processor Queue Length', '\Memory\Available MBytes',
  '\GPU Adapter Memory(*)\Dedicated Usage', '\GPU Adapter Memory(*)\Shared Usage')
$Sampler = New-Object CpuLab.Sampler -ArgumentList $Raw, $PdhPaths
$Sampler.IntervalMs = 1000
# Сборщик живёт на последнем логическом процессоре, чтобы не будить ядра, на которых идут пробы.
[CpuLab.Sampler]::PinLp = $AllLp[-1]
$Sampler.Start()
function Set-Stage([string]$s) { $Sampler.Stage = $s }

function Run-Stage([string]$name, [scriptblock]$body) {
  if ($Stages -notcontains $name) { return }
  try { & $body } catch { Warn ("этап {0}: {1}" -f $name, $_.Exception.Message) }
  Save-State
}

# ================================================================== PREFLIGHT
$Tools = [ordered]@{}
function Find-PresentMon {
  $c = @(Get-ChildItem -Path (Join-Path $Root 'tools') -Filter 'PresentMon*.exe' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
  if ($c.Count) { return $c[0].FullName }
  $cmd = Get-Command 'PresentMon*.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($cmd) { return $cmd.Source }
  return $null
}
function Get-PresentMon {
  $pm = Find-PresentMon
  if ($pm) { return $pm }
  if ($NoDownload) { return $null }
  if (-not (Ask-YesNo 'PresentMon не найден. Скачать официальный PresentMon (Intel, GitHub) в папку tools?' $true 30)) { return $null }
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $rel = Invoke-RestMethod 'https://api.github.com/repos/GameTechDev/PresentMon/releases/latest' -Headers @{ 'User-Agent' = 'CPULab' } -TimeoutSec 30
    $assets = @($rel.assets)
    $a = $assets | Where-Object { $_.name -match '^PresentMon-[\d\.]+-x64\.exe$' } | Select-Object -First 1
    if (-not $a) { $a = $assets | Where-Object { $_.name -match '^PresentMon.*x64.*\.exe$' -and $_.name -notmatch 'Setup|Service|Capture|arm' } | Select-Object -First 1 }
    if (-not $a) { Warn ('в релизе {0} не найден консольный PresentMon x64: {1}' -f $rel.tag_name, (($assets | ForEach-Object name) -join ', ')); return $null }
    New-Item -ItemType Directory -Force -Path (Join-Path $Root 'tools') | Out-Null
    $dst = Join-Path $Root ('tools\' + $a.name)
    Say ("  Загрузка {0} ({1} МБ)..." -f $a.name, [math]::Round($a.size / 1MB, 1))
    Invoke-WebRequest $a.browser_download_url -OutFile $dst -UseBasicParsing -TimeoutSec 300
    $sig = Get-AuthenticodeSignature $dst
    $signer = if ($sig.SignerCertificate) { $sig.SignerCertificate.Subject } else { '' }
    $Tools.presentmon_signature = [ordered]@{ status = "$($sig.Status)"; signer = $signer; release = $rel.tag_name }
    if ($sig.Status -ne 'Valid' -or $signer -notmatch 'Intel') {
      Warn ("подпись PresentMon: {0}, {1}" -f $sig.Status, $signer)
      if (-not (Ask-YesNo 'Подпись не подтверждена как Intel. Всё равно использовать?' $false 30)) { Remove-Item $dst -Force; return $null }
    } else { Ok ("подпись проверена: " + $signer) }
    return $dst
  } catch { Warn ("не удалось скачать PresentMon: " + $_.Exception.Message); return $null }
}
function Find-NvidiaSmi {
  foreach ($p in @("$env:SystemRoot\System32\nvidia-smi.exe", "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe")) { if (Test-Path $p) { return $p } }
  $c = Get-Command nvidia-smi -ErrorAction SilentlyContinue; if ($c) { return $c.Source }; return $null
}
function Find-HwInfoExe {
  foreach ($p in @("$env:ProgramFiles\HWiNFO64\HWiNFO64.EXE", "${env:ProgramFiles(x86)}\HWiNFO64\HWiNFO64.EXE", (Join-Path $Root 'tools\HWiNFO64.exe'))) { if ($p -and (Test-Path $p)) { return $p } }
  $c = @(Get-ChildItem (Join-Path $Root 'tools') -Recurse -Filter 'HWiNFO64*.exe' -ErrorAction SilentlyContinue); if ($c.Count) { return $c[0].FullName }
  return $null
}

Run-Stage 'preflight' {
  Head 'Проверка окружения и инструментов'
  $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  $Tools.admin = $isAdmin
  if ($isAdmin) { Ok 'права администратора' } else { Warn 'нет прав администратора: PresentMon и часть журналов будут недоступны (запускайте через START.bat)' }
  $Tools.powershell = $PSVersionTable.PSVersion.ToString()
  $Tools.process_64bit = [Environment]::Is64BitProcess
  if (-not [Environment]::Is64BitProcess) { Warn '32-битный PowerShell: пробы памяти будут ограничены' }
  $Tools.os = (Get-CimInstance Win32_OperatingSystem).Caption
  $drive = Get-PSDrive -Name ($Out.Substring(0, 1)) -ErrorAction SilentlyContinue
  if ($drive -and $drive.Free -lt 2GB) { Warn ('мало места на диске: {0} ГБ' -f [math]::Round($drive.Free / 1GB, 1)) }

  # PresentMon
  $pm = if ($Stages -contains 'ark') { Get-PresentMon } else { Find-PresentMon }
  $Tools.presentmon = $pm
  if ($pm) {
    $help = (& $pm --help 2>&1 | Out-String)
    $Tools.presentmon_flags = [ordered]@{ v2 = $help -match '--process_name'; no_console_stats = $help -match 'no_console_stats'; stop_existing = $help -match 'stop_existing_session' }
    if ($Tools.presentmon_flags.v2) { Ok ("PresentMon: " + (Split-Path $pm -Leaf)) } else { Warn 'PresentMon найден, но это не версия 2.x (нужны флаги --process_name)'; $Tools.presentmon = $null }
  } elseif ($Stages -contains 'ark') { Warn 'PresentMon недоступен: FPS/время кадра в этапе ARK не будут измерены' }

  # nvidia-smi
  $Tools.nvidia_smi = Find-NvidiaSmi
  if ($Tools.nvidia_smi) { Ok 'nvidia-smi' } else { Warn 'nvidia-smi не найден: загрузка GPU/VRAM — только из счётчиков Windows' }

  # HWiNFO (частота Ring/LLC, PL1/PL2, температуры, мощность, троттлинг — без драйвера иначе не получить)
  $snap = [CpuLab.HwInfo]::Snapshot()
  if (-not $snap) {
    $hwExe = Find-HwInfoExe
    $Tools.hwinfo_exe = $hwExe
    Warn ('HWiNFO: общая память недоступна ({0}).' -f [CpuLab.HwInfo]::LastError)
    Say  '    Без HWiNFO отчёт не покажет частоту Ring/LLC, PL1/PL2, температуры, мощность и флаги троттлинга.'
    Say  '    Запустите HWiNFO64 -> «Sensors-only» -> Настройки (шестерёнка) -> включите «Shared Memory Support».'
    if ($hwExe) { Say ("    Найден: " + $hwExe) } else { Say '    Скачать: https://www.hwinfo.com/download/ (portable)' }
    if (-not $NoPrompt) {
      Say '    Нажмите Enter, когда HWiNFO будет запущен, или S — продолжить без него (ожидание до 5 мин).' 'White'
      $sw = [Diagnostics.Stopwatch]::StartNew()
      while ($sw.Elapsed.TotalMinutes -lt 5) {
        if ([Console]::KeyAvailable) { $k = [Console]::ReadKey($true); if ($k.Key -eq 'S') { break }; if ($k.Key -eq 'Enter') { $snap = [CpuLab.HwInfo]::Snapshot(); if ($snap) { break } else { Say ('    Пока недоступно: ' + [CpuLab.HwInfo]::LastError) } } }
        if (($sw.ElapsedMilliseconds % 5000) -lt 120) { $snap = [CpuLab.HwInfo]::Snapshot(); if ($snap) { break } }
        Start-Sleep -Milliseconds 100
      }
    }
  }
  $Tools.hwinfo_shm = [bool]$snap
  if ($snap) {
    Ok ("HWiNFO: {0} показаний" -f $snap.Count)
    $snap | Select-Object Sensor, Label, Unit, Value | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $Raw 'hwinfo-sensors-list.csv')
  }

  # Ollama
  $ol = Get-Command ollama -ErrorAction SilentlyContinue
  $Tools.ollama = [bool]$ol
  if ($ol) {
    $ps = (& $ol.Source ps 2>&1 | Out-String).Trim()
    $R.ollama_ps_preflight = $ps
    $lines = @($ps -split "`n" | Select-Object -Skip 1 | Where-Object { $_.Trim() })
    if ($lines.Count) { Warn ("Ollama держит загруженные модели (занимают VRAM/ОЗУ): " + (($lines | ForEach-Object { ($_ -split '\s+')[0] }) -join ', ') + '. Генерацию во время замеров не запускайте.') }
    else { Ok 'Ollama: загруженных моделей нет' }
  }

  # Игра не должна работать во время синтетических проб
  if ((Get-Process -Name $GameProcess -ErrorAction SilentlyContinue) -and ($Stages | Where-Object { 'single', 'multi', 'memory' -contains $_ })) {
    Warn "ARK уже запущен: синтетические этапы будут искажены и помешают игре."
    if (Ask-YesNo 'Пропустить синтетические этапы (single/multi/memory) и перейти к мониторингу ARK?' $true 30) {
      $script:Stages = @($Stages | Where-Object { 'single', 'multi', 'memory' -notcontains $_ })
    }
  }

  # Фоновая нагрузка (шум для синтетических тестов)
  Say '  Оценка фоновой нагрузки (5 с)...'
  $before = @{}; foreach ($p in Get-Process) { try { $before[$p.Id] = $p.TotalProcessorTime.TotalMilliseconds } catch {} }
  Start-Sleep -Seconds 5
  $bg = foreach ($p in Get-Process) {
    try { if ($before.ContainsKey($p.Id)) { $d = $p.TotalProcessorTime.TotalMilliseconds - $before[$p.Id]
        [pscustomobject]@{ name = $p.ProcessName; pid = $p.Id; cpu_pct_of_system = [math]::Round($d / 5000 / $LpCount * 100, 2); ws_mb = [math]::Round($p.WorkingSet64 / 1MB) } } } catch {}
  }
  $bg = @($bg | Where-Object { $_.pid -ne $PID } | Sort-Object cpu_pct_of_system -Descending)
  $R.background_preflight = @($bg | Select-Object -First 15)
  $bgTotal = ($bg | Measure-Object cpu_pct_of_system -Sum).Sum
  $R.background_total_pct = [math]::Round($bgTotal, 2)
  if ($bgTotal -gt 3) { Warn ("фоновая нагрузка {0}% системы (топ: {1}). Закройте лишнее для чистоты проб." -f [math]::Round($bgTotal, 1), (($bg | Select-Object -First 3 | ForEach-Object { $_.name }) -join ', ')) }
  else { Ok ("фоновая нагрузка {0}% системы" -f [math]::Round($bgTotal, 2)) }
  $R.tools = $Tools
}
if (-not $R.tools) { $R.tools = $Tools }

# ================================================================== IDLE
Run-Stage 'idle' {
  Head 'Этап 1: система в простое'
  $o = Begin-Overhead 'idle'
  Set-Stage 'idle'
  $diagDir = Join-Path $Raw 'diag'
  & (Join-Path $Root 'diag\Collect-Diagnostics.ps1') -OutDir $diagDir -GameProcess $GameProcess | Out-Null
  $dj = Join-Path $diagDir 'diagnostics.json'
  if (Test-Path $dj) { $script:Diag = Get-Content -Raw -Encoding UTF8 $dj | ConvertFrom-Json; Ok 'сведения о системе собраны' }
  # WHEA (аппаратные ошибки) — признак нестабильности
  $R.whea = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger' } -MaxEvents 20 -ErrorAction SilentlyContinue | Select-Object TimeCreated, Id, LevelDisplayName)
  $R.cpusets_idle = @([CpuLab.Topology]::CpuSets() | ForEach-Object { [ordered]@{ lp = $_.Lp; core = $_.Core; numa = $_.Numa; llc = $_.Llc; parked = $_.Parked } })
  $sec = if ($Quick) { 10 } else { 30 }
  Say ("  Простой {0} с (не трогайте компьютер)..." -f $sec)
  Start-Sleep -Seconds $sec
  End-Overhead $o 0 $true
}

# ================================================================== SINGLE
$Probe = [ordered]@{}
Run-Stage 'single' {
  Head 'Этап 2: однопоточная нагрузка (каждое физическое ядро по очереди)'
  $o = Begin-Overhead 'single'
  $ms = if ($Quick) { 800 } else { 2000 }
  $rows = @()
  foreach ($c in $Cores) {
    Set-Stage ("single-core" + $c.Index)
    $f = [CpuLab.Probe]::Turbo(@($c.Lps[0]), $ms)[0]
    $rows += [ordered]@{ core = $c.Index; lp = $c.Lps[0]; mhz = [math]::Round($f) }
    Say ("  ядро {0,2} (LP {1,2}): {2,5:N0} МГц" -f $c.Index, $c.Lps[0], $f)
  }
  Set-Stage 'single-idle'; Start-Sleep -Milliseconds 500
  $Probe.single = $rows
  End-Overhead $o 0 $false
  $R.probe = $Probe
}

# ================================================================== MULTI
Run-Stage 'multi' {
  Head 'Этап 3: многопоточная нагрузка'
  $o = Begin-Overhead 'multi'
  $ms = if ($Quick) { 800 } else { 2000 }
  $rows = @()
  for ($k = 1; $k -le $FirstLp.Count; $k++) {
    Set-Stage ("multi-" + $k)
    $f = [CpuLab.Probe]::Turbo(@($FirstLp[0..($k - 1)]), $ms)
    $avg = ($f | Measure-Object -Average).Average; $min = ($f | Measure-Object -Minimum).Minimum
    $rows += [ordered]@{ active_cores = $k; avg_mhz = [math]::Round($avg); min_mhz = [math]::Round($min) }
    Say ("  {0,2} ядер: сред {1,5:N0}  мин {2,5:N0} МГц" -f $k, $avg, $min)
    Start-Sleep -Milliseconds 300
  }
  $Probe.multi = $rows
  if ($Cores[0].Lps.Count -ge 2) {
    Set-Stage 'multi-smt-pair'
    $f = [CpuLab.Probe]::Turbo(@($Cores[0].Lps[0], $Cores[0].Lps[1]), $ms)
    $Probe.smt_pair = [ordered]@{ lps = @($Cores[0].Lps[0], $Cores[0].Lps[1]); mhz_equiv = @($f | ForEach-Object { [math]::Round($_) })
      note = 'Два потока на одном ядре: «эквивалентная частота» каждого = доля ресурсов ядра, доставшаяся потоку.' }
    Say ("  SMT-пара ядра 0: {0:N0} + {1:N0} «экв. МГц»" -f $f[0], $f[1])
  }
  $susMs = if ($Quick) { 10000 } else { 60000 }
  Set-Stage 'multi-sustained'
  # Один LP (где работает сборщик) оставляем свободным и не поднимаем приоритет — иначе HWiNFO и сборщик
  # вытесняются и показания «замерзают» (обнаружено на первом прогоне).
  $susLps = @($AllLp | Where-Object { $_ -ne [CpuLab.Sampler]::PinLp })
  Say ("  Длительная нагрузка на {0} из {1} логических процессоров, {2} с (мощность, температура, лимиты)..." -f $susLps.Count, $LpCount, ($susMs / 1000))
  [CpuLab.Probe]::Priority = 0
  $f = [CpuLab.Probe]::Turbo($susLps, $susMs)
  [CpuLab.Probe]::Priority = 2
  $Probe.sustained = [ordered]@{ seconds = $susMs / 1000; lps = $susLps.Count; avg_mhz_equiv = [math]::Round(($f | Measure-Object -Average).Average); min_mhz_equiv = [math]::Round(($f | Measure-Object -Minimum).Minimum)
    note = 'При включённом SMT на ядро приходится 2 потока, поэтому «экв. МГц» на поток ниже реальной частоты ядра; реальная частота — из счётчиков Windows/HWiNFO за этот этап.' }
  Set-Stage 'multi-cooldown'; Say '  Остывание 10 с...'; Start-Sleep -Seconds 10
  End-Overhead $o 0 $false
  $R.probe = $Probe
}

# ================================================================== MEMORY
Run-Stage 'memory' {
  Head 'Этап 4: кеш и память'
  $o = Begin-Overhead 'memory'
  Set-Stage 'memory-latency'
  $sizes = @(16KB, 32KB, 64KB, 128KB, 256KB, 512KB, 1MB, 2MB, 4MB, 8MB, 12MB, 16MB, 24MB, 32MB, 64MB, 128MB, 256MB, 512MB)
  if ($Quick) { $sizes = @(16KB, 128KB, 1MB, 8MB, 24MB, 128MB, 512MB) }
  $lat = foreach ($s in $sizes) {
    $hops = if ($s -le 2MB) { 20000000 } elseif ($s -le 32MB) { 10000000 } else { 5000000 }
    if ($Quick) { $hops = [long]($hops / 4) }
    $ns = [CpuLab.Probe]::Latency($s, $FirstLp[0], $hops)
    Say ("  {0,8} КБ: {1,6:N1} нс" -f ($s / 1KB), $ns)
    [ordered]@{ size_kb = [int]($s / 1KB); ns = [math]::Round($ns, 2) }
  }
  $Probe.latency = @($lat)

  Set-Stage 'memory-bandwidth'
  $bw = @()
  $half = [math]::Max(1, [int]($FirstLp.Count / 2))
  $sets = [ordered]@{ '1 поток' = @($FirstLp[0]); ("{0} ядер" -f $half) = @($FirstLp[0..($half - 1)]); ("{0} ядер" -f $FirstLp.Count) = $FirstLp; ("{0} LP" -f $LpCount) = $AllLp }
  foreach ($k in $sets.Keys) {
    $g = [CpuLab.Probe]::Bandwidth([int[]]$sets[$k], 1GB, $(if ($Quick) { 2 } else { 4 }))
    $bw += [ordered]@{ threads = $k; gb_s = [math]::Round($g, 1) }
    Say ("  чтение, {0}: {1:N1} ГБ/с" -f $k, $g)
    [GC]::Collect()
  }
  $Probe.bandwidth = $bw

  Set-Stage 'memory-c2c'
  Say ("  Межъядерные задержки ({0} x {0})..." -f $LpCount)
  $rounds = if ($Quick) { 5000 } else { 20000 }
  $m = @()
  foreach ($a in $AllLp) {
    $row = @(); foreach ($b in $AllLp) { if ($a -eq $b) { $row += $null } else { $row += [math]::Round([CpuLab.Probe]::CoreToCore($a, $b, $rounds), 1) } }
    $m += , $row
  }
  $Probe.c2c = [ordered]@{ lps = $AllLp; one_way_ns = $m }
  End-Overhead $o 0 $false
  $R.probe = $Probe
}

# ================================================================== ARK
$Ark = [ordered]@{ runs = @() }
function Snap-Threads([int]$gpid) {
  $h = @{}; try { foreach ($t in (Get-Process -Id $gpid -ErrorAction Stop).Threads) { try { $h[$t.Id] = $t.TotalProcessorTime.TotalMilliseconds } catch {} } } catch {}
  $h
}
Run-Stage 'ark' {
  Head 'Этап 5: мониторинг ARK (без синтетической нагрузки)'
  Set-Stage 'ark-wait'
  $g = Get-Process -Name $GameProcess -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $g) {
    Say ("  Запустите ARK: Survival Ascended и зайдите в игровую сцену. Ожидание до {0} мин. S — пропустить этап." -f $ArkWaitMinutes) 'White'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not $g -and $sw.Elapsed.TotalMinutes -lt $ArkWaitMinutes) {
      if ([Console]::KeyAvailable -and [Console]::ReadKey($true).Key -eq 'S') { break }
      Start-Sleep -Seconds 2
      $g = Get-Process -Name $GameProcess -ErrorAction SilentlyContinue | Select-Object -First 1
    }
  }
  if (-not $g) { Warn 'ARK не обнаружен — этап пропущен'; $Ark.skipped = $true; $R.ark = $Ark; return }
  Ok ("ARK обнаружен, PID {0}" -f $g.Id)
  $Ark.pid = $g.Id

  Say ("  Прогрев {0} с: встаньте в выбранной сцене (одна и та же точка/маршрут для всех замеров)." -f $ArkWarmupSeconds) 'White'
  Say '  Можно переключиться в игру — замеры начнутся сами; сигнал прозвучит в начале и конце каждого замера. Enter — начать сразу.'
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt $ArkWarmupSeconds) {
    if ([Console]::KeyAvailable -and [Console]::ReadKey($true).Key -eq 'Enter') { break }
    Start-Sleep -Milliseconds 200
  }
  $ol = Get-Command ollama -ErrorAction SilentlyContinue
  if ($ol) { $Ark.ollama_ps = (& $ol.Source ps 2>&1 | Out-String).Trim() }

  $runs = if ($Quick) { 1 } else { $ArkRuns }
  $sec = if ($Quick) { 40 } else { $ArkSeconds }
  for ($i = 1; $i -le $runs; $i++) {
    if (-not (Get-Process -Id $g.Id -ErrorAction SilentlyContinue)) { Warn 'игра закрыта — замеры прекращены'; break }
    $o = Begin-Overhead ("ark-" + $i)
    Set-Stage ("ark-" + $i)
    [Console]::Beep(880, 200)
    Say ("  Замер {0}/{1}: {2} с..." -f $i, $runs, $sec)
    $run = [ordered]@{ index = $i; seconds = $sec }
    $helperMs = 0.0
    # nvidia-smi: один долгоживущий процесс с опросом раз в секунду
    $smiProc = $null
    if ($Tools.nvidia_smi) {
      $smiCsv = Join-Path $Raw ("ark_{0}_gpu.csv" -f $i)
      $q = 'timestamp,utilization.gpu,memory.used,memory.total,clocks.gr,clocks.mem,power.draw,temperature.gpu,pstate,pcie.link.gen.current,pcie.link.width.current,clocks_throttle_reasons.active,power.limit,enforced.power.limit'
      $smiProc = Start-Process -FilePath $Tools.nvidia_smi -ArgumentList @("--query-gpu=$q", '--format=csv,nounits', '-l', '1', '-f', "`"$smiCsv`"") -WindowStyle Hidden -PassThru
    }
    $t0 = Snap-Threads $g.Id
    $tStart = [Diagnostics.Stopwatch]::StartNew()
    if ($Tools.presentmon) {
      $pmCsv = Join-Path $Raw ("ark_{0}.csv" -f $i)
      $pmArgs = @('--process_name', "$GameProcess.exe", '--output_file', "`"$pmCsv`"", '--timed', "$sec", '--terminate_after_timed')
      if ($Tools.presentmon_flags.no_console_stats) { $pmArgs += '--no_console_stats' }
      if ($Tools.presentmon_flags.stop_existing) { $pmArgs += '--stop_existing_session' }
      $pmProc = Start-Process -FilePath $Tools.presentmon -ArgumentList $pmArgs -NoNewWindow -PassThru `
        -RedirectStandardOutput (Join-Path $Raw ("ark_{0}_presentmon.out.txt" -f $i)) -RedirectStandardError (Join-Path $Raw ("ark_{0}_presentmon.err.txt" -f $i))
      if (-not $pmProc.WaitForExit(($sec + 60) * 1000)) { Warn 'PresentMon не завершился вовремя — остановлен'; try { $pmProc.Kill() } catch {} }
      try { $helperMs += $pmProc.TotalProcessorTime.TotalMilliseconds } catch {}
      $run.presentmon_csv = Split-Path $pmCsv -Leaf
    } else { Start-Sleep -Seconds $sec }
    $elapsed = $tStart.Elapsed.TotalSeconds
    $t1 = Snap-Threads $g.Id
    if ($smiProc) { try { $helperMs += $smiProc.TotalProcessorTime.TotalMilliseconds; $smiProc.Kill() } catch {}; $run.gpu_csv = Split-Path $smiCsv -Leaf }
    [Console]::Beep(660, 300)
    $thr = foreach ($k in $t1.Keys) { if ($t0.ContainsKey($k)) { [pscustomobject]@{ tid = $k; core_pct = [math]::Round(($t1[$k] - $t0[$k]) / ($elapsed * 10), 1) } } }
    $run.threads_total = $t1.Count
    $run.top_threads = @($thr | Sort-Object core_pct -Descending | Select-Object -First 12)
    $run.game_cpu_pct_of_system = [math]::Round((($thr | Measure-Object core_pct -Sum).Sum) / $LpCount, 1)
    End-Overhead $o $helperMs $true
    $Ark.runs += $run
    Save-State
    if ($i -lt $runs) { Set-Stage 'ark-pause'; Start-Sleep -Seconds 10 }
  }
  $R.ark = $Ark
}

# ------------------------------------------------------------------ остановка сбора
Set-Stage 'end'
Start-Sleep -Milliseconds 1200
$Sampler.Stop()
if ($Sampler.Status) { Warn $Sampler.Status }
$R.overhead = @($Overhead)
$R.sampler = [ordered]@{ samples = $Sampler.Samples; interval_ms = $Sampler.IntervalMs; pinned_lp = [CpuLab.Sampler]::PinLp; cpu_ms = [math]::Round([CpuLab.Sampler]::ThreadCpuMs) }
$R.finished = (Get-Date).ToString('o')
$R.warnings = @($Warnings)
Save-State

# ================================================================== АНАЛИЗ
Head 'Формирование отчёта'
. (Join-Path $Root 'lib\Report.ps1')
$html = Join-Path $Out 'CPULab-отчёт.html'
try {
  Build-Report -R $R -Raw $Raw -HtmlPath $html
  Ok ("отчёт: " + $html)
} catch { Warn ("ошибка формирования отчёта: " + $_.Exception.Message + " @ " + $_.InvocationInfo.ScriptLineNumber) }
Save-State

try { Stop-Transcript | Out-Null } catch {}
$zip = Join-Path $OutRoot ("CPULab-результаты-" + $(if ($safeLabel) { $safeLabel + '-' } else { '' }) + $ts + ".zip")
try { Compress-Archive -Path (Join-Path $Out '*') -DestinationPath $zip -Force; Ok ("архив: " + $zip) } catch { Warn ("архив не создан: " + $_.Exception.Message) }
Say ''
Say 'Готово. Пришлите ZIP-архив с Рабочего стола. Перед отправкой можно просмотреть: в нём нет паролей, есть имена процессов и модели оборудования.' 'White'
if (Test-Path $html) { try { Invoke-Item $html } catch {} }
