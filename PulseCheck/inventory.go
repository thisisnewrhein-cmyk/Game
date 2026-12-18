package main

import (
	_ "embed"
	"encoding/json"
	"sort"
	"strings"
)

//go:embed inventory.ps1
var inventoryPS string

//go:embed queries.ps1
var commonPS string

//go:embed events.ps1
var eventsPS string

func script(body string) string {
	return commonPS + "\n" + body + "\n" + `[Console]::Write((ConvertTo-Json -InputObject $rows.ToArray() -Depth 3 -Compress))`
}

type row struct{ Kind, Area, Key, Value, A, B string }

// Gateway is deliberately not stored in the report.
func (s *Session) inventory(data []byte) (string, error) {
	var rows []row
	if err := json.Unmarshal(data, &rows); err != nil {
		return "", err
	}
	var gateway string
	rates := map[string]bool{}
	for _, r := range rows {
		a, k, v := r.Area, r.Key, r.Value
		n := integer(v)
		switch r.Kind {
		case "source":
			s.src(a, k, v)
		case "route":
			gateway = v
		case "event":
			s.Events = append(s.Events, Event{a, integer(k), n, integer(r.A), r.B})
		case "cpu":
			s.CPU = v
			s.Threads += integer(r.B)
			s.fact(a, k, v+" · ядер "+r.A+" · потоков "+r.B)
		case "volume":
			s.space(k, val(v), val(r.A))
		case "ram":
			s.TotalMB = val(v)
			s.fact(a, k, v)
		case "dimm":
			label := v + " ГиБ"
			if integer(r.A) > 0 {
				rates[r.A] = true
				label += " · настроено " + r.A
			}
			if integer(r.B) > 0 {
				label += " · Speed " + r.B
			}
			s.fact(a, "Модуль "+k, label)
			if integer(r.A) > 0 && integer(r.A) < integer(r.B) {
				s.add(note, a, "Частота модуля · "+k, "Настроено "+r.A+", поле Speed — "+r.B+". Источник SMBIOS.", "Сверьте с возможностями контроллера и остальных модулей. Более низкое значение может быть штатным.")
			}
		case "disk":
			s.fact(a, k, f("%s · %s · %s ГиБ", v, r.A, r.B))
			switch strings.ToLower(v) {
			case "warning", "unhealthy", "2", "1":
				sev := check
				if v == "Unhealthy" || v == "2" {
					sev = urgent
				}
				s.add(sev, a, "Статус накопителя · "+k, v, "Сначала сохраните важные файлы на другом носителе. Проверьте диагностику производителя и события диска.")
			case "healthy", "0":
			default:
				s.add(note, a, "Статус диска не определён", k+" · "+v, "Уточните состояние через утилиту производителя. За RAID или USB часть данных может быть скрыта.")
			}
		case "smart":
			label := map[string]string{"Temperature": "температура, °C", "Wear": "износ, %", "ReadErrorsUncorrected": "неисправленные ошибки чтения", "WriteErrorsUncorrected": "неисправленные ошибки записи", "PowerOnHours": "часы работы", "ReadLatencyMax": "макс. чтение, мс", "WriteLatencyMax": "макс. запись, мс"}[v]
			x, ok := number(r.A)
			if !ok || label == "" || v == "Temperature" && (x <= 0 || x > 125) || v == "Wear" && x > 100 {
				continue
			}
			s.fact(a, k+" · "+label, num(x))
			proof := label + " — " + num(x) + ". Источник Windows Storage."
			switch {
			case strings.Contains(v, "Uncorrected") && x > 0:
				s.add(urgent, a, "Ошибки накопителя · "+k, proof, "Сделайте резервную копию. Сверьте сырые показатели с диагностикой производителя. Счётчик может относиться к прошлому.")
			case v == "Temperature" && x >= 55:
				s.add(watch, a, "Нагрев · "+k, proof, "Проверьте указанный производителем допустимый диапазон и обдув при длительном копировании.")
			case v == "Wear" && x >= 80:
				s.add(check, a, "Износ · "+k, proof, "Сверьте значение с ресурсом SSD в программе производителя и проверьте резервные копии.")
			case strings.Contains(v, "LatencyMax") && x >= 1000:
				s.add(watch, a, "Большая историческая задержка · "+k, proof, "Время события неизвестно. Проверьте свежие ошибки диска и задержки в новой записи.")
			}
		case "cpuMax", "cpuBoost":
			source := "от сети"
			if k == "DC" {
				source = "от батареи"
			}
			if r.Kind == "cpuMax" {
				s.fact(a, "Максимум CPU "+source, v+"%")
				if k == "AC" && n < 100 {
					s.add(watch, a, "Лимит CPU в схеме питания", "При работе от сети максимум "+v+"%.", "Сверьте с выбранным режимом и частотой под нагрузкой. Значение ниже 100% на части платформ ограничивает Turbo Boost.")
				}
			} else {
				s.fact(a, "Режим ускорения "+source, "Индекс "+v)
				if k == "AC" && n == 0 {
					s.add(note, a, "Ускорение CPU отключено в схеме", "Режим Boost от сети — 0.", "Сверьте с желаемым профилем. Сравните измеренную частоту под нагрузкой с номиналом.")
				}
			}
		case "device":
			sev := check
			action := "В диспетчере устройств посмотрите свойства и журнал устройства. Уточните совместимость драйвера с моделью."
			if n == 22 || n == 45 {
				sev = note
				action = "Устройство может быть отключено намеренно или отсоединено. Если это ожидаемо, ничего не меняйте."
			}
			s.add(sev, a, "Код устройства "+v, "Класс "+k+" · ConfigManagerErrorCode "+v, action)
		default:
			s.fact(a, k, v)
			switch {
			case r.Kind == "uptime" && n >= 168:
				s.add(note, a, "Длительная сессия", v+" ч с загрузки Windows.", "При накоплении проблем сравните с обычной перезагрузкой после сохранения работы.")
			case r.Kind == "battery" && n > 0 && n < 80:
				s.add(watch, a, "Снижение ёмкости батареи", v+"% от проектной ёмкости.", "Сравните со штатной диагностикой батареи. Показатель зависит от калибровки.")
			case r.Kind == "signature" && n >= 7 && n < 65535:
				s.add(check, a, "Возраст баз Defender", v+" дней.", "Проверьте обновления защиты через «Безопасность Windows».")
			case r.Kind == "patch" && integer(r.A) > 60:
				s.add(watch, a, "Давняя запись в QFE", "Последнее видимое исправление — "+v+". QFE отражает только часть обновлений.", "Проверьте историю Центра обновления Windows.")
			case r.Kind == "mtu":
				s.interfaceCheck(n, 0, 0)
			case r.Kind == "page" && v == "0":
				s.add(watch, a, "Не найден активный файл подкачки", "Win32_PageFileUsage не вернул записей.", "Проверьте параметры виртуальной памяти и лимит выделения. При необходимости используйте автоматическое управление.")
			case r.Kind == "reboot" && v == "Да":
				s.add(watch, a, "Windows ожидает перезагрузки", "Обнаружен флаг обслуживания или обновлений.", "Сохраните работу, завершите обновления и сравните показатели после перезагрузки.")
			case r.Kind == "startup" && n >= 15:
				s.add(note, a, "Много записей автозапуска", v+" записей WMI. Не все обязательно включены.", "В диспетчере задач проверьте влияние на запуск. Сначала оцените необязательные приложения.")
			case r.Kind == "log" && n > 3000:
				s.add(note, a, "Журнал "+k+" ограничен", "Проанализированы последние 3000 предупреждений и ошибок.", "Более ранние события могут отсутствовать в этом отчёте.")
			}
		}
	}
	if len(rates) > 1 {
		s.add(watch, "Память", "Различаются настроенные скорости DIMM", "SMBIOS сообщает несколько значений ConfiguredClockSpeed.", "Сверьте показания с BIOS. Из этих значений нельзя определить число работающих каналов.")
	}
	return gateway, nil
}

