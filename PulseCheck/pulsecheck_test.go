package main

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func has(s *Session, level int, part string) bool {
	for _, i := range s.Issues {
		if i.Level == level && strings.Contains(i.Title, part) {
			return true
		}
	}
	return false
}
func TestPulseImport(t *testing.T) {
	raw := `Пульс ПК / 2026 18.12 01:02:03
Test CPU / логических процессоров 4
Последний замер   ЦП 25%   •   ОЗУ 43%   •   Диск 0%   •   GPU 26%   •   Пик потока 65%
Доступно ОЗУ 1500 МиБ из 2048 МиБ. Свободно на системном диске 12 ГиБ из 100 ГиБ.
app.exe  [1]    ЦП 2%    ОЗУ 135 МиБ    Ввод-вывод 1,4 МиБ/с
app.exe  [2]    ЦП 7%    ОЗУ 120 МиБ    Ввод-вывод 1,1 МиБ/с
18.12  01:00:00   0 мс   —
18.12  01:00:30   56 мс   70 мс
2026  18.12  01:00:00   35%   43%   1%   33%
2026  18.12  01:01:00   27%   43%   4%   33%`
	s, err := readPulse("\ufeff" + strings.ReplaceAll(raw, "\n", "\r\n"))
	if err != nil {
		t.Fatal(err)
	}
	s.finish()
	if s.Threads != 4 || s.Seconds != 123 || s.TotalMB != 2048 || len(s.Processes) != 1 || len(s.values("cpu")) != 2 || len(s.values("wan")) != 1 {
		t.Fatal(s)
	}
	p := s.Processes[0]
	if p.Count != 2 || p.RAM != 255 || p.IO != 2.5 || p.CPU != 9 || !has(s, watch, "Мало места") || !has(s, watch, "пробы без ответа") {
		t.Fatal(p, s.Issues)
	}
}
func TestFrameMetrics(t *testing.T) {
	var b strings.Builder
	b.WriteString("Application,ProcessID,SwapChainAddress,FrameTime,GPUBusy\n")
	for i := 0; i < 999; i++ {
		b.WriteString("game.exe,8,2,10,9.5\n")
	}
	b.WriteString("game.exe,8,2,110,10\ngame.exe,8,1,700,400\nother.exe,10,3,200,40\ngame.exe,8,2,NaN,0\n")
	s, err := readFrames(b.String())
	if err != nil {
		t.Fatal(err)
	}
	s.finish()
	if len(s.FrameMS) != 1000 || s.Stats[0].Max != 110 || s.Stats[0].P95 != 10 || s.Facts[0].Value != "99" || s.Facts[1].Value != "50 FPS" || s.Facts[2].Value != "9,1 FPS" || !has(s, watch, "Длинные кадры") {
		t.Fatal(s.Facts, s.Stats, s.Issues)
	}
}
func TestFrameDecimals(t *testing.T) {
	s, err := readFrames("Application;MsBetweenPresents\na;12,5\na;15,5\na;16,5")
	if err != nil || len(s.FrameMS) != 3 || s.FrameMS[0] != 12.5 {
		t.Fatal(err, s)
	}
}
func TestRejectMalformed(t *testing.T) {
	if _, err := readPulse("Пульс ПК\ninvalid\n1\n2\n3"); err == nil {
		t.Error("empty import")
	}
	if _, err := readFrames("FrameTime\n-12\nNaN\n0"); err == nil {
		t.Error("bad intervals")
	}
	if _, err := readFrames("Time,FPS\n1,0"); err == nil {
		t.Error("missing intervals")
	}
}
func TestMissingIsNotZero(t *testing.T) {
	s := &Session{Kind: "live", Samples: []Sample{{"1", map[string]float64{"core": 97}}, {"2", map[string]float64{"core": 98}}, {"3", map[string]float64{"core": 99}}, {"4", map[string]float64{"gpu": 0}}}}
	s.finish()
	if has(s, watch, "при запасе GPU") || len(s.values("gpu")) != 1 || s.Stats[0].N != 3 || s.Stats[0].Min != 97 {
		t.Fatal(s.Stats, s.Issues)
	}
}
func TestMinorSpike(t *testing.T) {
	s := &Session{Kind: "live"}
	for i := 0; i < 60; i++ {
		s.Samples = append(s.Samples, Sample{f("t%d", i), map[string]float64{"lat": 1, "dpc": .1}})
	}
	s.Samples[14].V["lat"] = 8
	s.finish()
	if len(s.Issues) != 1 || !has(s, note, "Короткий всплеск") || !strings.Contains(s.Issues[0].Proof, "t14") {
		t.Fatal(s.Issues)
	}
}
func TestConcurrentSymptoms(t *testing.T) {
	s := &Session{Kind: "live"}
	for i := 0; i < 10; i++ {
		s.Samples = append(s.Samples, Sample{"t", map[string]float64{"cpu": 80, "core": 98, "perf": 60, "gpu": 12, "ram": 94, "pages": 190, "lat": 44, "dpc": 8}})
	}
	s.finish()
	for _, p := range []string{"Нехватка ОЗУ", "Всплеск DPC", "Производительность ниже"} {
		if !has(s, check, p) {
			t.Error(p, s.Issues)
		}
	}
	if !has(s, watch, "при запасе GPU") {
		t.Fatal(s.Issues)
	}
}
func TestAggregation(t *testing.T) {
	raw := counters{
		"cpu": {"0": 27, "1": 91, "_Total": 59}, "avail": {"": 1024},
		"idle": {"0 C:": 75, "1 D:": 15, "_Total": 45}, "lat": {"0 C:": .005, "1 D:": .009},
		"engine":  {"pid_1_luid_0_eng_0_engtype_3D": 45, "pid_2_luid_0_eng_0_engtype_3D": 15, "pid_1_luid_0_eng_1_engtype_3D": 53, "pid_3_luid_0_eng_2_engtype_Copy": 100},
		"working": {"app": 1048576, "app#1": 2097152, "Idle": 1234}, "procCPU": {"app": 50, "app#1": 20, "Idle": 99},
		"rxErr": {"net": 4},
	}
	v := summarize(raw, 2048)
	if v["ram"] != 50 || v["cpu"] != 59 || v["core"] != 91 || v["disk"] != 85 || v["lat"] != 9 || v["gpu"] != 60 {
		t.Fatal(v)
	}
	tr := tracking{}
	tr.update(raw, 2, "1")
	tr.update(counters{"rxErr": {"net": 6}}, 2, "2")
	tr.update(counters{"rxErr": {"net": 0}}, 2, "3")
	s := &Session{}
	tr.complete(s)
	if tr.errors != 2 || len(s.Processes) != 1 || s.Processes[0].Count != 2 || s.Processes[0].CPU != 35 || s.Processes[0].PeakRAM != 3 || s.Processes[0].ION != 0 {
		t.Fatal(tr, s.Processes)
	}
}
func TestSensorMemory(t *testing.T) {
	b := make([]byte, 44+264+316)
	for off, n := range map[int]uint32{0: 0x53695748, 12: 1234, 20: 44, 24: 264, 28: 1, 32: 308, 36: 316, 40: 1, 308: 1} {
		binary.LittleEndian.PutUint32(b[off:], n)
	}
	copy(b[52:], "CPU [#0]")
	copy(b[320:], "CPU Package")
	binary.LittleEndian.PutUint64(b[592:], math.Float64bits(88.5))
	if hwInfo(b, 1235)["cTemp"] != 88.5 {
		t.Fatal("valid sensor not found")
	}
	if len(hwInfo(b, 1300)) != 0 || len(hwInfo(b[:500], 1234)) != 0 {
		t.Fatal("stale or partial")
	}
	copy(b[320:], "Core 0 Distance to TjMAX")
	if len(hwInfo(b, 1234)) != 0 {
		t.Fatal("distance interpreted as temperature")
	}
	binary.LittleEndian.PutUint32(b[36:], 0xffffffff)
	if len(hwInfo(b, 1234)) != 0 {
		t.Fatal("invalid offset")
	}
}
func TestEvents(t *testing.T) {
	s := &Session{Start: "2026-03-01 09:00:00", End: "2026-03-01 10:00:00", Events: []Event{
		{"Microsoft-Windows-WHEA-Logger", 17, 1, 3, "2026-03-01 09:23:54"}, {"disk", 7, 1, 2, "2026-02-28 11:11:01"}, {"Other", 41, 1, 3, "2026-02-27 21:00:00"},
	}}
	s.finish()
	if !has(s, urgent, "накопителю") || !has(s, check, "во время замера") || !has(s, note, "Other") || has(s, check, "завершение") {
		t.Fatal(s.Issues)
	}
}
func TestHTMLAndPrivacy(t *testing.T) {
	s := &Session{Kind: "live", CPU: "</script><img src=x onerror=alert(1)>", Samples: []Sample{{"</script>", map[string]float64{"cpu": 25}}}}
	gw, e := s.inventory([]byte(`[{"Kind":"route","Value":"192.0.2.1"},{"Kind":"smart","Key":"Test","Value":"ReadErrorsUncorrected","A":"1"}]`))
	if gw != "192.0.2.1" || e != nil || !has(s, urgent, "накопителя") {
		t.Fatal(gw, e)
	}
	s.finish()
	dir := t.TempDir()
	if err := writeReport(dir, s); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"Report.html", "Data.json", "Summary.txt"} {
		b, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil || len(b) == 0 || bytes.Contains(b, []byte("192.0.2.1")) {
			t.Fatal(name, err)
		}
		if name == "Report.html" && (bytes.Contains(b, []byte("<img src=x")) || bytes.Contains(b, []byte("ZgotmplZ")) || bytes.Count(b, []byte("</script>")) != 1) {
			t.Fatal("unsafe HTML")
		}
		if name == "Data.json" && !json.Valid(b) {
			t.Fatal("json")
		}
	}
}
func TestPowerShellPipeline(t *testing.T) {
	exe, err := exec.LookPath("pwsh")
	if err != nil {
		t.Skip("requires PowerShell 7 for fixture execution")
	}
	mocks, err := os.ReadFile("testdata/mocks.ps1")
	if err != nil {
		t.Fatal(err)
	}
	s := &Session{}
	for _, body := range []string{inventoryPS, eventsPS} {
		data, e := exec.Command(exe, "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", string(mocks)+"\n"+script(body)).Output()
		if e != nil {
			t.Fatal(e)
		}
		if bytes.Contains(data, []byte("PRIVATE MESSAGE")) {
			t.Fatal("event message leaked")
		}
		gateway, e := s.inventory(data)
		if e != nil {
			t.Fatal(e)
		}
		if body == inventoryPS && gateway != "192.0.2.1" {
			t.Fatal("gateway", gateway)
		}
	}
	s.finish()
	if len(s.Events) != 1 || s.Events[0].Count != 2 || s.Threads != 12 || s.TotalMB != 8192 || s.CPU != "Mock processor" {
		t.Fatal(s.Events, s.Facts)
	}
	for _, a := range []string{"Ошибки накопителя", "Аппаратное событие", "автозапуска", "Код устройства", "баз Defender", "Лимит CPU"} {
		if !strings.Contains(string(summary(s)), a) {
			t.Error(a)
		}
	}
}
func TestComponentPeaks(t *testing.T) {
	s := &Session{Kind: "live"}
	tr := tracking{}
	for i := 0; i < 30; i++ {
		x := .001
		if i == 5 {
			x = .011
		}
		raw := counters{"lat": {"0 C:": x, "1 D:": .002}, "cpu": {"0": 5, "1": 98, "_Total": 52}}
		when := f("t%d", i)
		tr.update(raw, 2, when)
		s.Samples = append(s.Samples, Sample{when, summarize(raw, 2048)})
	}
	tr.complete(s)
	s.finish()
	if len(s.Components) != 4 || !strings.Contains(string(summary(s)), "t5 · Диск 0 C:") || !strings.Contains(string(summary(s)), "t0 · CPU 1") {
		t.Fatal(s.Components, s.Issues)
	}
}
func TestProcessGrowth(t *testing.T) {
	tr := tracking{}
	s := &Session{}
	for i := 0; i < 120; i++ {
		tr.update(counters{"working": {"edit": float64(1024+4*i) * 1048576}, "procCPU": {"edit": 3}, "handles": {"edit": float64(100 + 2*i)}}, 4, "t")
	}
	tr.complete(s)
	s.finish()
	if !has(s, note, "рост числа дескрипторов") || !has(s, note, "рост памяти") {
		t.Fatal(s.Issues)
	}
}
func TestSmallFrameChanges(t *testing.T) {
	s, err := readFrames("FrameTime\n8\n8\n8\n11\n")
	if err != nil {
		t.Fatal(err)
	}
	s.finish()
	if !has(s, note, "Небольшие перепады") || len(s.Stats) != 1 || s.Stats[0].PeakTime != "0.035 с" {
		t.Fatal(s.Issues, s.Stats)
	}
}
