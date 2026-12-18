package main

import (
	"bytes"
	"encoding/binary"
	"math"
	"strconv"
	"strings"
)

type counters map[string]map[string]float64

func maximum(v map[string]float64, k string, x float64) {
	if prev, ok := v[k]; !ok || x > prev {
		v[k] = x
	}
}
func summarize(raw counters, totalMB float64) map[string]float64 {
	v := map[string]float64{}
	for _, k := range []string{"queue", "perf", "freq", "avail", "pages", "pool", "commit", "read", "write"} {
		if x, ok := raw[k][""]; ok {
			if k == "pool" || k == "read" || k == "write" {
				x /= 1048576
			}
			v[k] = x
		}
	}
	if x, ok := v["avail"]; ok && totalMB > 0 && x <= totalMB {
		v["ram"] = 100 * (totalMB - x) / totalMB
	}
	for _, k := range []string{"cpu", "dpc", "isr", "idle", "lat", "dq", "down", "up"} {
		for name, x := range raw[k] {
			if strings.HasSuffix(strings.ToLower(name), "_total") {
				if name == "_Total" && k == "cpu" {
					v["cpu"] = min(100, x)
				}
				continue
			}
			switch k {
			case "cpu":
				maximum(v, "core", min(100, x))
			case "idle":
				maximum(v, "disk", max(0, 100-x))
			case "lat":
				maximum(v, k, 1000*x)
			case "down", "up":
				maximum(v, k, 8*x/1e6)
			default:
				maximum(v, k, x)
			}
		}
	}
	// A GPU engine is shared between processes. Never sum different engines.
	engines := map[string]float64{}
	for instance, x := range raw["engine"] {
		_, id, ok := strings.Cut(strings.ToLower(instance), "_luid_")
		if ok && strings.Contains(id, "_engtype_3d") {
			engines[id] += x
		}
	}
	for _, load := range engines {
		maximum(v, "gpu", min(load, 100))
	}
	return v
}
func procs(raw counters, threads int) map[string]Process {
	cur := map[string]Process{}
	for instance, mb := range raw["working"] {
		name := instance
		if ix := strings.LastIndex(name, "#"); ix > 0 {
			if _, e := strconv.Atoi(name[ix+1:]); e == nil {
				name = name[:ix]
			}
		}
		if name == "_Total" || name == "Idle" || threads < 1 {
			continue
		}
		cpu, ok := raw["procCPU"][instance]
		if !ok {
			continue
		}
		key := strings.ToLower(name)
		p := cur[key]
		p.Name = name
		p.Count++
		p.RAM += mb / 1048576
		p.CPU += cpu / float64(threads)
		if x, ok := raw["io"][instance]; ok {
			p.IO += x / 1048576
			p.ION++
		}
		p.Handles += int(raw["handles"][instance])
		cur[key] = p
	}
	return cur
}

type tracking struct {
	apps          map[string]Process
	components    components
	previous      counters
	errors, drops int
	activity      map[string]string
}

