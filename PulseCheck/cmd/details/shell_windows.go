package main

import (
	"errors"
	"path/filepath"
	"syscall"
	"unsafe"
)

func systemShell() (string, error) {
	var buf [32768]uint16
	n, _, _ := syscall.NewLazyDLL("kernel32.dll").NewProc("GetSystemDirectoryW").Call(uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
	if n == 0 || n >= uintptr(len(buf)) {
		return "", errors.New("Не найдена системная папка Windows.")
	}
	return filepath.Join(syscall.UTF16ToString(buf[:n]), "WindowsPowerShell", "v1.0", "powershell.exe"), nil
}
