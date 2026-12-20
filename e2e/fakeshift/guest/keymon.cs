// Throwaway e2e (not for merge): log every key event the low-level hook is
// shown, with the async state of both Shift keys and Num Lock before it.
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public static class KeyMon
{
    delegate IntPtr HookProc(int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, HookProc fn, IntPtr mod, uint tid);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] static extern short GetKeyState(int vk);
    [DllImport("kernel32.dll")] static extern IntPtr GetModuleHandle(string name);
    [StructLayout(LayoutKind.Sequential)] struct KBD { public uint vk, scan, flags, time; public UIntPtr extra; }

    static HookProc proc = Hook;
    static StreamWriter log;

    static int Down(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0 ? 1 : 0; }

    static IntPtr Hook(int code, IntPtr w, IntPtr l)
    {
        if (code >= 0)
        {
            var k = (KBD)Marshal.PtrToStructure(l, typeof(KBD));
            int msg = w.ToInt32();
            bool up = msg == 0x101 || msg == 0x105;
            log.WriteLine("{0} key vk={1:X2} sc={2:X2} fl={3:X2} {4} pre: L={5} R={6} nl={7}",
                DateTime.UtcNow.ToString("HH:mm:ss.fff"), k.vk, k.scan, k.flags, up ? "up" : "down",
                Down(0xA0), Down(0xA1), GetKeyState(0x90) & 1);
            log.Flush();
        }
        return CallNextHookEx(IntPtr.Zero, code, w, l);
    }

    [STAThread]
    public static void Main(string[] args)
    {
        log = new StreamWriter(args[0], true);
        IntPtr h = SetWindowsHookEx(13, proc, GetModuleHandle(null), 0);
        log.WriteLine("{0} keymon start hook={1}", DateTime.UtcNow.ToString("HH:mm:ss.fff"), h != IntPtr.Zero);
        log.Flush();
        Application.Run();
    }
}
