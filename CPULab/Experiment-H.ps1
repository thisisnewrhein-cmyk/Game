<#
.SYNOPSIS
  Эксперимент H: схема питания с минимальным состоянием процессора 100 % (обратимо).

.DESCRIPTION
  Ничего не меняет без явного ключа. Трогает ТОЛЬКО схемы электропитания Windows (powercfg):
  BIOS, реестр вручную, напряжения, службы и защита не затрагиваются.
    -Apply  : резервная копия активной схемы (powercfg /export) в Документы\CPULab-backup,
              копия активной схемы «CPULab H», в ней мин. состояние процессора 100 % (сеть и батарея),
              схема делается активной. Исходная схема не изменяется.
    -Revert : возвращает исходную активную схему и удаляет «CPULab H».
    -Status : показывает активную схему и параметры процессора.
  Откат на крайний случай: powercfg /import <файл .pow из резервной папки>, затем powercfg /setactive <GUID>.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\Experiment-H.ps1 -Apply
#>
[CmdletBinding(PositionalBinding = $false)]
param([switch]$Apply, [switch]$Revert, [switch]$Status)
$ErrorActionPreference = 'Stop'
$bk = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'CPULab-backup'
$state = Join-Path $bk 'experiment-H.json'
function Active-Guid { if ((powercfg /getactivescheme) -match '([0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})') { $Matches[1] } else { throw 'не удалось определить активную схему' } }
function Show { powercfg /getactivescheme; powercfg /qh SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN | Select-String 'Current|Текущ|индекс' }
if (-not ($Apply -or $Revert -or $Status)) { Get-Help $MyInvocation.MyCommand.Path -Detailed; exit 0 }
if ($Status) { Show; exit 0 }
if ($Apply) {
  if (Test-Path $state) { throw "эксперимент уже применён ($state). Сначала -Revert." }
  New-Item -ItemType Directory -Force $bk | Out-Null
  $orig = Active-Guid
  $pow = Join-Path $bk ("scheme-$orig-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.pow')
  powercfg /export $pow $orig | Out-Null; if (-not (Test-Path $pow)) { throw 'резервная копия не создана — ничего не меняю' }
  $out = powercfg /duplicatescheme $orig
  if (-not ($out -match '([0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})')) { throw "duplicatescheme: $out" }
  $new = $Matches[1]
  @{ original = $orig; experiment = $new; backup = $pow; applied = (Get-Date).ToString('s') } | ConvertTo-Json | Set-Content -Encoding UTF8 $state
  powercfg /changename $new 'CPULab H' 'Эксперимент H: минимальное состояние процессора 100 %' | Out-Null
  powercfg /setacvalueindex $new SUB_PROCESSOR PROCTHROTTLEMIN 100
  powercfg /setdcvalueindex $new SUB_PROCESSOR PROCTHROTTLEMIN 100
  powercfg /setactive $new
  "Применено. Исходная схема: $orig, резервная копия: $pow"
  Show
}
if ($Revert) {
  if (-not (Test-Path $state)) { throw "нет $state — эксперимент не применялся этим скриптом" }
  $s = Get-Content -Raw $state | ConvertFrom-Json
  powercfg /setactive $s.original
  if ((Active-Guid) -ne $s.original) { throw "не удалось вернуть схему $($s.original); резервная копия: $($s.backup)" }
  powercfg /delete $s.experiment
  Move-Item $state ($state + '.reverted-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
  "Откат выполнен: активна исходная схема $($s.original)."
  Show
}
