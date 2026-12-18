& {
# Fixed read-only queries. Return a UTF-8 report to the launcher.
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$ProgressPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'
$ErrorActionPreference = 'Stop'
$start = (Get-Date).AddDays(-14)
function DescribeRecord([string]$hex) {
    $hex = $hex -replace '\s',''
    if ($hex.Length -lt 400 -or $hex.Length -gt 2097152 -or $hex.Length%2 -ne 0 -or $hex -notmatch '^43504552[0-9a-f]+$') {
        return 'Нет распознаваемой записи CPER'
    }
    # CPER: заголовок 128 байт, каждый дескриптор 72 байта.
    $count = [Convert]::ToInt32($hex.Substring(22,2)+$hex.Substring(20,2),16)
    if ($count -lt 1 -or $count -gt 128 -or 2*(128+72*$count) -gt $hex.Length) {return 'Неполная запись CPER'}
    $b = [byte[]]::new(128+72*$count)
    for ($i=0; $i -lt $b.Length; $i++) { $b[$i]=[Convert]::ToByte($hex.Substring(2*$i,2),16) }
    $size = [BitConverter]::ToUInt32($b,20)
    if ($size -gt $hex.Length/2 -or $size -lt $b.Length -or [BitConverter]::ToUInt32($b,6) -ne [uint32]::MaxValue) {return 'Некорректная длина или сигнатура CPER'}
    $labels = @{
        '9876ccad-47b4-4bdb-b65e-16f193c4f3db'='Процессор'
        'dc3ea0b0-a144-4797-b95b-53fa242b6e1d'='Процессор x86/x64'
        'a5bc1114-6f64-4ede-b863-3e83ed7c83b1'='Подсистема памяти'
        'd995e954-bbc1-430f-ad91-b44dcb3c6f35'='PCI Express'
        '81212a96-09ed-4996-9471-8d729c8e69ed'='Ссылка на запись прошивки'
    }
    $sections = for ($i=0; $i -lt $count; $i++) {
        $at=128+72*$i+16
        $guid=[guid]::new([byte[]]$b[$at..($at+15)]).ToString()
        if ($labels.ContainsKey($guid)) { $labels[$guid] } else { "Тип $guid" }
    }
    $severity = [BitConverter]::ToUInt32($b,12)
    return "CPER, severity=$severity, разделы: $($sections -join ', ')"
}
function Records($log,$provider,$code,$limit) {
    try {
        Get-WinEvent -FilterHashtable @{LogName=$log; ProviderName=$provider; Id=$code; StartTime=$start} -MaxEvents $limit
    } catch {
        if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { throw }
    }
}
function Section($label,[scriptblock]$body) {
    ''
    "=== $label ==="
    try {
        $lines=@(& $body)
        if ($lines.Count) { $lines } else { 'Нет записей за период или объектов для проверки' }
    } catch { "Недоступно: $($_.Exception.GetType().Name)" }
}
$result = & {
    "PulseCheck / $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') / события за 14 дней"
    Section 'WHEA · до 20 последних событий ID 1' {
        foreach ($e in (Records 'System' 'Microsoft-Windows-WHEA-Logger' 1 20)) {
            $xml = [xml]$e.ToXml()
            $raw = $xml.SelectSingleNode("//*[local-name()='Data' and @Name='RawData']")
            $text = if ($null -ne $raw) { DescribeRecord $raw.InnerText } else {'Нет поля RawData'}
            "$($e.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss')) | $text"
        }
    }
    Section 'Kernel-Power 41 · до 20 последних записей' {
        foreach ($e in (Records 'System' 'Microsoft-Windows-Kernel-Power' 41 20)) {
            $xml = [xml]$e.ToXml()
            $code = $xml.SelectSingleNode("//*[local-name()='Data' and @Name='BugcheckCode']")
            $bug = if ($null -ne $code -and $code.InnerText -match '^\d+$') { '0x{0:X8}' -f [uint32]$code.InnerText } else {'нет данных'}
            "$($e.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss')) | BugcheckCode=$bug"
        }
    }
    Section 'Устройства с кодом 28 · без серийных номеров' {
        $rows = foreach ($dev in (Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode=28')) {
            $mark = if ($null -eq $dev.Present) {'статус неизвестен'} elseif ($dev.Present) {'присутствует'} else {'отключено'}
            $value = $dev.HardwareID -join ' '
            if (!$value) { $value = $dev.PNPDeviceID }
            $type = if ($value -match '(PCI\\VEN_[a-f0-9]{4}&DEV_[a-f0-9]{4}|USB\\VID_[a-f0-9]{4}&PID_[a-f0-9]{4}|ACPI\\[A-Z0-9_]{3,12})') { $Matches[1] } else {'другой тип'}
            "$mark | $type"
        }
        "Всего записей с кодом 28 — $(@($rows | Where-Object { $_ }).Count)"
        $rows | Group-Object | Sort-Object Count -Descending | ForEach-Object { "$($_.Count) x $($_.Name)" }
    }
    Section 'MariaDB 100 · категории последних 100 событий, без текста сообщений' {
        $types=foreach ($e in (Records 'Application' 'MariaDB' 100 100)) {
            try { $m=$e.Message } catch { $m='' }
            if ($m -match 'aborted connection|communication packets|reading communication') {'Соединение прервано'}
            elseif ($m -match 'access denied') {'Доступ отклонён'}
            elseif ($m -match 'disk full|no space left|error 28\b') {'Недостаток места'}
            elseif ($m -match 'corrupt|crashed|checksum mismatch') {'Сообщение о возможном повреждении данных'}
            elseif ($m -match 'cannot open|can.t open|failed to open') {'Ошибка открытия'}
            elseif ($m -match 'InnoDB') {'Другое сообщение InnoDB'}
            else {'Нужно проверить текст локально'}
        }
        $types | Group-Object | Sort-Object Count -Descending | ForEach-Object { "$($_.Count) x $($_.Name)" }
    }
    Section 'Центр обновления Windows · код ошибки ID 20' {
        foreach ($e in (Records 'System' 'Microsoft-Windows-WindowsUpdateClient' 20 20)) {
            $xml=[xml]$e.ToXml()
            $v=$xml.SelectSingleNode("//*[local-name()='Data' and @Name='errorCode']")
            if ($null -ne $v -and $v.InnerText -match '^(0x[0-9A-Fa-f]{1,8}|-?\d{1,10})$') {
                "$($e.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss')) | $($v.InnerText)"
            } else { "$($e.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss')) | код не прочитан" }
        }
    }
}
[Console]::WriteLine(($result -join [Environment]::NewLine))
}
