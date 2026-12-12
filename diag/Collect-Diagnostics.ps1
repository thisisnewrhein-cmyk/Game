<#
.SYNOPSIS
  CPU Optimization Lab — первичная диагностика (ТОЛЬКО ЧТЕНИЕ).

.DESCRIPTION
  Собирает фактические данные о процессоре, памяти, электропитании, GPU и фоне.
  Ничего не меняет в системе: не пишет в реестр, не меняет план питания,
  не трогает affinity/приоритеты, не устанавливает драйверы, не открывает
  процесс игры на запись и не читает его память.
  Пишет только в папку отчёта (по умолчанию Документы\CPULab\diag-<время>).

  Что НЕ собирается (нужен драйвер режима ядра; используйте HWiNFO64 в режиме
  «Sensors-only» и его CSV-журнал): температуры ядер, мощность пакета, PL1/PL2,
  флаги Thermal/Power-limit throttling, резидентность C-состояний, частота Uncore,
  тайминги памяти.

.PARAMETER GameProcess
  Имя процесса игры без .exe. Для ARK: Survival Ascended — ArkAscended.

.PARAMETER LoadSeconds
  Если игра запущена — сколько секунд наблюдать её потоки и частоты (0 = пропустить).
  Запускайте, стоя в игре в типичной сцене (не в меню).

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\Collect-Diagnostics.ps1
  powershell -ExecutionPolicy Bypass -File .\Collect-Diagnostics.ps1 -LoadSeconds 30
