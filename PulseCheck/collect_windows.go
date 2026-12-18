//go:build windows && amd64

package main

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

func openReport(path string) {
	file, _ := syscall.UTF16PtrFromString(path)
	show := systemLib("shell32.dll").NewProc("ShellExecuteW")
	if show.Find() == nil {
		show.Call(0, 0, uintptr(unsafe.Pointer(file)), 0, 0, 1)
	}
}
func memStatus() (float64, float64) {
	var b struct {
		Length, Load                                           uint32
		Total, Avail, Page, Free, Virtual, Remaining, Extended uint64
	}
	b.Length = uint32(unsafe.Sizeof(b))
	if ok, _, _ := kernel.NewProc("GlobalMemoryStatusEx").Call(uintptr(unsafe.Pointer(&b))); ok == 0 {
		return 0, 0
	}
	return float64(b.Total) / 1048576, float64(b.Avail) / 1048576
}
func collectLocal(seconds int, network bool) (*Session, error) {
	s := &Session{Kind: "live", Mode: "Диагностика Windows", Date: time.Now().Format("02.01.2006 · 15:04:05")}
	fmt.Println("  1/3  Windows, накопители и устройства…")
	gw := s.queryWindows("Инвентаризация Windows", inventoryPS)
	if s.Threads == 0 {
		s.Threads = runtime.NumCPU()
	}
	total, _ := memStatus()
	if total > 0 {
		s.TotalMB = total
	}
	if network && gw == "" {
		s.src("Шлюз", "Нет данных", "Не найден маршрут IPv4 на физическом адаптере.")
	}
	if network {
		s.src("ICMP", "Есть", "Проба раз в пять точек, тайм-аут 350 мс. Пропущенные ответы учитываются отдельно.")
	}
	if !network {
		s.src("ICMP", "Пропущено", "Локальный режим. К внешним адресам нет запросов.")
	}
	nv := nvInit()
	if nv != nil {
		defer nv.shutdown.Call()
	}
	q := newQuery()
	defer q.close()
	if len(q.h) == 0 {
		s.src("Счётчики Windows", "Нет данных", "PDH не вернул счётчиков. Проверьте доступ в системном мониторе perfmon.")
	}
	t := tracking{}
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, os.Interrupt)
	defer signal.Stop(signals)
	fmt.Printf("  2/3  Наблюдение · %d с. Пользуйтесь ПК как обычно.\n       Ctrl+C завершит замер досрочно с сохранением.\n", seconds)
	initialCPU := cpuTimes()
	start := time.Now()
	s.Start = start.Format("2006-01-02 15:04:05")
	prev := start
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	readKeys := map[string]bool{}
	foundHW := false