func (s *Session) analyzeEvents() {
	sort.SliceStable(s.Events, func(i, j int) bool { return s.Events[i].Last > s.Events[j].Last })
	for _, e := range s.Events {
		p := strings.ToLower(e.Provider)
		id := e.ID
		sev, area, title, action := note, "Журналы", "События "+e.Provider, "Откройте просмотр событий Windows по указанному источнику, коду и времени. Сопоставьте с симптомом."
		switch {
		case strings.Contains(p, "whea-logger"):
			area = "Оборудование"
			title = "Аппаратное событие WHEA"
			sev = check
			if id == 18 || id == 46 || e.Level <= 2 {
				sev = urgent
			}
			action = "Посмотрите тип и компонент в тексте WHEA. Сохраните данные, проверьте штатные частоты и охлаждение. Исправленная ошибка сама по себе не доказывает поломку."
		case p == "disk" && (id == 7 || id == 51 || id == 153 || id == 157 || id == 11), strings.Contains(p, "ntfs") && (id == 55 || id == 98 || id == 140), id == 129 && (strings.Contains(p, "stor") || strings.Contains(p, "iastor")):
			area = "Накопители"
			title = "Сбой пути к накопителю"
			sev = check
			if id == 7 || id == 55 {
				sev = urgent
			}
			action = "Сохраните данные. Проверьте, какой диск указан в событии, его состояние, кабель, питание и контроллер. Не запускайте исправление файловой системы до копии."
		case p == "display" && id == 4101, p == "nvlddmkm", p == "amdwddmg":
			area = "GPU"
			title = "Событие графического драйвера"
			sev = check
			action = "Сверьте с чёрным экраном или вылетом в это время. Запишите версию драйвера и проверьте температуру GPU."
		case strings.HasSuffix(p, "kernel-power") && id == 41, p == "eventlog" && id == 6008, p == "microsoft-windows-wer-systemerrorreporting" && id == 1001:
			area = "Система"
			title = "Нештатное завершение работы"
			sev = check
			action = "Проверьте, был ли принудительный сброс, остановка с кодом или потеря питания. Записи 41 и 6008 могут описывать одно выключение."
		case strings.HasSuffix(p, "kernel-processor-power") && id == 37:
			area = "Процессор"
			title = "Ограничение скорости прошивкой"
			sev = check
			action = "Сопоставьте с температурой и доступной мощностью под нагрузкой. Не меняйте BIOS по одному событию."
		case p == "application hang" && id == 1002, p == "application error" && id == 1000, p == ".net runtime" && id == 1026:
			area = "Программы"
			title = "Зависание или сбой приложения"
			sev = watch
			if e.Count >= 3 {
				sev = check
			}
			action = "Откройте монитор стабильности Windows (perfmon /rel) и найдите приложение по времени. Содержание события не копируется."
		case p == "microsoft-windows-resource-exhaustion-detector" && id == 2004:
			area = "Память"
			title = "Исчерпание виртуальной памяти"
			sev = check
			action = "Проверьте лимит выделения, файл подкачки и расход памяти в момент сбоя."
		case p == "microsoft-windows-dns-client" && id == 1014:
			area = "Сеть"
			title = "Тайм-аут разрешения имени"
			sev = watch
			action = "Сопоставьте со сменой сети, VPN и доступностью DNS в тот момент."
		case p == "service control manager" && (id == 7000 || id == 7009 || id == 7011 || id == 7031 || id == 7034):
			title = "Служба не запустилась или завершилась"
			sev = watch
		case e.Level == 1:
			sev = check
		case e.Level == 2 || e.Count >= 10:
			sev = watch
		}
		if s.Start != "" && e.Last >= s.Start && e.Last <= s.End {
			title += " · во время замера"
		}
		s.add(sev, area, title, f("%s · ID %d · %d событий за период до 14 дней · последнее %s.", e.Provider, id, e.Count, e.Last), action)
	}
}