func (t *tracking) update(raw counters, threads int, when string) {
	if t.apps == nil {
		t.apps = map[string]Process{}
		t.components = components{}
		t.activity = map[string]string{}
	}
	t.components.sample(raw, when)
	var top, ioTop Process
	for k, cur := range procs(raw, threads) {
		if cur.CPU > top.CPU {
			top = cur
		}
		if cur.IO > ioTop.IO {
			ioTop = cur
		}
		p := t.apps[k]
		p.Name = cur.Name
		p.Count = max(p.Count, cur.Count)
		p.N++
		p.RAM += cur.RAM
		p.CPU += cur.CPU
		if cur.ION > 0 {
			p.IO += cur.IO
			p.ION++
		}
		if p.N == 1 {
			p.FirstMB = cur.RAM
			p.FirstCount = cur.Count
			p.FirstHandles = cur.Handles
		}
		p.LastMB = cur.RAM
		p.LastCount = cur.Count
		p.LastHandles = cur.Handles
		if cur.CPU > p.Peak || p.N == 1 {
			p.Peak = cur.CPU
			p.Seen = when
		}
		p.PeakRAM = max(p.PeakRAM, cur.RAM)
		p.MaxHandles = max(p.MaxHandles, cur.Handles)
		t.apps[k] = p
	}
	if top.CPU > 0 {
		t.activity[when] = f("CPU · %s %s%%", top.Name, num(top.CPU))
	}
	if ioTop.IO >= .1 {
		t.activity[when] += f("   Ввод-вывод · %s %s МиБ/с", ioTop.Name, num(ioTop.IO))
	}
	for _, k := range []string{"rxErr", "txErr", "rxDrop", "txDrop"} {
		for id, x := range raw[k] {
			if prev, ok := t.previous[k][id]; ok && x > prev {
				if strings.HasSuffix(k, "Err") {
					t.errors += int(x - prev)
				} else {
					t.drops += int(x - prev)
				}
			}
		}
	}
	t.previous = raw
}
func (t *tracking) complete(s *Session) {
	t.components.complete(s)
	s.Activity = t.activity
	for _, p := range t.apps {
		p.RAM /= float64(p.N)
		p.CPU /= float64(p.N)
		if p.ION > 0 {
			p.IO /= float64(p.ION)
		}
		s.Processes = append(s.Processes, p)
	}
	if len(t.previous["rxErr"]) > 0 || len(t.previous["txErr"]) > 0 {
		s.fact("Сеть", "Прирост по интерфейсам", f("Ошибок %d · отброшено %d (включая виртуальные)", t.errors, t.drops))
	}
	s.interfaceCheck(0, t.errors, t.drops)
}

func hwString(b []byte) string {
	if i := bytes.IndexByte(b, 0); i >= 0 {
		b = b[:i]
	}
	return strings.TrimSpace(strings.ToLower(string(b)))
}

// HWiNFO Shared Memory v2, packed layout used by CPULab. Validate offsets
// against the mapped size, even if a writer has only partly updated the header.
func hwInfo(b []byte, now int64) map[string]float64 {
	v := map[string]float64{}
	if len(b) < 44 {
		return v
	}
	u := func(i int) int { return int(binary.LittleEndian.Uint32(b[i:])) }
	if u(0) != 0x53695748 && u(0) != 0x48576953 {
		return v
	}
	ts := int64(binary.LittleEndian.Uint64(b[12:]))
	if ts < now-60 || ts > now+5 {
		return v
	}
	so, ss, sn, ro, rs, rn := u(20), u(24), u(28), u(32), u(36), u(40)
	if so < 44 || ro < 44 || ss < 264 || rs < 292 || sn > 4096 || rn > 32768 || so+sn*ss > len(b) || ro+rn*rs > len(b) {
		return v
	}
	for i := 0; i < rn; i++ {
		pos := ro + rs*i
		idx := u(pos + 4)
		if idx >= sn {
			continue
		}
		origin := hwString(b[so+idx*ss+8 : so+idx*ss+136])
		label := hwString(b[pos+12 : pos+140])
		unit := hwString(b[pos+268 : pos+284])
		x := math.Float64frombits(binary.LittleEndian.Uint64(b[pos+284:]))
		if math.IsNaN(x) || math.IsInf(x, 0) || x < 0 {
			continue
		}
		cpu := strings.Contains(origin, "cpu")
		switch {
		case cpu && u(pos) == 1 && x > 0 && x < 130 && (strings.Contains(label, "cpu package") || strings.Contains(label, "core max") || strings.Contains(label, "tctl/tdie") || (strings.HasPrefix(label, "core ") && !strings.Contains(label, "distance"))):
			maximum(v, "cTemp", x)
		case strings.Contains(origin, "gpu") && u(pos) == 1 && label == "gpu temperature" && x > 0 && x < 130:
			maximum(v, "gTemp", x)
		case cpu && strings.Contains(label, "thermal throttling") && x <= 1:
			maximum(v, "throttle", x)
		case cpu && strings.Contains(label, "cpu package power") && unit == "w" && x < 2500:
			maximum(v, "power", x)
		case cpu && strings.Contains(label, "effective clock") && unit == "mhz" && x < 15000:
			maximum(v, "effective", x)
		}
	}
	return v
}
