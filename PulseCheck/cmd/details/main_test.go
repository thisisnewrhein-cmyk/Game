package main

import (
	"bytes"
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func fixture(t *testing.T, mock string) []byte {
	t.Helper()
	pwsh, err := exec.LookPath("pwsh")
	if err != nil {
		t.Skip("PowerShell 7 needed for mocks")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	b, err := collect(ctx, pwsh, mock+"\n"+script)
	if err != nil {
		t.Fatal(err)
	}
	return b
}
func TestDetailedWindowsSources(t *testing.T) {
	raw, err := os.ReadFile("testdata/source.ps1")
	if err != nil {
		t.Fatal(err)
	}
	b := fixture(t, string(raw))
	for _, want := range []string{"CPER, severity=1, разделы: PCI Express, Подсистема памяти", "Нет распознаваемой записи CPER", "0x00000124", "кодом 28 — 3", `2 x присутствует | PCI\VEN_8086&DEV_2FB0`, `1 x присутствует | USB\VID_0001&PID_1234`, "1 x Соединение прервано", "0x80200010"} {
		if !bytes.Contains(b, []byte(want)) {
			t.Errorf("missing %q in %s", want, b)
		}
	}
	for _, forbidden := range []string{"HIDDEN", "RawData", "SUBSYS", "Недоступно:"} {
		if bytes.Contains(b, []byte(forbidden)) {
			t.Fatal(forbidden)
		}
	}
}
func TestUnavailable(t *testing.T) {
	b := fixture(t, `function Get-WinEvent {throw 'HIDDEN'}
function Get-CimInstance {return $null}`)
	if bytes.Count(b, []byte("Недоступно:")) != 4 || bytes.Contains(b, []byte("HIDDEN")) || !bytes.Contains(b, []byte("кодом 28 — 0")) {
		t.Fatal(string(b))
	}
}
func TestOutput(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "Отчёт ПК")
	if e := os.Mkdir(dir, 0700); e != nil {
		t.Fatal(e)
	}
	data := []byte("данные")
	a, e := save(data, filepath.Join(dir, "missing"), dir)
	if e != nil {
		t.Fatal(e)
	}
	b, e := save(data, dir)
	if e != nil || a == b || !strings.HasSuffix(a, ".txt") {
		t.Fatal(e, a, b)
	}
	got, e := os.ReadFile(a)
	if e != nil || string(got) != "\ufeffданные" {
		t.Fatal(e)
	}
}
