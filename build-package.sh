#!/usr/bin/env bash
# Сборка CPULab-<версия>.zip: UTF-8 с BOM для .ps1/.cs/.txt (иначе Windows PowerShell 5.1 читает кириллицу как ANSI),
# CRLF для Windows-файлов. Запуск: ./build-package.sh
set -euo pipefail
cd "$(dirname "$0")"
VER=$(grep -m1 "^\$Version = " CPULab/Run-CPULab.ps1 | sed "s/.*'\(.*\)'.*/\1/")
OUT=dist/CPULab
rm -rf dist && mkdir -p "$OUT/lib" "$OUT/diag" "$OUT/tools" "$OUT/docs"
cp CPULab/START.bat CPULab/RESTORE.bat CPULab/Run-CPULab.ps1 CPULab/Rebuild-Report.ps1 CPULab/Compare-Results.ps1 CPULab/Power-Plan.ps1 CPULab/Affinity.ps1 CPULab/Restore-All.ps1 CPULab/ПРОЧТИ.txt "$OUT/"
cp CPULab/lib/CpuLab.cs CPULab/lib/Numa.cs CPULab/lib/Report.ps1 CPULab/lib/Report22.ps1 CPULab/lib/Changes.ps1 CPULab/lib/Load.ps1 "$OUT/lib/"
cp diag/Collect-Diagnostics.ps1 diag/Probe-CpuLab.ps1 "$OUT/diag/"
cp docs/*.md "$OUT/docs/"
printf 'Сюда можно положить PresentMon-*-x64.exe, Coreinfo64.exe и/или портативный HWiNFO64.\r\n' > "$OUT/tools/README.txt"
python3 - "$OUT" <<'PY'
import os, sys
root = sys.argv[1]
for d, _, fs in os.walk(root):
    for f in fs:
        p = os.path.join(d, f); ext = os.path.splitext(f)[1].lower()
        if ext not in ('.ps1', '.cs', '.txt', '.bat', '.md'): continue
        b = open(p, 'rb').read()
        if b.startswith(b'\xef\xbb\xbf'): b = b[3:]
        t = b.decode('utf-8').replace('\r\n', '\n').replace('\n', '\r\n')
        if ext == '.bat':
            t.encode('ascii')  # .bat — строго ASCII
            open(p, 'wb').write(t.encode('ascii'))
        else:
            open(p, 'wb').write(b'\xef\xbb\xbf' + t.encode('utf-8'))
PY
python3 - "dist/CPULab-$VER.zip" <<'PY'
import os, sys, zipfile
# zipfile ставит флаг UTF-8 (бит 11) для имён с кириллицей — Проводник Windows распакует их корректно
with zipfile.ZipFile(sys.argv[1], 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for d, _, fs in os.walk('dist/CPULab'):
        for f in sorted(fs):
            p = os.path.join(d, f); z.write(p, os.path.relpath(p, 'dist'))
PY
python3 -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); bad=[i.filename for i in z.infolist() if any(ord(c)>127 for c in i.filename) and not i.flag_bits & 0x800]; print(sys.argv[1], len(z.infolist()), 'файлов', 'ОШИБКА UTF-8:'+str(bad) if bad else 'имена UTF-8 OK')" "dist/CPULab-$VER.zip"
