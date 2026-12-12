<#
.SYNOPSIS
  Менеджер схем питания CPULab: отдельные обратимые профили, исходные схемы не изменяются.
.DESCRIPTION
  -Profile balanced|high|adaptive   включить профиль (резервная копия активной схемы + журнал)
  -Lab A..F                         то же по матрице экспериментов (схема питания профиля; COD меняется в BIOS вручную)
  -Adaptive @{PERFINCTHRESHOLD=20}  свои значения для adaptive
  -Status                           активная схема и параметры процессора
  -Restore                          вернуть исходную схему и удалить временные (то же делает RESTORE.bat)
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\Power-Plan.ps1 -Lab E
#>
[CmdletBinding(PositionalBinding = $false)]
param([string]$Profile = '', [string]$Lab = '', [hashtable]$Adaptive = $null, [switch]$Status, [switch]$Restore)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\Load.ps1')
if ($Restore) { Restore-CpuLabChanges | ForEach-Object { "{0}: {1} — {2}" -f $_.kind, $_.what, $(if ($_.ok) { 'восстановлено' } else { 'НЕ УДАЛОСЬ' }) }; $Status = $true }
if ($Lab) { $lp = $script:LabProfiles[$Lab.ToUpper()]; if (-not $lp) { throw "профиль $Lab не найден (A..F)" }; $Profile = $lp.power
  $nodes = @([CpuLab.NumaApi]::Nodes()).Count
  if ($nodes -ne $lp.numa) { Write-Warning ("Профиль {0} рассчитан на COD {1} ({2} NUMA-узла), сейчас узлов: {3}. Схема питания будет включена, но профиль неполный." -f $Lab.ToUpper(), $lp.cod, $lp.numa, $nodes) } }
if ($Profile) {
  $r = Enable-PowerProfile $Profile $Adaptive
  "Активна схема: {0} ({1}), проверка: {2}" -f $r.name, $r.scheme, $(if ($r.active_ok) { 'OK' } else { 'НЕ АКТИВНА' })
  foreach ($c in $r.settings) { "  {0,-17} запрошено {1,4}, сохранено {2,4} {3}" -f $c.alias, $c.requested, $c.stored_ac, $(if ($c.applied) { 'OK' } else { 'НЕ ПРИМЕНЕНО' }) }
  "Резервная копия исходной схемы: {0}" -f $r.backup
  "Откат: RESTORE.bat или Power-Plan.ps1 -Restore"
}
if ($Status -or -not ($Profile -or $Restore)) {
  powercfg /getactivescheme
  $s = Get-ProcessorPowerSettings
  foreach ($k in $s.Keys) { "  {0,-17} {1}" -f $k, $(if ($s[$k] -eq $null) { 'недоступен' } else { $s[$k] }) }
  if (Test-PendingChanges) { 'Есть неоткатанные изменения CPULab (журнал): ' + ((Get-Journal | ForEach-Object { $_.what }) -join '; ') }
}
