package main

import (
	"sort"
	"strings"
)

func (s *Session) space(drive string, free, total float64) {
	if total <= 0 || free > total || free < 0 {
		return
	}
	pct := free * 100 / total
	s.fact("Накопители", drive, f("Свободно %s из %s ГиБ · %s%%", num(free), num(total), num(pct)))
	if pct < 15 || free < 5 {
		sev := watch
		if free < 5 || pct < 5 && free < 30 {
			sev = check
		}
		if free < 1 && total >= 10 {
			sev = urgent
		}
		s.add(sev, "Накопители", "Мало места · "+drive, f("Осталось %s%% (%s ГиБ).", num(pct), num(free)), "Проверьте раздел «Память» в параметрах Windows и размер предстоящих обновлений. Если места хватает, процент сам по себе не доказывает проблему со скоростью.")
	}
}
func (s *Session) interfaceCheck(mtu, errCount, dropped int) {
	if mtu > 9000 {
		s.add(note, "Сеть", "Необычный MTU", f("MTU %d байт. Возможен виртуальный адаптер.", mtu), "Сверьте физический адаптер и активный маршрут. Не подбирайте MTU по скорости виртуального интерфейса.")
	}
	if errCount+dropped > 0 {
		s.add(check, "Сеть", "Счётчики ошибок или сбросов", f("Ошибок %d · отброшено %d за интервал.", errCount, dropped), "Повторите без фоновой загрузки. Уточните, на каком адаптере растут счётчики, проверьте кабель или качество Wi-Fi.")
	}
}

type trigger struct {
	key, area, title string
	threshold        float64
	reason           string
}

var triggers = []trigger{
	{"cpu", "Процессор", "Высокая общая нагрузка", 90, "Сверьте время с активностью процессов. На коротком старте программы это ожидаемо."},
	{"core", "Процессор", "Загрузка отдельного потока", 95, "При просадке FPS сравните график GPU и лимит кадров. Логический CPU на пике ещё не доказывает ограничение игры процессором."},
	{"dpc", "Драйверы", "Всплеск DPC", 5, "Проверьте, повторяется ли при звуковых щелчках или подключении устройств. Для поиска драйвера нужна трассировка WPR. Это доля времени, а не задержка в мкс."},
	{"isr", "Драйверы", "Время обработки прерываний", 3, "Сравните замер с подключёнными и отключёнными необязательными USB-устройствами. Проверьте драйверы аудио и сети."},
	{"ram", "Память", "Высокая занятость ОЗУ", 85, "Сопоставьте доступную память, ввод страниц и рабочие наборы. Оставьте автоматическое управление файлом подкачки."},
	{"commit", "Память", "Приближение к лимиту выделения", 85, "Проверьте объём выделенной памяти в диспетчере задач и запас места под файл подкачки."},
	{"pages", "Память", "Всплеск чтения страниц", 512, "Сравните со свободной ОЗУ и задержкой диска. Чтение отображённых файлов тоже входит в счётчик."},
	{"disk", "Накопители", "Накопитель почти всё время занят", 95, "Сравните с задержкой операций и временем загрузки игры. Быстрое копирование тоже даёт высокий процент."},
	{"lat", "Накопители", "Медленные операции диска", 20, "Сопоставьте с очередью и событиями 129/153. Единичное пробуждение HDD может дать высокий отклик."},
	{"dq", "Накопители", "Очередь операций диска", 4, "Сверьте с задержкой. У быстрого NVMe несколько параллельных операций допустимы."},
	{"gpu", "GPU", "Высокая загрузка GPU", 95, "При стабильном FPS это ожидаемо. При рывках повторите ту же сцену с меньшим разрешением."},
	{"vram", "GPU", "Видеопамять близка к заполнению", 90, "Снизьте качество текстур на один шаг и повторите сцену. Зарезервированная память не всегда активно используется."},
	{"cTemp", "Температуры", "Высокая температура CPU", 85, "Сверьте с пределами конкретной модели и флагом thermal throttling. Проверьте охлаждение и обороты вентилятора."},
	{"gTemp", "Температуры", "Высокая температура GPU", 83, "Сверьте с температурным лимитом именно этой модели, проверьте обдув. Одно значение не доказывает перегрев."},
	{"throttle", "Температуры", "Датчик сообщает о термоограничении CPU", 1, "Прекратите тяжёлую нагрузку при повторении. Проверьте охлаждение и температурный предел CPU в HWiNFO."},
	{"gap", "Замер", "Пропуск в записи", 1.75, "Пауза могла возникнуть при сне, задержке сборщика или зависании. Сопоставьте метку с журналом событий."},
}

