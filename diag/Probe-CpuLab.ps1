<#
.SYNOPSIS
  CPU Optimization Lab — измерительные пробы процессора (ничего в системе не меняет).

.DESCRIPTION
  Без драйверов и без доступа к другим процессам. Нагружает ТОЛЬКО собственные потоки
  и привязывает к ядрам ТОЛЬКО их (SetThreadAffinityMask для своих потоков).

  1. turbo  — реальная частота по числу активных физических ядер (1..N).
              Метод: цепочка зависимых умножений IMUL r64 (задержка 3 такта на Haswell),
              частота = 3 * число умножений / время. Не зависит от счётчиков Windows.
              Отвечает на вопросы: работает ли Turbo Unlock (3,5 ГГц на всех ядрах)
              и даёт ли процессор 3,5 ГГц хотя бы на 1–2 ядрах (C-состояния).
  2. latency — задержка доступа к памяти по размеру блока (L1/L2/L3/ОЗУ), случайный обход цепочки.
  3. c2c    — задержка передачи кеш-строки между логическими процессорами (пинг-понг).
              Показывает реальные пары SMT, топологию кольцевой шины, эффект Cluster-on-Die.

  Перед запуском закройте игру, Ollama-генерацию и тяжёлые программы. Время работы ~1–3 мин.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\Probe-CpuLab.ps1
  powershell -ExecutionPolicy Bypass -File .\Probe-CpuLab.ps1 -Tests turbo
