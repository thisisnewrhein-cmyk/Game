#!/usr/bin/env python3
"""CPU Optimization Lab — анализ кадров PresentMon и сравнение режимов.

Работает офлайн, после замера: во время игры ничего не нагружает.
Только стандартная библиотека Python 3.8+.

Имена файлов: <РЕЖИМ>_<номер>.csv, например A_01.csv, B_01.csv, A_02.csv ...
(чередование контроль/эксперимент — см. docs/02-план-экспериментов.md).

    python analyze_frametimes.py runs/ --baseline A --out report --warmup 5

Понимает CSV PresentMon 1.x (MsBetweenPresents, msGPUActive) и 2.x
(FrameTime, CPUBusy, CPUWait, GPUBusy, GPUWait, MsBetweenDisplayChange).
"""
from __future__ import annotations

import argparse
import csv
import html
import json
import math
import os
import re
import statistics as st
import sys
from dataclasses import dataclass, asdict, field

FRAME_COLS = ["FrameTime", "MsBetweenPresents", "msBetweenPresents"]
GPU_BUSY_COLS = ["GPUBusy", "MsGPUActive", "msGPUActive", "MsGPUBusy"]
CPU_BUSY_COLS = ["CPUBusy", "MsCPUBusy"]
DISPLAY_COLS = ["MsBetweenDisplayChange", "msBetweenDisplayChange", "DisplayedTime"]
TIME_COLS = ["CPUStartTime", "TimeInSeconds", "CPUStartQPCTime"]
APP_COLS = ["Application", "ProcessName"]


def _pick(header, names):
    for n in names:
        if n in header:
            return n
    return None


def _num(v):
    try:
        x = float(v)
    except (TypeError, ValueError):
        return None
    return x if math.isfinite(x) else None


@dataclass
class RunMetrics:
    file: str
    mode: str
    frames: int
    duration_s: float
    avg_fps: float            # кадры / суммарное время (взвешено по времени, не среднее FPS)
    low1_fps: float           # средний FPS по 1% самых долгих кадров
    low01_fps: float          # то же для 0,1%
    p99_ms: float             # 99-й перцентиль времени кадра
    p999_ms: float
    median_ms: float
    stdev_ms: float
    stutter_pct: float        # доля кадров > 2x медианы
    gpu_busy_ratio: float | None = None  # медиана GPUBusy / медиана FrameTime
    cpu_busy_ratio: float | None = None
    bound: str = "неизвестно"
    app: str = ""
    warnings: list = field(default_factory=list)


def percentile(sorted_vals, q):
    """Линейная интерполяция (как numpy default). q в [0,100]."""
    if not sorted_vals:
        return float("nan")
    k = (len(sorted_vals) - 1) * q / 100.0
    lo, hi = math.floor(k), math.ceil(k)
    if lo == hi:
        return sorted_vals[lo]
    return sorted_vals[lo] + (sorted_vals[hi] - sorted_vals[lo]) * (k - lo)


def low_fps(frame_ms, frac):
    """Средний FPS по доле frac самых долгих кадров (минимум 1 кадр)."""
    worst = sorted(frame_ms, reverse=True)[: max(1, int(len(frame_ms) * frac))]
    return 1000.0 / (sum(worst) / len(worst))


def mode_of(path):
    m = re.match(r"([A-Za-z0-9]+)_", os.path.basename(path))
    return m.group(1).upper() if m else os.path.splitext(os.path.basename(path))[0].upper()


