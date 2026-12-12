// CPU Optimization Lab — вспомогательная библиотека (C# 5, совместима с Windows PowerShell 5.1).
// Ничего не изменяет в системе: только чтение API Windows, нагрузка и привязка СОБСТВЕННЫХ потоков.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace CpuLab {

  // ------------------------------------------------------------------ Топология
  public class CoreInfo { public int Index; public int[] Lps; public bool Smt; }
  public class CacheInfo { public int Level; public int SizeKb; public string Type; public int[] Lps; }
  public class NumaInfo { public int Node; public int[] Lps; }
  public class CpuSetInfo { public int Id; public int Lp; public int Core; public int Llc; public int Numa; public bool Parked; public bool Allocated; }

  public static class Topology {
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetLogicalProcessorInformationEx(int rel, IntPtr buf, ref uint len);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetSystemCpuSetInformation(IntPtr info, uint len, out uint ret, IntPtr proc, uint flags);

    static int[] Bits(ulong mask, int group) {
      var l = new List<int>();
      for (int i = 0; i < 64; i++) if (((mask >> i) & 1UL) != 0) l.Add(group * 64 + i);
      return l.ToArray();
    }

    public static List<CoreInfo> Cores = new List<CoreInfo>();
    public static List<CacheInfo> Caches = new List<CacheInfo>();
    public static List<NumaInfo> Numa = new List<NumaInfo>();
    public static int Packages;

    public static void Load() {
      Cores.Clear(); Caches.Clear(); Numa.Clear(); Packages = 0;
      uint len = 0;
      GetLogicalProcessorInformationEx(0xFFFF, IntPtr.Zero, ref len);
      IntPtr buf = Marshal.AllocHGlobal((int)len);
      try {
        if (!GetLogicalProcessorInformationEx(0xFFFF, buf, ref len)) throw new System.ComponentModel.Win32Exception();
        int off = 0;
        while (off < len) {
          IntPtr p = IntPtr.Add(buf, off);
          int rel = Marshal.ReadInt32(p, 0), size = Marshal.ReadInt32(p, 4);
          if (rel == 0 || rel == 3) {
            int gc = Marshal.ReadInt16(p, 30);
            var lps = new List<int>();
            for (int g = 0; g < gc; g++) lps.AddRange(Bits((ulong)Marshal.ReadInt64(p, 32 + g * 16), Marshal.ReadInt16(p, 40 + g * 16)));
            if (rel == 0) Cores.Add(new CoreInfo { Index = Cores.Count, Lps = lps.ToArray(), Smt = (Marshal.ReadByte(p, 8) & 1) != 0 });
            else Packages++;
          } else if (rel == 1) {
            Numa.Add(new NumaInfo { Node = Marshal.ReadInt32(p, 8), Lps = Bits((ulong)Marshal.ReadInt64(p, 32), Marshal.ReadInt16(p, 40)) });
          } else if (rel == 2) {
            int t = Marshal.ReadInt32(p, 16);
            Caches.Add(new CacheInfo { Level = Marshal.ReadByte(p, 8), SizeKb = Marshal.ReadInt32(p, 12) / 1024,
              Type = t == 0 ? "unified" : t == 1 ? "instruction" : t == 2 ? "data" : "trace",
              Lps = Bits((ulong)Marshal.ReadInt64(p, 40), Marshal.ReadInt16(p, 48)) });
          }
          off += size;
        }
      } finally { Marshal.FreeHGlobal(buf); }
    }

    public static List<CpuSetInfo> CpuSets() {
      var res = new List<CpuSetInfo>();
      uint ret;
      GetSystemCpuSetInformation(IntPtr.Zero, 0, out ret, IntPtr.Zero, 0);
      IntPtr buf = Marshal.AllocHGlobal((int)ret);
      try {
        if (!GetSystemCpuSetInformation(buf, ret, out ret, IntPtr.Zero, 0)) throw new System.ComponentModel.Win32Exception();
        int off = 0;
        while (off < ret) {
          IntPtr p = IntPtr.Add(buf, off);
          int size = Marshal.ReadInt32(p, 0); byte fl = Marshal.ReadByte(p, 19);
          res.Add(new CpuSetInfo { Id = Marshal.ReadInt32(p, 8), Lp = Marshal.ReadByte(p, 14), Core = Marshal.ReadByte(p, 15),
            Llc = Marshal.ReadByte(p, 16), Numa = Marshal.ReadByte(p, 17), Parked = (fl & 1) != 0, Allocated = (fl & 2) != 0 });
          off += size;
        }
      } finally { Marshal.FreeHGlobal(buf); }
      return res;
    }
  }

  // ------------------------------------------------------------------ PDH (английские имена — не зависят от языка Windows)
  public class Pdh : IDisposable {
    [DllImport("pdh.dll", CharSet = CharSet.Unicode)] static extern uint PdhOpenQueryW(string src, IntPtr user, out IntPtr q);
    [DllImport("pdh.dll", CharSet = CharSet.Unicode)] static extern uint PdhAddEnglishCounterW(IntPtr q, string path, IntPtr user, out IntPtr c);
    [DllImport("pdh.dll")] static extern uint PdhCollectQueryData(IntPtr q);
    [DllImport("pdh.dll")] static extern uint PdhCloseQuery(IntPtr q);
    [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
    static extern uint PdhGetFormattedCounterArrayW(IntPtr c, uint fmt, ref uint bufSize, out uint count, IntPtr buf);
    const uint PDH_FMT_DOUBLE = 0x200, PDH_FMT_NOCAP100 = 0x8000, PDH_MORE_DATA = 0x800007D2;

    IntPtr q;
    readonly List<KeyValuePair<string, IntPtr>> counters = new List<KeyValuePair<string, IntPtr>>();
    public readonly List<string> Failed = new List<string>();

    public Pdh(string[] paths) {
      if (PdhOpenQueryW(null, IntPtr.Zero, out q) != 0) throw new Exception("PdhOpenQuery failed");
      foreach (var p in paths) {
        IntPtr c;
        if (PdhAddEnglishCounterW(q, p, IntPtr.Zero, out c) == 0) counters.Add(new KeyValuePair<string, IntPtr>(p, c));
        else Failed.Add(p);
      }
      PdhCollectQueryData(q);
    }

    // Возвращает "путь|экземпляр" -> значение
    public Dictionary<string, double> Collect() {
      var r = new Dictionary<string, double>();
      PdhCollectQueryData(q);
      foreach (var kv in counters) {
        uint size = 0, count;
        uint s = PdhGetFormattedCounterArrayW(kv.Value, PDH_FMT_DOUBLE | PDH_FMT_NOCAP100, ref size, out count, IntPtr.Zero);
        if (s != PDH_MORE_DATA || size == 0) continue;
        IntPtr buf = Marshal.AllocHGlobal((int)size);
        try {
          if (PdhGetFormattedCounterArrayW(kv.Value, PDH_FMT_DOUBLE | PDH_FMT_NOCAP100, ref size, out count, buf) != 0) continue;
          // PDH_FMT_COUNTERVALUE_ITEM_W: LPWSTR name; PDH_FMT_COUNTERVALUE { DWORD status; (pad); double value }
          int item = IntPtr.Size + 16;
          for (int i = 0; i < count; i++) {
            IntPtr it = IntPtr.Add(buf, i * item);
            string name = Marshal.PtrToStringUni(Marshal.ReadIntPtr(it, 0));
            uint status = (uint)Marshal.ReadInt32(it, IntPtr.Size);
            if (status != 0 && status != 1) continue; // PDH_CSTATUS_VALID_DATA / NEW_DATA
            double v = BitConverter.Int64BitsToDouble(Marshal.ReadInt64(it, IntPtr.Size + 8));
            string key = kv.Key + "|" + name;
            if (r.ContainsKey(key)) r[key] += v; else r[key] = v; // экземпляры GPU с одинаковым именем суммируются
          }
        } finally { Marshal.FreeHGlobal(buf); }
      }
      return r;
    }

    public void Dispose() { if (q != IntPtr.Zero) { PdhCloseQuery(q); q = IntPtr.Zero; } }
  }

  // ------------------------------------------------------------------ HWiNFO Shared Memory (только чтение)
  public class HwReading { public string Sensor; public string Label; public string Unit; public int Type; public double Value; }

  public static class HwInfo {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr OpenFileMappingW(uint access, bool inherit, string name);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr MapViewOfFile(IntPtr h, uint access, uint hi, uint lo, UIntPtr size);
    [DllImport("kernel32.dll")] static extern bool UnmapViewOfFile(IntPtr p);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    const uint FILE_MAP_READ = 4;
    public static string LastError = "";

    static string Str(IntPtr p, int off, int max) {
      var b = new byte[max]; Marshal.Copy(IntPtr.Add(p, off), b, 0, max);
      int n = Array.IndexOf(b, (byte)0); if (n < 0) n = max;
      return Encoding.Default.GetString(b, 0, n).Trim();
    }

    // Снимок всех показаний. null — общая память недоступна (HWiNFO не запущен или Shared Memory Support выключен).
    public static List<HwReading> Snapshot() {
      IntPtr h = OpenFileMappingW(FILE_MAP_READ, false, "Global\\HWiNFO_SENS_SM2");
      if (h == IntPtr.Zero) { LastError = "нет Global\\HWiNFO_SENS_SM2 (код " + Marshal.GetLastWin32Error() + ")"; return null; }
      IntPtr v = MapViewOfFile(h, FILE_MAP_READ, 0, 0, UIntPtr.Zero);
      if (v == IntPtr.Zero) { CloseHandle(h); LastError = "MapViewOfFile"; return null; }
      try {
        // _HWiNFO_SENSORS_SHARED_MEM2 (pack 1): sig, ver, rev, poll_time(8), offS, sizeS, numS, offR, sizeR, numR
        if ((uint)Marshal.ReadInt32(v, 0) != 0x53695748) { LastError = "неверная сигнатура (HWiNFO выключает доступ?)"; return null; }
        int offS = Marshal.ReadInt32(v, 20), sizeS = Marshal.ReadInt32(v, 24), numS = Marshal.ReadInt32(v, 28);
        int offR = Marshal.ReadInt32(v, 32), sizeR = Marshal.ReadInt32(v, 36), numR = Marshal.ReadInt32(v, 40);
        var sensors = new string[numS];
        for (int i = 0; i < numS; i++) {
          IntPtr s = IntPtr.Add(v, offS + i * sizeS);
          string user = Str(s, 136, 128); sensors[i] = user.Length > 0 ? user : Str(s, 8, 128);
        }
        var res = new List<HwReading>(numR);
        for (int i = 0; i < numR; i++) {
          IntPtr r = IntPtr.Add(v, offR + i * sizeR);
          int si = Marshal.ReadInt32(r, 4);
          string lu = Str(r, 140, 128);
          res.Add(new HwReading { Type = Marshal.ReadInt32(r, 0), Sensor = si >= 0 && si < numS ? sensors[si] : "?",
            Label = lu.Length > 0 ? lu : Str(r, 12, 128), Unit = Str(r, 268, 16),
            Value = BitConverter.Int64BitsToDouble(Marshal.ReadInt64(r, 284)) });
        }
        LastError = "";
        return res;
      } finally { UnmapViewOfFile(v); CloseHandle(h); }
    }
  }

  // ------------------------------------------------------------------ Фоновый сборщик (одна строка в CSV за интервал)
  public class Sampler {
    public int IntervalMs = 1000;
    public string Stage = "";
    readonly string pdhCsv, hwCsv;
    readonly string[] pdhPaths;
    Thread th; volatile bool stop;
    public long Samples;
    public string Status = "", StatusDetail = "";
    public static int PinLp = -1;
    public static double ThreadCpuMs; // процессорное время самого сборщика (контроль накладных расходов)
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentThread();
    [DllImport("kernel32.dll")] static extern UIntPtr SetThreadAffinityMask(IntPtr h, UIntPtr mask);
    [DllImport("kernel32.dll")] static extern bool GetThreadTimes(IntPtr h, out long c, out long e, out long k, out long u);
    static double MyCpuMs() { long c, e, k, u; return GetThreadTimes(GetCurrentThread(), out c, out e, out k, out u) ? (k + u) / 10000.0 : 0; }

    public Sampler(string outDir, string[] pdhPaths) {
      this.pdhPaths = pdhPaths;
      pdhCsv = Path.Combine(outDir, "pdh.csv");
      hwCsv = Path.Combine(outDir, "hwinfo.csv");
    }

    static string Csv(string s) { return "\"" + (s ?? "").Replace("\"", "\"\"") + "\""; }
    static string Num(double d) { return d.ToString("0.###", CultureInfo.InvariantCulture); }

    public void Start() {
      stop = false;
      th = new Thread(Run) { IsBackground = true, Priority = ThreadPriority.AboveNormal, Name = "CpuLabSampler" };
      th.Start();
    }
    public void Stop() { stop = true; if (th != null) th.Join(5000); }

    void Run() {
      List<string> pdhCols = null, hwCols = null;
      StreamWriter pw = null, hw = null;
      try {
        Thread.BeginThreadAffinity();
        if (PinLp >= 0 && Environment.OSVersion.Platform == PlatformID.Win32NT) SetThreadAffinityMask(GetCurrentThread(), new UIntPtr(1UL << PinLp));
        double cpu0 = MyCpuMs(), base0 = ThreadCpuMs;
        Pdh pdh = null;
        try { pdh = new Pdh(pdhPaths); } catch (Exception e) { Status = "счётчики Windows (PDH) недоступны: " + e.Message; }
        try {
          pw = new StreamWriter(pdhCsv, false, new UTF8Encoding(true));
          var sw = Stopwatch.StartNew();
          long next = 0;
          while (!stop) {
            long now = sw.ElapsedMilliseconds;
            if (now < next) { Thread.Sleep((int)Math.Min(100, next - now)); continue; }
            next += IntervalMs;
            string ts = DateTime.Now.ToString("o");
            string stage = Stage;
            var d = pdh != null ? pdh.Collect() : new Dictionary<string, double>();
            if (pdhCols == null) {
              pdhCols = new List<string>(d.Keys); pdhCols.Sort(StringComparer.Ordinal);
              var hdr = new StringBuilder("time,stage");
              foreach (var c in pdhCols) hdr.Append(",").Append(Csv(c));
              pw.WriteLine(hdr);
            }
            var line = new StringBuilder(ts + "," + Csv(stage));
            foreach (var c in pdhCols) { double v; line.Append(",").Append(d.TryGetValue(c, out v) ? Num(v) : ""); }
            pw.WriteLine(line);

            var snap = HwInfo.Snapshot();
            if (snap != null) {
              if (hwCols == null) {
                hwCols = new List<string>();
                hw = new StreamWriter(hwCsv, false, new UTF8Encoding(true));
                var hdr = new StringBuilder("time,stage");
                var seen = new Dictionary<string, int>();
                foreach (var r in snap) {
                  string k = r.Sensor + " | " + r.Label + " [" + r.Unit + "]";
                  int dup; if (seen.TryGetValue(k, out dup)) { seen[k] = dup + 1; k = k + " #" + (dup + 1); } else seen[k] = 1;
                  hwCols.Add(k); hdr.Append(",").Append(Csv(k));
                }
                hw.WriteLine(hdr);
              }
              var hl = new StringBuilder(ts + "," + Csv(stage));
              for (int i = 0; i < hwCols.Count; i++) hl.Append(",").Append(i < snap.Count ? Num(snap[i].Value) : "");
              hw.WriteLine(hl);
            }
            Samples++;
            ThreadCpuMs = base0 + MyCpuMs() - cpu0;
            if (Samples % 10 == 0) { pw.Flush(); if (hw != null) hw.Flush(); }
          }
        } finally { if (pdh != null) pdh.Dispose(); }
      } catch (Exception ex) { Status = "ошибка сборщика: " + ex.Message; StatusDetail = ex.ToString(); }
      finally { if (pw != null) pw.Dispose(); if (hw != null) hw.Dispose(); }
    }
  }

  // ------------------------------------------------------------------ Синтетические пробы (только свои потоки)
  public static class Probe {
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentThread();
    [DllImport("kernel32.dll")] static extern UIntPtr SetThreadAffinityMask(IntPtr h, UIntPtr mask);
    [DllImport("kernel32.dll")] static extern bool SetThreadPriority(IntPtr h, int prio);
    public static bool Pin = true;
    public static long Mul = 3;
    public static long Sink;

    internal static void PinTo(int lp) {
      if (!Pin || lp < 0) return;
      Thread.BeginThreadAffinity();
      SetThreadAffinityMask(GetCurrentThread(), new UIntPtr(1UL << lp));
      SetThreadPriority(GetCurrentThread(), Priority);
    }
    public static int Priority = 1; // THREAD_PRIORITY_ABOVE_NORMAL — не выше сборщика телеметрии (2.2); 0 — обычный (длительная нагрузка)

    // 16 зависимых IMUL r64 за итерацию; задержка IMUL на Haswell — 3 такта.
    internal static long ImulChain(long iters, long m, long x) {
      for (long i = 0; i < iters; i++) {
        x *= m; x *= m; x *= m; x *= m; x *= m; x *= m; x *= m; x *= m;
        x *= m; x *= m; x *= m; x *= m; x *= m; x *= m; x *= m; x *= m;
      }
      return x;
    }

    // МГц на каждом LP; все потоки стартуют одновременно.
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
          ImulChain(300000, m, 7);
          ready.Signal(); go.Wait();
          var sw = Stopwatch.StartNew();
          long iters = 0, chunk = 250000, x = 7;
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

    // Задержка случайного обхода (нс) в блоке sizeBytes.
    public static double Latency(long sizeBytes, int lp, long hops) {
      double result = 0;
      var th = new Thread(() => {
        PinTo(lp);
        int n = (int)Math.Max(2, sizeBytes / 64);
        var a = new long[(long)n * 8];
        var perm = new int[n];
        for (int i = 0; i < n; i++) perm[i] = i;
        var rnd = new Random(12345);
        for (int i = n - 1; i > 0; i--) { int j = rnd.Next(i); int t = perm[i]; perm[i] = perm[j]; perm[j] = t; }
        for (int i = 0; i < n; i++) a[(long)perm[i] * 8] = (long)perm[(i + 1) % n] * 8;
        long p = 0;
        long warm = Math.Min(hops, (long)n * 2);
        for (long i = 0; i < warm; i++) p = a[p];
        var sw = Stopwatch.StartNew();
        for (long i = 0; i < hops; i++) p = a[p];
        result = sw.Elapsed.TotalMilliseconds * 1e6 / hops;
        Interlocked.Add(ref Sink, p);
      });
      th.Start(); th.Join();
      return result;
    }

    // Пропускная способность чтения (ГБ/с) n потоками по LP из списка, блок по 256 МБ на поток / n.
    public static double Bandwidth(int[] lps, long totalBytes, int passes) {
      int n = lps.Length;
      long per = totalBytes / n / 8;
      var arrs = new long[n][];
      var ready = new CountdownEvent(n);
      var go = new ManualResetEventSlim(false);
      var ths = new Thread[n];
      var times = new double[n];
      for (int k = 0; k < n; k++) {
        int idx = k;
        ths[k] = new Thread(() => {
          PinTo(lps[idx]);
          var a = new long[per];
          for (long i = 0; i < per; i += 512) a[i] = i; // заставить ОС выделить страницы (первое касание — на своём узле NUMA)
          long s = 0;
          for (long i = 0; i < per; i++) s += a[i];
          ready.Signal(); go.Wait();
          var sw = Stopwatch.StartNew();
          for (int p = 0; p < passes; p++) {
            long s0 = 0, s1 = 0, s2 = 0, s3 = 0;
            for (long i = 0; i + 3 < per; i += 4) { s0 += a[i]; s1 += a[i + 1]; s2 += a[i + 2]; s3 += a[i + 3]; }
            s += s0 + s1 + s2 + s3;
          }
          times[idx] = sw.Elapsed.TotalSeconds;
          Interlocked.Add(ref Sink, s);
        });
        ths[k].Start();
      }
      ready.Wait(); go.Set();
      foreach (var t in ths) t.Join();
      double maxT = 0; foreach (var t in times) maxT = Math.Max(maxT, t);
      return (double)per * 8 * n * passes / maxT / 1e9;
    }

    // Задержка в одну сторону (нс) передачи кеш-строки между LP.
    public static double CoreToCore(int lpA, int lpB, int rounds) {
      var flag = new long[32];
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
        var sw = new Stopwatch();
        int skip = rounds / 10;
        for (long v = 0; v < 2L * rounds; v += 2) {
          if (v == 2L * skip) sw.Start();
          Volatile.Write(ref flag[I], v + 1);
          while (Volatile.Read(ref flag[I]) != v + 2) { }
        }
        sw.Stop();
        result = sw.Elapsed.TotalMilliseconds * 1e6 / (rounds - skip) / 2.0;
      });
      tb.Start(); ta.Start(); ta.Join(); tb.Join();
      return result;
    }
  }

  // ------------------------------------------------------------------ Быстрая агрегация CSV по этапам (для отчёта)
  public class StageCsv {
    public string[] Cols = new string[0];
    readonly Dictionary<string, double[]> sum = new Dictionary<string, double[]>(), max = new Dictionary<string, double[]>();
    readonly Dictionary<string, int[]> cnt = new Dictionary<string, int[]>();
    readonly Dictionary<string, int> colIx = new Dictionary<string, int>();
    readonly Dictionary<string, int> rows = new Dictionary<string, int>();
    public int Rows(string stage) { int n; return rows.TryGetValue(stage, out n) ? n : 0; }

    public static string Group(string s) {
      if (s.StartsWith("single-core")) return "single";
      if (s.StartsWith("memory")) return "memory";
      if (s.StartsWith("ark-") && s.Length > 4 && char.IsDigit(s[4])) return "ark";
      return s;
    }
    internal static List<string> Split(string line) {
      var res = new List<string>(); var sb = new StringBuilder(); bool q = false;
      for (int i = 0; i < line.Length; i++) {
        char ch = line[i];
        if (q) { if (ch == '"') { if (i + 1 < line.Length && line[i + 1] == '"') { sb.Append('"'); i++; } else q = false; } else sb.Append(ch); }
        else if (ch == '"') q = true; else if (ch == ',') { res.Add(sb.ToString()); sb.Length = 0; } else sb.Append(ch);
      }
      res.Add(sb.ToString()); return res;
    }
    public static StageCsv Load(string path) {
      if (!System.IO.File.Exists(path)) return null;
      var r = new StageCsv(); var ci = CultureInfo.InvariantCulture;
      using (var rd = new StreamReader(path, Encoding.UTF8, true)) {
        string hl = rd.ReadLine(); if (hl == null) return null;
        var h = Split(hl); int n = h.Count - 2; if (n <= 0) return null;
        r.Cols = h.GetRange(2, n).ToArray();
        for (int i = 0; i < n; i++) if (!r.colIx.ContainsKey(r.Cols[i])) r.colIx[r.Cols[i]] = i;
        string line;
        while ((line = rd.ReadLine()) != null) {
          var f = Split(line); if (f.Count < 2) continue;
          string st = f[1], gr = Group(st);
          foreach (var key in gr == st ? new[] { st } : new[] { st, gr }) {
            int rc; r.rows.TryGetValue(key, out rc); r.rows[key] = rc + 1;
            double[] su, mx; int[] cn;
            if (!r.sum.TryGetValue(key, out su)) { su = new double[n]; mx = new double[n]; cn = new int[n]; for (int i = 0; i < n; i++) mx[i] = double.NegativeInfinity; r.sum[key] = su; r.max[key] = mx; r.cnt[key] = cn; }
            mx = r.max[key]; cn = r.cnt[key];
            for (int i = 0; i < n && i + 2 < f.Count; i++) {
              double v; if (f[i + 2].Length == 0 || !double.TryParse(f[i + 2], NumberStyles.Float, ci, out v)) continue;
              su[i] += v; cn[i]++; if (v > mx[i]) mx[i] = v;
            }
          }
        }
      }
      return r;
    }
    public bool Has(string stage) { return sum.ContainsKey(stage); }
    public double Avg(string stage, string col) { int i; double[] su; if (!colIx.TryGetValue(col, out i) || !sum.TryGetValue(stage, out su) || cnt[stage][i] == 0) return double.NaN; return su[i] / cnt[stage][i]; }
    public double Max(string stage, string col) { int i; double[] mx; if (!colIx.TryGetValue(col, out i) || !max.TryGetValue(stage, out mx) || cnt[stage][i] == 0) return double.NaN; return mx[i]; }
  }

  // ------------------------------------------------------------------ Анализ кадров PresentMon
  public class FrameStats {
    public string File; public int Frames; public double DurationS, AvgFps, Low1Fps, Low01Fps, P50Ms, P99Ms, P999Ms, StutterPct;
    public double GpuBusyRatio = -1, CpuBusyRatio = -1; public string Bound = "", App = "", Error = "";
    public double SlowGpuBusyRatio = -1;   // медиана GPUBusy/время кадра среди 1% самых долгих кадров
    public int Hitches50; public double FirstHitchS = -1, LastHitchS = -1; // кадры > 50 мс и их время от начала
    public int Hitches33, Hitches100; public double P95Ms;
    // кадры > 33,3 мс: время от начала записи PresentMon (с), длительность (мс), GPUBusy/кадр, CPUBusy (мс) — для сопоставления с телеметрией
    public double[] HitchAtS = new double[0], HitchMs = new double[0], HitchGpuRatio = new double[0], HitchCpuBusyMs = new double[0];
    public string PresentModes = "";
    public static readonly double[] Quantiles = { 50, 75, 90, 95, 97, 98, 99, 99.5, 99.8, 99.9, 100 };
    public double[] PercentileMs; // значения для Quantiles (для графика)
  }

  public static class Frames {
    static readonly string[] FT = { "FrameTime", "MsBetweenPresents", "msBetweenPresents" };
    static readonly string[] GPU = { "GPUBusy", "MsGPUBusy", "MsGPUActive", "msGPUActive" };
    static readonly string[] CPU = { "CPUBusy", "MsCPUBusy" };
    static int Find(string[] hdr, string[] names) {
      foreach (var n in names) for (int i = 0; i < hdr.Length; i++) if (hdr[i].Trim() == n) return i;
      return -1;
    }
    static double Pct(List<double> s, double q) {
      double k = (s.Count - 1) * q / 100.0; int lo = (int)Math.Floor(k), hi = (int)Math.Ceiling(k);
      return lo == hi ? s[lo] : s[lo] + (s[hi] - s[lo]) * (k - lo);
    }
    static double Median(List<double> v) { var s = new List<double>(v); s.Sort(); return s.Count == 0 ? double.NaN : Pct(s, 50); }
    static double LowFps(List<double> sortedDesc, double frac) {
      int n = Math.Max(1, (int)(sortedDesc.Count * frac)); double sum = 0;
      for (int i = 0; i < n; i++) sum += sortedDesc[i];
      return 1000.0 / (sum / n);
    }

    public static FrameStats Analyze(string path, string app, double warmupS, double tailS) {
      var r = new FrameStats { File = Path.GetFileName(path) };
      if (string.IsNullOrEmpty(app)) app = null; // PowerShell передаёт $null как ""
      try {
        var lines = System.IO.File.ReadAllLines(path);
        int h = -1; string[] hdr = null;
        for (int i = 0; i < lines.Length && i < 50; i++) { var c = lines[i].Split(','); if (Find(c, FT) >= 0) { h = i; hdr = c; break; } }
        if (h < 0) { r.Error = "нет колонки времени кадра"; return r; }
        int cT = Find(hdr, new[] { "TimeInMs", "TimeInSeconds" }); bool tSec = cT >= 0 && hdr[cT].Trim() == "TimeInSeconds";
        int cFt = Find(hdr, FT), cG = Find(hdr, GPU), cC = Find(hdr, CPU), cA = Find(hdr, new[] { "Application", "ProcessName" }), cM = Find(hdr, new[] { "PresentMode" });
        var modes = new Dictionary<string, int>();
        var ft = new List<double>(); var g = new List<double>(); var cp = new List<double>(); var at = new List<double>();
        var ci = CultureInfo.InvariantCulture;
        for (int i = h + 1; i < lines.Length; i++) {
          var c = lines[i].Split(',');
          if (c.Length <= cFt) continue;
          if (app != null && cA >= 0 && c.Length > cA && !string.Equals(c[cA], app, StringComparison.OrdinalIgnoreCase)) continue;
          double v;
          if (!double.TryParse(c[cFt], NumberStyles.Float, ci, out v) || v <= 0 || double.IsNaN(v)) continue;
          ft.Add(v);
          double tv; at.Add(cT >= 0 && c.Length > cT && double.TryParse(c[cT], NumberStyles.Float, ci, out tv) ? (tSec ? tv : tv / 1000.0) : double.NaN);
          if (cM >= 0 && c.Length > cM) { int mc; modes.TryGetValue(c[cM], out mc); modes[c[cM]] = mc + 1; }
          double gv; g.Add(cG >= 0 && c.Length > cG && double.TryParse(c[cG], NumberStyles.Float, ci, out gv) ? gv : double.NaN);
          double cv; cp.Add(cC >= 0 && c.Length > cC && double.TryParse(c[cC], NumberStyles.Float, ci, out cv) ? cv : double.NaN);
        }
        // отрезать прогрев/хвост по накопленному времени
        double total = 0; foreach (var v in ft) total += v / 1000.0;
        var keep = new List<int>(); double acc = 0;
        for (int i = 0; i < ft.Count; i++) { if (acc >= warmupS && acc <= total - tailS) keep.Add(i); acc += ft[i] / 1000.0; }
        var f2 = new List<double>(); var g2 = new List<double>(); var c2 = new List<double>();
        foreach (var i in keep) { f2.Add(ft[i]); if (!double.IsNaN(g[i])) g2.Add(g[i]); if (!double.IsNaN(cp[i])) c2.Add(cp[i]); }
        if (f2.Count < 100) { r.Error = "мало кадров: " + f2.Count; return r; }
        var s = new List<double>(f2); s.Sort();
        var d = new List<double>(s); d.Reverse();
        double dur = 0; foreach (var v in f2) dur += v / 1000.0;
        double med = Pct(s, 50);
        int stut = 0; foreach (var v in f2) if (v > 2 * med) stut++;
        r.Frames = f2.Count; r.DurationS = dur; r.AvgFps = f2.Count / dur;
        r.Low1Fps = LowFps(d, 0.01); r.Low01Fps = LowFps(d, 0.001);
        r.P50Ms = med; r.P95Ms = Pct(s, 95); r.P99Ms = Pct(s, 99); r.P999Ms = Pct(s, 99.9); r.StutterPct = 100.0 * stut / f2.Count;
        r.PercentileMs = new double[FrameStats.Quantiles.Length]; for (int q = 0; q < FrameStats.Quantiles.Length; q++) r.PercentileMs[q] = Pct(s, FrameStats.Quantiles[q]);
        if (g2.Count > f2.Count / 2) r.GpuBusyRatio = Median(g2) / med;
        if (c2.Count > f2.Count / 2) r.CpuBusyRatio = Median(c2) / med;
        // 1% самых долгих кадров: кто их задерживает
        var idx = new List<int>(keep); idx.Sort((a, b) => ft[b].CompareTo(ft[a]));
        var slow = new List<double>();
        for (int i = 0; i < Math.Max(1, idx.Count / 100); i++) if (!double.IsNaN(g[idx[i]])) slow.Add(g[idx[i]] / ft[idx[i]]);
        if (slow.Count > 0) r.SlowGpuBusyRatio = Median(slow);
        double tt = 0;
        foreach (var i in keep) { tt += ft[i] / 1000.0; if (ft[i] > 50) { r.Hitches50++; if (r.FirstHitchS < 0) r.FirstHitchS = tt; r.LastHitchS = tt; } if (ft[i] > 33.34) r.Hitches33++; if (ft[i] > 100) r.Hitches100++; }
        // время каждого тяжёлого кадра от начала записи (по столбцу времени, иначе — накоплением)
        var hA = new List<double>(); var hM = new List<double>(); var hG = new List<double>(); var hC = new List<double>();
        double acc2 = 0, t0 = double.NaN;
        for (int i = 0; i < ft.Count; i++) {
          acc2 += ft[i] / 1000.0;
          if (double.IsNaN(t0) && !double.IsNaN(at[i])) t0 = at[i] - acc2;
          if (ft[i] > 33.34 && keep.Count > 0 && i >= keep[0] && i <= keep[keep.Count - 1]) {
            hA.Add(!double.IsNaN(at[i]) && !double.IsNaN(t0) ? at[i] - t0 : acc2); hM.Add(ft[i]);
            hG.Add(double.IsNaN(g[i]) ? -1 : g[i] / ft[i]); hC.Add(double.IsNaN(cp[i]) ? -1 : cp[i]);
          }
        }
        r.HitchAtS = hA.ToArray(); r.HitchMs = hM.ToArray(); r.HitchGpuRatio = hG.ToArray(); r.HitchCpuBusyMs = hC.ToArray();
        var ml = new List<string>(); foreach (var kv in modes) ml.Add(kv.Key + ": " + (100.0 * kv.Value / ft.Count).ToString("0.#", ci) + "%");
        r.PresentModes = string.Join("; ", ml.ToArray());
        r.Bound = r.GpuBusyRatio < 0 ? "нет GPUBusy" : r.GpuBusyRatio >= 0.90 ? "GPU" : r.GpuBusyRatio <= 0.75 ? "CPU/не-GPU" : "смешанное";
      } catch (Exception ex) { r.Error = ex.Message; }
      return r;
    }
  }
}
