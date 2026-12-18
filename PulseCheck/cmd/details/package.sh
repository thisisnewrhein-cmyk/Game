#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p dist
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath -buildvcs=false -ldflags="-s -w" -o dist/PulseCheck-Details.exe ./cmd/details
python3 - <<'PY'
from pathlib import Path
import zipfile, hashlib
base=Path('dist')
name='PulseCheck-Details'
file=base/(name+'.zip')
doc=Path('cmd/details/README.md').read_text(encoding='utf-8').replace('\n','\r\n').encode('utf-8-sig')
exe=(base/(name+'.exe')).read_bytes()
with zipfile.ZipFile(file,'w') as archive:
    for label,content in [(name+'.exe',exe),('ПРОЧТИ.txt',doc)]:
        entry=zipfile.ZipInfo(label,(2026,1,1,0,0,0))
        archive.writestr(entry,content,compress_type=zipfile.ZIP_DEFLATED)
with zipfile.ZipFile(file) as archive:
    assert archive.testzip() is None
    assert archive.read(name+'.exe')==exe and archive.read('ПРОЧТИ.txt')==doc
print(hashlib.sha256(file.read_bytes()).hexdigest(),file)
PY
