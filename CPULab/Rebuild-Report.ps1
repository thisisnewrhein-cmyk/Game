<#
.SYNOPSIS  Пересобрать HTML-отчёт из папки результатов (например, после обновления инструмента).
.EXAMPLE   powershell -ExecutionPolicy Bypass -File .\Rebuild-Report.ps1 "C:\Users\me\Desktop\CPULab-20261212-120000"
#>
param([Parameter(Mandatory = $true)][string]$ResultDir)
$raw = Join-Path $ResultDir 'raw'
if (-not ('CpuLab.NumaApi' -as [type])) { Add-Type -Path @((Join-Path $PSScriptRoot 'lib\CpuLab.cs'), (Join-Path $PSScriptRoot 'lib\Numa.cs')) -IgnoreWarnings }
. (Join-Path $PSScriptRoot 'lib\Report.ps1')
$R = Get-Content -Raw -Encoding UTF8 (Join-Path $raw 'results.json') | ConvertFrom-Json
$html = Join-Path $ResultDir 'CPULab-отчёт.html'
Build-Report -R $R -Raw $raw -HtmlPath $html
Write-Host "Отчёт: $html"
