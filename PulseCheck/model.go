// PulseCheck. Missing measurements are absent map keys, not zeros.
package main

import (
	"fmt"
	"math"
	"sort"
	"strconv"
	"strings"
)

const version = "1.0"
const (
	urgent = iota
	check
	watch
	note
)

var levels = []string{"Срочно", "Проверить", "Наблюдать", "Деталь"}

type Issue struct {
	Level                      int
	Area, Title, Proof, Action string
}
type Source struct{ Name, Status, Detail string }
type Fact struct{ Area, Name, Value string }
type Event struct {
	Provider         string
	ID, Count, Level int
	Last             string
}
type Sample struct {
	Time string
	V    map[string]float64
}
type Process struct {
	Name                        string
	Count, N                    int
	CPU, Peak, RAM, IO, PeakRAM float64
	Handles, MaxHandles         int
	ION                         int
	FirstMB, LastMB             float64
	FirstHandles, LastHandles   int
	FirstCount, LastCount       int
	Seen                        string
}
type Statistic struct {
	Key, Title, Unit    string
	N                   int
	Min, Mean, P95, Max float64
	PeakTime            string
}
type Metric struct{ Key, Name, Unit string }

var metrics = []Metric{
	{"cpu", "Все процессоры", "%"}, {"core", "Самый занятый логический CPU", "%"}, {"queue", "Потоки в очереди CPU", ""},
	{"freq", "Частота по Windows", "МГц"}, {"perf", "Производительность от номинала", "%"},
	{"dpc", "DPC на самом занятом CPU", "%"}, {"isr", "Прерывания на одном CPU", "%"},
	{"ram", "Занято ОЗУ", "%"}, {"avail", "Свободно и доступно", "МиБ"}, {"commit", "Выделено от лимита", "%"},
	{"pages", "Прочитано страниц", "/с"}, {"pool", "Невыгружаемый пул", "МиБ"},
	{"disk", "Занятость диска", "%"}, {"lat", "Время операции", "мс"}, {"dq", "Очередь диска", ""},
	{"read", "Чтение", "МиБ/с"}, {"write", "Запись", "МиБ/с"},
	{"gpu", "GPU", "%"}, {"vram", "Видеопамять NVIDIA", "%"}, {"cTemp", "Температура CPU", "°C"},
	{"gTemp", "Температура GPU", "°C"}, {"power", "Мощность CPU", "Вт"}, {"effective", "Эффективная частота, макс.", "МГц"},
	{"throttle", "Термоограничение CPU", ""}, {"down", "Приём, пик интерфейса", "Мбит/с"}, {"up", "Отдача, пик интерфейса", "Мбит/с"},
	{"lan", "Шлюз", "мс"}, {"wan", "1.1.1.1", "мс"}, {"gap", "Интервал замера", "с"},
}

type Session struct {
	Version, Kind, Mode, Date, CPU string
	Seconds, Threads               int
	TotalMB                        float64
	Facts                          []Fact
	Sources                        []Source
	Samples                        []Sample
	FrameMS                        []float64 `json:",omitempty"`
	Last                           map[string]float64
	Processes                      []Process
	Events                         []Event
	Issues                         []Issue
	Stats                          []Statistic
	Activity                       map[string]string `json:",omitempty"`
	Start, End                     string
	Components                     []Component
}

func (s *Session) add(level int, area, title, proof, action string) {
	s.Issues = append(s.Issues, Issue{level, area, title, proof, action})
}
func (s *Session) fact(area, name, v string) {
	if strings.TrimSpace(v) != "" {
		s.Facts = append(s.Facts, Fact{area, name, v})
	}
}
func (s *Session) src(name, status, detail string) {
	s.Sources = append(s.Sources, Source{name, status, detail})
}
func (s *Session) values(k string) []float64 {
	if k == "frames" {
		return s.FrameMS
	}
	var out []float64
	for _, p := range s.Samples {
		if v, ok := p.V[k]; ok {
			out = append(out, v)
		}
	}
	return out
}
func quantile(sorted []float64, q float64) float64 {
	if len(sorted) == 0 {
		return 0
	}
	x := float64(len(sorted)-1) * q
	a, b := int(x), int(math.Ceil(x))
	return sorted[a] + (x-float64(a))*(sorted[b]-sorted[a])
}
func f(format string, a ...any) string { return fmt.Sprintf(format, a...) }
func num(v float64) string {
	if v != 0 && math.Abs(v) < 1 {
		return strings.ReplaceAll(strconv.FormatFloat(math.Round(v*1000)/1000, 'f', -1, 64), ".", ",")
	}
	return strings.ReplaceAll(strings.TrimSuffix(f("%.1f", v), ".0"), ".", ",")
}
func (s *Session) finish() {
	s.Version = version
	for _, m := range metrics {
		vals := s.values(m.Key)
		if len(vals) == 0 {
			continue
		}
		var sum float64
		for _, v := range vals {
			sum += v
		}
		sort.Float64s(vals)
		st := Statistic{m.Key, m.Name, m.Unit, len(vals), vals[0], sum / float64(len(vals)), quantile(vals, .95), vals[len(vals)-1], ""}
		for _, p := range s.Samples {
			if v, ok := p.V[m.Key]; ok && v == st.Max {
				st.PeakTime = p.Time
				break
			}
		}
		s.Stats = append(s.Stats, st)
	}
	if s.Kind != "frames" {
		s.analyzeLoad()
		s.minor()
		s.analyzeProcesses()
		s.analyzeNetwork()
		s.analyzeEvents()
	}
	sort.SliceStable(s.Issues, func(i, j int) bool { return s.Issues[i].Level < s.Issues[j].Level })
	sort.SliceStable(s.Processes, func(i, j int) bool { return s.Processes[i].PeakRAM > s.Processes[j].PeakRAM })
}
