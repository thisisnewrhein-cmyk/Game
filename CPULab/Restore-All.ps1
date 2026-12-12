# Восстановление всех изменений CPULab по журналу (Документы\CPULab-backup\journal.json).
# Запускается RESTORE.bat; безопасно запускать повторно.
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\Load.ps1')
if (-not (Test-PendingChanges)) { 'Неоткатанных изменений CPULab нет.' } else {
  Restore-CpuLabChanges | ForEach-Object { "{0}: {1} — {2}" -f $_.kind, $_.what, $(if ($_.ok) { 'восстановлено' } else { 'НЕ УДАЛОСЬ (см. Документы\CPULab-backup\changes.log)' }) }
}
powercfg /getactivescheme
