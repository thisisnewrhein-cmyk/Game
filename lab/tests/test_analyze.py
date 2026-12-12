import csv
import os
import random
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import analyze_frametimes as af  # noqa: E402


def write_pm2(path, frames, gpu_ratio=0.6, app="ArkAscended.exe", extra_app=0):
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["Application", "ProcessID", "CPUStartTime", "FrameTime", "CPUBusy", "GPUBusy", "MsBetweenDisplayChange"])
        t = 0.0
        for ft in frames:
            w.writerow([app, 1, f"{t:.3f}", f"{ft:.4f}", f"{ft * 0.95:.4f}", f"{ft * gpu_ratio:.4f}", f"{ft:.4f}"])
            t += ft
        for _ in range(extra_app):
            w.writerow(["dwm.exe", 2, "0", "16.6", "1", "1", "16.6"])


def synth(mean_ms, n=6000, seed=0, spikes=0.01):
    r = random.Random(seed)
    return [max(1.0, r.gauss(mean_ms, mean_ms * 0.05)) * (3 if r.random() < spikes else 1) for _ in range(n)]


class T(unittest.TestCase):
    def test_metrics_constant(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "A_01.csv")
            write_pm2(p, [20.0] * 7000)
            m = af.load_run(p)
            self.assertEqual(m.mode, "A")
            self.assertAlmostEqual(m.avg_fps, 50.0, places=2)
            self.assertAlmostEqual(m.low1_fps, 50.0, places=2)
            self.assertAlmostEqual(m.p99_ms, 20.0, places=3)
            self.assertEqual(m.bound, "CPU/не-GPU")

    def test_low_is_slowest_frames(self):
        frames = [10.0] * 990 + [100.0] * 10
        self.assertAlmostEqual(af.low_fps(frames, 0.01), 10.0)
        self.assertAlmostEqual(af.low_fps(frames, 0.001), 10.0)

    def test_avg_is_time_weighted(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "A_01.csv")
            write_pm2(p, [10.0] * 500 + [30.0] * 500)  # 1000 кадров за 20 с = 50 FPS, а не среднее (100+33)/2
            self.assertAlmostEqual(af.load_run(p).avg_fps, 50.0, places=2)

    def test_filters_other_apps_and_v1_columns(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "B_01.csv")
            write_pm2(p, [25.0] * 5000, extra_app=200)
            m = af.load_run(p)
            self.assertEqual(m.frames, 5000)
            p1 = os.path.join(d, "C_01.csv")
            with open(p1, "w", newline="") as f:
                w = csv.writer(f)
                w.writerow(["Application", "TimeInSeconds", "MsBetweenPresents", "msGPUActive"])
                for i in range(3000):
                    w.writerow(["x.exe", i * 0.02, 20.0, 19.5])
            m1 = af.load_run(p1)
            self.assertEqual(m1.bound, "GPU")

    def test_warmup_cut(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "A_01.csv")
            write_pm2(p, [50.0] * 200 + [10.0] * 12000)  # 10 с медленного прогрева
            m = af.load_run(p, warmup_s=10.5)
            self.assertAlmostEqual(m.avg_fps, 100.0, places=1)

    def test_verdicts(self):
        with tempfile.TemporaryDirectory() as d:
            for i in range(3):
                write_pm2(os.path.join(d, f"A_0{i}.csv"), synth(20.0, seed=i))
                write_pm2(os.path.join(d, f"B_0{i}.csv"), synth(17.0, seed=10 + i))   # ~+18%
                write_pm2(os.path.join(d, f"C_0{i}.csv"), synth(20.0, seed=20 + i))   # то же
            runs = [af.load_run(os.path.join(d, f)) for f in sorted(os.listdir(d))]
            s = af.summarize(runs, "A")
            self.assertEqual(s["A"]["verdict"], "контроль")
            self.assertEqual(s["B"]["verdict"], "ПОДТВЕРЖДЁННОЕ УЛУЧШЕНИЕ")
            self.assertEqual(s["C"]["verdict"], "нет значимого эффекта")
            out = os.path.join(d, "rep", "r")
            af.write_reports(runs, s, af.baseline_drift(runs, "A"), out, "A")
            for suf in (".json", ".html", "_runs.csv", "_modes.csv"):
                self.assertTrue(os.path.getsize(out + suf) > 0)

    def test_too_few_runs_no_verdict(self):
        with tempfile.TemporaryDirectory() as d:
            write_pm2(os.path.join(d, "A_01.csv"), synth(20.0))
            write_pm2(os.path.join(d, "B_01.csv"), synth(15.0, seed=3))
            runs = [af.load_run(os.path.join(d, f)) for f in sorted(os.listdir(d))]
            self.assertIn("мало замеров", af.summarize(runs, "A")["B"]["verdict"])


if __name__ == "__main__":
    unittest.main()
