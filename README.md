# CPU Optimization Lab

Исследование и инструменты для повышения игровой производительности существующего процессора
(Xeon E5-2690 v3, Haswell-EP) без замены железа. Пример применения — ARK: Survival Ascended, но инструменты универсальные.

**Текущий этап: 2 — автоматическая диагностика только чтением.** Ничего в системе не меняется.

## Быстрый старт (домашний ПК)
1. Скачать `release/CPULab-2.0.zip`, распаковать.
2. (Рекомендуется) запустить HWiNFO64 → Sensors-only → включить «Shared Memory Support».
3. Запустить `START.bat` → подтвердить права администратора. Подробно — `ПРОЧТИ.txt` в архиве.
4. Результат на Рабочем столе: `CPULab-<дата>\CPULab-отчёт.html` и `CPULab-результаты-<дата>.zip`.

Сборка архива из исходников: `./build-package.sh` → `dist/CPULab-<версия>.zip`.

| Путь | Что это |
|---|---|
| `CPULab/` | Пакет: `START.bat`, `Run-CPULab.ps1` (этапы, контроль накладных расходов), `lib/CpuLab.cs` (топология, PDH, HWiNFO, пробы, анализ кадров), `lib/Report.ps1` (HTML-отчёт) |
| `docs/01-исследование.md` | Анализ технологий объединения ядер, патента Intel, турбо, планировщика, гипотезы |
| `docs/02-план-экспериментов.md` | Матрица режимов A–L (+M, V), протокол замеров, откат, риски — **выполняется только после разрешения** |
| `docs/03-аудит-BIOS.md` | Разбор аудита BIOS X99-QD4, проверки этапа 2, эксперименты BIOS Б1–Б5 |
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
