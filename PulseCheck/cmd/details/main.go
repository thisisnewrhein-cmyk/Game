// PulseCheck Details reads a fixed set of diagnostic records. It never
// evaluates pasted text, command-line input or user-supplied scripts.
package main

import (
	"bytes"
	"context"
	_ "embed"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
	"unicode/utf8"
)

//go:embed details.ps1
var script string

func collect(ctx context.Context, shell, source string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, shell, "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", source)
	out, err := cmd.Output()
	if ctx.Err() != nil {
		return nil, errors.New("Превышено время ожидания Windows PowerShell (90 с).")
	}
	if err != nil {
		return nil, errors.New("Не удалось выполнить диагностику в Windows PowerShell. Проверьте, доступна ли версия 5.1.")
	}
	out = bytes.TrimPrefix(out, []byte("\xef\xbb\xbf"))
	if !utf8.Valid(out) || !bytes.HasPrefix(out, []byte("PulseCheck / ")) || bytes.Count(out, []byte("=== ")) != 5 {
		return nil, errors.New("Не удалось получить пять разделов отчёта. Неполный вывод не сохранён.")
	}
	return out, nil
}

func save(out []byte, dirs ...string) (string, error) {
	for _, dir := range dirs {
		if dir == "" {
			continue
		}
		file, err := os.CreateTemp(dir, "PulseCheck-Details-"+time.Now().Format("20060102-150405")+"-*.txt")
		if err != nil {
			continue
		}
		_, err = file.Write(append([]byte("\xef\xbb\xbf"), out...))
		end := file.Close()
		if err == nil && end == nil {
			return file.Name(), nil
		}
		os.Remove(file.Name()) // only this incomplete, newly created report
	}
	return "", errors.New("Не удалось создать файл. Распакуйте программу в папку с правом записи.")
}

func run() error {
	shell, err := systemShell()
	if err != nil {
		return err
	}
	path, err := os.Executable()
	if err != nil {
		return err
	}
	home, _ := os.UserHomeDir()
	fmt.Println("PulseCheck Details   /   Проверка журналов и устройств")
	fmt.Println("Читаю записи за 14 дней. Настройки не изменяются. Подождите до 90 секунд…")
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	data, err := collect(ctx, shell, script)
	if err != nil {
		return err
	}
	name, err := save(data, filepath.Dir(path), home)
	if err != nil {
		return err
	}
	fmt.Println("\n" + strings.TrimSpace(string(data)))
	if bytes.Contains(data, []byte("Недоступно:")) {
		fmt.Println("\nЧасть источников недоступна. Остальные результаты сохранены.")
	}
	fmt.Printf("\nГотово. Расположение файла отчёта:\n%s\n", name)
	return nil
}
func main() {
	err := run()
	if err != nil {
		fmt.Println("Ошибка.", err)
	}
	fmt.Println("\nНажмите Enter, чтобы закрыть окно.")
	fmt.Scanln()
	if err != nil {
		os.Exit(1)
	}
}