#>
[CmdletBinding()]
param(
  [string[]]$Tests = @('turbo', 'latency', 'c2c'),
  [int]$TurboMs = 1500,
  [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'
$onWindows = [Environment]::OSVersion.Platform -eq 'Win32NT'
if (-not $OutDir) {
  $base = [Environment]::GetFolderPath('MyDocuments'); if (-not $base) { $base = $PWD.Path }
  $OutDir = Join-Path $base ("CPULab\probe-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

# C# 5 (совместимо с Windows PowerShell 5.1)
$cs = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

public static class CpuLabProbe {
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentThread();
  [DllImport("kernel32.dll")] static extern UIntPtr SetThreadAffinityMask(IntPtr h, UIntPtr mask);
  [DllImport("kernel32.dll")] static extern bool SetThreadPriority(IntPtr h, int prio);
  public static bool Pin = true;

  static void PinTo(int lp) {
    if (!Pin || lp < 0) return;
    Thread.BeginThreadAffinity();
    SetThreadAffinityMask(GetCurrentThread(), new UIntPtr(1UL << lp));
    SetThreadPriority(GetCurrentThread(), 2); // THREAD_PRIORITY_HIGHEST — только для своего потока
  }

  public static long Mul = 3; // поле, чтобы JIT не свернул константы

  // Зависимая цепочка IMUL: 16 умножений за итерацию, каждое ждёт предыдущее (3 такта).
  static long ImulChain(long iters, long m, long x) {
    for (long i = 0; i < iters; i++) {
      x *= m; x *= m; x *= m; x *= m; x *= m; x *= m; x *= m; x *= m;
      x *= m; x *= m; x *= m; x *= m; x *= m; x *= m; x *= m; x *= m;
    }
    return x;
  }
  public static long Sink;

  // Частота (МГц) на каждом из lps одновременно. Все потоки стартуют вместе.
  public static double[] Turbo(int[] lps, int ms) {
    int n = lps.Length;
    var res = new double[n];
    var ready = new CountdownEvent(n);
    var go = new ManualResetEventSlim(false);
    var ths = new Thread[n];
    for (int k = 0; k < n; k++) {
      int idx = k;
      ths[k] = new Thread(() => {
        PinTo(lps[idx]);
        long m = Mul | 1;
        ImulChain(200000, m, 7); // прогрев и выход из простоя
        ready.Signal(); go.Wait();
        var sw = Stopwatch.StartNew();
        long iters = 0, chunk = 250000; long x = 7;
        while (sw.ElapsedMilliseconds < ms) { x = ImulChain(chunk, m, x); iters += chunk; }
        double sec = sw.Elapsed.TotalSeconds;
        Interlocked.Add(ref Sink, x);
        res[idx] = iters * 16.0 * 3.0 / sec / 1e6;
      });
      ths[k].Start();
    }
    ready.Wait(); go.Set();
    foreach (var t in ths) t.Join();
    return res;
  }

  // Средняя задержка (нс) случайного обхода цепочки в блоке sizeBytes, поток на lp.
  public static double Latency(long sizeBytes, int lp, long hops) {
    double result = 0;
    var th = new Thread(() => {
      PinTo(lp);
      int n = (int)(sizeBytes / 64); if (n < 2) n = 2;
      // один элемент на кеш-строку (stride 8 x long = 64 байта)
      var a = new long[(long)n * 8];
      var perm = new int[n];
      for (int i = 0; i < n; i++) perm[i] = i;
      var rnd = new Random(12345);
      for (int i = n - 1; i > 0; i--) { int j = rnd.Next(i); int t = perm[i]; perm[i] = perm[j]; perm[j] = t; } // Sattolo: один цикл
      for (int i = 0; i < n; i++) a[(long)perm[i] * 8] = (long)perm[(i + 1) % n] * 8;
      long p = 0;
      for (long i = 0; i < Math.Min(hops, (long)n * 2); i++) p = a[p]; // прогрев
      var sw = Stopwatch.StartNew();
      for (long i = 0; i < hops; i++) p = a[p];
      double ns = sw.Elapsed.TotalMilliseconds * 1e6 / hops;
      Interlocked.Add(ref Sink, p);
      result = ns;
    });
    th.Start(); th.Join();
    return result;
  }

  // Задержка в одну сторону (нс) передачи кеш-строки между lpA и lpB.
  public static double CoreToCore(int lpA, int lpB, int rounds) {
    var flag = new long[32]; // значение в отдельной строке
    const int I = 8;
    double result = 0;
    var ready = new CountdownEvent(2);
    var tb = new Thread(() => {
      PinTo(lpB); ready.Signal(); ready.Wait();
      for (long v = 1; v <= 2L * rounds; v += 2) {
        while (Volatile.Read(ref flag[I]) != v) { }
        Volatile.Write(ref flag[I], v + 1);
      }
    });
    var ta = new Thread(() => {
      PinTo(lpA); ready.Signal(); ready.Wait();
      // прогрев
      var sw = new Stopwatch();
      for (long v = 0; v < 2L * rounds; v += 2) {
        if (v == 2L * (rounds / 10)) sw.Start();
        Volatile.Write(ref flag[I], v + 1);
        while (Volatile.Read(ref flag[I]) != v + 2) { }
      }
      sw.Stop();
      int measured = rounds - rounds / 10;
      result = sw.Elapsed.TotalMilliseconds * 1e6 / measured / 2.0;
    });
    tb.Start(); ta.Start(); ta.Join(); tb.Join();
    return result;
  }
}
'@
Add-Type -TypeDefinition $cs -Language CSharp

# ---------- Топология: реальные пары SMT ----------
function Get-Cores {
  if (-not $onWindows) {
    # Linux — только для отладки скрипта
    $n = [Environment]::ProcessorCount
    return @(0..($n - 1) | ForEach-Object { , @($_) })
  }
  $topo = @'
using System; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class CpuLabCores {
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetLogicalProcessorInformationEx(int rel, IntPtr buf, ref uint len);
  public static string[] Get() {
    uint len = 0; GetLogicalProcessorInformationEx(0, IntPtr.Zero, ref len);
    IntPtr buf = Marshal.AllocHGlobal((int)len); var res = new List<string>();
    try {
      if (!GetLogicalProcessorInformationEx(0, buf, ref len)) throw new System.ComponentModel.Win32Exception();
      int off = 0;
      while (off < len) {
        IntPtr p = IntPtr.Add(buf, off); int size = Marshal.ReadInt32(p, 4);
        ulong m = (ulong)Marshal.ReadInt64(p, 32); int grp = Marshal.ReadInt16(p, 40); var l = new List<string>();
        for (int i = 0; i < 64; i++) if (((m >> i) & 1UL) != 0) l.Add((grp * 64 + i).ToString());
        res.Add(string.Join(",", l)); off += size;
      }
    } finally { Marshal.FreeHGlobal(buf); }
    return res.ToArray();
  }
}
'@
  if (-not ('CpuLabCores' -as [type])) { Add-Type -TypeDefinition $topo -Language CSharp }
  return @([CpuLabCores]::Get() | ForEach-Object { , @($_.Split(',') | ForEach-Object { [int]$_ }) })
}
if (-not $onWindows) { [CpuLabProbe]::Pin = $false; Write-Warning 'Не Windows: привязка отключена, результаты только для отладки.' }

$cores = Get-Cores
$R = [ordered]@{ schema = 'cpulab-probe/1'; collected_at = (Get-Date).ToString('o'); machine = $env:COMPUTERNAME
  cpu = if ($onWindows) { (Get-CimInstance Win32_Processor | Select-Object -First 1).Name } else { 'n/a' }
  physical_cores = $cores.Count; cores = $cores }
$firstLp = @($cores | ForEach-Object { $_[0] })
Write-Host ("Физических ядер: {0}; LP ядер: {1}" -f $cores.Count, (($cores | ForEach-Object { '[' + ($_ -join ',') + ']' }) -join ' '))

if ($Tests -contains 'turbo') {
  Write-Host "`n[turbo] частота по числу активных физических ядер (по одному потоку на ядро)"
  $rows = @()
  # 1 ядро — на каждом ядре по очереди (разброс между ядрами), затем 2..N
  foreach ($lp in $firstLp) {
    $f = [CpuLabProbe]::Turbo(@($lp), $TurboMs)
    $rows += [ordered]@{ active_cores = 1; lps = @($lp); mhz = @([math]::Round($f[0])) }
    Write-Host ("  1 ядро, LP {0,2}: {1,5:N0} МГц" -f $lp, $f[0])
  }
  for ($k = 2; $k -le $firstLp.Count; $k++) {
    $set = @($firstLp[0..($k - 1)])
    $f = [CpuLabProbe]::Turbo($set, $TurboMs)
    $min = ($f | Measure-Object -Minimum).Minimum; $avg = ($f | Measure-Object -Average).Average
    $rows += [ordered]@{ active_cores = $k; lps = $set; mhz = @($f | ForEach-Object { [math]::Round($_) }) }
    Write-Host ("  {0,2} ядер: мин {1,5:N0}  сред {2,5:N0} МГц" -f $k, $min, $avg)
  }
  # SMT: оба логических процессора одного ядра — сколько остаётся каждому потоку
  if ($cores[0].Count -ge 2) {
    $f = [CpuLabProbe]::Turbo(@($cores[0][0], $cores[0][1]), $TurboMs)
    Write-Host ("  SMT-пара ядра 0 (LP {0},{1}): {2:N0} и {3:N0} «эффективных МГц» на поток" -f $cores[0][0], $cores[0][1], $f[0], $f[1])
    $R.smt_pair_core0 = @($f | ForEach-Object { [math]::Round($_) })
  }
  $R.turbo = $rows
  $R.turbo_note = 'Частота = 3 такта x IMUL / время. 1–2 ядра ~3500 при штатной работе; все ядра ~3100 — штатно, ~3500 — Turbo Unlock активен. Если и 1 ядро ~3100 — турбо-ступени не работают (C-состояния/BIOS).'
}

if ($Tests -contains 'latency') {
  Write-Host "`n[latency] задержка памяти, поток на LP $($firstLp[0])"
  $sizes = @(16KB, 32KB, 128KB, 256KB, 1MB, 4MB, 8MB, 16MB, 24MB, 48MB, 128MB, 512MB)
  $lat = foreach ($s in $sizes) {
    $hops = if ($s -le 1MB) { 20000000 } else { 10000000 }
    $ns = [CpuLabProbe]::Latency($s, $firstLp[0], $hops)
    Write-Host ("  {0,8} КБ: {1,6:N1} нс" -f ($s / 1KB), $ns)
    [ordered]@{ size_kb = $s / 1KB; ns = [math]::Round($ns, 2) }
  }
  $R.latency = @($lat)
  $R.latency_note = 'Обычные 4 КБ страницы: в блоках ≥ 16 МБ задержка включает промахи TLB. Сравнивайте режимы между собой, а не с AIDA64.'
}

if ($Tests -contains 'c2c') {
  $lps = @($cores | ForEach-Object { $_ } | Sort-Object)
  Write-Host "`n[c2c] задержка между логическими процессорами ($($lps.Count) x $($lps.Count))"
  $m = @{}
  foreach ($a in $lps) {
    $row = foreach ($b in $lps) { if ($a -eq $b) { $null } else { [math]::Round([CpuLabProbe]::CoreToCore($a, $b, 20000), 1) } }
    $m["$a"] = @($row)
    Write-Host ("  LP {0,2}: " -f $a) -NoNewline
    Write-Host (($row | ForEach-Object { if ($_ -eq $null) { '   -' } else { '{0,4:N0}' -f $_ } }) -join '')
  }
  $R.c2c = [ordered]@{ lps = $lps; one_way_ns = $m
    note = 'Минимальные значения (~5–15 нс) — пары SMT одного ядра. Группы со сходной задержкой — соседство на кольце / кластер COD.' }
  # Самопроверка пар SMT
  $pairs = foreach ($c in $cores) { if ($c.Count -ge 2) { $c[0..1] -join '-' } }
  $R.c2c.smt_pairs_from_os = @($pairs)
}

$json = Join-Path $OutDir 'probe.json'
$R | ConvertTo-Json -Depth 6 | Out-File -Encoding utf8 $json
Write-Host "`nГотово: $json"