loop:
	for {
		select {
		case <-signals:
			break loop
		case <-ticker.C:
		}
		now := time.Now()
		when := now.Format("15:04:05")
		raw := q.read()
		for k, values := range raw {
			if len(values) > 0 {
				readKeys[k] = true
			}
		}
		v := summarize(raw, s.TotalMB)
		if _, ok := v["cpu"]; !ok {
			current := cpuTimes()
			if initialCPU.total != 0 && current.total > initialCPU.total && current.idle >= initialCPU.idle {
				v["cpu"] = max(0, 100-100*float64(current.idle-initialCPU.idle)/float64(current.total-initialCPU.total))
			}
			initialCPU = current
		} else {
			initialCPU = times{}
		}
		if _, ok := v["ram"]; !ok {
			if total, avail := memStatus(); total > 0 {
				v["ram"] = 100 * (total - avail) / total
				v["avail"] = avail
			}
		}
		t.update(raw, s.Threads, when)
		v["gap"] = now.Sub(prev).Seconds()
		prev = now
		hw := readHW()
		if len(hw) > 0 {
			foundHW = true
		}
		for k, x := range hw {
			v[k] = x
		}
		nv.sample(v)
		i := len(s.Samples)
		if network && i%5 == 0 {
			for _, probe := range []struct{ k, addr string }{{"lan", gw}, {"wan", "1.1.1.1"}} {
				if probe.addr == "" {
					continue
				}
				if ms, ok := ping(probe.addr); ok {
					v[probe.k] = ms
				} else {
					v[probe.k+"Miss"] = 1
				}
			}
		}
		s.Samples = append(s.Samples, Sample{when, v})
		elapsed := int(now.Sub(start).Round(time.Second) / time.Second)
		fmt.Printf("\r       %3d%%   %d / %d с   ", min(100, elapsed*100/seconds), elapsed, seconds)
		if elapsed >= seconds {
			break
		}
	}
	fmt.Println("\n  3/3  Журналы, проверка отклонений и подготовка отчёта…")
	s.Seconds = int(time.Since(start).Round(time.Second) / time.Second)
	s.End = time.Now().Format("2006-01-02 15:04:05")
	s.queryWindows("Журналы Windows", eventsPS)
	t.complete(s)
	if s.Seconds < seconds {
		s.add(note, "Замер", "Наблюдение остановлено досрочно", f("Собрано %d из %d с.", s.Seconds, seconds), "Для оценки редких событий запишите полную сессию.")
	}
	for _, group := range []struct{ name, keys string }{
		{"CPU и прерывания", "cpu queue dpc isr perf freq"}, {"Память", "avail pages pool commit"},
		{"Диски", "lat idle dq read write"}, {"Процессы", "working procCPU io handles"},
		{"Сеть", "down up rxErr txErr rxDrop txDrop"}, {"GPU Windows", "engine"},
	} {
		var missing []string
		keys := strings.Fields(group.keys)
		for _, k := range keys {
			if !readKeys[k] {
				missing = append(missing, paths[k])
			}
		}
		status, detail := "Есть", f("Счётчиков PDH — %d из %d", len(keys)-len(missing), len(keys))
		if len(missing) > 0 {
			status = "Частично"
			detail += ". Нет: " + strings.Join(missing, ", ")
		}
		if len(missing) == len(keys) {
			status = "Нет данных"
		}
		s.src(group.name, status, detail)
	}
	if nv != nil && len(nv.devices) > 0 {
		s.src("NVIDIA NVML", "Есть", f("Устройств — %d. Доступные показания приведены в таблице.", len(nv.devices)))
	} else {
		s.src("NVIDIA NVML", "Нет данных", "Не обнаружена совместимая библиотека драйвера или видеокарта NVIDIA.")
	}
	if foundHW {
		s.src("HWiNFO", "Есть", "Получены доступные значения Shared Memory v2.")
	} else {
		s.src("HWiNFO", "Нет данных", "Необязательно. Запустите HWiNFO64 Sensors-only и разрешите Shared Memory Support перед записью.")
	}
	if len(s.values("cTemp")) == 0 {
		s.src("Температура CPU", "Нет данных", "Отсутствует подходящий датчик. Перегрев не исключён.")
	}
	if len(s.values("gTemp")) == 0 {
		s.src("Температура GPU", "Нет данных", "Нет показаний доступного датчика.")
	}
	s.src("Время кадра", "Пропущено", "Для анализа FPS перетащите CSV PresentMon на PulseCheck.exe. Этот замер не подключается к игре.")
	return s, nil
}

func (s *Session) queryWindows(section, body string) string {
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	ps := filepath.Join(systemPath(), "WindowsPowerShell", "v1.0", "powershell.exe")
	cmd := exec.CommandContext(ctx, ps, "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script(body))
	var gw string
	data, err := cmd.Output()
	if err == nil {
		gw, err = s.inventory(data)
	}
	if err != nil {
		why := "Нет ответа Windows PowerShell. Проверьте доступность CIM и журналов."
		if ctx.Err() != nil {
			why = "Лимит ожидания 90 с. Проверьте состояние WMI и журналов."
		}
		s.src(section, "Нет данных", why)
		fmt.Println("       Раздел недоступен, остальные данные сохранятся.")
	}
	return gw
}

type times struct{ total, idle uint64 }

func cpuTimes() times {
	var idle, kernelTime, user uint64
	r, _, _ := kernel.NewProc("GetSystemTimes").Call(uintptr(unsafe.Pointer(&idle)), uintptr(unsafe.Pointer(&kernelTime)), uintptr(unsafe.Pointer(&user)))
	if r == 0 {
		return times{}
	}
	return times{kernelTime + user, idle}
}
