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
Probe 'Windows' {
    $os=Cim Win32_OperatingSystem
    if ($os) {
        Row fact 'Система' 'ОС' "$($os.Caption) · $($os.Version) · $($os.OSArchitecture)"
        Row uptime 'Система' 'С последней загрузки, ч' (N (((Get-Date) - $os.LastBootUpTime).TotalHours))
        Row ram 'Память' 'Доступно системе, МиБ' (N ($os.TotalVisibleMemorySize / 1024))
        $admin=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        Row fact 'Система' 'Права администратора' $(if ($admin) {'Да'} else {'Нет'})
    }
}
Probe 'Процессор' {
    foreach ($c in (Cim Win32_Processor)) {
        Row cpu 'Процессор' 'Модель' $c.Name.Trim() $c.NumberOfCores $c.NumberOfLogicalProcessors
    }
}
Probe 'Плата и BIOS' {
    foreach ($p in (Cim Win32_BaseBoard)) { Row fact 'Система' 'Плата' "$($p.Manufacturer) $($p.Product)" }
    foreach ($bios in (Cim Win32_BIOS)) { Row fact 'Система' 'BIOS' "$($bios.SMBIOSBIOSVersion) · $($bios.ReleaseDate.ToString('yyyy-MM-dd'))" }
}
Probe 'Модули памяти' {
    foreach ($m in (Cim Win32_PhysicalMemory)) {
        Row dimm 'Память' $m.DeviceLocator (N ($m.Capacity / 1GB)) $m.ConfiguredClockSpeed $m.Speed
    }
}
Probe 'Файл подкачки' {
    $files = @(Cim Win32_PageFileUsage)
    Row page 'Память' 'Активных файлов подкачки' $files.Count
    foreach ($page in $files) {
        Row fact 'Память' 'Файл подкачки' "$($page.CurrentUsage) из $($page.AllocatedBaseSize) МиБ, пик $($page.PeakUsage) МиБ"
    }
}
Probe 'Видео и драйверы' {
    foreach ($g in (Cim Win32_VideoController)) {
        Row fact 'GPU' $g.Name "Драйвер $($g.DriverVersion) · $($g.CurrentHorizontalResolution) × $($g.CurrentVerticalResolution) · $($g.CurrentRefreshRate) Гц"
    }
}
Probe 'Локальные тома' {
    foreach ($disk in (Cim Win32_LogicalDisk)) {
        if ($disk.DriveType -eq 3 -and $disk.Size -gt 0 -and $null -ne $disk.FreeSpace) {
            Row volume 'Накопители' $disk.DeviceID (N ($disk.FreeSpace / 1GB)) (N ($disk.Size / 1GB))
        }
    }
}
Probe 'Состояние накопителей' {
    foreach ($drive in (Get-PhysicalDisk)) {
        $label = "Диск $($drive.DeviceId) · $($drive.FriendlyName)"
        Row disk 'Накопители' $label $drive.HealthStatus $drive.MediaType (N ($drive.Size / 1GB))
        try {
            $r = Get-StorageReliabilityCounter -PhysicalDisk $drive
            $seen=0
            foreach ($param in 'Temperature','Wear','ReadErrorsUncorrected','WriteErrorsUncorrected','PowerOnHours','ReadLatencyMax','WriteLatencyMax') {
                if ($null -ne $r.$param) { Row smart 'Накопители' $label $param (N $r.$param); $seen++ }
            }
            if ($seen -gt 0) { Row source "Телеметрия · $label" 'Есть' "Полей от драйвера — $seen" }
            else { Row source "Телеметрия · $label" 'Нет данных' 'Драйвер не передал показатели' }
        } catch { Row source "Телеметрия · $label" 'Нет данных' 'Драйвер или права доступа' }
    }
}
Probe 'Устройства с кодами ошибок' {
    $devs = @(Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -OperationTimeoutSec 12)
    Row fact 'Устройства' 'Устройства с ненулевым кодом' $devs.Count
    foreach ($dev in $devs) {
        if ($null -ne $dev.ConfigManagerErrorCode) { Row device 'Устройства' $dev.PNPClass $dev.ConfigManagerErrorCode }
    }
}
Probe 'Питание' {
    $plan=Get-CimInstance -Namespace root/cimv2/power -ClassName Win32_PowerPlan -Filter 'IsActive=True' -OperationTimeoutSec 8
    if ($plan) { Row fact 'Система' 'План питания' $plan.ElementName }
    $bat=@(Cim Win32_Battery)
    if ($bat.Count -gt 0) {
        foreach ($unit in $bat) { Row fact 'Питание' 'Заряд батареи' "$($unit.EstimatedChargeRemaining)%" }
        $spec=@(Get-CimInstance -Namespace root/wmi -ClassName BatteryStaticData)
        $cap=@(Get-CimInstance -Namespace root/wmi -ClassName BatteryFullChargedCapacity)
        foreach ($u in $spec) {
            foreach ($v in $cap) {
                if ($u.InstanceName -eq $v.InstanceName -and $u.DesignedCapacity -gt 0 -and $v.FullChargedCapacity -gt 0) {
                    Row battery 'Питание' 'Полная ёмкость от проектной, %' (N (100 * $v.FullChargedCapacity / $u.DesignedCapacity))
                }
            }
        }
    }
}
Probe 'Сетевые адаптеры' {
    $physical=@(Get-NetAdapter -Physical | Where-Object { $_.Status -eq 'Up' })
    Row fact 'Сеть' 'Активные физические интерфейсы' $physical.Count
    foreach ($adapter in $physical) {
        Row fact 'Сеть' $adapter.InterfaceDescription "$($adapter.LinkSpeed)"
        $iface=Get-NetIPInterface -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
        if ($iface) { Row mtu 'Сеть' 'MTU IPv4' $iface.NlMtu }
    }
    # The gateway is used only in RAM for the explicitly selected ICMP mode.
    $routes=@(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 | Where-Object { $physical.ifIndex -contains $_.ifIndex -and $_.NextHop -ne '0.0.0.0' } | Sort-Object { $_.RouteMetric + $_.InterfaceMetric })
    if ($routes.Count -gt 0) { Row route '' '' $routes[0].NextHop }
}
Probe 'Автозагрузка' {
    Row startup 'Система' 'Записей автозагрузки WMI' @(Cim Win32_StartupCommand).Count
}
Probe 'Обслуживание Windows' {
    $needed=(Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
    Row reboot 'Система' 'Ожидается перезагрузка' $(if ($needed) {'Да'} else {'Нет'})
}
Probe 'Журнал установки исправлений' {
    $q=Cim Win32_QuickFixEngineering | Where-Object { $_.InstalledOn } | Sort-Object InstalledOn -Descending | Select-Object -First 1
    if ($q) { Row patch 'Система' 'Последнее исправление QFE' $q.InstalledOn.ToString('yyyy-MM-dd') (N (((Get-Date)-$q.InstalledOn).TotalDays)) }
}
Probe 'Microsoft Defender' {
    $mp=Get-MpComputerStatus
    if ($mp -and $mp.AntivirusEnabled) { Row signature 'Система' 'Возраст баз Defender, дней' $mp.AntivirusSignatureAge }
    elseif ($mp) { Row fact 'Система' 'Microsoft Defender' 'Не активен, возможен другой антивирус' }
}
foreach ($log in 'System','Application') {
    Probe "Журнал $log" {
        $filter=@{LogName=$log;StartTime=(Get-Date).AddDays(-14);Level=1,2,3}
        try { $events=@(Get-WinEvent -FilterHashtable $filter -MaxEvents 3001) }
        catch { if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') {$events=@()} else {throw} }
        Row log 'Журналы' $log $events.Count
        $events | Select-Object -First 3000 | Group-Object ProviderName,Id,Level | ForEach-Object {
            $event=$_.Group[0]
            Row event $event.ProviderName $event.Id $_.Count $event.Level $event.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss')
        }
    }
}
[Console]::Write((ConvertTo-Json -InputObject $rows.ToArray() -Depth 3 -Compress))
