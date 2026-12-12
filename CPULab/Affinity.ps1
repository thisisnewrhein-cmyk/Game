<#
.SYNOPSIS
  Привязка процессов к ядрам с учётом топологии (по данным API Windows, не по номерам LP). Обратимо, с журналом.
.DESCRIPTION
  -Process ollama,ollama_llama_server -Mode node1     фоновые процессы — на второй NUMA-узел
  -Mode: all | phys (одно LP на физическое ядро) | node0 | node1 | node0-phys | node1-phys | lps:0,2,4
  По умолчанию — CPU Sets (мягко: Windows может отступить от них при нехватке ядер); -Hard — жёсткая маска affinity.
  -Game — разрешить применение к процессу игры (ArkAscended). Только открытие процесса с правом изменения
         планирования, как в Диспетчере задач; память игры не читается и не изменяется. Защищённый античитом процесс
         может отказать в доступе — это фиксируется и ничего не обходится.
  -Topology — показать карту ядер, SMT-пар, NUMA-узлов и CPU Sets.
  -Restore — вернуть исходную привязку всех изменённых процессов.
#>
[CmdletBinding(PositionalBinding = $false)]
param([string[]]$Process = @(), [string]$Mode = '', [switch]$Hard, [switch]$Game, [switch]$Topology, [switch]$Restore)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\Load.ps1')
[CpuLab.Topology]::Load()
if ($Restore) { Restore-CpuLabChanges | Where-Object { $_.kind -eq 'affinity' -or $true } | ForEach-Object { "{0}: {1} — {2}" -f $_.kind, $_.what, $(if ($_.ok) { 'восстановлено' } else { 'НЕ УДАЛОСЬ' }) }; return }
if ($Topology -or -not $Process) {
  $sets = @([CpuLab.Topology]::CpuSets())
  foreach ($c in [CpuLab.Topology]::Cores) {
    $lps = @($c.Lps); $nodes = ($lps | ForEach-Object { [CpuLab.NumaApi]::NodeOfLp($_) } | Sort-Object -Unique) -join ','
    "Ядро {0,2}: LP {1,-7} NUMA {2}  CPU Set {3}" -f $c.Index, ($lps -join ','), $nodes, (($sets | Where-Object { $lps -contains $_.Lp } | ForEach-Object { $_.Id }) -join ',')
  }
  foreach ($n in [CpuLab.NumaApi]::Nodes()) { "NUMA {0}: LP {1}; свободно памяти {2:N0} МБ" -f $n.Node, ($n.Lps -join ','), $n.AvailableMb }
  if (-not $Process) { return }
}
if (-not $Mode) { throw 'укажите -Mode' }
$gameNames = @('ArkAscended', 'ShooterGame')
if (-not $Game -and @($Process | Where-Object { $gameNames -contains $_ }).Count) { throw 'для процесса игры нужен явный ключ -Game (см. описание)' }
Set-ProcessPlacement $Process $Mode -Hard:$Hard | ForEach-Object { "{0} PID {1}: {2} [{3}] {4} {5}" -f $_.name, $_.pid, $_.mode, $_.lps, $_.method, $(if ($_.ok) { 'OK' } else { 'ОШИБКА: ' + $_.error }) }
'Откат: RESTORE.bat или Affinity.ps1 -Restore'
