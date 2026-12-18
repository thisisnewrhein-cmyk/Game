function Get-CimInstance($ClassName,$Filter) {
    1..2|ForEach-Object{[pscustomobject]@{Present=$true; HardwareID=@('PCI\VEN_8086&DEV_2FB0&SUBSYS_1234');PNPDeviceID='HIDDEN'}}
    [pscustomobject]@{Present=$true; HardwareID=@('USB\VID_0001&PID_1234&REV_4');PNPDeviceID='HIDDEN'}
}
function Get-WinEvent($FilterHashtable,$MaxEvents) {
    $b=[byte[]]::new(280)
    [bitconverter]::GetBytes([uint32]0x52455043).CopyTo($b,0)
    [bitconverter]::GetBytes([uint32]::MaxValue).CopyTo($b,6)
    $b[10]=2;$b[12]=1
    [bitconverter]::GetBytes([int]$b.Length).CopyTo($b,20)
    ([guid]'d995e954-bbc1-430f-ad91-b44dcb3c6f35').ToByteArray().CopyTo($b,144)
    ([guid]'a5bc1114-6f64-4ede-b863-3e83ed7c83b1').ToByteArray().CopyTo($b,216)
    $r=[bitconverter]::ToString($b).Replace('-','')
    $ob=[pscustomobject]@{TimeCreated=(Get-Date);Message='Aborted connection HIDDEN';Xml="<Event xmlns='urn:test'><EventData><Data Name='RawData'>$r</Data><Data Name='BugcheckCode'>292</Data><Data Name='errorCode'>0x80200010</Data></EventData></Event>"}
    $ob|Add-Member -MemberType ScriptMethod -Name ToXml -Value {return $this.Xml}
    $ob
    if ($FilterHashtable.Id -eq 1) {
      $copy=$ob.psobject.Copy()
      $copy.Xml="<Event><EventData><Data Name='RawData'>43504552</Data></EventData></Event>"
      $copy
    }
}
