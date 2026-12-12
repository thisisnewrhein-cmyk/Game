# Загрузка библиотек CPULab (один раз на сеанс PowerShell).
if (-not ('CpuLab.NumaApi' -as [type])) {
  Add-Type -Path @((Join-Path $PSScriptRoot 'CpuLab.cs'), (Join-Path $PSScriptRoot 'Numa.cs')) -IgnoreWarnings -ErrorAction Stop
}
. (Join-Path $PSScriptRoot 'Changes.ps1')
