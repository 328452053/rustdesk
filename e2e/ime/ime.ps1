# ime.ps1: issue #16869 (Shift stays down on the peer, Windows controller with a Chinese IME). Windows controller
# (nightly) with Microsoft Pinyin active in the remote window, against a Linux peer elsewhere, Input source 2 and 1.
# Keys are injected with keybd_event, which goes through the IME like a keyboard.
param([string]$Secret, [string]$Exe, [string]$Out)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Out | Out-Null
$lines = [IO.File]::ReadAllLines($Secret)
$hostAddr = $lines[0]; $hostPw = $lines[1]
$hostIp, $hostPort = $hostAddr.Split(':')
Add-Content "$env:SystemRoot\System32\drivers\etc\hosts" "`n$hostIp smoke-host.test"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @"
using System; using System.Runtime.InteropServices; using System.Text;
public static class W {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hh, bool r);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr LoadKeyboardLayout(string id, uint flags);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
  [DllImport("user32.dll")] public static extern IntPtr GetKeyboardLayout(uint tid);
  [DllImport("imm32.dll")] public static extern IntPtr ImmGetDefaultIMEWnd(IntPtr h);
}
"@
function Log($m) { $t = (Get-Date).ToUniversalTime().ToString('HH:mm:ss.fff'); "$t $m" | Tee-Object -Append "$Out\steps.log" }
function Shot($name) {
  $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
  $g = [Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
  $bmp.Save("$Out\$name.png"); $g.Dispose(); $bmp.Dispose()
}
function Ms($n) { Start-Sleep -Milliseconds $n }
# vk, scan, flags (1 = extended).
$Keys = @{ LShift = @(0xA0, 0x2A, 0); RShift = @(0xA1, 0x36, 0); LCtrl = @(0xA2, 0x1D, 0); M = @(0x4D, 0x32, 0); C = @(0x43, 0x2E, 0)
  Esc = @(0x1B, 0x01, 0); Ret = @(0x0D, 0x1C, 0); Right = @(0x27, 0x4D, 1) }
function KD($name) { $v = $Keys[$name]; [W]::keybd_event($v[0], $v[1], $v[2], [UIntPtr]::Zero); Log "down $name" }
function KU($name) { $v = $Keys[$name]; [W]::keybd_event($v[0], $v[1], $v[2] -bor 2, [UIntPtr]::Zero); Log "up $name" }
function Tap($name) { $v = $Keys[$name]; [W]::keybd_event($v[0], $v[1], $v[2], [UIntPtr]::Zero); Ms 60; [W]::keybd_event($v[0], $v[1], $v[2] -bor 2, [UIntPtr]::Zero); Log "tap $name" }
function Click($p, $what) { [W]::SetCursorPos($p[0], $p[1]) | Out-Null; Ms 100; [W]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); Ms 80; [W]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero); Log "click $what" }
function FindWin($match) {
  $script:found = [IntPtr]::Zero
  [W]::EnumWindows({ param($h, $l)
    if ([W]::IsWindowVisible($h)) {
      $t = New-Object Text.StringBuilder 256; [W]::GetWindowText($h, $t, 256) | Out-Null
      if (& $match $t.ToString() $h) { $script:found = $h; return $false }
    }
    $true }, [IntPtr]::Zero) | Out-Null
  $script:found
}
# Layout of the window's thread, and the IME's open state and conversion mode (bit 0 = Chinese) as IMM reports them.
function ImeState() {
  $h = [W]::GetForegroundWindow()
  $tid = [W]::GetWindowThreadProcessId($h, [IntPtr]::Zero)
  $hkl = [W]::GetKeyboardLayout($tid).ToInt64()
  $ime = [W]::ImmGetDefaultIMEWnd($h)
  $open = [W]::SendMessage($ime, 0x283, [IntPtr]5, [IntPtr]::Zero).ToInt64()
  $conv = [W]::SendMessage($ime, 0x283, [IntPtr]1, [IntPtr]::Zero).ToInt64()
  $c = New-Object Text.StringBuilder 256; [W]::GetClassName($h, $c, 256) | Out-Null
  'fg={0} rd={1} hkl=0x{2:X} imewnd={3} open={4} conv=0x{5:X}' -f $c, ($h -eq $script:rd), $hkl, ($ime -ne [IntPtr]::Zero), $open, $conv
}
function Check($what) { Log "ime $what $(ImeState)" }
function Layout($klid, $what) {
  $hkl = [W]::LoadKeyboardLayout($klid, 1)
  [W]::PostMessage($script:rd, 0x50, [IntPtr]::Zero, $hkl) | Out-Null
  Ms 1500; Check "layout $what"
}