func (s *Session) analyzeLoad() {
	list := append([]trigger{}, triggers...)
	if s.Threads > 0 {
		list = append(list, trigger{"queue", "Процессор", "Потоки ожидают исполнения", float64(s.Threads), "Сравните с общей загрузкой CPU. Короткая очередь возможна при старте приложения."})
	}
	for _, r := range list {
		for _, st := range s.Stats {
			if st.Key != r.key || st.Max < r.threshold {
				continue
			}
			hits, streak, longest := 0, 0, 0
			for _, p := range s.Samples {
				if x, ok := p.V[r.key]; ok && x >= r.threshold {
					hits++
					streak++
					longest = max(longest, streak)
				} else {
					streak = 0
				}
			}
			level := note
			if hits >= 2 {
				level = watch
			}
			if longest >= 5 || hits >= 5 && hits*10 >= st.N {
				level = check
			}
			if r.key == "gpu" || r.key == "cpu" || r.key == "core" || r.key == "dq" || r.key == "pages" || r.key == "disk" {
				level = max(level, watch)
			}
			if r.key == "throttle" {
				level = check
			}
			if r.key == "commit" && st.Max >= 98 {
				level = check
			}
			s.add(level, r.area, r.title, f("Пик %s %s в %s. Порог %s %s достигнут в %d из %d замеров, подряд до %d.", num(st.Max), st.Unit, s.location(r.key, st.PeakTime, st.Max), num(r.threshold), st.Unit, hits, st.N, longest), r.reason)
		}
	}
	if s.Kind == "pulse" {
		return
	}
	var low, combo, mem int
	for _, p := range s.Samples {
		v := p.V
		if gpu, ok := v["gpu"]; ok && gpu < 75 && v["core"] >= 95 {
			combo++
		}
		if perf, ok := v["perf"]; ok && perf < 80 && v["cpu"] >= 75 {
			low++
		}
		if v["pages"] > 100 && v["ram"] >= 90 && v["lat"] >= 20 {
			mem++
		}
	}
	if combo >= 3 {
		s.add(watch, "Процессор", "Пик CPU при запасе GPU", f("В %d точках поток занят ≥95%% при GPU <75%%.", combo), "Проверьте лимит FPS и сравните одну сцену при двух разрешениях. Счётчик CPU общий для всех программ.")
	}
	if low >= 3 {
		s.add(check, "Процессор", "Производительность ниже номинала под нагрузкой", f("В %d точках CPU занят ≥75%% при производительности ниже 80%% от номинала.", low), "Проверьте питание, температуру, ограничения мощности и эффективные частоты в HWiNFO.")
	}
	if mem > 0 {
		s.add(check, "Память", "Нехватка ОЗУ могла повлиять на задержки", f("В %d точках одновременно ОЗУ ≥90%%, ввод страниц >100/с и отклик диска ≥20 мс.", mem), "Повторите ту же операцию после закрытия ненужных программ, сопоставьте время задержек.")
	}
	if p := s.values("pool"); len(p) >= 120 && p[len(p)-1] > p[0]+256 && p[len(p)-1] > p[0]*1.3 {
		s.add(watch, "Память", "Рост невыгружаемого пула", f("С %s до %s МиБ.", num(p[0]), num(p[len(p)-1])), "Проверьте, уменьшается ли объём после снятия нагрузки. Для проверки утечки нужна более длинная серия.")
	}
}
func (s *Session) analyzeProcesses() {
	var tunnels, overlay []string
	sort.Slice(s.Processes, func(i, j int) bool { return s.Processes[i].Name < s.Processes[j].Name })
	for _, p := range s.Processes {
		name := strings.ToLower(strings.TrimSuffix(strings.ToLower(p.Name), ".exe"))
		switch name {
		case "sing-box", "xray", "premium_vpn", "mozillavpn", "mozilla vpn", "amneziavpn-service", "turbo_vpn-service", "openvpn", "wireguard", "v2ray", "nekoray", "hiddify":
			tunnels = append(tunnels, p.Name)
		case "nvidia overlay", "gameoverlayui64", "gameoverlayui", "overlay64", "gamebar", "rtss":
			overlay = append(overlay, p.Name)
		}
		if p.PeakRAM >= 4096 && p.Count >= 3 {
			s.add(note, "Программы", p.Name+" · большой рабочий набор", f("До %s ГиБ суммарно, максимум %d процессов. Общие страницы могут учитываться повторно.", num(p.PeakRAM/1024), p.Count), "Сравните тот же сценарий без лишних вкладок или экземпляров. Сам объём не доказывает нехватку ОЗУ.")
		}
		if p.IO >= 10 {
			s.add(note, "Программы", p.Name+" · активный ввод-вывод", f("%s МиБ/с в среднем по доступным точкам (%d). Включает сеть и файлы.", num(p.IO), p.ION), "Сверьте с передачей данных и очередью диска. Это не скорость записи на SSD.")
		}
		if p.N >= 120 && p.FirstCount == p.LastCount && p.FirstCount == p.Count {
			if p.LastMB > p.FirstMB+256 && p.LastMB > 1.3*p.FirstMB {
				s.add(note, "Программы", p.Name+" · рост памяти за замер", f("Рабочий набор с %s до %s МиБ при одинаковом числе экземпляров.", num(p.FirstMB), num(p.LastMB)), "Понаблюдайте в простое после завершения операции. Кэширование и смена процессов могут объяснить рост.")
			}
			if p.LastHandles > p.FirstHandles+200 && p.LastHandles > p.FirstHandles*2 && p.FirstHandles > 0 {
				s.add(note, "Программы", p.Name+" · рост числа дескрипторов", f("С %d до %d за время присутствия группы.", p.FirstHandles, p.LastHandles), "Повторите без открытия новых окон. Устойчивый рост требует проверки, одно сравнение не подтверждает утечку.")
			}
		}
		if p.MaxHandles >= 10000 {
			s.add(note, "Программы", p.Name+" · много дескрипторов", f("До %d в группе.", p.MaxHandles), "Проверьте динамику при неизменной нагрузке. Одно число не доказывает утечку.")
		}
		if p.N >= 60 && p.RAM > 0 && p.PeakRAM-p.RAM > 1024 {
			s.add(note, "Программы", p.Name+" · изменчивый расход памяти", f("Среднее %s МиБ, пик %s МиБ.", num(p.RAM), num(p.PeakRAM)), "Сверьте с открытием новых окон и загрузкой уровней. Сравните с периодом простоя.")
		}
		switch name {
		case "msmpeng", "nissrv", "nvdisplay.container", "sing-box", "xray", "searchindexer", "tiworker", "onedrive", "fdm", "chrome", "steamwebhelper", "discord", "nvidia overlay":
			if p.CPU >= 3 || p.Peak >= 12 {
				action := "Сравните в той же сцене без необязательной фоновой работы. Не завершайте системные службы."
				if name == "msmpeng" || name == "nissrv" {
					action = "Сверьте время с проверкой Microsoft Defender. Повторите после её окончания, не отключая защиту."
				}
				proof := f("Среднее %s%% CPU, пик %s%% в %s.", num(p.CPU), num(p.Peak), p.Seen)
				if p.N == 1 {
					proof = f("%s%% CPU в одном снимке. Длительность неизвестна.", num(p.CPU))
				}
				s.add(note, "Программы", p.Name+" · фоновая нагрузка", proof, action)
			}
		}
	}
	if len(tunnels) > 1 {
		s.add(watch, "Сеть", "Несколько компонентов VPN или прокси", strings.Join(tunnels, ", ")+". Часть процессов может принадлежать одному клиенту.", "Проверьте активный маршрут. Если допустимо, сравните задержку в одной игре с одним нужным клиентом и без него. Наличие служб не означает одновременную передачу.")
	}
	if len(overlay) > 0 {
		s.add(note, "Программы", "Обнаружены игровые оверлеи", strings.Join(overlay, ", ")+". Наличие процесса не подтверждает запись видео.", "Если есть рывки, по очереди сравните 1% Low с отключёнными в приложениях оверлеями.")
	}
}
func (s *Session) analyzeNetwork() {
	for _, k := range []string{"lan", "wan"} {
		v := s.values(k)
		miss := len(s.values(k + "Miss"))
		label := "Шлюз"
		if k == "wan" {
			label = "1.1.1.1"
		}
		if miss > 0 {
			s.add(watch, "Сеть", label+" · пробы без ответа", f("%d из %d проб не дали ответа.", miss, len(v)+miss), "ICMP может фильтроваться. Сравните со статистикой потерь самой игры.")
		}
		if len(v) < 2 {
			continue
		}
		sort.Float64s(v)
		diff := v[len(v)-1] - v[0]
		if k == "wan" && v[0] == 0 {
			s.add(note, "Сеть", "Нулевой ответ от внешнего адреса", "Внешний ICMP показал 0 мс. Возможны округление и ответ прокси.", "Проверяйте задержку также в самой игре. Нулевое значение не доказывает мгновенный маршрут.")
		}
		limit := 30.
		if k == "lan" {
			limit = 10
		}
		if diff >= limit || v[len(v)-1] > 150 {
			level := watch
			if diff >= 50 && len(v) >= 5 {
				level = check
			}
			when := ""
			for _, p := range s.Samples {
				if p.V[k] == v[len(v)-1] {
					when = p.Time
					break
				}
			}
			s.add(level, "Сеть", label+" · нестабильная задержка", f("От %s до %s мс за %d ответов. Пик в %s.", num(v[0]), num(v[len(v)-1]), len(v), when), "Сравните с физическим подключением по кабелю и пингом сервера игры в тот же момент. ICMP и FPS измеряют разные вещи.")
		}
	}
}
