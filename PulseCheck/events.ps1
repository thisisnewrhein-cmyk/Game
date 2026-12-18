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
