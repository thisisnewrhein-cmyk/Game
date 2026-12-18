package main

import (
	"bytes"
	_ "embed"
	"encoding/json"
	"fmt"
	"html/template"
	"math"
	"os"
	"path/filepath"
	"strings"
)

//go:embed report.html
var page string

type card struct{ Title, Value, Caption, Color, Points, Unit string }
type view struct {
	*Session
	Counts                    [4]int
	Series                    []Sample
	Missing                   int
	Levels                    []string
	Charts                    []card
	Headline, Duration, Scope string
}

func makeView(s *Session) view {
	d := view{Session: s, Levels: levels, Headline: "По доступным данным превышений нет", Duration: f("%d мин %02d с", s.Seconds/60, s.Seconds%60)}
	if s.Seconds < 1 {
		d.Duration = "Короткий снимок"
	}
	for _, i := range s.Issues {
		d.Counts[i.Level]++
	}
	for _, src := range s.Sources {
		if src.Status == "Нет данных" || src.Status == "Частично" {
			d.Missing++
		}
	}
	if s.Kind != "frames" {
		d.Series = s.Samples
	}
	switch {
	case d.Counts[urgent] > 0:
		d.Headline = "Сначала проверьте критичные события"
	case d.Counts[check] > 0:
		d.Headline = "Есть сигналы для проверки"
	case len(s.Stats) == 0 || (s.Kind == "live" && (len(s.values("cpu")) == 0 || len(s.values("disk")) == 0)):
		d.Headline = "Мало данных для оценки"
	case len(s.Issues) > 0:
		d.Headline = "Есть небольшие отклонения"
	}
	d.Scope = "Показаны максимумы. Для нескольких дисков, ядер и графических устройств учитывается наибольшее показание."
	if s.Kind == "pulse" {
		d.Scope = "Для нагрузки показаны минутные пики, для сети — отдельные пробы. Среднее по пикам не равно средней нагрузке."
	}
	if s.Kind == "frames" {
		d.Scope = "Показаны интервалы между кадрами одного потока. Низкие перцентили FPS рассчитаны по среднему времени самых длинных кадров."
	}
	colors := []string{"#3263ea", "#087e78", "#8d57cc", "#bd5719"}
	for _, group := range []Metric{{"cpu", "Процессор", "%"}, {"ram", "ОЗУ", "%"}, {"disk", "Диск", "%"}, {"gpu", "Графика", "%"}, {"lan", "Шлюз", "мс"}, {"wan", "1.1.1.1", "мс"}, {"cTemp", "CPU", "°C"}, {"gTemp", "GPU", "°C"}, {"frames", "Время кадра", "мс"}} {
		vals := s.values(group.Key)
		if len(vals) == 0 {
			continue
		}
		mx := 0.
		for _, x := range vals {
			mx = max(mx, x)
		}
		scale := max(1, mx)
		if group.Unit == "%" {
			scale = 100
		}
		var pts strings.Builder
		// Preserve isolated spikes while limiting the size of the offline chart.
		count := min(180, len(vals))
		for j := 0; j < count; j++ {
			peak := 0.
			for _, x := range vals[j*len(vals)/count : (j+1)*len(vals)/count] {
				peak = max(peak, x)
			}
			fmt.Fprintf(&pts, "%.2f,%.2f ", 200*float64(j)/float64(max(1, count-1)), 48-44*peak/scale)
		}
		if count == 1 {
			fmt.Fprintf(&pts, "200,%.2f", 48-44*mx/scale)
		}
		when := ""
		for _, st := range s.Stats {
			if st.Key == group.Key {
				when = st.PeakTime
			}
		}
		d.Charts = append(d.Charts, card{group.Name, num(mx), "Пик · " + when, colors[len(d.Charts)%4], pts.String(), group.Unit})
	}
	return d
}
func summary(s *Session) []byte {
	var b bytes.Buffer
	fmt.Fprintf(&b, "\ufeffPulseCheck %s · %s · %s\n%s\n%s\n\n", version, s.Mode, s.Date, s.CPU, makeView(s).Duration)
	if len(s.Issues) == 0 {
		fmt.Fprintln(&b, "В доступных данных правила не нашли отклонений. См. охват ниже.")
	}
	for _, i := range s.Issues {
		fmt.Fprintf(&b, "[%s · %s] %s\n%s\n%s\n\n", levels[i.Level], i.Area, i.Title, i.Proof, i.Action)
	}
	fmt.Fprintln(&b, "ПОКАЗАТЕЛИ   минимум / среднее / P95 / пик   ·   время пика")
	if s.Kind == "pulse" {
		fmt.Fprintln(&b, "Для нагрузки это статистика минутных пиков.")
	}
	for _, m := range s.Stats {
		fmt.Fprintf(&b, "%s (%s)  %s / %s / %s / %s  ·  %s  ·  N=%d\n", m.Title, m.Unit, num(m.Min), num(m.Mean), num(m.P95), num(m.Max), m.PeakTime, m.N)
	}
	fmt.Fprintln(&b, "\nСВЕДЕНИЯ")
	for _, m := range s.Facts {
		fmt.Fprintf(&b, "%s · %s — %s\n", m.Area, m.Name, m.Value)
	}
	fmt.Fprintln(&b, "\nОХВАТ")
	for _, x := range s.Sources {
		fmt.Fprintf(&b, "%s · %s · %s\n", x.Name, x.Status, x.Detail)
	}
	fmt.Fprintln(&b, "\nПороги эвристические. Совпадение событий не устанавливает причину. Непроверенные источники нельзя считать исправными.")
	return []byte(strings.ReplaceAll(b.String(), "\n", "\r\n"))
}
func writeReport(dir string, s *Session) error {
	write := func(name string, b []byte) error { return os.WriteFile(filepath.Join(dir, name), b, 0600) }
	if err := write("Summary.txt", summary(s)); err != nil {
		return err
	}
	report, err := template.New("report").Funcs(template.FuncMap{"num": num, "round": func(x float64) int { return int(math.Round(x)) }}).Parse(page)
	if err != nil {
		return err
	}
	var html bytes.Buffer
	if err = report.Execute(&html, makeView(s)); err != nil {
		return err
	}
	if err = write("Report.html", html.Bytes()); err != nil {
		return err
	}
	data, err := json.Marshal(s)
	if err != nil {
		return err
	}
	return write("Data.json", data)
}
