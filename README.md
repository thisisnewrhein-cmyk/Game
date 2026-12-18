# CPU Optimization Lab

Исследование и инструменты для повышения игровой производительности существующего процессора
(Xeon E5-2690 v3, Haswell-EP) без замены железа. Пример применения — ARK: Survival Ascended, но инструменты универсальные.

**Текущий этап: 2.2 — исследование NUMA / P-state / планировщика.** Диагностика только чтением; обратимые профили схем питания и привязки — только по явному параметру, с журналом и откатом (`RESTORE.bat`).

## Самодиагностика Windows без смены профиля

[PulseCheck](PulseCheck/README.md) — отдельная переносимая утилита для Windows x64. Проверяет журналы, датчики и кратковременные отклонения, строит локальный отчёт. Принимает TXT «Пульс ПК» и CSV PresentMon. Для сборки ZIP выполните `bash PulseCheck/package.sh`. Утилита не запускает эксперименты CPULab.

## Быстрый старт (домашний ПК)
1. Скачать `release/CPULab-2.2.zip`, распаковать.
2. (Рекомендуется) запустить HWiNFO64 → Sensors-only → включить «Shared Memory Support».
3. Запустить `START.bat` → подтвердить права администратора. Подробно — `ПРОЧТИ.txt` в архиве.
4. Результат на Рабочем столе: `CPULab-<дата>\CPULab-отчёт.html` и `CPULab-результаты-<дата>.zip`.

Сборка архива из исходников: `./build-package.sh` → `dist/CPULab-<версия>.zip`.

| Путь | Что это |
|---|---|
| `CPULab/` | Пакет: `START.bat`, `Run-CPULab.ps1` (этапы), `lib/CpuLab.cs` (топология, PDH, HWiNFO, пробы, кадры), `lib/Numa.cs` (NUMA API, c2c, память по узлам, P-state, потоки, Ollama, affinity), `lib/Report.ps1`+`Report22.ps1` (HTML-отчёт) |
| `CPULab/Power-Plan.ps1`, `Affinity.ps1`, `RESTORE.bat` | Профили A–F (отдельные копии схем), привязка с учётом NUMA, откат по журналу (`lib/Changes.ps1`) |
| `CPULab/Compare-Results.ps1` | Сравнение профилей: среднее, 1 %/0,1 % Low, P95–P99.9, кадры >33/50/100 мс, Ollama; вердикт с учётом разброса |
| `docs/01-исследование.md` | Анализ технологий объединения ядер, патента Intel, турбо, планировщика, гипотезы |
| `docs/02-план-экспериментов.md` | Матрица режимов A–L (+M, V), протокол замеров, откат, риски — **выполняется только после разрешения** |
| `docs/03-аудит-BIOS.md` | Разбор аудита BIOS X99-QD4, проверки этапа 2, эксперименты BIOS Б1–Б5 |
| `docs/04-NUMA-исследование.md` | COD, кольцо, L3/CBo, snoop, планировщик, P-state; перепроверка первого прогона; матрица A–F; ETW; Ollama |
| `docs/05-восстановление.md` | Откат всех изменений CPULab (автоматически и вручную) |
| `diag/Probe-CpuLab.ps1` | Пробы без драйверов: реальная частота по числу активных ядер (Turbo/Unlock), задержка L1–ОЗУ, межъядерная задержка |
| `diag/Collect-Diagnostics.ps1` | Диагностика ПК (только чтение, без драйверов) → `diagnostics.json` |
| `lab/analyze_frametimes.py` | Метрики кадров PresentMon и сравнение режимов → JSON / CSV / HTML |

## Шаг 1. Диагностика (на ПК с Windows)

```powershell
# в простое (лучше от администратора — тогда доступно больше событий журнала)
powershell -ExecutionPolicy Bypass -File .\diag\Collect-Diagnostics.ps1

# в игре: зайдите в типичную сцену, затем (Alt+Tab) запустите и вернитесь в игру на 30 с
powershell -ExecutionPolicy Bypass -File .\diag\Collect-Diagnostics.ps1 -LoadSeconds 30
```
Результат: `Документы\CPULab\diag-<дата>\diagnostics.json`. Дополнительно — журнал HWiNFO64 (Sensors-only → Logging) за те же 30 с:
температуры, мощность пакета, флаги throttling, частота Uncore, тайминги памяти (этих данных без драйвера не получить).

Затем пробы (игра и тяжёлые программы закрыты, ~2 мин):

```powershell
powershell -ExecutionPolicy Bypass -File .\diag\Probe-CpuLab.ps1
```

## Шаг 2. Быстрая проверка главной гипотезы (тоже без изменений системы)

```
PresentMon.exe --process_name ArkAscended.exe --output_file A_01.csv --timed 130 --terminate_after_timed
python lab\analyze_frametimes.py A_01.csv --warmup 5 --tail 5 --out report\проверка
```
Колонка «GPUBusy/кадр»: ≥ 0,9 — упор в видеокарту (тогда проблема в настройках разрешения/апскейлера);
≤ 0,75 — кадр ограничен CPU-потоком или синхронизацией.

## Тесты анализатора

```
cd lab && python -m unittest discover -s tests
```
