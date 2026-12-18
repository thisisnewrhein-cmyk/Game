//go:build !windows || !amd64

package main

import "errors"

func collectLocal(int, bool) (*Session, error) {
	return nil, errors.New("для локального замера нужна Windows x64. Импорт доступен на всех платформах")
}
func openReport(string) {}