def load_run(path, app=None, warmup_s=0.0, cut_tail_s=0.0):
    with open(path, newline="", encoding="utf-8-sig", errors="replace") as f:
        rows = [r for r in csv.reader(f) if r]
    # Пропуск возможных строк-комментариев до заголовка
    hi = next((i for i, r in enumerate(rows) if _pick(r, FRAME_COLS)), None)
    if hi is None:
        raise ValueError(f"{path}: нет колонки времени кадра ({', '.join(FRAME_COLS)})")
    header, data = rows[hi], rows[hi + 1:]
    ix = {h: i for i, h in enumerate(header)}
    c_ft, c_gpu, c_cpu = _pick(header, FRAME_COLS), _pick(header, GPU_BUSY_COLS), _pick(header, CPU_BUSY_COLS)
    c_t, c_app = _pick(header, TIME_COLS), _pick(header, APP_COLS)

    warnings = []
    if c_app:
        apps = {}
        for r in data:
            if len(r) > ix[c_app]:
                apps[r[ix[c_app]]] = apps.get(r[ix[c_app]], 0) + 1
        if app is None and len(apps) > 1:
            app = max(apps, key=apps.get)
            warnings.append(f"несколько процессов в файле, взят {app}")
        if app is not None:
            data = [r for r in data if len(r) > ix[c_app] and r[ix[c_app]].lower() == app.lower()]

    ft, gpu, cpu, t = [], [], [], []
    for r in data:
        if len(r) <= ix[c_ft]:
            continue
        v = _num(r[ix[c_ft]])
        if v is None or v <= 0:
            continue
        ft.append(v)
        gpu.append(_num(r[ix[c_gpu]]) if c_gpu and len(r) > ix[c_gpu] else None)
        cpu.append(_num(r[ix[c_cpu]]) if c_cpu and len(r) > ix[c_cpu] else None)
        t.append(_num(r[ix[c_t]]) if c_t and len(r) > ix[c_t] else None)

    # Отрезаем прогрев и хвост по накопленному времени кадров (не зависит от единиц CPUStartTime)
    if warmup_s or cut_tail_s:
        total = sum(ft) / 1000.0
        acc, keep = 0.0, []
        for i, v in enumerate(ft):
            if warmup_s <= acc <= total - cut_tail_s:
                keep.append(i)
            acc += v / 1000.0
        ft = [ft[i] for i in keep]
        gpu = [gpu[i] for i in keep]
        cpu = [cpu[i] for i in keep]

    if len(ft) < 100:
        raise ValueError(f"{path}: слишком мало кадров ({len(ft)})")
    s = sorted(ft)
    dur = sum(ft) / 1000.0
    med = st.median(ft)
    if dur < 110:
        warnings.append(f"длительность {dur:.0f} с < 120 с методики")

    def ratio(xs):
        xs = [x for x in xs if x is not None]
        return round(st.median(xs) / med, 3) if len(xs) > len(ft) * 0.5 else None

    g, c = ratio(gpu), ratio(cpu)
    if g is None:
        bound = "нет данных GPUBusy (нужен PresentMon 2.x)"
    elif g >= 0.90:
        bound = "GPU"
    elif g <= 0.75:
        bound = "CPU/не-GPU"
    else:
        bound = "смешанное"

    return RunMetrics(
        file=os.path.basename(path), mode=mode_of(path), frames=len(ft), duration_s=round(dur, 1),
        avg_fps=round(len(ft) / dur, 2), low1_fps=round(low_fps(ft, 0.01), 2), low01_fps=round(low_fps(ft, 0.001), 2),
        p99_ms=round(percentile(s, 99), 3), p999_ms=round(percentile(s, 99.9), 3), median_ms=round(med, 3),
        stdev_ms=round(st.pstdev(ft), 3), stutter_pct=round(100.0 * sum(1 for v in ft if v > 2 * med) / len(ft), 3),
        gpu_busy_ratio=g, cpu_busy_ratio=c, bound=bound, app=app or "", warnings=warnings,
    )


KEYS = [("avg_fps", +1), ("low1_fps", +1), ("low01_fps", +1), ("p99_ms", -1)]


def summarize(runs, baseline, min_effect_pct=2.0):
    """Сводка по режимам и консервативный вердикт относительно контроля.

    «Лучше» засчитывается, только если по avg_fps И low1_fps разница:
      * больше min_effect_pct процентов,
      * больше 2 стандартных ошибок разности (Welch),
      * и при этом p99_ms не ухудшился сверх того же шума.
    При < 3 замерах на режим вердикт не выносится.
    """
    by = {}
    for r in runs:
        by.setdefault(r.mode, []).append(r)
    out = {}
    for mode, rs in sorted(by.items()):
        d = {"mode": mode, "n": len(rs)}
        for k, _ in KEYS:
            vals = [getattr(r, k) for r in rs]
            d[k] = round(st.mean(vals), 3)
            d[k + "_sd"] = round(st.stdev(vals), 3) if len(vals) > 1 else None
            d[k + "_cv_pct"] = round(100 * st.stdev(vals) / st.mean(vals), 2) if len(vals) > 1 and st.mean(vals) else None
        g = [r.gpu_busy_ratio for r in rs if r.gpu_busy_ratio is not None]
        d["gpu_busy_ratio"] = round(st.mean(g), 3) if g else None
        out[mode] = d

    base = by.get(baseline)
    for mode, d in out.items():
        if base is None:
            d["verdict"] = f"нет контрольного режима {baseline}"
            continue
        if mode == baseline:
            d["verdict"] = "контроль"
            continue
        rs = by[mode]
        if len(rs) < 3 or len(base) < 3:
            d["verdict"] = "мало замеров (<3) — без вердикта"
        deltas, sig = {}, {}
        for k, sign in KEYS:
            a = [getattr(r, k) for r in base]
            b = [getattr(r, k) for r in rs]
            ma, mb = st.mean(a), st.mean(b)
            se = math.sqrt((st.variance(a) / len(a) if len(a) > 1 else 0) + (st.variance(b) / len(b) if len(b) > 1 else 0))
            diff = (mb - ma) * sign  # >0 = лучше
            pct = 100.0 * diff / ma if ma else 0.0
            deltas[k] = round(pct, 2)
            if diff > 0 and pct >= min_effect_pct and diff > 2 * se:
                sig[k] = "лучше"
            elif diff < 0 and -pct >= min_effect_pct and -diff > 2 * se:
                sig[k] = "хуже"
            else:
                sig[k] = "в пределах шума"
        d["delta_pct_vs_baseline"] = deltas
        d["significance"] = sig
        if "verdict" not in d:
            if sig["avg_fps"] == "лучше" and sig["low1_fps"] == "лучше" and sig["p99_ms"] != "хуже":
                d["verdict"] = "ПОДТВЕРЖДЁННОЕ УЛУЧШЕНИЕ"
            elif "хуже" in (sig["avg_fps"], sig["low1_fps"], sig["p99_ms"]):
                d["verdict"] = "УХУДШЕНИЕ"
            else:
                d["verdict"] = "нет значимого эффекта"
    return out