Log "pinyin binary: $(Test-Path "$env:WINDIR\System32\InputMethod\CHS\ChsIME.exe")"
$cfg = "$env:APPDATA\RustDesk\config"
New-Item -ItemType Directory -Force $cfg | Out-Null
[IO.File]::WriteAllText("$cfg\RustDesk2.toml", "[options]`ncustom-rendezvous-server = '127.0.0.1:1'`nenable-lan-discovery = 'N'`n")
$sb = [Windows.Forms.Screen]::PrimaryScreen.Bounds
function Session($src) {
  Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep 3
  [IO.File]::WriteAllText("$cfg\RustDesk_local.toml", "[options]`ninput-source = '$src'`nenable-check-update = 'N'`n")
  Start-Process $Exe -ArgumentList '--connect', "smoke-host.test:$hostPort", '--password', $hostPw | Out-Null
  Start-Sleep 45
  $script:rd = FindWin { param($t, $h) $c = New-Object Text.StringBuilder 256; [W]::GetClassName($h, $c, 256) | Out-Null; $c.ToString() -eq 'FLUTTER_RUNNER_WIN32_WINDOW' -and $t -like '*smoke-host*' }
  if ($script:rd -eq [IntPtr]::Zero) { $script:rd = FindWin { param($t, $h) $t -like '*Remote Desktop*' } }
  [W]::ShowWindow($script:rd, 1) | Out-Null
  [W]::MoveWindow($script:rd, 0, 0, [int]($sb.Width * 0.7), [int]($sb.Height * 0.92), $true) | Out-Null
  Start-Sleep 3
  $r = New-Object W+RECT; [W]::GetWindowRect($script:rd, [ref]$r) | Out-Null
  $script:img = @([int](($r.Left + $r.Right) / 2), [int](($r.Top + $r.Bottom) / 2 + 20))
  $script:img2 = @([int](($r.Left + $r.Right) / 2 + 120), [int](($r.Top + $r.Bottom) / 2 + 60))
  Log "session [$src] rd=$($script:rd -ne [IntPtr]::Zero) $($r.Left),$($r.Top),$($r.Right),$($r.Bottom)"
  Click $script:img 'session'; Ms 2000; Tap Ret; Ms 1200
}
$monExe = Join-Path $env:RUNNER_TEMP 'keymon.exe'
& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /r:System.Windows.Forms.dll "/out:$monExe" "$PSScriptRoot\keymon.cs" | Out-Host
if (-not (Test-Path $monExe)) { throw 'keymon build failed' }
function After() { Ms 800; Check 'after'; Log 'type m'; Tap M; Ms 900; Tap Esc; Ms 300; Tap Ret; Ms 1000 }
function Scenarios($tag) {
  Log "== SH lone left Shift tap, then again [$tag]"
  Tap LShift; Ms 300; Check 'after 1st tap'; Tap LShift; After
  Log "== SR lone right Shift tap, then again [$tag]"
  Tap RShift; Ms 300; Check 'after 1st tap'; Tap RShift; After
  Log "== SC Shift held, two clicks (select) [$tag]"
  KD LShift; Ms 150; Click $script:img 'a'; Ms 300; Click $script:img2 'b'; Ms 150; KU LShift; After
  Log "== SA Shift held, Right x3 [$tag]"
  KD LShift; Ms 150; Tap Right; Ms 80; Tap Right; Ms 80; Tap Right; Ms 150; KU LShift; After
  Log "== SCC Shift+Right, then Ctrl+Shift+C (copy) [$tag]"
  KD LShift; Ms 150; Tap Right; Ms 100; KD LCtrl; Ms 80; Tap C; Ms 80; KU LCtrl; Ms 80; KU LShift; After
  Log "== CC Ctrl+C [$tag]"
  KD LCtrl; Ms 100; Tap C; Ms 100; KU LCtrl; After
  Log "== SM Shift+M [$tag]"
  KD LShift; Ms 120; Tap M; Ms 120; KU LShift; After
}
foreach ($src in 'Input source 2', 'Input source 1') {
  Session $src
  $tag = $src -replace ' ', ''
  $stop = Join-Path $env:RUNNER_TEMP "keymon-$tag.stop"
  Start-Process $monExe -ArgumentList "$Out\keymon-$tag.txt", $stop | Out-Null
  Start-Sleep 2
  Log "keymon start tick $([Environment]::TickCount)"
  Check 'before'
  Layout '00000804' 'zh-CN'
  Shot "pinyin-$tag"
  foreach ($i in 1, 2) { Scenarios "$src pinyin r$i" }
  Layout '00000409' 'en-US'
  Shot "enus-$tag"
  Scenarios "$src en-US control"
  New-Item -ItemType File $stop | Out-Null
  Start-Sleep 2
  Shot "end-$tag"
}
Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force
Copy-Item -Recurse -Force "$env:APPDATA\RustDesk\log" "$Out\rdlog" -ErrorAction SilentlyContinue
Log '== end'
