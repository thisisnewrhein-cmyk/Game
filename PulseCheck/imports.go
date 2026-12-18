package main

import (
	"encoding/csv"
	"errors"

	"io"
	"math"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

func number(a string) (float64, bool) {
	v, e := strconv.ParseFloat(strings.ReplaceAll(strings.TrimSpace(a), ",", "."), 64)
	return v, e == nil && v >= 0 && v < 1e12 && !math.IsNaN(v)
}
func val(a string) float64 { v, _ := number(a); return v }
func integer(a string) int { return int(val(a)) }
func readPulse(raw string) (*Session, error) {
	lines := strings.Split(strings.TrimSpace(strings.TrimPrefix(raw, "\ufeff")), "\n")
	if len(lines) < 5 || !strings.HasPrefix(lines[0], "Пульс ПК") {
		return nil, errors.New("нужен TXT «Пульс ПК» в UTF-8 или CSV PresentMon")
	}
	_, stamp, _ := strings.Cut(lines[0], "/")
	s := &Session{Kind: "pulse", Mode: "Импорт «Пульс ПК»", Date: strings.TrimSpace(stamp), Last: map[string]float64{}}
	s.CPU = strings.TrimSpace(strings.SplitN(lines[1], "/", 2)[0])
	match := func(re string) []string { return regexp.MustCompile(re).FindStringSubmatch(raw) }
	if m := match(`логических процессоров +(\d+)`); m != nil {
		s.Threads = integer(m[1])
	}
	if m := match(`Доступно ОЗУ (\d+) МиБ из (\d+) МиБ`); m != nil {
		s.TotalMB = val(m[2])
		s.fact("Память", "Доступно", m[1]+" из "+m[2]+" МиБ")
	}
	if m := match(`на системном диске (\d+) ГиБ из (\d+) ГиБ`); m != nil {
		s.space("Системный диск", val(m[1]), val(m[2]))
	}
	if m := match(`Последний замер +ЦП (\d+)%.*?ОЗУ (\d+)%.*?Диск (\d+)%.*?GPU (\d+)%.*?Пик потока (\d+)%`); m != nil {
		for i, k := range []string{"cpu", "ram", "disk", "gpu", "core"} {
			s.Last[k] = val(m[i+1])
		}
		s.fact("Нагрузка", "Последний замер", f("CPU %s%% · поток %s%% · ОЗУ %s%% · диск %s%% · GPU %s%%", m[1], m[5], m[2], m[3], m[4]))
	}
	if m := match(`Отклик диска (.+?)\s*\r?\n`); m != nil {
		s.fact("Накопители", "Моментальный замер", m[1])
	}
	if m := match(`MTU (\d+) +Ошибки за интервал (\d+) +Отброшено (\d+)`); m != nil {
		s.fact("Сеть", "Интерфейс", f("MTU %s · ошибки %s · отброшено %s", m[1], m[2], m[3]))
		s.interfaceCheck(integer(m[1]), integer(m[2]), integer(m[3]))
	}
	if m := match(`Скорость линии (.+?)\s*\r?\n`); m != nil {
		s.fact("Сеть", "Линия", m[1])
	}
	proc := regexp.MustCompile(`^(.+?)\s+\[\d+\]\s+ЦП (\d+)%\s+ОЗУ (\d+) МиБ\s+Ввод-вывод ([\d,.]+) МиБ/с`)
	peak := regexp.MustCompile(`^(\d{4}\s+\d\d\.\d\d)\s+(\d\d:\d\d:\d\d)\s+(\d+)%\s+(\d+)%\s+(\d+)%\s+(\d+)%`)
	ping := regexp.MustCompile(`^\d\d\.\d\d\s+(\d\d:\d\d:\d\d)\s+(\d+|—)(?: мс)?\s+(\d+|—)(?: мс)?$`)
	groups := map[string]*Process{}
	nProc := 0
	var first, last time.Time
	var probes []Sample
	for _, line := range lines {
		line = strings.TrimSpace(line)
		if m := proc.FindStringSubmatch(line); m != nil {
			key := strings.ToLower(m[1])
			p := groups[key]
			if p == nil {
				p = &Process{Name: m[1], N: 1, ION: 1}
				groups[key] = p
			}
			p.Count++
			nProc++
			p.CPU += val(m[2])
			p.RAM += val(m[3])
			p.IO += val(m[4])
			p.Peak = p.CPU
			p.PeakRAM = p.RAM
		} else if m := peak.FindStringSubmatch(line); m != nil {
			d, err := time.Parse("2006 02.01 15:04:05", strings.Join(strings.Fields(m[1]), " ")+" "+m[2])
			if err != nil {
				continue
			}
			if first.IsZero() {
				first = d
			}
			last = d
			s.Samples = append(s.Samples, Sample{m[2], map[string]float64{"cpu": val(m[3]), "ram": val(m[4]), "disk": val(m[5]), "gpu": val(m[6])}})
		} else if m := ping.FindStringSubmatch(line); m != nil {
			v := map[string]float64{}
			for i, k := range []string{"lan", "wan"} {
				if x, ok := number(m[i+2]); ok {
					v[k] = x
				} else {
					v[k+"Miss"] = 1
				}
			}
			probes = append(probes, Sample{m[1], v})
		}
	}
	if len(s.Samples) == 0 && len(s.Last) == 0 && nProc == 0 {
		return nil, errors.New("в файле «Пульс ПК» не распознаны показатели")
	}
	if !first.IsZero() {
		if end, err := time.Parse("2006 02.01 15:04:05", strings.Join(strings.Fields(s.Date), " ")); err == nil && end.After(last) {
			last = end
			s.Date = end.Format("02.01.2006 · 15:04:05")
		}
		s.Seconds = int(last.Sub(first).Seconds())
	}
	if len(s.Samples) == 0 && len(s.Last) > 0 {
		s.Samples = []Sample{{"Последний", s.Last}}
	}
	for _, p := range groups {
		s.Processes = append(s.Processes, *p)
	}
	s.src("Пульс ПК", "Есть", f("Строк нагрузки — %d · процессов — %d · сетевых проб — %d. Пики за минуту не отражают среднюю нагрузку.", len(s.Samples), nProc, len(probes)))
	s.Samples = append(s.Samples, probes...)
	s.src("Windows и датчики", "Нет данных", "В TXT нет журналов Windows, SMART, частот, температур, модели GPU и времён кадров. Для них нужен новый замер.")
	if s.Seconds < 300 {
		s.add(note, "Замер", "Короткое наблюдение", f("По меткам времени собрано %d с. Одновременность минутных пиков не установлена.", s.Seconds), "Повторите 15-минутную запись во время обычной игры, отметьте время подвисания.")
	}
	return s, nil
}

func readFrames(raw string) (*Session, error) {
	raw = strings.TrimPrefix(raw, "\ufeff")
	head := strings.SplitN(raw, "\n", 2)[0]
	r := csv.NewReader(strings.NewReader(raw))
	r.FieldsPerRecord = -1
	if strings.Count(head, ";") > strings.Count(head, ",") {
		r.Comma = ';'
	}
	headers, err := r.Read()
	if err != nil {
		return nil, err
	}
	get := func(keys ...string) int {
		for _, key := range keys {
			for i, x := range headers {
				if strings.EqualFold(strings.TrimSpace(x), key) {
					return i
				}
			}
		}
		return -1
	}
	ft, gpu, app, pid, swap := get("FrameTime", "MsBetweenPresents"), get("GPUBusy", "MsGPUActive", "MsGPUBusy"), get("Application", "ProcessName"), get("ProcessID"), get("SwapChainAddress")
	if ft < 0 {
		return nil, errors.New("в CSV нет FrameTime или MsBetweenPresents (PresentMon)")
	}
	type stream struct {
		name        string
		times, busy []float64
	}
	groups := map[string]*stream{}
	var main *stream
	bad := 0
	for n := 0; ; n++ {
		row, err := r.Read()
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, err
		}
		if n >= 2000000 {
			return nil, errors.New("разделите CSV на части до 2 млн кадров")
		}
		field := func(i int) string {
			if i < 0 || i >= len(row) {
				return ""
			}
			return row[i]
		}
		v, ok := number(field(ft))
		if !ok || v <= 0 || v > 3600000 {
			bad++
			continue
		}
		name := filepath.Base(strings.ReplaceAll(field(app), "\\", "/"))
		if name == "." {
			name = "Один поток"
		}
		id := name + "\x00" + field(pid) + "\x00" + field(swap)
		a := groups[id]
		if a == nil {
			if len(groups) > 10000 {
				return nil, errors.New("слишком много потоков в CSV")
			}
			a = &stream{name: name}
			groups[id] = a
		}
		a.times = append(a.times, v)
		if x, ok := number(field(gpu)); ok {
			a.busy = append(a.busy, x)
		}
		if main == nil || len(a.times) > len(main.times) {
			main = a
		}
	}
	if main == nil || len(main.times) < 3 {
		return nil, errors.New("в CSV недостаточно положительных интервалов кадров")
	}
	s := &Session{Kind: "frames", Mode: "Кадры PresentMon", Date: "Импорт CSV", CPU: main.name, FrameMS: main.times}
	times := main.times
	n := len(times)
	sorted := append([]float64(nil), times...)
	sort.Float64s(sorted)
	median := quantile(sorted, .5)
	slow := 0
	minor := 0
	firstMinor := ""
	maxTime := ""
	long := 0
	sum := 0.
	for _, t := range times {
		sum += t
		if t > median*2 {
			slow++
		} else if t >= median*1.35 && t-median >= 3 && t < 50 {
			minor++
			if firstMinor == "" {
				firstMinor = f("%.3f с", sum/1000)
			}
		}
		if t == sorted[n-1] && maxTime == "" {
			maxTime = f("%.3f с", sum/1000)
		}
		if t >= 50 {
			long++
		}

	}
	s.Seconds = int(math.Round(sum / 1000))
	s.Stats = append(s.Stats, Statistic{"frames", "Время кадра", "мс", n, sorted[0], sum / float64(n), quantile(sorted, .95), sorted[n-1], maxTime})
	low := func(p float64) float64 {
		count := max(1, int(float64(n)*p))
		m := 0.
		for _, x := range sorted[n-count:] {
			m += x
		}
		return 1000 * float64(count) / m
	}
	s.fact("Кадры", "Средний FPS", num(float64(n)*1000/sum))
	for i, x := range []int{100, 1000} {
		if n >= x {
			s.fact("Кадры", []string{"1% Low", "0,1% Low"}[i], num(low(1/float64(x)))+" FPS")
		}
	}
	s.fact("Кадры", "Медиана / P99 / P99,9", f("%s / %s / %s мс", num(median), num(quantile(sorted, .99)), num(quantile(sorted, .999))))
	s.fact("Кадры", "Длинные кадры", f("Более 2× медианы — %d. От 50 мс — %d", slow, long))
	if minor > 0 {
		s.add(note, "Кадры", "Небольшие перепады времени кадра", f("%d интервалов на 35–100%% и хотя бы на 3 мс длиннее медианы, но короче 50 мс. Первый — %s.", minor, firstMinor), "Проверьте, заметны ли перепады на мониторе, и сравните повторный проход с тем же лимитом FPS.")
	}
	if slow > 0 || long > 0 {
		level := watch
		if slow*100 >= n || long*100 >= n {
			level = check
		}
		s.add(level, "Кадры", "Длинные кадры", f("%d из %d длиннее двойной медианы, %d от 50 мс. Максимум %s мс на отметке %s.", slow, n, long, num(sorted[n-1]), maxTime), "Сравните ту же сцену после прогрева шейдеров. Уберите из замера меню и загрузку.")
	}
	if n < 1000 || sum < 60000 {
		s.add(note, "Кадры", "Короткая выборка", f("%d интервалов за %s с", n, num(sum/1000)), "Для оценки редких просадок запишите ещё 2–3 минуты.")
	}
	if len(main.busy)*2 >= n {
		sort.Float64s(main.busy)
		ratio := quantile(main.busy, .5) / median
		s.fact("Кадры", "GPU Busy / время кадра", num(ratio*100)+"% по медианам")
		if ratio >= .90 && ratio <= 1.1 {
			s.add(watch, "GPU", "GPU занят почти весь кадр", f("Медианы GPU Busy и времени кадра дают %s%%.", num(ratio*100)), "Снизьте разрешение на один шаг и повторите запись с тем же лимитом FPS.")
		}
	}
	if len(groups) > 1 {
		s.add(note, "Кадры", "Несколько потоков вывода", f("Выбран самый длинный по числу кадров из %d, %s.", len(groups), main.name), "Проверьте выбранное приложение. Для точного сравнения запишите целевой процесс отдельно.")
	}
	s.src("PresentMon", "Есть", f("%d интервалов выбранного потока, пропущено некорректных строк во всём файле — %d. Время относительно начала выборки.", n, bad))
	return s, nil
}
