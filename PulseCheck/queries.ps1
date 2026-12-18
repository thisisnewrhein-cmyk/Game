# Embedded read-only Windows PowerShell 5.1 queries. No input from files or users.
$ErrorActionPreference = 'Stop'
$WarningPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$rows = [Collections.Generic.List[object]]::new()
function Row($kind, $area, $key, $value, $a='', $b='') {
    $rows.Add([ordered]@{ Kind="$kind"; Area="$area"; Key="$key"; Value="$value"; A="$a"; B="$b" })
}
function Probe($label, [scriptblock]$body) {
    try {
        $count = $rows.Count
        $null = & $body
        if ($count -eq $rows.Count) { Row source $label 'Нет данных' 'Пустой ответ' }
        else { Row source $label 'Есть' 'Запрос завершён' }
    } catch {
        $status = if ($rows.Count -gt $count) {'Частично'} else {'Нет данных'}
        Row source $label $status $_.Exception.GetType().Name
    }
}
function Cim($class) { Get-CimInstance -ClassName $class -OperationTimeoutSec 10 }
function N($v) { if ($null -ne $v) { ([double]$v).ToString('0.###',[cultureinfo]::InvariantCulture) } }
