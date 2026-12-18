package main

import (
	"bufio"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"
	"unicode/utf8"
)

func readInput(path string) (*Session, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	const limit = 128 << 20
	raw, err := io.ReadAll(io.LimitReader(file, limit+1))
	if err != nil {
		return nil, err
	}
	if len(raw) > limit {
		return nil, errors.New("лимит файла 128 МиБ")
	}
	if !utf8.Valid(raw) {
		return nil, errors.New("сохраните файл в UTF-8")
	}
	if strings.EqualFold(filepath.Ext(path), ".csv") {
		return readFrames(string(raw))
	}
	return readPulse(string(raw))
}
func createOutput(parent string) (string, error) {
	var bases []string
	if parent != "" {
		bases = []string{parent}
	} else {
		if exe, err := os.Executable(); err == nil {
			bases = append(bases, filepath.Dir(exe))
		}
		if home, err := os.UserHomeDir(); err == nil {
			bases = append(bases, filepath.Join(home, "PulseCheck"))
		}
	}
	for _, base := range bases {
		base, err := filepath.Abs(base)
		if err != nil {
			continue
		}
		if err = os.MkdirAll(base, 0700); err != nil {
			continue
		}
		dir, err := os.MkdirTemp(base, "PulseCheck-"+time.Now().Format("20060102-150405")+"-")
		if err == nil {
			return dir, nil
		}
	}
	return "", errors.New("не удалось создать папку отчёта. Выберите доступную папку через -out")
}
func run(in *bufio.Reader, interactive bool) (string, error) {
	seconds := flag.Int("seconds", 120, "длительность наблюдения, 5–3600 секунд")
	network := flag.Bool("ping", false, "разрешить ICMP к шлюзу и 1.1.1.1 каждые 5 замеров")
	out := flag.String("out", "", "родительская папка для нового отчёта")
	flag.Parse()
	if flag.NArg() > 1 {
		return "", errors.New("перетащите один TXT или CSV за раз")
	}
	var s *Session
	var err error
	if flag.NArg() == 1 {
		s, err = readInput(flag.Arg(0))
	} else {
		if interactive {
			fmt.Println(`
  ДИАГНОСТИКА ПК  /  только чтение

  1   Быстро      2 минуты · без сетевых проб
  2   Подробно   15 минут · без сетевых проб
  3   Игра + сеть 15 минут · ICMP к шлюзу и 1.1.1.1

  Отчёт сохраняется локально. Ничего не исправляется автоматически.
  Для импорта перетащите TXT «Пульс ПК» или CSV PresentMon на EXE.`)
			fmt.Print("\n  Выберите 1–3 (Enter — подробно)   ")
			answer, _ := in.ReadString('\n')
			switch strings.TrimSpace(answer) {
			case "1":
				*seconds = 120
			case "", "2":
				*seconds = 900
			case "3":
				*seconds = 900
				*network = true
			default:
				return "", errors.New("ожидалось 1, 2 или 3")
			}
		}
		if *seconds < 5 || *seconds > 3600 {
			return "", errors.New("выберите от 5 до 3600 секунд")
		}
		s, err = collectLocal(*seconds, *network)
	}
	if err != nil {
		return "", err
	}
	s.finish()
	dir, err := createOutput(*out)
	if err != nil {
		return "", err
	}
	if err = writeReport(dir, s); err != nil {
		return "", err
	}
	fmt.Printf("\n  Наблюдений и замечаний: %d. Папка отчёта:\n  %s\n", len(s.Issues), dir)
	return filepath.Join(dir, "Report.html"), nil
}
func main() {
	fmt.Println("\n  PulseCheck  /  " + version + "     CPU Optimization Lab")
	in := bufio.NewReader(os.Stdin)
	interactive := runtime.GOOS == "windows" && (len(os.Args) == 1 || len(os.Args) == 2 && !strings.HasPrefix(os.Args[1], "-"))
	path, err := run(in, interactive)
	if err != nil {
		fmt.Println("\n  Ошибка:", err)
	}
	if interactive {
		if err == nil {
			fmt.Println("  Enter — открыть Report.html, 0 — выход.")
		} else {
			fmt.Println("  Enter — выход.")
		}
		input, e := in.ReadString('\n')
		if e == nil && err == nil && strings.TrimSpace(input) == "" {
			openReport(path)
		}
	}
	if err != nil {
		os.Exit(1)
	}
}
