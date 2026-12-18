#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p dist
export GOOS=windows GOARCH=amd64 CGO_ENABLED=0
go build -trimpath -buildvcs=false -ldflags="-s -w" -o dist/PulseCheck.exe .
python3 - <<'PY'
from pathlib import Path
import hashlib, zipfile
base=Path('dist')
package=base/'PulseCheck-1.0-Windows-x64.zip'
doc=Path('README.md').read_text(encoding='utf-8').replace('\n','\r\n').encode('utf-8-sig')
exe=(base/'PulseCheck.exe').read_bytes()
with zipfile.ZipFile(package,'w') as archive:
    for name,payload in [('PulseCheck.exe',exe),('ПРОЧТИ.txt',doc)]:
        entry=zipfile.ZipInfo(name,(2026,1,1,0,0,0))
        entry.external_attr=(0o755 if name.endswith('.exe') else 0o644)<<16
        archive.writestr(entry,payload,compress_type=zipfile.ZIP_DEFLATED)
with zipfile.ZipFile(package) as archive:
    assert archive.testzip() is None
    assert archive.read('PulseCheck.exe')==exe and archive.read('ПРОЧТИ.txt')==doc
for file in [package,base/'PulseCheck.exe']:
    print(hashlib.sha256(file.read_bytes()).hexdigest(),file)
PY