def baseline_drift(runs, baseline):
    """Дрейф контроля во времени (по порядку файлов): если контроль «уплывает», сравнения ненадёжны."""
    b = [r for r in runs if r.mode == baseline]
    if len(b) < 2:
        return None
    first, last = b[0].avg_fps, b[-1].avg_fps
    return round(100.0 * (last - first) / first, 2)


def write_reports(runs, summary, drift, out_prefix, baseline):
    os.makedirs(os.path.dirname(out_prefix) or ".", exist_ok=True)
    with open(out_prefix + ".json", "w", encoding="utf-8") as f:
        json.dump({"baseline": baseline, "baseline_drift_pct": drift, "modes": summary,
                   "runs": [asdict(r) for r in runs]}, f, ensure_ascii=False, indent=2)
    cols = [k for k in asdict(runs[0]).keys() if k != "warnings"]
    with open(out_prefix + "_runs.csv", "w", newline="", encoding="utf-8-sig") as f:
        w = csv.writer(f)
        w.writerow(cols + ["warnings"])
        for r in runs:
            d = asdict(r)
            w.writerow([d[c] for c in cols] + ["; ".join(r.warnings)])
    with open(out_prefix + "_modes.csv", "w", newline="", encoding="utf-8-sig") as f:
        w = csv.writer(f)
        w.writerow(["mode", "n", "avg_fps", "avg_fps_sd", "low1_fps", "low1_fps_sd", "low01_fps", "p99_ms",
                    "gpu_busy_ratio", "d_avg_pct", "d_low1_pct", "d_p99_pct", "verdict"])
        for m, d in summary.items():
            dd = d.get("delta_pct_vs_baseline", {})
            w.writerow([m, d["n"], d["avg_fps"], d["avg_fps_sd"], d["low1_fps"], d["low1_fps_sd"], d["low01_fps"],
                        d["p99_ms"], d["gpu_busy_ratio"], dd.get("avg_fps"), dd.get("low1_fps"), dd.get("p99_ms"), d["verdict"]])

    e = html.escape
    color = {"ПОДТВЕРЖДЁННОЕ УЛУЧШЕНИЕ": "#1a7f37", "УХУДШЕНИЕ": "#cf222e"}
    rows = []
    for m, d in summary.items():
        dd = d.get("delta_pct_vs_baseline", {})
        fmt = lambda v: "" if v is None else (f"{v:+.1f}%" if isinstance(v, float) else str(v))
        sd = lambda v: "" if v is None else f" ± {v:.1f}"
        rows.append(
            f"<tr><td><b>{e(m)}</b></td><td>{d['n']}</td><td>{d['avg_fps']:.1f}{sd(d['avg_fps_sd'])}</td>"
            f"<td>{d['low1_fps']:.1f}{sd(d['low1_fps_sd'])}</td><td>{d['low01_fps']:.1f}</td><td>{d['p99_ms']:.2f}</td>"
            f"<td>{'' if d['gpu_busy_ratio'] is None else d['gpu_busy_ratio']}</td>"
            f"<td>{fmt(dd.get('avg_fps'))}</td><td>{fmt(dd.get('low1_fps'))}</td><td>{fmt(dd.get('p99_ms'))}</td>"
            f"<td style='color:{color.get(d['verdict'], 'inherit')}'>{e(d['verdict'])}</td></tr>")
    run_rows = "".join(
        f"<tr><td>{e(r.file)}</td><td>{e(r.mode)}</td><td>{r.duration_s}</td><td>{r.avg_fps}</td><td>{r.low1_fps}</td>"
        f"<td>{r.low01_fps}</td><td>{r.p99_ms}</td><td>{'' if r.gpu_busy_ratio is None else r.gpu_busy_ratio}</td>"
        f"<td>{e(r.bound)}</td><td>{e('; '.join(r.warnings))}</td></tr>" for r in runs)
    drift_txt = "—" if drift is None else f"{drift:+.2f}% (первый → последний контрольный замер)"
    doc = f"""<!DOCTYPE html><html lang="ru"><head><meta charset="utf-8"><title>CPU Optimization Lab — сравнение режимов</title>
<style>body{{font:14px system-ui,sans-serif;margin:24px;color:#1f2328}}table{{border-collapse:collapse;margin:12px 0}}
td,th{{border:1px solid #d0d7de;padding:4px 8px;text-align:right}}th{{background:#f6f8fa}}td:first-child{{text-align:left}}
.note{{color:#59636e;max-width:900px}}</style></head><body>
<h1>Сравнение режимов</h1>
<p>Контроль: <b>{e(baseline)}</b>. Дрейф контроля: {e(drift_txt)}.</p>
<table><tr><th>Режим</th><th>n</th><th>Средний FPS</th><th>1% Low</th><th>0,1% Low</th><th>P99, мс</th><th>GPUBusy/кадр</th>
<th>Δ FPS</th><th>Δ 1% Low</th><th>Δ P99 (+ = лучше)</th><th>Вердикт</th></tr>{''.join(rows)}</table>
<p class="note">Улучшение признаётся только если средний FPS и 1% Low выросли больше чем на порог и больше 2 стандартных ошибок,
а P99 не ухудшился. GPUBusy/кадр ≥ 0,9 — упор в GPU; ≤ 0,75 — кадр ограничен не GPU (CPU, синхронизация, ограничитель FPS).</p>
<h2>Замеры</h2><table><tr><th>Файл</th><th>Режим</th><th>с</th><th>FPS</th><th>1% Low</th><th>0,1% Low</th><th>P99, мс</th>
<th>GPUBusy/кадр</th><th>Ограничение</th><th>Предупреждения</th></tr>{run_rows}</table></body></html>"""
    with open(out_prefix + ".html", "w", encoding="utf-8") as f:
        f.write(doc)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("inputs", nargs="+", help="CSV-файлы PresentMon или папки с ними")
    ap.add_argument("--baseline", default="A", help="контрольный режим (по умолчанию A)")
    ap.add_argument("--app", default=None, help="имя процесса в CSV (по умолчанию самый частый)")
    ap.add_argument("--warmup", type=float, default=0.0, help="отбросить первые N секунд каждого замера")
    ap.add_argument("--tail", type=float, default=0.0, help="отбросить последние N секунд")
    ap.add_argument("--min-effect", type=float, default=2.0, help="минимальный значимый эффект, %%")
    ap.add_argument("--out", default="report", help="префикс выходных файлов (.json, .html, _runs.csv, _modes.csv)")
    a = ap.parse_args(argv)

    files = []
    for p in a.inputs:
        if os.path.isdir(p):
            files += sorted(os.path.join(p, f) for f in os.listdir(p) if f.lower().endswith(".csv"))
        else:
            files.append(p)
    runs = []
    for f in files:
        try:
            runs.append(load_run(f, a.app, a.warmup, a.tail))
        except ValueError as ex:
            print("пропуск:", ex, file=sys.stderr)
    if not runs:
        print("нет пригодных замеров", file=sys.stderr)
        return 2
    summary = summarize(runs, a.baseline.upper(), a.min_effect)
    drift = baseline_drift(runs, a.baseline.upper())
    write_reports(runs, summary, drift, a.out, a.baseline.upper())
    for m, d in summary.items():
        print(f"{m:>3}  n={d['n']}  FPS {d['avg_fps']:7.1f}  1%Low {d['low1_fps']:7.1f}  P99 {d['p99_ms']:6.2f} мс  {d['verdict']}")
    if drift is not None and abs(drift) > a.min_effect:
        print(f"ВНИМАНИЕ: контроль дрейфует на {drift:+.1f}% — сравнения ненадёжны (прогрев/температура/фон).")
    print("отчёт:", a.out + ".html")
    return 0


if __name__ == "__main__":
    sys.exit(main())
