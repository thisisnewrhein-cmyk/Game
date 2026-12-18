//go:build !windows

package main

import "errors"

func systemShell() (string, error) {
	return "", errors.New("Для чтения журналов нужна Windows.")
}
