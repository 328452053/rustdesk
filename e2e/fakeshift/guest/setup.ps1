# Throwaway e2e (not for merge): first-logon setup and command agent inside the Windows VM.
# setup.ps1 <tools drive>: build keymon, then poll the host for commands.
param([string]$drive)
$ErrorActionPreference = 'Continue'
$H = 'http://10.0.2.2:8000'
New-Item -ItemType Directory -Force C:\t, C:\out | Out-Null
Start-Transcript C:\out\setup.log -Append | Out-Null
Get-Process ServerManager -ErrorAction SilentlyContinue | Stop-Process -Force
New-Item -Path HKLM:\SYSTEM\CurrentControlSet\Control\Network\NewNetworkWindowOff -Force | Out-Null
Copy-Item "$drive\*" C:\t -Recurse -Force
& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /out:C:\t\keymon.exe /r:System.Windows.Forms.dll C:\t\keymon.cs
$pw = (Get-Content C:\t\pw.txt -Raw).Trim()
$cfg = "$env:APPDATA\RustDesk\config"
New-Item -ItemType Directory -Force $cfg | Out-Null
Set-Content "$cfg\RustDesk2.toml" "[options]`ncustom-rendezvous-server = '127.0.0.1'`nenable-lan-discovery = 'N'`n"
Start-Process C:\t\keymon.exe -ArgumentList C:\out\keymon.log
function Send($path, $file) { try { Invoke-WebRequest -UseBasicParsing -Method Put -InFile $file "$H/up/$path" -TimeoutSec 20 | Out-Null } catch { } }
for ($i = 0; $i -lt 600; $i++) {
  try { Invoke-WebRequest -UseBasicParsing "$H/ready" -TimeoutSec 5 | Out-Null; break } catch { Start-Sleep 2 }
}
$last = ''
while ($true) {
  try { $c = (Invoke-WebRequest -UseBasicParsing "$H/cmd" -TimeoutSec 5).Content.Trim() } catch { $c = '' }
  if ($c -and $c -ne $last) {
    $last = $c
    $p = $c -split ' '
    $id = $p[0]; $verb = $p[1]
    switch ($verb) {
      'start' {
        Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force
        Start-Sleep 2
        Set-Content "$cfg\RustDesk_local.toml" "[options]`ninput-source = 'Input source $($p[2])'`n"
        Start-Process (Get-ChildItem C:\t\rustdesk-*.exe | Select-Object -First 1).FullName -ArgumentList "--connect 10.0.2.2:21118 --password $pw"
      }
      'kill' { Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force }
      'up' {
        # keymon keeps the log open for writing, so copy it with a sharing mode that allows that.
        try { $src = [IO.File]::Open('C:\out\keymon.log', 'Open', 'Read', 'ReadWrite'); $dst = [IO.File]::Create('C:\out\keymon-copy.log'); $src.CopyTo($dst); $dst.Close(); $src.Close() } catch { }
        Send 'keymon.log' C:\out\keymon-copy.log
        Get-Process | Select-Object Name, Id, SessionId, MainWindowTitle | Format-Table -AutoSize | Out-String -Width 200 | Set-Content C:\out\ps.txt
        Send 'ps.txt' C:\out\ps.txt
        Send 'setup.log' C:\out\setup.log
        $logs = Get-ChildItem "$env:APPDATA\RustDesk\log" -Recurse -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 2
        $n = 0; foreach ($f in $logs) { $n++; Send "rdlog$n.txt" $f.FullName }
      }
    }
    try { Invoke-WebRequest -UseBasicParsing "$H/ack/$id" -TimeoutSec 5 | Out-Null } catch { }
  }
  Start-Sleep -Milliseconds 500
}
