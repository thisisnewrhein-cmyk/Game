# Synthetic PowerShell sources for Linux and Windows test runners.
function Get-CimInstance($ClassName,$Filter,$Namespace,$OperationTimeoutSec) {
    switch ($ClassName) {
        'Win32_OperatingSystem' { [pscustomobject]@{Caption='Test OS'; Version='11';OSArchitecture='64';LastBootUpTime=(Get-Date).AddDays(-10);TotalVisibleMemorySize=8192*1024} }
        'Win32_Processor' { [pscustomobject]@{Name=' Mock processor ';NumberOfCores=6;NumberOfLogicalProcessors=12} }
        'Win32_BaseBoard' { [pscustomobject]@{Manufacturer='Lab';Product='Board'} }
        'Win32_BIOS' { [pscustomobject]@{SMBIOSBIOSVersion='1.0';ReleaseDate=(Get-Date)} }
        'Win32_PhysicalMemory' { [pscustomobject]@{Capacity=8GB;DeviceLocator='DIMM0';ConfiguredClockSpeed=2133;Speed=2400} }
        'Win32_PageFileUsage' { [pscustomobject]@{CurrentUsage=14;AllocatedBaseSize=1024;PeakUsage=17} }
        'Win32_VideoController' { [pscustomobject]@{Name='GPU';DriverVersion='1.0';CurrentHorizontalResolution=1920;CurrentVerticalResolution=1080;CurrentRefreshRate=120} }
        'Win32_LogicalDisk' { [pscustomobject]@{DriveType=3;Size=200GB;FreeSpace=10GB;DeviceID='C:'} }
        'Win32_PnPEntity' { [pscustomobject]@{PNPClass='Audio';ConfigManagerErrorCode=22} }
        'Win32_PowerPlan' { [pscustomobject]@{ElementName='Balanced';InstanceID='Microsoft:PowerPlan\\{abcdef01-0000-0000-0000-000000000000}'} }
        'Win32_PowerSettingDataIndex' { [pscustomobject]@{InstanceID='Microsoft:PowerSettingDataIndex\\{abcdef01-0000-0000-0000-000000000000}\\AC\\{bc5038f7-23e0-4960-96da-33abaf5935ec}';SettingIndexValue=99} }
        'Win32_StartupCommand' { 1..16 }
        'Win32_QuickFixEngineering' { [pscustomobject]@{InstalledOn=(Get-Date).AddDays(-2)} }
    }
}
function Get-PhysicalDisk { [pscustomobject]@{DeviceId=1;FriendlyName='Test disk';Size=200GB;HealthStatus='Healthy';MediaType='SSD'} }
function Get-StorageReliabilityCounter($PhysicalDisk) { [pscustomobject]@{Temperature=45;Wear=2;ReadErrorsUncorrected=1;PowerOnHours=1234} }
function Get-NetAdapter([switch]$Physical) { [pscustomobject]@{Status='Up';ifIndex=123;InterfaceDescription='Adapter';LinkSpeed='100 Mbps'} }
function Get-NetIPInterface($InterfaceIndex,$AddressFamily,$ErrorAction) { [pscustomobject]@{NlMtu=1500} }
function Get-NetRoute($DestinationPrefix,$AddressFamily) { [pscustomobject]@{InterfaceIndex=123;NextHop='192.0.2.1';RouteMetric=1;InterfaceMetric=2} }
function Get-MpComputerStatus { [pscustomobject]@{AntivirusEnabled=$true;AntivirusSignatureAge=9} }
function Get-WinEvent($FilterHashtable,$MaxEvents) {
    if ($FilterHashtable.LogName -eq 'System') {
        1..2 | ForEach-Object { [pscustomobject]@{ProviderName='Microsoft-Windows-WHEA-Logger';Id=17;Level=3;TimeCreated=(Get-Date);Message='PRIVATE MESSAGE'} }
    }
}
