package main

import (
	"sort"
	"strings"
)

type Component struct {
	Key, Device, Caption, Unit string
	N                          int
	Mean, Peak                 float64
	When                       string
}
type componentKey struct{ metric, device string }
type components map[componentKey]Component

func (c components) sample(raw counters, when string) {
	for _, r := range []struct{ counter, key, prefix, caption, unit string }{
		{"cpu", "core", "CPU ", "Загрузка", "%"}, {"dpc", "dpc", "CPU ", "DPC", "%"}, {"isr", "isr", "CPU ", "Прерывания", "%"},
		{"idle", "disk", "Диск ", "Занятость", "%"}, {"lat", "lat", "Диск ", "Отклик", "мс"}, {"dq", "dq", "Диск ", "Очередь", ""},
	} {
		for id, v := range raw[r.counter] {
			if strings.HasSuffix(strings.ToLower(id), "_total") {
				continue
			}
			switch r.key {
			case "disk":
				v = max(0, 100-v)
			case "lat":
				v *= 1000
			case "core":
				v = min(100, v)
			}
			k := componentKey{r.key, id}
			p := c[k]
			if p.N == 0 {
				p = Component{Key: r.key, Device: r.prefix + id, Caption: r.caption, Unit: r.unit}
			}
			if p.N == 0 || v > p.Peak {
				p.Peak, p.When = v, when
			}
			p.Mean += v
			p.N++
			c[k] = p
		}
	}
}
func (c components) complete(s *Session) {
	for _, p := range c {
		p.Mean /= float64(p.N)
		s.Components = append(s.Components, p)
	}
	sort.Slice(s.Components, func(i, j int) bool {
		a, b := s.Components[i], s.Components[j]
		if a.Key != b.Key {
			return a.Key < b.Key
		}
		if a.Peak != b.Peak {
			return a.Peak > b.Peak
		}
		return a.Device < b.Device
	})
}
func (s *Session) location(key, when string, x float64) string {
	for _, p := range s.Components {
		if p.Key == key && p.When == when && p.Peak == x {
			return when + " · " + p.Device
		}
	}
	return when
}