#>
[CmdletBinding()]
param(
  [string]$GameProcess = 'ArkAscended',
  [int]$LoadSeconds = 0,
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Continue'
if (-not $OutDir) {
  $OutDir = Join-Path ([Environment]::GetFolderPath('MyDocuments')) ("CPULab\diag-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$R = [ordered]@{ schema = 'cpulab-diag/1'; collected_at = (Get-Date).ToString('o') }
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$R.is_admin = $isAdmin

function Try-Get([string]$name, [scriptblock]$sb) {
  Write-Host ("  - " + $name)
  try { & $sb } catch { [ordered]@{ error = $_.Exception.Message } }
}

Write-Host "CPU Optimization Lab: диагностика (только чтение) -> $OutDir"

# ---------- Топология через штатные API Windows (без драйвера) ----------
$cs = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class CpuLabTopo {
  [DllImport("kernel32.dll", SetLastError=true)]
  static extern bool GetLogicalProcessorInformationEx(int rel, IntPtr buf, ref uint len);
  [DllImport("kernel32.dll", SetLastError=true)]
  static extern bool GetSystemCpuSetInformation(IntPtr info, uint len, out uint ret, IntPtr proc, uint flags);

  static List<int> Bits(ulong mask, int group) {
    var l = new List<int>();
    for (int i = 0; i < 64; i++) if (((mask >> i) & 1UL) != 0) l.Add(group * 64 + i);
    return l;
  }
  // Возвращает строки "kind|a|b|c|lps" — разбор в PowerShell.
  public static string[] Topology() {
    uint len = 0;
    GetLogicalProcessorInformationEx(0xFFFF, IntPtr.Zero, ref len);
    IntPtr buf = Marshal.AllocHGlobal((int)len);
    var res = new List<string>();
    try {
      if (!GetLogicalProcessorInformationEx(0xFFFF, buf, ref len)) throw new System.ComponentModel.Win32Exception();
      int off = 0;
      while (off < len) {
        IntPtr p = IntPtr.Add(buf, off);
        int rel = Marshal.ReadInt32(p, 0);
        int size = Marshal.ReadInt32(p, 4);
        if (rel == 0 || rel == 3) { // ProcessorCore / ProcessorPackage
          byte flags = Marshal.ReadByte(p, 8);
          byte eff = Marshal.ReadByte(p, 9);
          int gc = Marshal.ReadInt16(p, 30);
          var lps = new List<int>();
          for (int g = 0; g < gc; g++) {
            ulong m = (ulong)Marshal.ReadInt64(p, 32 + g * 16);
            int grp = Marshal.ReadInt16(p, 40 + g * 16);
            lps.AddRange(Bits(m, grp));
          }
          res.Add((rel == 0 ? "core" : "package") + "|" + flags + "|" + eff + "|0|" + string.Join(",", lps));
        } else if (rel == 1) { // NumaNode
          int node = Marshal.ReadInt32(p, 8);
          ulong m = (ulong)Marshal.ReadInt64(p, 32);
          int grp = Marshal.ReadInt16(p, 40);
          res.Add("numa|" + node + "|0|0|" + string.Join(",", Bits(m, grp)));
        } else if (rel == 2) { // Cache
          byte level = Marshal.ReadByte(p, 8);
          int sizeB = Marshal.ReadInt32(p, 12);
          int type = Marshal.ReadInt32(p, 16);
          ulong m = (ulong)Marshal.ReadInt64(p, 40);
          int grp = Marshal.ReadInt16(p, 48);
          res.Add("cache|" + level + "|" + sizeB + "|" + type + "|" + string.Join(",", Bits(m, grp)));
        }
        off += size;
      }
    } finally { Marshal.FreeHGlobal(buf); }
    return res.ToArray();
  }
  // CPU Sets: "id|group|lp|core|llc|numa|eff|flags|schedclass"
  public static string[] CpuSets() {
    uint ret;
    GetSystemCpuSetInformation(IntPtr.Zero, 0, out ret, IntPtr.Zero, 0);
    IntPtr buf = Marshal.AllocHGlobal((int)ret);
    var res = new List<string>();
    try {
      if (!GetSystemCpuSetInformation(buf, ret, out ret, IntPtr.Zero, 0)) throw new System.ComponentModel.Win32Exception();
      int off = 0;
      while (off < ret) {
        IntPtr p = IntPtr.Add(buf, off);
        int size = Marshal.ReadInt32(p, 0);
        res.Add(Marshal.ReadInt32(p, 8) + "|" + Marshal.ReadInt16(p, 12) + "|" + Marshal.ReadByte(p, 14) + "|" +
                Marshal.ReadByte(p, 15) + "|" + Marshal.ReadByte(p, 16) + "|" + Marshal.ReadByte(p, 17) + "|" +
                Marshal.ReadByte(p, 18) + "|" + Marshal.ReadByte(p, 19) + "|" + Marshal.ReadByte(p, 20));
        off += size;
      }
    } finally { Marshal.FreeHGlobal(buf); }
    return res.ToArray();
  }
}
'@
try { Add-Type -TypeDefinition $cs -Language CSharp -ErrorAction Stop } catch { Write-Warning "Add-Type: $($_.Exception.Message)" }

function Parse-List($s) { if ($s) { @($s.Split(',') | ForEach-Object { [int]$_ }) } else { @() } }

Write-Host "Процессор и топология"
$R.cpu = Try-Get 'Win32_Processor' {
  Get-CimInstance Win32_Processor | Select-Object Name, Manufacturer, Description, NumberOfCores, NumberOfLogicalProcessors,
    MaxClockSpeed, CurrentClockSpeed, L2CacheSize, L3CacheSize, SocketDesignation, Stepping, Revision, ProcessorId,
    VirtualizationFirmwareEnabled
}
$R.microcode = Try-Get 'микрокод (реестр)' {
  $k = Get-ItemProperty 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0'
  function Rev($b) { if ($b -and $b.Length -ge 8) { '0x{0:X}' -f [BitConverter]::ToUInt32($b, 4) } else { $null } }
  [ordered]@{
    identifier = $k.Identifier; processor_name = $k.ProcessorNameString; vendor = $k.VendorIdentifier
    nominal_mhz = $k.'~MHz'
    update_revision_running = Rev $k.'Update Revision'        # загруженный сейчас (BIOS или Windows)
    previous_update_revision = Rev $k.'Previous Update Revision' # что дал BIOS до обновления ОС
    windows_mcupdate_dll_present = Test-Path "$env:SystemRoot\System32\mcupdate_GenuineIntel.dll"
  }
}
$R.topology = Try-Get 'топология (GetLogicalProcessorInformationEx)' {
  $cores = @(); $pk = @(); $numa = @(); $caches = @()
  foreach ($line in [CpuLabTopo]::Topology()) {
    $f = $line.Split('|')
    switch ($f[0]) {
      'core'    { $cores += [ordered]@{ index = $cores.Count; smt = ([int]$f[1] -band 1) -eq 1; efficiency_class = [int]$f[2]; logical = Parse-List $f[4] } }
      'package' { $pk += [ordered]@{ logical = Parse-List $f[4] } }
      'numa'    { $numa += [ordered]@{ node = [int]$f[1]; logical = Parse-List $f[4] } }
      'cache'   { $caches += [ordered]@{ level = [int]$f[1]; size_kb = [int]$f[2] / 1024; type = @('unified','instruction','data','trace')[[int]$f[3]]; logical = Parse-List $f[4] } }
    }
  }
  [ordered]@{
    physical_cores = $cores.Count; packages = $pk.Count; numa_nodes = $numa.Count
    logical_processors = ($cores | ForEach-Object { $_.logical.Count } | Measure-Object -Sum).Sum
    smt_enabled = [bool]($cores | Where-Object { $_.logical.Count -gt 1 })
    cores = $cores; numa = $numa
    l3 = @($caches | Where-Object { $_.level -eq 3 })
    l2_per_core_kb = ($caches | Where-Object { $_.level -eq 2 } | Select-Object -First 1).size_kb
    note = 'logical = номера логических процессоров. Пары SMT берутся отсюда, а не из предположения о чётности.'
  }
}
$R.cpu_sets = Try-Get 'CPU Sets (GetSystemCpuSetInformation)' {
  foreach ($line in [CpuLabTopo]::CpuSets()) {
    $f = $line.Split('|'); $fl = [int]$f[7]
    [ordered]@{ id = [int]$f[0]; group = [int]$f[1]; lp = [int]$f[2]; core = [int]$f[3]; llc = [int]$f[4]; numa = [int]$f[5]
                efficiency_class = [int]$f[6]; parked = ($fl -band 1) -ne 0; allocated = ($fl -band 2) -ne 0; realtime = ($fl -band 8) -ne 0 }
  }
}

Write-Host "BIOS, плата, память"
$R.bios = Try-Get 'Win32_BIOS' { Get-CimInstance Win32_BIOS | Select-Object Manufacturer, SMBIOSBIOSVersion, BIOSVersion, ReleaseDate, Version }
$R.board = Try-Get 'Win32_BaseBoard' { Get-CimInstance Win32_BaseBoard | Select-Object Manufacturer, Product, Version }
$R.memory = Try-Get 'Win32_PhysicalMemory' {
  $m = @(Get-CimInstance Win32_PhysicalMemory | Select-Object DeviceLocator, BankLabel, Capacity, Speed, ConfiguredClockSpeed, ConfiguredVoltage, Manufacturer, PartNumber, FormFactor)
  [ordered]@{ modules = $m; total_gb = [math]::Round((($m | Measure-Object Capacity -Sum).Sum) / 1GB, 1)
    note = 'Число каналов определяется по DeviceLocator/BankLabel (проверьте вручную по руководству платы); тайминги — через HWiNFO/CPU-Z.' }
}

Write-Host "Электропитание"
$R.power = Try-Get 'powercfg (чтение)' {
  [ordered]@{
    active_scheme = (powercfg /getactivescheme) -join "`n"
    processor_settings = (powercfg /qh scheme_current sub_processor) -join "`n"   # /qh показывает и скрытые параметры (парковка и т.п.)
  }
}
$R.power_events = Try-Get 'Kernel-Processor-Power (события 55 и 37)' {
  [ordered]@{
    # 55: возможности управления питанием CPU при загрузке (номинал, макс. % производительности, C-/P-состояния)
    capabilities = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Processor-Power'; Id = 55 } -MaxEvents 2 -ErrorAction SilentlyContinue |
      Select-Object TimeCreated, Message)
    # 37: «скорость процессора ограничена микропрограммой системы» — признак ограничения со стороны BIOS/термо
    firmware_limited = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Processor-Power'; Id = 37 } -MaxEvents 20 -ErrorAction SilentlyContinue |
      Select-Object TimeCreated, Message)
  }
}

Write-Host "GPU"
$R.gpu = Try-Get 'nvidia-smi / драйвер' {
  $smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
  $q = 'name,driver_version,pstate,temperature.gpu,utilization.gpu,memory.used,memory.total,clocks.gr,clocks.mem,power.draw,pcie.link.gen.current,pcie.link.gen.max,pcie.link.width.current,pcie.link.width.max'
  [ordered]@{
    video_controllers = @(Get-CimInstance Win32_VideoController | Select-Object Name, DriverVersion, DriverDate, CurrentHorizontalResolution, CurrentVerticalResolution, CurrentRefreshRate)
    nvidia_smi = if ($smi) { (& $smi.Source --query-gpu=$q --format=csv) -join "`n" } else { 'nvidia-smi не найден' }
    nvidia_smi_apps = if ($smi) { (& $smi.Source --query-compute-apps=pid,process_name,used_memory --format=csv) -join "`n" } else { $null }
    hags_HwSchMode = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' -ErrorAction SilentlyContinue).HwSchMode
    # Классы WMI с английскими именами работают на любой локализации Windows (в отличие от Get-Counter).
    gpu_adapter_memory = @(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUAdapterMemory -ErrorAction SilentlyContinue |
      Select-Object Name, @{ n = 'dedicated_mb'; e = { [math]::Round($_.DedicatedUsage / 1MB) } }, @{ n = 'shared_mb'; e = { [math]::Round($_.SharedUsage / 1MB) } })
    note = 'shared_mb заметно > 0 во время игры = VRAM переполнена, данные ходят по PCIe (у 4060 Ti всего x8; на X99 это PCIe 3.0).'
  }
}

Write-Host "Ollama / Hermes / фон"
$R.ollama = Try-Get 'ollama ps' {
  $o = Get-Command ollama -ErrorAction SilentlyContinue
  [ordered]@{
    ps = if ($o) { (& $o.Source ps) -join "`n" } else { 'ollama не найден в PATH' }   # колонка PROCESSOR: доля модели на GPU/CPU
    env = @(Get-ChildItem Env: | Where-Object Name -like 'OLLAMA_*' | Select-Object Name, Value)
  }
}
$R.system_counters = Try-Get 'счётчики системы (5 с)' {
  $acc = @{}
  for ($i = 0; $i -lt 6; $i++) {
    $p = Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'"
    $y = Get-CimInstance Win32_PerfFormattedData_PerfOS_System
    $m = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory
    if ($i -gt 0) {  # первый опрос «прогревает» форматированные счётчики
      foreach ($kv in @{ cpu_pct = $p.PercentProcessorTime; dpc_pct = $p.PercentDPCTime; interrupt_pct = $p.PercentInterruptTime
                         context_switches_per_s = $y.ContextSwitchesPersec; processor_queue = $y.ProcessorQueueLength
                         available_mb = $m.AvailableMBytes; pages_per_s = $m.PagesPersec }.GetEnumerator()) {
        $acc[$kv.Key] += [double]$kv.Value }
    }
    Start-Sleep -Seconds 1
  }
  $o = [ordered]@{}; foreach ($k in ($acc.Keys | Sort-Object)) { $o[$k] = [math]::Round($acc[$k] / 5, 2) }; $o
}
$R.top_processes = Try-Get 'процессы (CPU за 5 с, память)' {
  $a = @{}; Get-Process | ForEach-Object { try { $a[$_.Id] = $_.TotalProcessorTime.TotalMilliseconds } catch {} }
  Start-Sleep -Seconds 5
  $n = [Environment]::ProcessorCount
  Get-Process | ForEach-Object {
    $t = $null; try { $t = $_.TotalProcessorTime.TotalMilliseconds } catch {}
    [pscustomobject]@{ name = $_.ProcessName; pid = $_.Id
      cpu_pct_of_system = if ($t -ne $null -and $a.ContainsKey($_.Id)) { [math]::Round(($t - $a[$_.Id]) / (5000 * $n) * 100, 2) } else { $null }
      ws_mb = [math]::Round($_.WorkingSet64 / 1MB); threads = $_.Threads.Count }
  } | Sort-Object cpu_pct_of_system -Descending | Select-Object -First 30
}
$R.os = Try-Get 'ОС' {
  $os = Get-CimInstance Win32_OperatingSystem
  $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
  [ordered]@{ caption = $os.Caption; version = $os.Version; display_version = $cv.DisplayVersion; ubr = $cv.UBR; last_boot = $os.LastBootUpTime
    game_mode_AutoGameModeEnabled = (Get-ItemProperty 'HKCU:\Software\Microsoft\GameBar' -ErrorAction SilentlyContinue).AutoGameModeEnabled
    vbs_running = (Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction SilentlyContinue).VirtualizationBasedSecurityStatus }
}

# ---------- Эффективные частоты ----------
function Sample-Freq([int]$sec) {
  $nom = (Get-CimInstance Win32_Processor | Select-Object -First 1).MaxClockSpeed
  $cls = 'Win32_PerfFormattedData_Counters_ProcessorInformation'
  $acc = @{}
  for ($i = 0; $i -le $sec; $i++) {
    $rows = Get-CimInstance $cls -ErrorAction Stop | Where-Object { $_.Name -notmatch '_Total' }
    if ($i -gt 0) {
      foreach ($r in $rows) {
        if (-not $acc[$r.Name]) { $acc[$r.Name] = @{ perf = 0.0; busy = 0.0; n = 0 } }
        $acc[$r.Name].perf += [double]$r.PercentProcessorPerformance
        $acc[$r.Name].busy += [double]$r.PercentProcessorTime
        $acc[$r.Name].n++
      }
    }
    Start-Sleep -Seconds 1
  }
  $per = foreach ($k in $acc.Keys) { $a = $acc[$k]
    [ordered]@{ lp = $k; eff_mhz = [math]::Round($nom * $a.perf / $a.n / 100); busy_pct = [math]::Round($a.busy / $a.n, 1) } }
  [ordered]@{ nominal_mhz = $nom
    method = 'Effective MHz = номинал x PercentProcessorPerformance (аналог APERF/MPERF, без драйвера). lp = «группа,номер».'
    per_lp = @($per | Sort-Object { [int](($_.lp -split ',')[-1]) }) }
}
Write-Host "Частоты в простое (5 с)"
$R.freq_idle = Try-Get 'частоты' { Sample-Freq 5 }

# ---------- Наблюдение за игрой (без доступа к её памяти) ----------
$gp = Get-Process -Name $GameProcess -ErrorAction SilentlyContinue | Select-Object -First 1
if ($gp -and $LoadSeconds -gt 0) {
  Write-Host "Игра найдена (PID $($gp.Id)). Наблюдение $LoadSeconds с — оставайтесь в игровой сцене."
  $R.game = Try-Get 'потоки игры' {
    # Process.Threads берётся из системного снимка (NtQuerySystemInformation): дескриптор игры на запись не нужен.
    $t0 = @{}; foreach ($t in (Get-Process -Id $gp.Id).Threads) { try { $t0[$t.Id] = $t.TotalProcessorTime.TotalMilliseconds } catch {} }
    $freq = Sample-Freq $LoadSeconds
    $p1 = Get-Process -Id $gp.Id
    $thr = foreach ($t in $p1.Threads) {
      try { if ($t0.ContainsKey($t.Id)) { [pscustomobject]@{ tid = $t.Id; core_pct = [math]::Round(($t.TotalProcessorTime.TotalMilliseconds - $t0[$t.Id]) / ($LoadSeconds * 10), 1); prio = $t.CurrentPriority; state = "$($t.ThreadState)" } } } catch {}
    }
    $top = @($thr | Sort-Object core_pct -Descending | Select-Object -First 16)
    $aff = $null; try { $aff = '0x{0:X}' -f [int64]$p1.ProcessorAffinity } catch { $aff = 'нет доступа (ожидаемо при античите)' }
    [ordered]@{ pid = $gp.Id; threads_total = $p1.Threads.Count; affinity = $aff
      top_threads = $top
      sum_core_pct = [math]::Round(($thr | Measure-Object core_pct -Sum).Sum, 1)
      interpretation = 'core_pct = % одного логического процессора. Поток ~90–100% — кандидат на Game/Render Thread; это признак CPU-ограничения этого потока (подтверждается PresentMon: GPUBusy << FrameTime).'
      freq_under_load = $freq }
  }
} elseif ($LoadSeconds -gt 0) { $R.game = "Процесс $GameProcess не найден — наблюдение пропущено." }

# ---------- Сохранение ----------
$json = Join-Path $OutDir 'diagnostics.json'
$R | ConvertTo-Json -Depth 8 | Out-File -Encoding utf8 $json
Write-Host ""
Write-Host "Готово: $json"
Write-Host "Пришлите этот файл (в нём нет паролей; есть имена процессов и модель оборудования — просмотрите перед отправкой)."
