// CPU Optimization Lab 2.2 — NUMA, межъядерные задержки, отклик P-state, потоки процессов, Ollama.
// C# 5 (Windows PowerShell 5.1). Только документированные API Windows; системные настройки не меняются.
// Нагрузочные потоки — с приоритетом не выше ABOVE_NORMAL и не на LP сборщика телеметрии.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace CpuLab {

  // ------------------------------------------------------------------ NUMA: документированные API
  public class NumaNodeInfo { public int Node; public int Group; public int[] Lps; public double AvailableMb = -1; }

  public static class NumaApi {
    [StructLayout(LayoutKind.Sequential)] struct GROUP_AFFINITY { public UIntPtr Mask; public ushort Group; public ushort R0, R1, R2; }
    [StructLayout(LayoutKind.Sequential)] struct PROCESSOR_NUMBER { public ushort Group; public byte Number; public byte Reserved; }
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetNumaHighestNodeNumber(out uint highest);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetNumaNodeProcessorMaskEx(ushort node, out GROUP_AFFINITY aff);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetNumaAvailableMemoryNodeEx(ushort node, out ulong bytes);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetNumaProcessorNodeEx(ref PROCESSOR_NUMBER p, out ushort node);

    public static int Highest() { uint h; return GetNumaHighestNodeNumber(out h) ? (int)h : -1; }

    public static List<NumaNodeInfo> Nodes() {
      var res = new List<NumaNodeInfo>();
      int hi = Highest();
      for (int n = 0; n <= hi; n++) {
        GROUP_AFFINITY a;
        if (!GetNumaNodeProcessorMaskEx((ushort)n, out a)) continue;
        ulong m = a.Mask.ToUInt64(); var lps = new List<int>();
        for (int i = 0; i < 64; i++) if (((m >> i) & 1UL) != 0) lps.Add(a.Group * 64 + i);
        if (lps.Count == 0) continue; // узел без процессоров (бывает у узлов только с памятью)
        ulong b; double mb = GetNumaAvailableMemoryNodeEx((ushort)n, out b) ? b / 1048576.0 : -1;
        res.Add(new NumaNodeInfo { Node = n, Group = a.Group, Lps = lps.ToArray(), AvailableMb = Math.Round(mb) });
      }
      return res;
    }

    // Узел логического процессора по API (а не по номеру LP).
    public static int NodeOfLp(int lp) {
      var p = new PROCESSOR_NUMBER { Group = (ushort)(lp / 64), Number = (byte)(lp % 64) };
      ushort n; return GetNumaProcessorNodeEx(ref p, out n) ? n : -1;
    }
  }

  // ------------------------------------------------------------------ Память на заданном узле NUMA
  public class NumaMemResult { public int MemNode; public int CpuNode; public double LatencyNs = -1, LatencyL1Ns = -1, BandwidthGBs = -1; public string PageNodes = ""; public int Threads; public string Error = ""; }

  public static class NumaMem {
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr VirtualAllocExNuma(IntPtr proc, IntPtr addr, UIntPtr size, uint type, uint protect, uint node);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool VirtualFree(IntPtr addr, UIntPtr size, uint type);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [StructLayout(LayoutKind.Sequential)] struct WS_EX { public IntPtr VirtualAddress; public UIntPtr Attributes; }
    [DllImport("kernel32.dll", EntryPoint = "K32QueryWorkingSetEx", SetLastError = true)] static extern bool QueryWorkingSetEx(IntPtr proc, [In, Out] WS_EX[] info, int cb);

    public static IntPtr Alloc(long bytes, int node) {
      IntPtr p = VirtualAllocExNuma(GetCurrentProcess(), IntPtr.Zero, new UIntPtr((ulong)bytes), 0x3000, 0x04, (uint)node);
      if (p == IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
      for (long o = 0; o < bytes; o += 4096) Marshal.WriteByte(p, (int)o, 1); // первое касание: страницы выделяются на предпочтительном узле
      return p;
    }
    public static void Free(IntPtr p) { if (p != IntPtr.Zero) VirtualFree(p, UIntPtr.Zero, 0x8000); }

    // Фактическое размещение страниц: узел каждой проверенной страницы (бит 16..21 атрибутов рабочего набора).
    public static string PageNodes(IntPtr p, long bytes, int samples) {
      long pages = bytes / 4096; int n = (int)Math.Min(samples, pages);
      var info = new WS_EX[n];
      for (int i = 0; i < n; i++) info[i].VirtualAddress = new IntPtr(p.ToInt64() + (pages * i / n) * 4096);
      if (!QueryWorkingSetEx(GetCurrentProcess(), info, n * Marshal.SizeOf(typeof(WS_EX)))) return "ошибка QueryWorkingSetEx " + Marshal.GetLastWin32Error();
      var cnt = new SortedDictionary<int, int>(); int invalid = 0;
      foreach (var w in info) { ulong a = w.Attributes.ToUInt64(); if ((a & 1) == 0) { invalid++; continue; } int node = (int)((a >> 16) & 0x3F); int c; cnt.TryGetValue(node, out c); cnt[node] = c + 1; }
      var parts = new List<string>(); foreach (var kv in cnt) parts.Add("узел " + kv.Key + ": " + (100.0 * kv.Value / n).ToString("0", CultureInfo.InvariantCulture) + "%");
      if (invalid > 0) parts.Add("не в памяти: " + invalid);
      return string.Join(", ", parts.ToArray());
    }

    static double Chase(IntPtr b, long bytes, long hops) {
      int n = (int)(bytes / 64);
      var perm = new int[n]; for (int i = 0; i < n; i++) perm[i] = i;
      var rnd = new Random(12345);
      for (int i = n - 1; i > 0; i--) { int j = rnd.Next(i); int t = perm[i]; perm[i] = perm[j]; perm[j] = t; }
      for (int i = 0; i < n; i++) Marshal.WriteInt64(b, perm[i] * 64, (long)perm[(i + 1) % n] * 64);
      long p = 0; long warm = Math.Min(hops, (long)n * 2);
      for (long i = 0; i < warm; i++) p = Marshal.ReadInt64(b, (int)p);
      var sw = Stopwatch.StartNew();
      for (long i = 0; i < hops; i++) p = Marshal.ReadInt64(b, (int)p);
      double ns = sw.Elapsed.TotalMilliseconds * 1e6 / hops;
      Interlocked.Add(ref Probe.Sink, p);
      return ns;
    }

    // Задержка (нс): память узла memNode, поток на LP lp. Возвращает также задержку той же процедуры в L1 (накладные вызова).
    public static NumaMemResult Latency(int memNode, int lp, long bytes, long hops) {
      var r = new NumaMemResult { MemNode = memNode, CpuNode = NumaApi.NodeOfLp(lp), Threads = 1 };
      var th = new Thread(() => {
        IntPtr b = IntPtr.Zero, s = IntPtr.Zero;
        try {
          Probe.PinTo(lp);
          s = Alloc(16384, memNode); r.LatencyL1Ns = Chase(s, 16384, hops);
          b = Alloc(bytes, memNode); r.PageNodes = PageNodes(b, bytes, 512);
          r.LatencyNs = Chase(b, bytes, hops);
        } catch (Exception ex) { r.Error = ex.Message; }
        finally { Free(b); Free(s); }
      });
      th.Start(); th.Join();
      return r;
    }

    // Пропускная способность чтения (ГБ/с): память узла memNode, потоки на lps (по одному на LP). Чтение блоками в буфер в кеше.
    public static NumaMemResult Bandwidth(int memNode, int[] lps, long totalBytes, int passes) {
      int n = lps.Length; long per = totalBytes / n; per -= per % (256 * 1024);
      var r = new NumaMemResult { MemNode = memNode, CpuNode = NumaApi.NodeOfLp(lps[0]), Threads = n };
      IntPtr b = IntPtr.Zero;
      try {
        b = Alloc(per * n, memNode); r.PageNodes = PageNodes(b, per * n, 512);
        var ready = new CountdownEvent(n); var go = new ManualResetEventSlim(false); var times = new double[n]; var ths = new Thread[n];
        for (int k = 0; k < n; k++) {
          int idx = k;
          ths[k] = new Thread(() => {
            Probe.PinTo(lps[idx]);
            var buf = new long[4096]; // 32 КБ — остаётся в L1/L2
            IntPtr my = new IntPtr(b.ToInt64() + per * idx);
            for (long o = 0; o < per; o += 32768) Marshal.Copy(new IntPtr(my.ToInt64() + o), buf, 0, 4096);
            ready.Signal(); go.Wait();
            var sw = Stopwatch.StartNew();
            for (int p = 0; p < passes; p++) for (long o = 0; o < per; o += 32768) Marshal.Copy(new IntPtr(my.ToInt64() + o), buf, 0, 4096);
            times[idx] = sw.Elapsed.TotalSeconds;
            Interlocked.Add(ref Probe.Sink, buf[17]);
          });
          ths[k].Start();
        }
        ready.Wait(); go.Set(); foreach (var t in ths) t.Join();
        double maxT = 0; foreach (var t in times) maxT = Math.Max(maxT, t);
        r.BandwidthGBs = (double)per * n * passes / maxT / 1e9;
      } catch (Exception ex) { r.Error = ex.Message; }
      finally { Free(b); }
      return r;
    }
  }

  // ------------------------------------------------------------------ Межъядерные задержки и синхронизация
  public static class C2C {
    // Матрица задержек передачи кеш-строки (нс, в одну сторону) между заданными LP; медиана из repeats измерений.
    public static double[][] Matrix(int[] lps, int rounds, int repeats) {
      int n = lps.Length; var m = new double[n][];
      for (int i = 0; i < n; i++) { m[i] = new double[n]; m[i][i] = double.NaN; }
      for (int i = 0; i < n; i++) for (int j = i + 1; j < n; j++) {
        var v = new List<double>();
        for (int k = 0; k < repeats; k++) v.Add(k % 2 == 0 ? Probe.CoreToCore(lps[i], lps[j], rounds) : Probe.CoreToCore(lps[j], lps[i], rounds));
        v.Sort(); m[i][j] = m[j][i] = v[v.Count / 2];
      }
      return m;
    }

    // То же, но кеш-строка синхронизации выделена на заданном NUMA-узле (её домашний агент известен).
    // В режиме COD задержка зависит не только от пары ядер, но и от того, чей домашний агент обслуживает строку.
    public static double PingPongHome(int lpA, int lpB, int rounds, int homeNode) {
      IntPtr mem = NumaMem.Alloc(4096, homeNode); IntPtr line = new IntPtr(mem.ToInt64() + 64);
      try {
        Marshal.WriteInt64(line, 0);
        double result = 0; var ready = new CountdownEvent(2);
        var tb = new Thread(() => {
          Probe.PinTo(lpB); ready.Signal(); ready.Wait();
          for (long v = 1; v <= 2L * rounds; v += 2) { while (Marshal.ReadInt64(line) != v) { } Marshal.WriteInt64(line, v + 1); }
        });
        var ta = new Thread(() => {
          Probe.PinTo(lpA); ready.Signal(); ready.Wait();
          var sw = new Stopwatch(); int skip = rounds / 10;
          for (long v = 0; v < 2L * rounds; v += 2) { if (v == 2L * skip) sw.Start(); Marshal.WriteInt64(line, v + 1); while (Marshal.ReadInt64(line) != v + 2) { } }
          sw.Stop(); result = sw.Elapsed.TotalMilliseconds * 1e6 / (rounds - skip) / 2.0;
        });
        tb.Start(); ta.Start(); ta.Join(); tb.Join();
        return result;
      } finally { NumaMem.Free(mem); }
    }
    public static double[][] MatrixHome(int[] lps, int rounds, int repeats, int homeNode) {
      int n = lps.Length; var m = new double[n][];
      for (int i = 0; i < n; i++) { m[i] = new double[n]; m[i][i] = double.NaN; }
      for (int i = 0; i < n; i++) for (int j = i + 1; j < n; j++) {
        var v = new List<double>();
        for (int k = 0; k < repeats; k++) v.Add(k % 2 == 0 ? PingPongHome(lps[i], lps[j], rounds, homeNode) : PingPongHome(lps[j], lps[i], rounds, homeNode));
        v.Sort(); m[i][j] = m[j][i] = v[v.Count / 2];
      }
      return m;
    }

    // Задержка пробуждения ожидающего потока ядром Windows (нс, в одну сторону): событие AutoReset, туда-обратно.
    // Это стоимость синхронизации через планировщик — в отличие от когерентной передачи кеш-строки.
    public static double WakeLatency(int lpA, int lpB, int rounds) {
      var ea = new AutoResetEvent(false); var eb = new AutoResetEvent(false);
      double result = 0; var ready = new CountdownEvent(2);
      var tb = new Thread(() => { Probe.PinTo(lpB); ready.Signal(); for (int i = 0; i < rounds; i++) { eb.WaitOne(); ea.Set(); } });
      var ta = new Thread(() => {
        Probe.PinTo(lpA); ready.Signal(); ready.Wait();
        int skip = rounds / 10; var sw = new Stopwatch();
        for (int i = 0; i < rounds; i++) { if (i == skip) sw.Start(); eb.Set(); ea.WaitOne(); }
        sw.Stop(); result = sw.Elapsed.TotalMilliseconds * 1e6 / (rounds - skip) / 2.0;
      });
      tb.Start(); ta.Start(); ta.Join(); tb.Join();
      return result;
    }
  }

  // ------------------------------------------------------------------ Отклик P-state на прерывистую нагрузку
  // Поток работает busyMs и спит idleMs (как типичный игровой рабочий поток). Внутри каждого рабочего окна
  // частота измеряется цепочкой IMUL. Показывает, на какой частоте ИСПОЛНЯЕТСЯ поток при частичной загрузке ядра —
  // то, что Effective Clock (среднее с простоем) не показывает. Сравнение схем питания проверяет, применяются ли их параметры.
  public class BurstResult { public int Lp, BusyMs, IdleMs, Windows; public double MedianMHz, P10MHz, P90MHz, FirstMsMHz; }

  public static class Ppm {
    public static BurstResult Burst(int lp, int busyMs, int idleMs, int seconds) {
      var r = new BurstResult { Lp = lp, BusyMs = busyMs, IdleMs = idleMs };
      var th = new Thread(() => {
        Probe.PinTo(lp);
        long m = Probe.Mul | 1, x = 7; var all = new List<double>(); var first = new List<double>();
        var total = Stopwatch.StartNew();
        while (total.ElapsedMilliseconds < seconds * 1000L) {
          var sw = Stopwatch.StartNew(); long iters = 0; bool firstDone = false;
          while (sw.Elapsed.TotalMilliseconds < busyMs) {
            x = Probe.ImulChain(5000, m, x); iters += 5000; // ~0,07 мс на 3,5 ГГц
            if (!firstDone && sw.Elapsed.TotalMilliseconds >= 1.0) { first.Add(iters * 48.0 / sw.Elapsed.TotalMilliseconds / 1000.0); firstDone = true; }
          }
          all.Add(iters * 48.0 / sw.Elapsed.TotalMilliseconds / 1000.0);
          Thread.Sleep(idleMs);
        }
        Interlocked.Add(ref Probe.Sink, x);
        all.Sort(); first.Sort();
        r.Windows = all.Count;
        if (all.Count > 0) { r.MedianMHz = all[all.Count / 2]; r.P10MHz = all[all.Count / 10]; r.P90MHz = all[all.Count * 9 / 10]; }
        if (first.Count > 0) r.FirstMsMHz = first[first.Count / 2];
      });
      th.Start(); th.Join();
      return r;
    }
  }

  // ------------------------------------------------------------------ Потоки процесса без открытия процесса
  // NtQuerySystemInformation(SystemProcessInformation): время ЦП, переключения контекста, состояние каждого потока.
  // Процесс игры не открывается и не читается — это общесистемный снимок, как у Диспетчера задач.
  public class ThreadSample { public long Tid; public double CpuMs; public long CtxSwitches; public int State, WaitReason, Priority; }

  public static class SysThreads {
    [DllImport("ntdll.dll")] static extern int NtQuerySystemInformation(int cls, IntPtr buf, int len, out int ret);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenThread(uint access, bool inherit, uint tid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll")] static extern int GetThreadDescription(IntPtr h, out IntPtr desc);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr p);

    static IntPtr buf = IntPtr.Zero; static int bufLen = 0;

    public static Dictionary<long, ThreadSample> Snapshot(int pid) {
      var res = new Dictionary<long, ThreadSample>();
      if (IntPtr.Size != 8) return res;
      int ret; int st;
      for (int attempt = 0; attempt < 5; attempt++) {
        if (buf == IntPtr.Zero) { bufLen = 4 << 20; buf = Marshal.AllocHGlobal(bufLen); }
        st = NtQuerySystemInformation(5, buf, bufLen, out ret);
        if (st == 0) break;
        Marshal.FreeHGlobal(buf); bufLen = Math.Max(bufLen * 2, ret + (1 << 20)); buf = Marshal.AllocHGlobal(bufLen);
        if (attempt == 4) return res;
      }
      int off = 0;
      while (true) {
        IntPtr p = IntPtr.Add(buf, off);
        int next = Marshal.ReadInt32(p, 0), nth = Marshal.ReadInt32(p, 4);
        long upid = Marshal.ReadInt64(p, 0x50);
        if (upid == pid) {
          for (int t = 0; t < nth; t++) {
            IntPtr q = IntPtr.Add(p, 0x100 + t * 0x50);
            var s = new ThreadSample {
              CpuMs = (Marshal.ReadInt64(q, 0) + Marshal.ReadInt64(q, 8)) / 10000.0,
              Tid = Marshal.ReadInt64(q, 48), Priority = Marshal.ReadInt32(q, 56),
              CtxSwitches = (uint)Marshal.ReadInt32(q, 64), State = Marshal.ReadInt32(q, 68), WaitReason = Marshal.ReadInt32(q, 72)
            };
            res[s.Tid] = s;
          }
          break;
        }
        if (next == 0) break; off += next;
      }
      return res;
    }

    // Имя потока (SetThreadDescription в приложении). Только THREAD_QUERY_LIMITED_INFORMATION; при отказе — "".
    public static string Name(long tid) {
      IntPtr h = OpenThread(0x0800, false, (uint)tid);
      if (h == IntPtr.Zero) return "";
      try { IntPtr d; if (GetThreadDescription(h, out d) >= 0 && d != IntPtr.Zero) { string s = Marshal.PtrToStringUni(d); LocalFree(d); return s ?? ""; } return ""; }
      catch { return ""; } finally { CloseHandle(h); }
    }
  }

  // Периодический сбор по потокам процесса в CSV: t_ms, tid, cpu_ms (за интервал), ctx (за интервал), state, wait_reason, priority.
  public class ThreadSampler {
    public int Pid; public int IntervalMs = 500; public string Path; public long Samples; public string Error = "";
    public static double ThreadCpuMs;
    Thread th; volatile bool stop; Stopwatch clock;
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentThread();
    [DllImport("kernel32.dll")] static extern bool GetThreadTimes(IntPtr h, out long c, out long e, out long k, out long u);
    [DllImport("kernel32.dll")] static extern UIntPtr SetThreadAffinityMask(IntPtr h, UIntPtr mask);
    public ThreadSampler(int pid, string path, Stopwatch sharedClock) { Pid = pid; Path = path; clock = sharedClock ?? Stopwatch.StartNew(); }
    public void Start() { th = new Thread(Run) { IsBackground = true, Priority = ThreadPriority.AboveNormal, Name = "CpuLabThreads" }; th.Start(); }
    public void Stop() { stop = true; if (th != null) th.Join(5000); }
    void Run() {
      long c0, e0, k0, u0;
      Thread.BeginThreadAffinity();
      if (Sampler.PinLp >= 0) SetThreadAffinityMask(GetCurrentThread(), new UIntPtr(1UL << Sampler.PinLp));
      GetThreadTimes(GetCurrentThread(), out c0, out e0, out k0, out u0);
      var ci = CultureInfo.InvariantCulture;
      try {
        using (var w = new StreamWriter(Path, false, new UTF8Encoding(false))) {
          w.WriteLine("t_ms,tid,cpu_ms,ctx,state,wait_reason,priority");
          var prev = SysThreads.Snapshot(Pid);
          while (!stop) {
            Thread.Sleep(IntervalMs);
            var cur = SysThreads.Snapshot(Pid); long t = clock.ElapsedMilliseconds;
            foreach (var kv in cur) {
              ThreadSample p; if (!prev.TryGetValue(kv.Key, out p)) continue;
              double d = kv.Value.CpuMs - p.CpuMs; long dc = kv.Value.CtxSwitches - p.CtxSwitches; if (dc < 0) dc += 4294967296L;
              if (d <= 0 && dc == 0) continue; // простаивающие потоки не пишем
              w.WriteLine(t + "," + kv.Key + "," + d.ToString("0.###", ci) + "," + dc + "," + kv.Value.State + "," + kv.Value.WaitReason + "," + kv.Value.Priority);
            }
            prev = cur; Samples++;
          }
        }
      } catch (Exception ex) { Error = ex.Message; }
      long c1, e1, k1, u1; GetThreadTimes(GetCurrentThread(), out c1, out e1, out k1, out u1);
      ThreadCpuMs += ((k1 - k0) + (u1 - u0)) / 10000.0;
    }
  }

  // ------------------------------------------------------------------ Ollama: скорость локальной модели
  public class OllamaRun { public double TtftMs = -1, PromptTokS = -1, GenTokS = -1, TotalS = -1, LoadS = -1; public int PromptTokens, GenTokens; public string Error = ""; }

  public static class Ollama {
    static double Num(string json, string key) {
      var m = Regex.Match(json, "\"" + key + "\"\\s*:\\s*(-?[0-9.eE+]+)");
      double v; return m.Success && double.TryParse(m.Groups[1].Value, NumberStyles.Float, CultureInfo.InvariantCulture, out v) ? v : -1;
    }
    public static string Escape(string s) { return s.Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\r", "\\r").Replace("\n", "\\n").Replace("\t", "\\t"); }

    // Потоковый запрос /api/generate: время до первого токена — по первому непустому фрагменту ответа.
    public static OllamaRun Generate(string url, string model, string prompt, int numCtx, int numPredict, int numThread, int seed, int timeoutS) {
      var r = new OllamaRun();
      try {
        var opts = "\"seed\":" + seed + ",\"temperature\":0,\"top_k\":1,\"num_ctx\":" + numCtx + ",\"num_predict\":" + numPredict + (numThread > 0 ? ",\"num_thread\":" + numThread : "");
        var body = "{\"model\":\"" + Escape(model) + "\",\"prompt\":\"" + Escape(prompt) + "\",\"stream\":true,\"keep_alive\":\"10m\",\"options\":{" + opts + "}}";
        var req = (HttpWebRequest)WebRequest.Create(url.TrimEnd('/') + "/api/generate");
        req.Method = "POST"; req.ContentType = "application/json"; req.Timeout = timeoutS * 1000; req.ReadWriteTimeout = timeoutS * 1000; req.Proxy = null;
        var bytes = Encoding.UTF8.GetBytes(body);
        var sw = Stopwatch.StartNew();
        using (var s = req.GetRequestStream()) s.Write(bytes, 0, bytes.Length);
        using (var resp = req.GetResponse()) using (var rd = new StreamReader(resp.GetResponseStream(), Encoding.UTF8)) {
          string line, last = "";
          while ((line = rd.ReadLine()) != null) {
            if (line.Length == 0) continue;
            if (r.TtftMs < 0 && Regex.IsMatch(line, "\"(response|thinking)\"\\s*:\\s*\"[^\"]")) r.TtftMs = sw.Elapsed.TotalMilliseconds;
            if (line.Contains("\"error\"")) { r.Error = line; break; }
            last = line;
          }
          r.TotalS = sw.Elapsed.TotalSeconds;
          double pc = Num(last, "prompt_eval_count"), pd = Num(last, "prompt_eval_duration"), ec = Num(last, "eval_count"), ed = Num(last, "eval_duration"), ld = Num(last, "load_duration");
          r.PromptTokens = (int)Math.Max(0, pc); r.GenTokens = (int)Math.Max(0, ec);
          if (pc > 0 && pd > 0) r.PromptTokS = pc / (pd / 1e9);
          if (ec > 0 && ed > 0) r.GenTokS = ec / (ed / 1e9);
          if (ld >= 0) r.LoadS = ld / 1e9;
        }
      } catch (Exception ex) { r.Error = ex.Message; }
      return r;
    }
  }
  // ------------------------------------------------------------------ Привязка процессов (CPU Sets — мягко, Affinity — жёстко)
  // Используются только документированные функции и минимальные права доступа. Память процесса не читается.
  public static class ProcAffinity {
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetProcessDefaultCpuSets(IntPtr h, [Out] uint[] ids, uint count, out uint required);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetProcessDefaultCpuSets(IntPtr h, uint[] ids, uint count);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetProcessAffinityMask(IntPtr h, out UIntPtr proc, out UIntPtr sys);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetProcessAffinityMask(IntPtr h, UIntPtr mask);
    const uint QUERY_LIMITED = 0x1000, SET_LIMITED = 0x2000, QUERY = 0x0400, SET_INFO = 0x0200;
    public static string LastError = "";

    static IntPtr Open(int pid, uint access) {
      IntPtr h = OpenProcess(access, false, pid);
      if (h == IntPtr.Zero) LastError = "OpenProcess: ошибка " + Marshal.GetLastWin32Error() + (Marshal.GetLastWin32Error() == 5 ? " (доступ запрещён — процесс защищён)" : "");
      return h;
    }
    // null — ошибка; пустой массив — CPU Sets не заданы (процесс может работать на всех).
    public static uint[] GetCpuSets(int pid) {
      IntPtr h = Open(pid, QUERY_LIMITED); if (h == IntPtr.Zero) return null;
      try {
        uint req; var ids = new uint[256];
        if (!GetProcessDefaultCpuSets(h, ids, (uint)ids.Length, out req)) { LastError = "GetProcessDefaultCpuSets: " + Marshal.GetLastWin32Error(); return null; }
        var r = new uint[req]; Array.Copy(ids, r, (int)req); return r;
      } finally { CloseHandle(h); }
    }
    public static bool SetCpuSets(int pid, uint[] ids) {
      IntPtr h = Open(pid, SET_LIMITED); if (h == IntPtr.Zero) return false;
      try {
        bool ok = (ids == null || ids.Length == 0) ? SetProcessDefaultCpuSets(h, null, 0) : SetProcessDefaultCpuSets(h, ids, (uint)ids.Length);
        if (!ok) LastError = "SetProcessDefaultCpuSets: " + Marshal.GetLastWin32Error();
        return ok;
      } finally { CloseHandle(h); }
    }
    public static ulong GetMask(int pid) {
      IntPtr h = Open(pid, QUERY_LIMITED); if (h == IntPtr.Zero) return 0;
      try { UIntPtr pm, sm; return GetProcessAffinityMask(h, out pm, out sm) ? pm.ToUInt64() : 0; } finally { CloseHandle(h); }
    }
    public static bool SetMask(int pid, ulong mask) {
      IntPtr h = Open(pid, SET_INFO | QUERY_LIMITED); if (h == IntPtr.Zero) return false;
      try { bool ok = SetProcessAffinityMask(h, new UIntPtr(mask)); if (!ok) LastError = "SetProcessAffinityMask: " + Marshal.GetLastWin32Error(); return ok; } finally { CloseHandle(h); }
    }
  }
  // ------------------------------------------------------------------ CSV целиком (построчно) — для сопоставления по времени
  public class CsvTable {
    public string[] Cols = new string[0]; public DateTime[] Time = new DateTime[0]; public string[] Stage = new string[0];
    public double[][] Data = new double[0][]; // Data[столбец][строка], NaN — нет значения
    Dictionary<string, int> ix = new Dictionary<string, int>();
    public int RowCount { get { return Stage.Length; } }
    public static CsvTable Load(string path) {
      if (!File.Exists(path)) return null;
      var lines = new List<List<string>>(); List<string> h;
      using (var rd = new StreamReader(path, Encoding.UTF8, true)) {
        string hl = rd.ReadLine(); if (hl == null) return null; h = StageCsv.Split(hl);
        string line; while ((line = rd.ReadLine()) != null) { var f = StageCsv.Split(line); if (f.Count >= 2) lines.Add(f); }
      }
      var t = new CsvTable(); int n = h.Count - 2; if (n <= 0) return null;
      t.Cols = h.GetRange(2, n).ToArray(); for (int i = 0; i < n; i++) if (!t.ix.ContainsKey(t.Cols[i])) t.ix[t.Cols[i]] = i;
      int m = lines.Count; t.Time = new DateTime[m]; t.Stage = new string[m]; t.Data = new double[n][];
      for (int c = 0; c < n; c++) t.Data[c] = new double[m];
      var ci = CultureInfo.InvariantCulture;
      for (int r = 0; r < m; r++) {
        var f = lines[r]; DateTime dt; t.Time[r] = DateTime.TryParse(f[0], ci, DateTimeStyles.RoundtripKind, out dt) ? dt.ToUniversalTime() : DateTime.MinValue; t.Stage[r] = f[1];
        for (int c = 0; c < n; c++) { double v; t.Data[c][r] = (c + 2 < f.Count && f[c + 2].Length > 0 && double.TryParse(f[c + 2], NumberStyles.Float, ci, out v)) ? v : double.NaN; }
      }
      return t;
    }
    public int Col(string name) { int i; return ix.TryGetValue(name, out i) ? i : -1; }
    public int[] RowsWhere(string stageRegex) { var re = new Regex(stageRegex); var l = new List<int>(); for (int r = 0; r < Stage.Length; r++) if (re.IsMatch(Stage[r])) l.Add(r); return l.ToArray(); }
    public double At(string col, int row) { int c = Col(col); return c < 0 || row < 0 || row >= RowCount ? double.NaN : Data[c][row]; }
    // строка, ближайшая по времени (UTC), не дальше maxSec
    public int Nearest(DateTime utc, double maxSec) {
      int best = -1; double bd = maxSec;
      for (int r = 0; r < Time.Length; r++) { double d = Math.Abs((Time[r] - utc).TotalSeconds); if (d <= bd) { bd = d; best = r; } }
      return best;
    }
    // медиана отношения a/b*k по строкам, где b > minB (оценка активной частоты: Effective Clock / загрузка)
    public double MedianRatio(int[] rows, string a, string b, double k, double minB) {
      int ca = Col(a), cb = Col(b); if (ca < 0 || cb < 0) return double.NaN; var v = new List<double>();
      foreach (int r in rows) { double x = Data[ca][r], y = Data[cb][r]; if (!double.IsNaN(x) && !double.IsNaN(y) && y > minB) v.Add(x / y * k); }
      if (v.Count == 0) return double.NaN; v.Sort(); return v[v.Count / 2];
    }
    public double Mean(int[] rows, string col) { int c = Col(col); if (c < 0) return double.NaN; double s = 0; int k = 0; foreach (int r in rows) { double x = Data[c][r]; if (!double.IsNaN(x)) { s += x; k++; } } return k > 0 ? s / k : double.NaN; }
    public double MaxOf(int[] rows, string col) { int c = Col(col); if (c < 0) return double.NaN; double m = double.NaN; foreach (int r in rows) { double x = Data[c][r]; if (!double.IsNaN(x) && (double.IsNaN(m) || x > m)) m = x; } return m; }
    // доля строк, где значение не менялось относительно предыдущей (признак «замёрзшей» телеметрии)
    public double FrozenShare(int[] rows, string col) { int c = Col(col); if (c < 0 || rows.Length < 3) return double.NaN; int same = 0, tot = 0; for (int i = 1; i < rows.Length; i++) { double a = Data[c][rows[i - 1]], b = Data[c][rows[i]]; if (double.IsNaN(a) || double.IsNaN(b)) continue; tot++; if (a == b) same++; } return tot > 0 ? (double)same / tot : double.NaN; }
  }
}
