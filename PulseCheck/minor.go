package main

import (
	"math"
	"sort"
)

// Compare a short spike to the host's own median and median absolute
// deviation. Floors avoid reporting counter noise on an otherwise idle PC.
func (s *Session) minor() {
	if s.Kind != "live" {
		return
	}
	for _, r := range []struct {
		key, area, name, action string
		delta, upper            float64
	}{
		{"lat", "Накопители", "отклик диска", "Сравните с чтением данных и очередью диска. Разовое обращение к спящему диску может оказаться нормой.", 5, 20},
		{"isr", "Драйверы", "прерывания", "Проверьте, совпадает ли всплеск со щелчком звука или подключением USB.", .8, 3},
		{"dpc", "Драйверы", "отложенные вызовы", "Проверьте, есть ли звуковой или сетевой сбой в эту секунду.", 1.5, 5},
		{"pages", "Память", "ввод страниц", "Сравните со временем запуска приложений. Загрузка файлов тоже учитывается.", 128, 512},
		{"gap", "Замер", "интервал измерений", "Возможна задержка самого сборщика. Сверьте с ощущаемой паузой.", .18, 1.75},
		{"lan", "Сеть", "задержка до шлюза", "Сравните с проводным подключением и проверьте, повторяется ли в простое.", 4, 10000},
		{"wan", "Сеть", "внешняя задержка", "Сравните с пингом игрового сервера в ту же секунду.", 12, 10000},
	} {
		a := s.values(r.key)
		if len(a) < 20 {
			continue
		}
		sort.Float64s(a)
		med := quantile(a, .5)
		peak := a[len(a)-1]
		if peak >= r.upper || peak-med < r.delta {
			continue
		}
		if r.key == "lan" && peak-a[0] >= 10 || r.key == "wan" && peak-a[0] >= 30 {
			continue
		}
		for i, v := range a {
			a[i] = math.Abs(v - med)
		}
		sort.Float64s(a)
		cutoff := med + max(r.delta, 6*quantile(a, .5))
		hits := 0
		when := ""
		for _, pt := range s.Samples {
			if x, ok := pt.V[r.key]; ok && x >= cutoff {
				hits++
				if x == peak && when == "" {
					when = pt.Time
				}
			}
		}
		if hits == 0 || hits*10 > len(a) {
			continue
		}
		unit := ""
		for _, m := range metrics {
			if m.Key == r.key {
				unit = m.Unit
			}
		}
		s.add(note, r.area, "Короткий всплеск · "+r.name,
			f("Медиана %s %s, максимум %s %s в %s. Выше локального порога %s %s — %d из %d.", num(med), unit, num(peak), unit, s.location(r.key, when, peak), num(cutoff), unit, hits, len(a)), r.action)
	}
}
