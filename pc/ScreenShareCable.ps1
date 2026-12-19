# ============================================================
#  Truyền màn hình PC sang app iPhone "Màn hình PC" qua CÁP USB
#  Không cần WiFi, không cần Điểm truy cập cá nhân, không cần Internet.
#  Chạy bằng: Chay-Truyen-Qua-Cap.bat
#  Tuỳ chọn (mặc định đều TỰ ĐỘNG, có thể đổi ngay trong app iPhone > Cài đặt):
#    -Fps 60 -Bitrate 12 -Scale 0.75 -Screen 1 -Codec jpeg -Quality 60 -NoControl
#    -VirtualDisplay   (tạo sẵn màn hình phụ ảo bằng driver Parsec khi khởi động)
# ============================================================
param(
    [int]$Fps = 0,
    [int]$Bitrate = 0,
    [double]$Scale = 1.0,
    [int]$Screen = -1,
    [string]$Codec = "auto",
    [int]$Quality = 60,
    [int]$PhonePort = 5555,
    [switch]$NoControl,
    [switch]$VirtualDisplay
)

try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
$Host.UI.RawUI.WindowTitle = "Truyền màn hình sang iPhone qua cáp USB"
$ErrorActionPreference = 'Stop'

$cs = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using System.Xml;

public static partial class UsbScreenShare
{
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X; public int Y; }
    [StructLayout(LayoutKind.Sequential)] struct CURSORINFO { public int cbSize; public int flags; public IntPtr hCursor; public POINT ptScreenPos; }
    [StructLayout(LayoutKind.Sequential)] struct ICONINFO { public bool fIcon; public int xHotspot; public int yHotspot; public IntPtr hbmMask; public IntPtr hbmColor; }

    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, int dx, int dy, int data, UIntPtr extra);
    [DllImport("user32.dll")] static extern bool GetCursorInfo(ref CURSORINFO pci);
    [DllImport("user32.dll")] static extern bool GetIconInfo(IntPtr hIcon, out ICONINFO info);
    [DllImport("user32.dll")] static extern bool DrawIcon(IntPtr hdc, int x, int y, IntPtr hIcon);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr h);

    const uint LEFTDOWN = 0x02, LEFTUP = 0x04, RIGHTDOWN = 0x08, RIGHTUP = 0x10, WHEEL = 0x0800;

    static TcpListener listener;
    static volatile bool running;
    static int port = 8080;
    static double scale = 1.0;
    static int minFrameMs = 50;
    static bool allowControl = true;
    static Rectangle bounds;
    static ImageCodecInfo jpegCodec;
    static EncoderParameters encParams;
    static readonly object frameLock = new object();
    static byte[] lastFrame;
    static DateTime lastFrameTime = DateTime.MinValue;
    static int clients;
    public static string Html = "";

    /// Đọc toạ độ/kích thước màn hình theo PIXEL THẬT của từng màn hình (kể cả màn để tỉ lệ 125%, 150%…)
    public static void DpiAware()
    {
        try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch { }   // PER_MONITOR_AWARE_V2
        try { if (SetProcessDpiAwarenessContext(new IntPtr(-3))) return; } catch { }   // PER_MONITOR_AWARE
        try { SetProcessDPIAware(); } catch { }
    }

    public static string[] ListScreens()
    {
        List<string> list = new List<string>();
        Screen[] all = Screen.AllScreens;
        for (int i = 0; i < all.Length; i++)
        {
            Rectangle b = all[i].Bounds;
            list.Add(i + ": " + b.Width + "x" + b.Height + (all[i].Primary ? " (man hinh chinh)" : ""));
        }
        return list.ToArray();
    }

    public static void Start(int p, int quality, double sc, int fps, int screenIndex, bool control)
    {
        port = p;
        Configure(quality, sc, fps, screenIndex, control);
        listener = new TcpListener(IPAddress.Any, port);
        listener.Start();
        running = true;
        Thread t = new Thread(AcceptLoop);
        t.IsBackground = true;
        t.Start();
    }

    public static void Configure(int quality, double sc, int fps, int screenIndex, bool control)
    {
        scale = Math.Max(0.2, Math.Min(1.0, sc));
        minFrameMs = 1000 / Math.Max(1, Math.Min(60, fps));
        allowControl = control;
        Screen[] all = Screen.AllScreens;
        Screen s = (screenIndex >= 0 && screenIndex < all.Length) ? all[screenIndex] : Screen.PrimaryScreen;
        bounds = s.Bounds;
        foreach (ImageCodecInfo c in ImageCodecInfo.GetImageEncoders())
            if (c.MimeType == "image/jpeg") jpegCodec = c;
        encParams = new EncoderParameters(1);
        encParams.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, (long)Math.Max(10, Math.Min(95, quality)));
    }

    public static void Stop()
    {
        running = false;
        try { if (listener != null) listener.Stop(); } catch { }
    }

    public static int ClientCount { get { return clients; } }
    public static string ScreenSize { get { return bounds.Width + "x" + bounds.Height; } }

    public static string[] GetAddresses()
    {
        List<string> list = new List<string>();
        foreach (NetworkInterface ni in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (ni.OperationalStatus != OperationalStatus.Up) continue;
            if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
            foreach (UnicastIPAddressInformation a in ni.GetIPProperties().UnicastAddresses)
                if (a.Address.AddressFamily == AddressFamily.InterNetwork)
                    list.Add(a.Address.ToString() + "|" + ni.Description);
        }
        return list.ToArray();
    }

    static void AcceptLoop()
    {
        while (running)
        {
            try
            {
                TcpClient c = listener.AcceptTcpClient();
                Thread t = new Thread(Handle);
                t.IsBackground = true;
                t.Start(c);
            }
            catch { if (!running) break; Thread.Sleep(100); }
        }
    }

    static string ReadHead(Stream s)
    {
        StringBuilder sb = new StringBuilder();
        int state = 0;
        while (true)
        {
            int b = s.ReadByte();
            if (b < 0) return null;
            sb.Append((char)b);
            if (sb.Length > 16384) return null;
            if (b == '\r' && (state == 0 || state == 2)) state++;
            else if (b == '\n' && (state == 1 || state == 3)) { state++; if (state == 4) return sb.ToString(); }
            else state = 0;
        }
    }

    static void Send(Stream s, int code, string status, string type, byte[] body, bool keep)
    {
        if (body == null) body = new byte[0];
        string h = "HTTP/1.1 " + code + " " + status + "\r\n" +
                   (type != null ? "Content-Type: " + type + "\r\n" : "") +
                   "Content-Length: " + body.Length + "\r\n" +
                   "Cache-Control: no-store\r\n" +
                   "Connection: " + (keep ? "keep-alive" : "close") + "\r\n\r\n";
        byte[] hb = Encoding.ASCII.GetBytes(h);
        s.Write(hb, 0, hb.Length);
        if (body.Length > 0) s.Write(body, 0, body.Length);
        s.Flush();
    }

    static Dictionary<string, string> ParseQuery(string q)
    {
        Dictionary<string, string> d = new Dictionary<string, string>();
        foreach (string part in q.Split('&'))
        {
            if (part.Length == 0) continue;
            int i = part.IndexOf('=');
            if (i < 0) d[Uri.UnescapeDataString(part)] = "";
            else d[Uri.UnescapeDataString(part.Substring(0, i))] = Uri.UnescapeDataString(part.Substring(i + 1));
        }
        return d;
    }

    static void Handle(object o)
    {
        TcpClient c = (TcpClient)o;
        Interlocked.Increment(ref clients);
        try
        {
            c.NoDelay = true;
            NetworkStream ns = c.GetStream();
            ns.ReadTimeout = 60000;
            Stream rs = new BufferedStream(ns);
            while (running)
            {
                string head = ReadHead(rs);
                if (head == null) break;
                string[] lines = head.Split(new string[] { "\r\n" }, StringSplitOptions.None);
                string[] parts = lines[0].Split(' ');
                if (parts.Length < 2) break;
                bool keep = !parts[parts.Length - 1].EndsWith("1.0");
                int contentLength = 0;
                for (int i = 1; i < lines.Length; i++)
                {
                    string l = lines[i].ToLowerInvariant();
                    if (l.StartsWith("connection:")) keep = !l.Contains("close");
                    else if (l.StartsWith("content-length:")) int.TryParse(l.Substring(15).Trim(), out contentLength);
                }
                for (int i = 0; i < contentLength && i < 1048576; i++) if (rs.ReadByte() < 0) break;

                string target = parts[1];
                string path = target, query = "";
                int qi = target.IndexOf('?');
                if (qi >= 0) { path = target.Substring(0, qi); query = target.Substring(qi + 1); }

                if (path == "/" || path == "/index.html")
                    Send(ns, 200, "OK", "text/html; charset=utf-8", Encoding.UTF8.GetBytes(Html), keep);
                else if (path == "/frame.jpg")
                {
                    byte[] f = Capture();
                    if (f != null) Send(ns, 200, "OK", "image/jpeg", f, keep);
                    else Send(ns, 503, "Busy", "text/plain", Encoding.ASCII.GetBytes("no frame"), keep);
                }
                else if (path == "/info")
                {
                    string json = "{\"w\":" + bounds.Width + ",\"h\":" + bounds.Height + ",\"control\":" + (allowControl ? "true" : "false") + "}";
                    Send(ns, 200, "OK", "application/json", Encoding.ASCII.GetBytes(json), keep);
                }
                else if (path == "/input")
                {
                    if (allowControl) { try { DoInput(ParseQuery(query)); } catch { } }
                    Send(ns, 204, "No Content", null, null, keep);
                }
                else
                    Send(ns, 404, "Not Found", "text/plain", Encoding.ASCII.GetBytes("404"), keep);

                if (!keep) break;
            }
        }
        catch { }
        finally
        {
            Interlocked.Decrement(ref clients);
            try { c.Close(); } catch { }
        }
    }

    static double Num(Dictionary<string, string> q, string k, double def)
    {
        string v; double r;
        if (q.TryGetValue(k, out v) && double.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out r)) return r;
        return def;
    }

    static void DoInput(Dictionary<string, string> q)
    {
        string t; if (!q.TryGetValue("t", out t)) return;
        double nx = Math.Max(0, Math.Min(1, Num(q, "x", -1)));
        double ny = Math.Max(0, Math.Min(1, Num(q, "y", -1)));
        bool hasPos = q.ContainsKey("x") && q.ContainsKey("y");
        if (hasPos)
            SetCursorPos(bounds.Left + (int)(nx * (bounds.Width - 1)), bounds.Top + (int)(ny * (bounds.Height - 1)));
        switch (t)
        {
            case "click": mouse_event(LEFTDOWN, 0, 0, 0, UIntPtr.Zero); mouse_event(LEFTUP, 0, 0, 0, UIntPtr.Zero); break;
            case "dbl":
                mouse_event(LEFTDOWN, 0, 0, 0, UIntPtr.Zero); mouse_event(LEFTUP, 0, 0, 0, UIntPtr.Zero);
                Thread.Sleep(40);
                mouse_event(LEFTDOWN, 0, 0, 0, UIntPtr.Zero); mouse_event(LEFTUP, 0, 0, 0, UIntPtr.Zero); break;
            case "right": mouse_event(RIGHTDOWN, 0, 0, 0, UIntPtr.Zero); mouse_event(RIGHTUP, 0, 0, 0, UIntPtr.Zero); break;
            case "down": mouse_event(LEFTDOWN, 0, 0, 0, UIntPtr.Zero); break;
            case "up": mouse_event(LEFTUP, 0, 0, 0, UIntPtr.Zero); break;
            case "wheel": mouse_event(WHEEL, 0, 0, (int)Num(q, "d", 0), UIntPtr.Zero); break;
            case "text":
                string s; if (q.TryGetValue("s", out s)) TypeText(s);
                break;
            case "key":
                string k; if (!q.TryGetValue("k", out k)) break;
                ushort vk = 0;
                switch (k)
                {
                    case "back": vk = 0x08; break; case "enter": vk = 0x0D; break; case "tab": vk = 0x09; break;
                    case "esc": vk = 0x1B; break; case "left": vk = 0x25; break; case "up": vk = 0x26; break;
                    case "right": vk = 0x27; break; case "down": vk = 0x28; break; case "del": vk = 0x2E; break;
                }
                int n = (int)Math.Max(1, Math.Min(200, Num(q, "n", 1)));
                if (vk != 0) for (int i = 0; i < n; i++) KeyVk(vk);
                break;
        }
    }

    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Explicit)] struct INPUTUNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public INPUTUNION u; }
    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
    const uint KEYUP = 0x0002, UNICODE = 0x0004;

    static INPUT Key(ushort vk, ushort scan, uint flags)
    {
        INPUT i = new INPUT();
        i.type = 1;
        i.u.ki.wVk = vk; i.u.ki.wScan = scan; i.u.ki.dwFlags = flags;
        return i;
    }

    static void KeyVk(ushort vk)
    {
        INPUT[] a = new INPUT[] { Key(vk, 0, 0), Key(vk, 0, KEYUP) };
        SendInput(2, a, Marshal.SizeOf(typeof(INPUT)));
    }

    static void TypeText(string s)
    {
        if (string.IsNullOrEmpty(s)) return;
        s = s.Normalize(NormalizationForm.FormC);
        List<INPUT> list = new List<INPUT>();
        foreach (char ch in s)
        {
            if (ch == '\n' || ch == '\r') { list.Add(Key(0x0D, 0, 0)); list.Add(Key(0x0D, 0, KEYUP)); continue; }
            list.Add(Key(0, ch, UNICODE));
            list.Add(Key(0, ch, UNICODE | KEYUP));
        }
        INPUT[] arr = list.ToArray();
        SendInput((uint)arr.Length, arr, Marshal.SizeOf(typeof(INPUT)));
    }

    static void DrawCursor(Graphics g)
    {
        CURSORINFO ci = new CURSORINFO();
        ci.cbSize = Marshal.SizeOf(typeof(CURSORINFO));
        if (!GetCursorInfo(ref ci) || (ci.flags & 1) == 0 || ci.hCursor == IntPtr.Zero) return;
        int hx = 0, hy = 0;
        ICONINFO ii;
        if (GetIconInfo(ci.hCursor, out ii))
        {
            hx = ii.xHotspot; hy = ii.yHotspot;
            if (ii.hbmMask != IntPtr.Zero) DeleteObject(ii.hbmMask);
            if (ii.hbmColor != IntPtr.Zero) DeleteObject(ii.hbmColor);
        }
        IntPtr hdc = g.GetHdc();
        try { DrawIcon(hdc, ci.ptScreenPos.X - bounds.Left - hx, ci.ptScreenPos.Y - bounds.Top - hy, ci.hCursor); }
        finally { g.ReleaseHdc(hdc); }
    }

    static byte[] Capture()
    {
        lock (frameLock)
        {
            double age = (DateTime.UtcNow - lastFrameTime).TotalMilliseconds;
            if (lastFrame != null && age < minFrameMs)
            {
                Thread.Sleep((int)(minFrameMs - age));
            }
            try
            {
                using (Bitmap bmp = new Bitmap(bounds.Width, bounds.Height, PixelFormat.Format24bppRgb))
                {
                    using (Graphics g = Graphics.FromImage(bmp))
                    {
                        g.CopyFromScreen(bounds.Left, bounds.Top, 0, 0, bounds.Size, CopyPixelOperation.SourceCopy);
                        try { DrawCursor(g); } catch { }
                    }
                    using (MemoryStream ms = new MemoryStream())
                    {
                        if (scale < 0.999)
                        {
                            int w = Math.Max(1, (int)(bounds.Width * scale));
                            int h = Math.Max(1, (int)(bounds.Height * scale));
                            using (Bitmap small = new Bitmap(w, h, PixelFormat.Format24bppRgb))
                            {
                                using (Graphics g2 = Graphics.FromImage(small))
                                {
                                    g2.InterpolationMode = InterpolationMode.Bilinear;
                                    g2.DrawImage(bmp, 0, 0, w, h);
                                }
                                small.Save(ms, jpegCodec, encParams);
                            }
                        }
                        else bmp.Save(ms, jpegCodec, encParams);
                        lastFrame = ms.ToArray();
                    }
                }
            }
            catch
            {
                // Man hinh khoa / UAC: gui lai khung hinh cu
            }
            lastFrameTime = DateTime.UtcNow;
            return lastFrame;
        }
    }
}

// ===== Thông tin màn hình: tần số quét (Hz) và vị trí DXGI (adapter/output) cho ddagrab =====
public static partial class UsbScreenShare
{
    [ComImport, Guid("7b7166ec-21c7-44ae-b21a-c9ae321ae369"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDXGIFactory
    {
        [PreserveSig] int SetPrivateData(ref Guid name, uint size, IntPtr data);
        [PreserveSig] int SetPrivateDataInterface(ref Guid name, IntPtr unknown);
        [PreserveSig] int GetPrivateData(ref Guid name, ref uint size, IntPtr data);
        [PreserveSig] int GetParent(ref Guid riid, out IntPtr parent);
        [PreserveSig] int EnumAdapters(uint index, out IntPtr adapter);
    }

    [ComImport, Guid("2411e7e1-12ac-4ccf-bd14-9798e8534dc0"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDXGIAdapter
    {
        [PreserveSig] int SetPrivateData(ref Guid name, uint size, IntPtr data);
        [PreserveSig] int SetPrivateDataInterface(ref Guid name, IntPtr unknown);
        [PreserveSig] int GetPrivateData(ref Guid name, ref uint size, IntPtr data);
        [PreserveSig] int GetParent(ref Guid riid, out IntPtr parent);
        [PreserveSig] int EnumOutputs(uint index, out IntPtr output);
    }

    [ComImport, Guid("ae02eedb-c735-4690-8d52-5a8dc20213aa"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDXGIOutput
    {
        [PreserveSig] int SetPrivateData(ref Guid name, uint size, IntPtr data);
        [PreserveSig] int SetPrivateDataInterface(ref Guid name, IntPtr unknown);
        [PreserveSig] int GetPrivateData(ref Guid name, ref uint size, IntPtr data);
        [PreserveSig] int GetParent(ref Guid riid, out IntPtr parent);
        [PreserveSig] int GetDesc(out DXGI_OUTPUT_DESC desc);
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DXGI_OUTPUT_DESC
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        public int Left, Top, Right, Bottom;
        public int AttachedToDesktop;
        public int Rotation;
        public IntPtr Monitor;
    }

    [DllImport("dxgi.dll")] static extern int CreateDXGIFactory1(ref Guid riid, out IntPtr factory);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DEVMODE
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
        public int dmFields;
        public int dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
        public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
        public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettings(string device, int mode, ref DEVMODE dm);

    /// Tần số quét hiện tại của màn hình (Hz), mặc định 60 nếu không đọc được.
    public static int RefreshRate(string device)
    {
        try
        {
            DEVMODE dm = new DEVMODE();
            dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
            if (EnumDisplaySettings(device, -1, ref dm) && dm.dmDisplayFrequency > 1)
                return dm.dmDisplayFrequency;
        }
        catch { }
        return 60;
    }

    /// Tìm adapter/output DXGI ứng với màn hình Windows (theo tên thiết bị \\.\DISPLAYn).
    static bool FindDxgiOutput(string deviceName, out int adapterIdx, out int outputIdx)
    {
        adapterIdx = 0; outputIdx = 0;
        try
        {
            Guid iid = new Guid("770aae78-f26f-4dba-a829-253c83d1b387"); // IDXGIFactory1
            IntPtr fp;
            if (CreateDXGIFactory1(ref iid, out fp) != 0 || fp == IntPtr.Zero) return false;
            IDXGIFactory factory = (IDXGIFactory)Marshal.GetObjectForIUnknown(fp);
            Marshal.Release(fp);
            try
            {
                for (uint a = 0; a < 16; a++)
                {
                    IntPtr ap;
                    if (factory.EnumAdapters(a, out ap) != 0 || ap == IntPtr.Zero) break;
                    IDXGIAdapter adapter = (IDXGIAdapter)Marshal.GetObjectForIUnknown(ap);
                    Marshal.Release(ap);
                    try
                    {
                        for (uint o = 0; o < 16; o++)
                        {
                            IntPtr op;
                            if (adapter.EnumOutputs(o, out op) != 0 || op == IntPtr.Zero) break;
                            IDXGIOutput output = (IDXGIOutput)Marshal.GetObjectForIUnknown(op);
                            Marshal.Release(op);
                            try
                            {
                                DXGI_OUTPUT_DESC d;
                                if (output.GetDesc(out d) == 0 &&
                                    string.Equals((d.DeviceName ?? "").Trim(), deviceName.Trim(), StringComparison.OrdinalIgnoreCase))
                                {
                                    adapterIdx = (int)a; outputIdx = (int)o;
                                    return true;
                                }
                            }
                            finally { Marshal.ReleaseComObject(output); }
                        }
                    }
                    finally { Marshal.ReleaseComObject(adapter); }
                }
            }
            finally { Marshal.ReleaseComObject(factory); }
        }
        catch { }
        return false;
    }
}

// ===== Danh sách màn hình (không phụ thuộc bộ đệm của WinForms) + màn hình ảo Parsec VDD =====
public static partial class UsbScreenShare
{
    public class ScreenInfo
    {
        public string Device;
        public Rectangle Bounds;
        public bool Primary;
        public bool Virtual;
        public string Adapter;
    }

    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }
    delegate bool MonitorEnumProc(IntPtr hMon, IntPtr hdc, ref RECT r, IntPtr data);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct MONITORINFOEX
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public int dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szDevice;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DISPLAY_DEVICE
    {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }

    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc proc, IntPtr data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool GetMonitorInfo(IntPtr hMon, ref MONITORINFOEX mi);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevices(string device, int index, ref DISPLAY_DEVICE dd, int flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int ChangeDisplaySettingsEx(string device, ref DEVMODE dm, IntPtr hwnd, int flags, IntPtr param);

    /// Danh sách màn hình hiện tại: màn hình chính trước, rồi theo vị trí từ trái sang phải.
    public static List<ScreenInfo> GetScreens()
    {
        List<ScreenInfo> list = new List<ScreenInfo>();
        try
        {
            Dictionary<string, string> adapters = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < 64; i++)
            {
                DISPLAY_DEVICE dd = new DISPLAY_DEVICE();
                dd.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE));
                if (!EnumDisplayDevices(null, i, ref dd, 0)) break;
                if (!string.IsNullOrEmpty(dd.DeviceName)) adapters[dd.DeviceName] = dd.DeviceString ?? "";
            }
            MonitorEnumProc cb = delegate (IntPtr h, IntPtr hdc, ref RECT r, IntPtr d)
            {
                MONITORINFOEX mi = new MONITORINFOEX();
                mi.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
                if (GetMonitorInfo(h, ref mi))
                {
                    ScreenInfo s = new ScreenInfo();
                    s.Device = mi.szDevice;
                    s.Bounds = new Rectangle(mi.rcMonitor.Left, mi.rcMonitor.Top, mi.rcMonitor.Right - mi.rcMonitor.Left, mi.rcMonitor.Bottom - mi.rcMonitor.Top);
                    s.Primary = (mi.dwFlags & 1) != 0;
                    string ad;
                    s.Adapter = adapters.TryGetValue(mi.szDevice ?? "", out ad) ? ad : "";
                    string low = s.Adapter.ToLowerInvariant();
                    s.Virtual = low.Contains("parsec") || low.Contains("virtual") || low.Contains("idd");
                    list.Add(s);
                }
                return true;
            };
            EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, cb, IntPtr.Zero);
            GC.KeepAlive(cb);
        }
        catch { }
        if (list.Count == 0)
        {
            // Dự phòng (ví dụ khi chạy thử ngoài Windows)
            foreach (Screen sc in Screen.AllScreens)
            {
                ScreenInfo s = new ScreenInfo();
                s.Device = sc.DeviceName; s.Bounds = sc.Bounds; s.Primary = sc.Primary; s.Adapter = ""; s.Virtual = false;
                list.Add(s);
            }
        }
        list.Sort(delegate (ScreenInfo a, ScreenInfo b)
        {
            if (a.Primary != b.Primary) return a.Primary ? -1 : 1;
            if (a.Bounds.Left != b.Bounds.Left) return a.Bounds.Left.CompareTo(b.Bounds.Left);
            return a.Bounds.Top.CompareTo(b.Bounds.Top);
        });
        return list;
    }

    // ---------- Parsec Virtual Display Driver ----------
    [StructLayout(LayoutKind.Sequential)]
    struct SP_DEVICE_INTERFACE_DATA { public int cbSize; public Guid InterfaceClassGuid; public int Flags; public IntPtr Reserved; }

    [DllImport("setupapi.dll", SetLastError = true)] static extern IntPtr SetupDiGetClassDevs(ref Guid g, IntPtr enumerator, IntPtr hwnd, int flags);
    [DllImport("setupapi.dll", SetLastError = true)] static extern bool SetupDiEnumDeviceInterfaces(IntPtr info, IntPtr devData, ref Guid g, int index, ref SP_DEVICE_INTERFACE_DATA data);
    [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool SetupDiGetDeviceInterfaceDetail(IntPtr info, ref SP_DEVICE_INTERFACE_DATA data, IntPtr detail, int size, out int required, IntPtr devData);
    [DllImport("setupapi.dll")] static extern bool SetupDiDestroyDeviceInfoList(IntPtr info);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr CreateFile(string name, uint access, uint share, IntPtr sec, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool DeviceIoControl(IntPtr h, uint code, IntPtr inBuf, int inSize, IntPtr outBuf, int outSize, IntPtr returned, IntPtr overlapped);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetOverlappedResultEx(IntPtr h, IntPtr overlapped, out int transferred, int ms, bool alertable);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateEvent(IntPtr sec, bool manualReset, bool initialState, IntPtr name);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool CancelIoEx(IntPtr h, IntPtr overlapped);

    const uint VDD_ADD = 0x0022e004, VDD_REMOVE = 0x0022a008, VDD_UPDATE = 0x0022a00c;
    static IntPtr vddHandle = IntPtr.Zero;
    static readonly object vddIoLock = new object();
    static readonly object vddStateLock = new object();
    static int vddIndex = -1;
    static Thread vddKeepAlive;
    static volatile bool vddAvailable;
    static volatile bool vddWanted;
    static int phoneW, phoneH;
    public static volatile string VddStatus = "";
    public static volatile string VddDiag = "";
    /// true khi không tạo được màn hình phụ vì thiếu driver / bị tắt / thiếu quyền
    public static volatile bool VddNeedsHelp;

    /// Đang dùng màn hình ảo của driver khác (VirtualDrivers VDD, RustDesk…) – không cần tạo bằng Parsec
    static volatile bool genericVirtual;

    public static bool VddActive { get { return vddIndex >= 0 || genericVirtual; } }

    /// Windows đang có màn hình ảo nào bật trên desktop không
    public static bool HasVirtualScreen() { return FindVirtualScreen(GetScreens()) >= 0; }

    /// Driver Parsec VDD đã sẵn sàng (mở được thiết bị)?
    public static bool ParsecReady()
    {
        if (vddHandle != IntPtr.Zero) return true;
        IntPtr h = VddOpen();
        if (h == IntPtr.Zero) return false;
        vddHandle = h;
        vddAvailable = true;
        return true;
    }

    /// Có card màn hình ảo nhưng màn hình của nó chưa được gắn vào desktop?
    static bool HasDetachedVirtualAdapter()
    {
        try
        {
            for (int i = 0; i < 64; i++)
            {
                DISPLAY_DEVICE dd = new DISPLAY_DEVICE();
                dd.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE));
                if (!EnumDisplayDevices(null, i, ref dd, 0)) break;
                string low = (dd.DeviceString ?? "").ToLowerInvariant();
                bool virt = low.Contains("parsec") || low.Contains("virtual") || low.Contains("idd");
                if (virt && (dd.StateFlags & 1) == 0) return true;   // chưa ATTACHED_TO_DESKTOP
            }
        }
        catch { }
        return false;
    }

    static void ForceExtend()
    {
        try { Process.Start(new ProcessStartInfo("DisplaySwitch.exe", "/extend") { UseShellExecute = false, CreateNoWindow = true }); } catch { }
    }

    /// Dùng màn hình ảo sẵn có của driver khác. true nếu có.
    static bool UseGenericVirtual()
    {
        int found = FindVirtualScreen(GetScreens());
        if (found < 0 && HasDetachedVirtualAdapter())
        {
            ForceExtend();
            for (int t = 0; t < 24 && found < 0; t++) { Thread.Sleep(250); found = FindVirtualScreen(GetScreens()); }
        }
        if (found < 0) return false;
        List<ScreenInfo> list = GetScreens();
        found = FindVirtualScreen(list);
        if (found < 0) return false;
        genericVirtual = true;
        string mode = PickVirtualMode(list[found].Device);
        VddStatus = "Dùng màn hình ảo " + (list[found].Adapter ?? "") + (mode.Length > 0 ? " " + mode : "") + ". Kéo cửa sổ sang phải màn hình chính để đưa lên iPhone.";
        return true;
    }

    static IntPtr VddOpen()
    {
        Guid g = new Guid("00b41627-04c4-429e-a26e-0265cf50c8fa");
        IntPtr info;
        int found = 0, lastErr = 0;
        try { info = SetupDiGetClassDevs(ref g, IntPtr.Zero, IntPtr.Zero, 0x02 | 0x10); } // DIGCF_PRESENT | DIGCF_DEVICEINTERFACE
        catch (Exception ex) { VddDiag = "SetupAPI lỗi: " + ex.Message; return IntPtr.Zero; }
        if (info == IntPtr.Zero || info == new IntPtr(-1)) { VddDiag = "SetupDiGetClassDevs lỗi " + Marshal.GetLastWin32Error(); return IntPtr.Zero; }
        try
        {
            for (int i = 0; i < 16; i++)
            {
                SP_DEVICE_INTERFACE_DATA d = new SP_DEVICE_INTERFACE_DATA();
                d.cbSize = Marshal.SizeOf(typeof(SP_DEVICE_INTERFACE_DATA));
                if (!SetupDiEnumDeviceInterfaces(info, IntPtr.Zero, ref g, i, ref d)) break;
                found++;
                int req;
                SetupDiGetDeviceInterfaceDetail(info, ref d, IntPtr.Zero, 0, out req, IntPtr.Zero);
                if (req <= 0) continue;
                IntPtr det = Marshal.AllocHGlobal(req);
                try
                {
                    Marshal.WriteInt32(det, IntPtr.Size == 8 ? 8 : 6);
                    if (!SetupDiGetDeviceInterfaceDetail(info, ref d, det, req, out req, IntPtr.Zero)) continue;
                    string path = Marshal.PtrToStringUni(new IntPtr(det.ToInt64() + 4));
                    // GENERIC_READ|WRITE, share all, OPEN_EXISTING, NORMAL|NO_BUFFERING|OVERLAPPED|WRITE_THROUGH
                    IntPtr h = CreateFile(path, 0xC0000000u, 7u, IntPtr.Zero, 3u, 0xE0000080u, IntPtr.Zero);
                    if (h != IntPtr.Zero && h != new IntPtr(-1)) { VddDiag = "OK"; return h; }
                    lastErr = Marshal.GetLastWin32Error();
                }
                finally { Marshal.FreeHGlobal(det); }
            }
        }
        finally { SetupDiDestroyDeviceInfoList(info); }
        if (found == 0) VddDiag = "NOTFOUND";
        else if (lastErr == 5) VddDiag = "ACCESS";
        else VddDiag = "OPENERR " + lastErr;
        return IntPtr.Zero;
    }

    /// Thử lại tạo màn hình phụ (sau khi bật driver / chạy quyền Admin)
    public static void RetryVirtualDisplay() { SetVirtualDisplay(true); }

    static int VddIo(uint code, byte[] data)
    {
        lock (vddIoLock)
        {
            if (vddHandle == IntPtr.Zero) return -1;
            IntPtr inBuf = Marshal.AllocHGlobal(32), outBuf = Marshal.AllocHGlobal(8), ov = Marshal.AllocHGlobal(64);
            IntPtr ev = CreateEvent(IntPtr.Zero, true, false, IntPtr.Zero);
            bool pending = false;
            try
            {
                byte[] zero = new byte[64];
                Marshal.Copy(zero, 0, inBuf, 32);
                Marshal.Copy(zero, 0, outBuf, 8);
                Marshal.Copy(zero, 0, ov, 64);
                if (data != null) Marshal.Copy(data, 0, inBuf, Math.Min(32, data.Length));
                Marshal.WriteIntPtr(ov, IntPtr.Size * 2 + 8, ev);   // OVERLAPPED.hEvent
                DeviceIoControl(vddHandle, code, inBuf, 32, outBuf, 4, IntPtr.Zero, ov);
                int n;
                if (!GetOverlappedResultEx(vddHandle, ov, out n, 5000, false))
                {
                    CancelIoEx(vddHandle, ov);
                    pending = true;   // không giải phóng bộ đệm khi thao tác có thể còn treo
                    return -1;
                }
                return Marshal.ReadInt32(outBuf);
            }
            finally
            {
                if (!pending)
                {
                    if (ev != IntPtr.Zero) CloseHandle(ev);
                    Marshal.FreeHGlobal(inBuf); Marshal.FreeHGlobal(outBuf); Marshal.FreeHGlobal(ov);
                }
            }
        }
    }

    /// Kiểm tra máy có Parsec VDD không (gọi lúc khởi động).
    public static bool VddProbe()
    {
        try
        {
            IntPtr h = VddOpen();
            if (h == IntPtr.Zero)
            {
                vddAvailable = FindVirtualScreen(GetScreens()) >= 0 || HasDetachedVirtualAdapter();
                return vddAvailable;
            }
            vddHandle = h;
            vddAvailable = true;
            return true;
        }
        catch { vddAvailable = false; return false; }
    }

    static int FindVirtualScreen(List<ScreenInfo> list)
    {
        for (int i = 0; i < list.Count; i++) if (list[i].Virtual && !list[i].Primary) return i;
        return -1;
    }

    /// Tạo màn hình ảo. Chạy vài giây, gọi ở luồng phụ.
    public static bool VddStart()
    {
        lock (vddStateLock)
        {
            VddNeedsHelp = false;
            if (vddIndex >= 0 || genericVirtual) return true;
            // Đã có sẵn màn hình ảo (vd. do app ParsecVDisplay tạo): dùng luôn, không tạo thêm
            {
                List<ScreenInfo> cur = GetScreens();
                int ex = FindVirtualScreen(cur);
                if (ex >= 0)
                {
                    genericVirtual = true;
                    vddAvailable = true;
                    string m = PickVirtualMode(cur[ex].Device);
                    VddStatus = "Dùng màn hình ảo có sẵn (" + (cur[ex].Adapter ?? "") + (m.Length > 0 ? ", " + m : "") + "). Kéo cửa sổ sang màn hình đó để đưa lên iPhone.";
                    return true;
                }
            }
            if (vddHandle == IntPtr.Zero) vddHandle = VddOpen();
            if (vddHandle == IntPtr.Zero)
            {
                // Không có Parsec: thử màn hình ảo của driver khác
                if (UseGenericVirtual()) { vddAvailable = true; return true; }
                vddAvailable = false;
                if (VddDiag == "ACCESS")
                    VddStatus = "Driver Parsec có nhưng bị từ chối truy cập: cần chạy bằng quyền Admin.";
                else if (VddDiag == "NOTFOUND")
                    VddStatus = "Chưa có màn hình ảo nào đang bật trong Windows (chưa có driver, hoặc driver chưa tạo màn hình).";
                else
                    VddStatus = "Không mở được driver Parsec (" + VddDiag + ").";
                VddNeedsHelp = true;
                return false;
            }
            vddAvailable = true;
            if (vddKeepAlive == null || !vddKeepAlive.IsAlive)
            {
                vddKeepAlive = new Thread(delegate ()
                {
                    while (vddHandle != IntPtr.Zero && (vddWanted || vddIndex >= 0))
                    {
                        VddIo(VDD_UPDATE, null);
                        Thread.Sleep(50);
                    }
                });
                vddKeepAlive.IsBackground = true;
                vddKeepAlive.Start();
            }
            VddStatus = "Đang tạo màn hình ảo…";
            int idx = VddIo(VDD_ADD, null);
            VddIo(VDD_UPDATE, null);
            if (idx < 0)
            {
                VddStatus = "Driver Parsec không tạo được màn hình ảo.";
                return false;
            }
            vddIndex = idx;

            // Chờ Windows nhận màn hình mới
            int found = -1;
            for (int t = 0; t < 24 && found < 0; t++) { Thread.Sleep(250); found = FindVirtualScreen(GetScreens()); }
            if (found < 0)
            {
                // Có thể Windows đang để "Chỉ màn hình PC" hoặc "Nhân bản": chuyển sang Mở rộng
                ForceExtend();
                for (int t = 0; t < 24 && found < 0; t++) { Thread.Sleep(250); found = FindVirtualScreen(GetScreens()); }
            }
            if (found < 0)
            {
                VddStatus = "Đã tạo màn hình ảo nhưng Windows chưa bật nó. Nhấn Win+P và chọn 'Mở rộng' (Extend).";
                return true;
            }
            List<ScreenInfo> list = GetScreens();
            string mode = PickVirtualMode(list[found].Device);
            VddStatus = "Đã tạo màn hình phụ" + (mode.Length > 0 ? " " + mode : "") + ". Kéo cửa sổ sang phải màn hình chính để đưa lên iPhone.";
            return true;
        }
    }

    public static void VddStop()
    {
        lock (vddStateLock)
        {
            if (genericVirtual)
            {
                genericVirtual = false;
                VddStatus = "Đã quay về màn hình chính (màn hình ảo của driver vẫn còn trong Windows).";
            }
            if (vddIndex >= 0)
            {
                int i = vddIndex;
                VddIo(VDD_REMOVE, new byte[] { (byte)(i >> 8), (byte)i });   // chỉ số 16-bit big-endian
                VddIo(VDD_UPDATE, null);
                vddIndex = -1;
                VddStatus = "Đã gỡ màn hình phụ.";
            }
        }
    }

    /// Chọn độ phân giải của màn hình ảo gần tỉ lệ màn iPhone nhất.
    static string PickVirtualMode(string device)
    {
        try
        {
            if (phoneW <= 0 || phoneH <= 0) phoneSizeChanged = true;
            double aspect = (phoneW > 0 && phoneH > 0) ? Math.Max(phoneW, phoneH) / (double)Math.Min(phoneW, phoneH) : 16.0 / 9.0;
            int wantHz = phoneMaxFps > 0 ? phoneMaxFps : 60;
            DEVMODE best = default(DEVMODE);
            bool ok = false;
            double bestScore = double.MaxValue;
            for (int i = 0; i < 4000; i++)
            {
                DEVMODE m = new DEVMODE();
                m.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
                if (!EnumDisplaySettings(device, i, ref m)) break;
                if (m.dmPelsHeight < 600 || m.dmPelsWidth < m.dmPelsHeight || m.dmPelsWidth > 3840) continue;
                double a = m.dmPelsWidth / (double)m.dmPelsHeight;
                int nativeW = Math.Max(phoneW, phoneH), nativeH = Math.Min(phoneW, phoneH);
                bool exact = nativeW > 0 && m.dmPelsWidth == nativeW && m.dmPelsHeight == nativeH;
                double score = Math.Abs(a - aspect) * 1000
                             + (exact ? -500 : 0)
                             + Math.Abs(m.dmPelsHeight - 1080) * 0.05
                             + Math.Abs(m.dmDisplayFrequency - wantHz) * 0.3;
                if (score < bestScore) { bestScore = score; best = m; ok = true; }
            }
            if (!ok) return "";
            best.dmFields = 0x80000 | 0x100000 | 0x400000;   // rộng, cao, tần số
            ChangeDisplaySettingsEx(device, ref best, IntPtr.Zero, 0, IntPtr.Zero);
            return best.dmPelsWidth + "x" + best.dmPelsHeight + "@" + best.dmDisplayFrequency + "Hz";
        }
        catch { return ""; }
    }
}

// ===== Truyền qua cáp USB bằng kênh usbmux của Apple (không cần mạng) =====
//  Gói tin: [4 byte độ dài BE][1 byte loại][dữ liệu]
//   PC -> iPhone : 1 = ảnh JPEG, 2 = thông tin/trạng thái (query string), 3 = 1 khung video H.264 (Annex B)
//   iPhone -> PC : 10 = đã hiện xong 1 ảnh JPEG, 11 = lệnh chuột/phím, 12 = cài đặt, 13 = xin khung gốc (keyframe)
public static partial class UsbScreenShare
{
    static volatile bool cableRunning;
    static int phonePort = 5555;
    static volatile string cableStatus = "Đang khởi động…";
    static int sentFrames;
    static long sentBytes;
    public static string MuxHost = "127.0.0.1";
    public static int MuxPort = 27015;

    // ffmpeg
    public static string FfmpegPath = null;
    public static string TestCaptureArgs = null;     // chỉ dùng khi kiểm thử
    static volatile string encoderName = null;
    static volatile string h264Problem = null;
    static volatile string lastFfmpegError = "";
    static int goodVariant = -1;
    static readonly object procLock = new object();
    static Process curProc;

    // Cài đặt (mặc định từ PC, iPhone có thể đổi)
    static readonly object setLock = new object();
    static int setScreen = -1, setFps = 0, setBitrate = 0, phoneMaxFps = 60;
    static double setScale = 1.0;
    static string setCodec = "auto";
    static volatile bool restartFlag;
    static volatile bool tunnelAlive;
    static DateTime lastKeyReq = DateTime.MinValue;
    static readonly ManualResetEvent settingsEvent = new ManualResetEvent(false);

    // Trạng thái đang chạy
    static int curScreen, curFps, curBitrate, curW, curH, curHz;
    static string curDevice = "";
    static string lastPhoneVd = null;
    static bool phoneSizeChanged;
    static string curMode = "jpeg";

    // JPEG: chờ iPhone báo đã hiện
    static readonly object jpegLock = new object();
    static int jpegInflight;

    public static string CableStatus { get { return cableStatus; } }
    public static string Encoder { get { return encoderName ?? "(chưa có)"; } }
    public static int TakeFrameCount() { return Interlocked.Exchange(ref sentFrames, 0); }
    public static long TakeByteCount() { return Interlocked.Exchange(ref sentBytes, 0); }

    public static void StartCable(int iphonePort, int quality, double sc, int fps, int screenIndex, bool control, int bitrate, string codec)
    {
        phonePort = iphonePort;
        setScreen = screenIndex; setFps = fps; setBitrate = bitrate; setScale = Math.Max(0.25, Math.Min(1.0, sc));
        setCodec = string.IsNullOrEmpty(codec) ? "auto" : codec.ToLowerInvariant();
        Configure(quality, 1.0, 30, screenIndex < 0 ? PrimaryIndex() : screenIndex, control);
        cableRunning = true;
        running = true;
        Thread t = new Thread(delegate ()
        {
            VddProbe();
            if (vddWanted) VddStart();
            if (FfmpegPath != null && setCodec != "jpeg")
            {
                cableStatus = "Đang dò bộ mã hoá video (NVIDIA / Intel / AMD / CPU)…";
                encoderName = DetectEncoder();
                if (encoderName == null) h264Problem = "ffmpeg không mã hoá được H.264";
            }
            CableLoop();
        });
        t.IsBackground = true;
        t.Start();
    }

    public static void StopCable()
    {
        cableRunning = false; running = false;
        lock (procLock) { KillProc(curProc); }
        vddWanted = false;
        try { VddStop(); } catch { }
    }

    static int PrimaryIndex()
    {
        Screen[] all = Screen.AllScreens;
        for (int i = 0; i < all.Length; i++) if (all[i].Primary) return i;
        return 0;
    }

    /// Bật màn hình phụ ảo ngay khi khởi động (tham số -VirtualDisplay)
    public static void WantVirtualDisplay(bool on) { vddWanted = on; }

    static void SetVirtualDisplay(bool on)
    {
        vddWanted = on;
        Thread t = new Thread(delegate ()
        {
            if (on) VddStart(); else VddStop();
            RequestRestart();
        });
        t.IsBackground = true;
        t.Start();
    }

    // ---------- ffmpeg ----------
    static void KillProc(Process p)
    {
        if (p == null) return;
        try { if (!p.HasExited) p.Kill(); } catch { }
    }

    static int RunQuiet(string exe, string args, int timeoutMs)
    {
        try
        {
            Process p = new Process();
            p.StartInfo.FileName = exe;
            p.StartInfo.Arguments = args;
            p.StartInfo.UseShellExecute = false;
            p.StartInfo.RedirectStandardOutput = true;
            p.StartInfo.RedirectStandardError = true;
            p.StartInfo.CreateNoWindow = true;
            p.Start();
            p.StandardOutput.ReadToEndAsync();
            p.StandardError.ReadToEndAsync();
            if (!p.WaitForExit(timeoutMs)) { KillProc(p); return -1; }
            return p.ExitCode;
        }
        catch { return -1; }
    }

    static string DetectEncoder()
    {
        string[] cands = { "h264_nvenc", "h264_qsv", "h264_amf", "libx264" };
        foreach (string c in cands)
        {
            int r = RunQuiet(FfmpegPath, "-hide_banner -loglevel error -f lavfi -i color=c=black:s=1280x720:r=30 -frames:v 5 -pix_fmt nv12 -c:v " + c + " -f null -", 20000);
            if (r == 0) return c;
        }
        return null;
    }

    static string EncArgs(string enc, int fps, int br)
    {
        string b = br + "M", half = Math.Max(1, br / 2) + "M", g = (fps * 2).ToString();
        switch (enc)
        {
            case "h264_nvenc":
                return "-c:v h264_nvenc -preset p1 -tune ull -zerolatency 1 -rc cbr -b:v " + b + " -maxrate " + b + " -bufsize " + half + " -bf 0 -g " + g + " -profile:v high";
            case "h264_qsv":
                return "-c:v h264_qsv -preset veryfast -b:v " + b + " -maxrate " + b + " -bufsize " + half + " -bf 0 -g " + g + " -async_depth 1 -profile:v high";
            case "h264_amf":
                return "-c:v h264_amf -usage ultralowlatency -quality speed -rc cbr -b:v " + b + " -maxrate " + b + " -bufsize " + half + " -bf 0 -g " + g + " -profile:v high";
            default:
                return "-c:v libx264 -preset ultrafast -tune zerolatency -b:v " + b + " -maxrate " + b + " -bufsize " + half + " -g " + g + " -profile:v high";
        }
    }

    // Các cách chụp màn hình, thử lần lượt: 0 = GPU trọn gói (chỉ NVIDIA, không thu nhỏ), 1 = chụp GPU + chuyển về CPU
    static List<string> CaptureVariants(int adapter, int output, int fps, int w, int h, bool scaled)
    {
        List<string> v = new List<string>();
        if (TestCaptureArgs != null)
        {
            v.Add(TestCaptureArgs.Replace("{fps}", fps.ToString()).Replace("{w}", w.ToString()).Replace("{h}", h.ToString()));
            return v;
        }
        string dev = "-init_hw_device d3d11va=dd:" + adapter + " -filter_hw_device dd ";
        string grab = "ddagrab=output_idx=" + output + ":framerate=" + fps + ":draw_mouse=1";
        if (encoderName == "h264_nvenc" && !scaled)
            v.Add(dev + "-filter_complex \"" + grab + "[v]\" -map \"[v]\"");
        else if (encoderName == "h264_qsv")
            // Intel: chụp + đổi màu/thu phóng + mã hoá đều trên card Intel, CPU gần như rảnh
            v.Add("-init_hw_device d3d11va=dd:" + adapter + " -init_hw_device qsv=qs@dd -filter_hw_device dd " +
                  "-filter_complex \"" + grab + ",hwmap=derive_device=qsv,format=qsv,scale_qsv=w=" + w + ":h=" + h + ":format=nv12[v]\" -map \"[v]\"");
        else
            v.Add(null);
        v.Add(dev + "-filter_complex \"" + grab + ",hwdownload,format=bgra,scale=" + w + ":" + h + ":flags=bilinear,format=nv12[v]\" -map \"[v]\"");
        return v;
    }

    // ---------- usbmux ----------
    static string PlistMsg(string type, string extra)
    {
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
               "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n" +
               "<plist version=\"1.0\"><dict>" +
               "<key>MessageType</key><string>" + type + "</string>" +
               "<key>ClientVersionString</key><string>usb-screen-share</string>" +
               "<key>ProgName</key><string>usb-screen-share</string>" +
               "<key>kLibUSBMuxVersion</key><integer>3</integer>" +
               extra + "</dict></plist>\n";
    }

    static void MuxSend(Stream s, string xml, int tag)
    {
        byte[] body = Encoding.UTF8.GetBytes(xml);
        byte[] h = new byte[16];
        WriteLE(h, 0, 16 + body.Length);
        WriteLE(h, 4, 1);
        WriteLE(h, 8, 8);
        WriteLE(h, 12, tag);
        s.Write(h, 0, 16);
        s.Write(body, 0, body.Length);
        s.Flush();
    }

    static void WriteLE(byte[] b, int o, int v) { b[o] = (byte)v; b[o + 1] = (byte)(v >> 8); b[o + 2] = (byte)(v >> 16); b[o + 3] = (byte)(v >> 24); }

    static void ReadExact(Stream s, byte[] buf, int off, int count)
    {
        while (count > 0)
        {
            int n = s.Read(buf, off, count);
            if (n <= 0) throw new IOException("closed");
            off += n; count -= n;
        }
    }

    static XmlDocument MuxRead(Stream s)
    {
        byte[] h = new byte[16];
        ReadExact(s, h, 0, 16);
        int len = BitConverter.ToInt32(h, 0);
        if (len < 16 || len > 4 * 1024 * 1024) throw new IOException("bad usbmux packet");
        byte[] body = new byte[len - 16];
        ReadExact(s, body, 0, body.Length);
        XmlReaderSettings st = new XmlReaderSettings();
        st.DtdProcessing = DtdProcessing.Ignore;
        st.XmlResolver = null;
        XmlDocument doc = new XmlDocument();
        doc.XmlResolver = null;
        using (XmlReader r = XmlReader.Create(new MemoryStream(body), st)) doc.Load(r);
        return doc;
    }

    static XmlNode DictGet(XmlNode dict, string key)
    {
        if (dict == null) return null;
        for (XmlNode n = dict.FirstChild; n != null; n = n.NextSibling)
        {
            if (n.NodeType == XmlNodeType.Element && n.Name == "key" && n.InnerText == key)
            {
                XmlNode v = n.NextSibling;
                while (v != null && v.NodeType != XmlNodeType.Element) v = v.NextSibling;
                return v;
            }
        }
        return null;
    }

    static XmlNode RootDict(XmlDocument d)
    {
        XmlNode plist = d.DocumentElement;
        if (plist == null) return null;
        foreach (XmlNode n in plist.ChildNodes) if (n.NodeType == XmlNodeType.Element && n.Name == "dict") return n;
        return null;
    }

    static TcpClient MuxOpen()
    {
        TcpClient c = new TcpClient();
        c.NoDelay = true;
        c.Connect(MuxHost, MuxPort);
        return c;
    }

    static int FindDevice()
    {
        using (TcpClient c = MuxOpen())
        {
            NetworkStream s = c.GetStream();
            s.ReadTimeout = 5000;
            MuxSend(s, PlistMsg("ListDevices", ""), 1);
            XmlNode arr = DictGet(RootDict(MuxRead(s)), "DeviceList");
            if (arr == null) return -1;
            foreach (XmlNode d in arr.ChildNodes)
            {
                if (d.NodeType != XmlNodeType.Element || d.Name != "dict") continue;
                XmlNode props = DictGet(d, "Properties");
                XmlNode type = DictGet(props, "ConnectionType");
                XmlNode id = DictGet(d, "DeviceID") ?? DictGet(props, "DeviceID");
                if (id == null) continue;
                if (type != null && type.InnerText != "USB") continue;
                return int.Parse(id.InnerText, CultureInfo.InvariantCulture);
            }
        }
        return -1;
    }

    static TcpClient ConnectDevice(int deviceId, int port)
    {
        TcpClient c = MuxOpen();
        try
        {
            NetworkStream s = c.GetStream();
            s.ReadTimeout = 5000;
            int swapped = ((port & 0xFF) << 8) | ((port >> 8) & 0xFF);
            MuxSend(s, PlistMsg("Connect",
                "<key>DeviceID</key><integer>" + deviceId + "</integer>" +
                "<key>PortNumber</key><integer>" + swapped + "</integer>"), 2);
            XmlNode num = DictGet(RootDict(MuxRead(s)), "Number");
            if (num != null && num.InnerText.Trim() == "0")
            {
                s.ReadTimeout = Timeout.Infinite;
                return c;
            }
        }
        catch { }
        c.Close();
        return null;
    }

    static void CableLoop()
    {
        while (cableRunning)
        {
            TcpClient tunnel = null;
            try
            {
                int dev;
                try { dev = FindDevice(); }
                catch (SocketException)
                {
                    cableStatus = "Không thấy dịch vụ Apple Mobile Device trên PC. Cài iTunes / Apple Devices / 3uTools rồi chạy lại.";
                    Thread.Sleep(2000); continue;
                }
                if (dev < 0)
                {
                    cableStatus = "Chưa thấy iPhone. Cắm cáp, mở khoá iPhone, bấm 'Tin cậy'.";
                    Thread.Sleep(1500); continue;
                }
                tunnel = ConnectDevice(dev, phonePort);
                if (tunnel == null)
                {
                    cableStatus = "Đã thấy iPhone. Hãy MỞ APP 'Màn hình PC' trên iPhone.";
                    Thread.Sleep(1500); continue;
                }
                StreamTo(tunnel);
                if (cableRunning) cableStatus = "Mất kết nối với app, đang thử lại…";
            }
            catch (Exception ex) { cableStatus = "Lỗi: " + ex.Message + " – đang thử lại…"; }
            finally { if (tunnel != null) try { tunnel.Close(); } catch { } }
            Thread.Sleep(800);
        }
    }

    static void WritePacket(Stream s, byte type, byte[] payload, int off, int n)
    {
        byte[] h = new byte[5];
        h[0] = (byte)(n >> 24); h[1] = (byte)(n >> 16); h[2] = (byte)(n >> 8); h[3] = (byte)n; h[4] = type;
        s.Write(h, 0, 5);
        if (n > 0) s.Write(payload, off, n);
        s.Flush();
    }

    static void WritePacket(Stream s, byte type, byte[] payload) { WritePacket(s, type, payload, 0, payload.Length); }

    // ---------- Cài đặt từ iPhone ----------
    static void ApplySettings(string q)
    {
        Dictionary<string, string> d = ParseQuery(q);
        bool changed = false;
        lock (setLock)
        {
            int iv; double dv; string sv;
            if (d.TryGetValue("screen", out sv) && int.TryParse(sv, out iv) && iv != setScreen) { setScreen = iv; changed = true; }
            if (d.TryGetValue("fps", out sv) && int.TryParse(sv, out iv) && iv != setFps) { setFps = iv; changed = true; }
            if (d.TryGetValue("br", out sv) && int.TryParse(sv, out iv) && iv != setBitrate) { setBitrate = iv; changed = true; }
            if (d.TryGetValue("maxfps", out sv) && int.TryParse(sv, out iv) && iv > 0 && iv != phoneMaxFps) { phoneMaxFps = iv; changed = true; }
            if (d.TryGetValue("scale", out sv) && double.TryParse(sv, NumberStyles.Float, CultureInfo.InvariantCulture, out dv))
            {
                dv = Math.Max(0.25, Math.Min(1.0, dv));
                if (Math.Abs(dv - setScale) > 0.001) { setScale = dv; changed = true; }
            }
            if (d.TryGetValue("codec", out sv) && sv.Length > 0 && sv != setCodec) { setCodec = sv; changed = true; }
            if (d.TryGetValue("pw", out sv) && int.TryParse(sv, out iv) && iv != phoneW) { phoneW = iv; phoneSizeChanged = true; }
            if (d.TryGetValue("ph", out sv) && int.TryParse(sv, out iv) && iv != phoneH) { phoneH = iv; phoneSizeChanged = true; }
        }
        string vs;
        if (d.TryGetValue("vd", out vs))
        {
            // Lần đầu chỉ dùng để BẬT (không gỡ màn hình phụ đã tạo bằng -VirtualDisplay); về sau theo công tắc trên iPhone
            bool want = vs == "1";
            bool first = lastPhoneVd == null;
            bool flipped = !first && vs != lastPhoneVd;
            lastPhoneVd = vs;
            bool on = vddWanted && (vddIndex >= 0 || genericVirtual);
            if ((first && want && !on) || (flipped && want != on)) SetVirtualDisplay(want);
        }
        // Biết kích thước iPhone rồi: chỉnh màn hình phụ ảo về đúng tỉ lệ iPhone
        if (phoneSizeChanged && VddActive)
        {
            phoneSizeChanged = false;
            Thread t = new Thread(delegate ()
            {
                List<ScreenInfo> l = GetScreens();
                int v = FindVirtualScreen(l);
                if (v >= 0)
                {
                    string m = PickVirtualMode(l[v].Device);
                    if (m.Length > 0) VddStatus = "Màn hình phụ đặt theo tỉ lệ iPhone: " + m;
                    Thread.Sleep(1500);
                }
                RequestRestart();
            });
            t.IsBackground = true;
            t.Start();
        }
        if (changed) RequestRestart();
        settingsEvent.Set();
    }

    static void RequestRestart()
    {
        restartFlag = true;
        lock (procLock) { KillProc(curProc); }
        lock (jpegLock) { Monitor.PulseAll(jpegLock); }
    }

    static string ScreenList()
    {
        StringBuilder sb = new StringBuilder();
        List<ScreenInfo> all = GetScreens();
        for (int i = 0; i < all.Count; i++)
        {
            if (i > 0) sb.Append('|');
            sb.Append(i).Append('~').Append(all[i].Bounds.Width).Append('x').Append(all[i].Bounds.Height)
              .Append('~').Append(RefreshRate(all[i].Device)).Append('~').Append(all[i].Primary ? 1 : 0)
              .Append('~').Append(all[i].Virtual ? 1 : 0);
        }
        return sb.ToString();
    }

    static void SendInfo(Stream ns)
    {
        string note = curMode == "jpeg" && h264Problem != null ? h264Problem :
                      (curMode == "jpeg" && FfmpegPath == null ? "Chưa có ffmpeg trên PC: đang dùng chế độ JPEG (chậm)" : "");
        string s = "v=2&w=" + bounds.Width + "&h=" + bounds.Height +
                   "&control=" + (allowControl ? 1 : 0) +
                   "&mode=" + curMode + "&enc=" + Uri.EscapeDataString(curMode == "h264" ? (encoderName ?? "") : "jpeg") +
                   "&fps=" + curFps + "&hz=" + curHz + "&br=" + curBitrate +
                   "&vw=" + curW + "&vh=" + curH +
                   "&cur=" + curScreen + "&screens=" + Uri.EscapeDataString(ScreenList()) +
                   "&ffmpeg=" + (FfmpegPath != null ? 1 : 0) +
                   "&vdd=" + ((vddIndex >= 0 || genericVirtual) ? 2 : (vddAvailable ? 1 : 0)) +
                   "&vdnote=" + Uri.EscapeDataString(VddStatus ?? "") +
                   "&note=" + Uri.EscapeDataString(note);
        WritePacket(ns, 2, Encoding.UTF8.GetBytes(s));
    }

    // ---------- Phiên truyền ----------
    static void StreamTo(TcpClient c)
    {
        c.NoDelay = true;
        c.SendBufferSize = 1 << 20;
        NetworkStream ns = c.GetStream();
        tunnelAlive = true;
        restartFlag = false;
        settingsEvent.Reset();
        lock (jpegLock) { jpegInflight = 0; }

        Thread reader = new Thread(delegate ()
        {
            try
            {
                byte[] h = new byte[5];
                while (true)
                {
                    ReadExact(ns, h, 0, 5);
                    int len = (h[0] << 24) | (h[1] << 16) | (h[2] << 8) | h[3];
                    if (len < 0 || len > 1048576) break;
                    byte[] p = new byte[len];
                    ReadExact(ns, p, 0, len);
                    switch (h[4])
                    {
                        case 10:
                            lock (jpegLock) { if (jpegInflight > 0) jpegInflight--; Monitor.PulseAll(jpegLock); }
                            break;
                        case 11:
                            if (allowControl) { try { DoInput(ParseQuery(Encoding.UTF8.GetString(p))); } catch { } }
                            break;
                        case 12:
                            ApplySettings(Encoding.UTF8.GetString(p));
                            break;
                        case 13:
                            if (curMode == "h264" && (DateTime.UtcNow - lastKeyReq).TotalSeconds > 1)
                            {
                                lastKeyReq = DateTime.UtcNow;
                                RequestRestart();
                            }
                            break;
                    }
                }
            }
            catch { }
            tunnelAlive = false;
            RequestRestart();
        });
        reader.IsBackground = true;
        reader.Start();

        try
        {
            // Báo thông tin ban đầu rồi chờ iPhone gửi cài đặt (tối đa 1,5 giây)
            PlanStream();
            SendInfo(ns);
            settingsEvent.WaitOne(1500);

            while (cableRunning && tunnelAlive)
            {
                restartFlag = false;
                PlanStream();
                SendInfo(ns);
                if (curMode == "h264")
                {
                    cableStatus = string.Format("ĐANG TRUYỀN video H.264 ({0}) {1}x{2} @{3}fps {4}Mbps – màn hình {5}{6}",
                        encoderName, curW, curH, curFps, curBitrate, curScreen + 1, ((vddIndex >= 0 || genericVirtual) && vddWanted) ? " (màn hình phụ ảo)" : "");
                    bool ok = RunH264(ns);
                    if (!ok && !restartFlag && tunnelAlive)
                    {
                        h264Problem = "Không chạy được ffmpeg/ddagrab: " + lastFfmpegError + " → dùng JPEG";
                        cableStatus = h264Problem;
                    }
                }
                else
                {
                    cableStatus = string.Format("ĐANG TRUYỀN ảnh JPEG – màn hình {0}{1}", curScreen + 1,
                        h264Problem != null ? " (" + h264Problem + ")" : (FfmpegPath == null ? " (chưa có ffmpeg nên chậm)" : ""));
                    RunJpeg(ns);
                }
            }
        }
        catch { }
        finally
        {
            tunnelAlive = false;
            lock (procLock) { KillProc(curProc); }
            try { c.Close(); } catch { }
        }
    }

    static void PlanStream()
    {
        int scr, fps, br; double sc; string codec;
        lock (setLock) { scr = setScreen; fps = setFps; br = setBitrate; sc = setScale; codec = setCodec; }
        List<ScreenInfo> all = GetScreens();
        if (vddWanted && (vddIndex >= 0 || genericVirtual))
        {
            int v = FindVirtualScreen(all);
            if (v >= 0) scr = v;
        }
        if (scr < 0 || scr >= all.Count) scr = 0;
        curScreen = scr;
        curDevice = all[scr].Device;
        bounds = all[scr].Bounds;
        curHz = RefreshRate(curDevice);
        int maxFps = phoneMaxFps > 0 ? phoneMaxFps : 60;
        curFps = fps > 0 ? fps : Math.Min(curHz, maxFps);
        curFps = Math.Max(10, Math.Min(240, curFps));
        // Màn hình lớn hơn Full HD + card yếu (Intel/AMD/CPU): tự gửi ở cỡ ~Full HD cho mượt
        double eff = sc;
        double px = bounds.Width * (double)bounds.Height;
        if (sc >= 0.999 && encoderName != "h264_nvenc" && px > 2.3e6) eff = Math.Sqrt(2.1e6 / px);
        curW = Math.Max(2, ((int)(bounds.Width * eff)) & ~1);
        curH = Math.Max(2, ((int)(bounds.Height * eff)) & ~1);
        curBitrate = br > 0 ? br : (int)Math.Max(4, Math.Min(60, Math.Round(curW * (double)curH * curFps * 0.09 / 1e6)));
        bool canH264 = FfmpegPath != null && encoderName != null && h264Problem == null;
        curMode = (codec != "jpeg" && canH264) ? "h264" : "jpeg";
        // JPEG dùng chung khung giới hạn FPS và tỉ lệ
        scale = sc;
        minFrameMs = 1000 / Math.Max(1, curFps);
    }

    static bool RunH264(Stream ns)
    {
        int adapter = 0, output = curScreen;
        if (!FindDxgiOutput(curDevice, out adapter, out output)) { adapter = 0; output = curScreen; }
        bool scaled = curW != (bounds.Width & ~1) || curH != (bounds.Height & ~1);
        List<string> variants = CaptureVariants(adapter, output, curFps, curW, curH, scaled);
        string common = " -an " + EncArgs(encoderName, curFps, curBitrate) +
                        " -bsf:v h264_metadata=aud=insert -flush_packets 1 -f h264 pipe:1";

        int start = (goodVariant >= 0 && goodVariant < variants.Count) ? goodVariant : 0;
        for (int i = start; i < variants.Count; i++)
        {
            if (variants[i] == null) continue;
            string args = "-hide_banner -loglevel error -fflags nobuffer " + variants[i] + common;
            string baseSt = cableStatus;
            int cut = baseSt.IndexOf(" · ");
            if (cut > 0) baseSt = baseSt.Substring(0, cut);
            cableStatus = baseSt + (i == 0 ? " · xử lý hoàn toàn trên GPU" : " · đổi màu bằng CPU (chậm hơn)");
            int r = RunFfmpeg(ns, args);
            if (r == 1) { goodVariant = i; return true; }
            if (restartFlag || !tunnelAlive) return true;
        }
        return false;
    }

    // 1 = đã truyền được (rồi dừng vì đổi cài đặt / mất kết nối), 0 = ffmpeg không ra hình
    static int RunFfmpeg(Stream ns, string args)
    {
        Process p = new Process();
        p.StartInfo.FileName = FfmpegPath;
        p.StartInfo.Arguments = args;
        p.StartInfo.UseShellExecute = false;
        p.StartInfo.RedirectStandardOutput = true;
        p.StartInfo.RedirectStandardError = true;
        p.StartInfo.CreateNoWindow = true;
        string lastErr = "";
        p.ErrorDataReceived += delegate (object s, DataReceivedEventArgs e) { if (!string.IsNullOrEmpty(e.Data)) lastErr = e.Data; };
        bool any = false;
        try { p.Start(); }
        catch (Exception ex) { lastFfmpegError = ex.Message; return 0; }
        p.BeginErrorReadLine();
        lock (procLock) { curProc = p; }
        if (restartFlag || !tunnelAlive) KillProc(p);
        System.Threading.Timer watchdog = new System.Threading.Timer(delegate (object o) { if (!any) KillProc(p); }, null, 10000, Timeout.Infinite);
        try
        {
            Stream so = p.StandardOutput.BaseStream;
            byte[] buf = new byte[1 << 20];
            int len = 0, auStart = -1;
            while (!restartFlag && tunnelAlive)
            {
                if (len == buf.Length)
                {
                    if (buf.Length >= 32 << 20) { len = 0; auStart = -1; }
                    else Array.Resize(ref buf, buf.Length * 2);
                }
                int n = so.Read(buf, len, buf.Length - len);
                if (n <= 0) break;
                int scanFrom = Math.Max(0, len - 4);
                len += n;
                // Mỗi khung bắt đầu bằng AUD: 00 00 (00) 01 09
                for (int i = scanFrom; i + 3 < len; i++)
                {
                    if (buf[i] == 0 && buf[i + 1] == 0 && buf[i + 2] == 1 && (buf[i + 3] & 0x1F) == 9)
                    {
                        int s = (i > 0 && buf[i - 1] == 0) ? i - 1 : i;
                        if (auStart >= 0 && s > auStart)
                        {
                            try { WritePacket(ns, 3, buf, auStart, s - auStart); }
                            catch { tunnelAlive = false; break; }
                            any = true;
                            Interlocked.Increment(ref sentFrames);
                            Interlocked.Add(ref sentBytes, s - auStart);
                        }
                        auStart = s;
                        i += 3;
                    }
                }
                if (auStart > 0)
                {
                    Buffer.BlockCopy(buf, auStart, buf, 0, len - auStart);
                    len -= auStart; auStart = 0;
                }
                else if (auStart < 0 && len > 4)
                {
                    Buffer.BlockCopy(buf, len - 4, buf, 0, 4);
                    len = 4;
                }
            }
        }
        catch { }
        finally
        {
            watchdog.Dispose();
            KillProc(p);
            lock (procLock) { if (curProc == p) curProc = null; }
        }
        if (!any) { lastFfmpegError = lastErr.Length > 0 ? lastErr : "ffmpeg không xuất hình"; return 0; }
        return 1;
    }

    static void RunJpeg(Stream ns)
    {
        while (!restartFlag && tunnelAlive && cableRunning)
        {
            lock (jpegLock)
            {
                DateTime waitStart = DateTime.UtcNow;
                while (tunnelAlive && !restartFlag && jpegInflight >= 2)
                {
                    Monitor.Wait(jpegLock, 500);
                    if ((DateTime.UtcNow - waitStart).TotalSeconds > 5) { jpegInflight = 0; break; }
                }
            }
            if (restartFlag || !tunnelAlive) break;
            byte[] f = Capture();
            if (f == null) { Thread.Sleep(100); continue; }
            WritePacket(ns, 1, f);
            lock (jpegLock) { jpegInflight++; }
            Interlocked.Increment(ref sentFrames);
            Interlocked.Add(ref sentBytes, f.Length);
        }
    }
}
'@

try {
    Add-Type -TypeDefinition $cs -ReferencedAssemblies System.Drawing, System.Windows.Forms, System.Xml, System.Core
} catch {
    Write-Host "Lỗi biên dịch: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# ---------- Tìm ffmpeg (để truyền video H.264 mượt, FPS cao) ----------
function Find-Ffmpeg {
    $cands = @(
        (Join-Path $PSScriptRoot 'ffmpeg\bin\ffmpeg.exe'),
        (Join-Path $PSScriptRoot 'ffmpeg.exe'),
        'C:\ffmpeg\bin\ffmpeg.exe',
        (Join-Path $env:ProgramFiles 'ffmpeg\bin\ffmpeg.exe')
    )
    foreach ($c in $cands) { if (Test-Path $c) { return $c } }
    $cmd = Get-Command ffmpeg -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

$ff = Find-Ffmpeg
if (-not $ff -and $Codec -ne 'jpeg') {
    Write-Host ""
    Write-Host "  Chưa có ffmpeg. ffmpeg giúp truyền VIDEO H.264 bằng card đồ hoạ: mượt 60-144 fps." -ForegroundColor Yellow
    Write-Host "  Không có ffmpeg thì vẫn chạy được nhưng chỉ ở chế độ ảnh JPEG (~10 fps)." -ForegroundColor Yellow
    Write-Host "  Nguồn tải: github.com/BtbN/FFmpeg-Builds (bản win64-gpl, khoảng 130 MB)." -ForegroundColor DarkGray
    $ans = Read-Host "  Tải ffmpeg về thư mục pc\ffmpeg ngay bây giờ? (Y/N)"
    if ($ans -match '^[yYcC]') {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $ProgressPreference = 'SilentlyContinue'
            $zip = Join-Path $env:TEMP 'ffmpeg-usbscreen.zip'
            $tmp = Join-Path $env:TEMP 'ffmpeg-usbscreen'
            Write-Host "  Đang tải… (tuỳ mạng, có thể mất vài phút)"
            Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-gpl.zip' -OutFile $zip
            Write-Host "  Đang giải nén…"
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
            Expand-Archive -Path $zip -DestinationPath $tmp -Force
            $bin = Get-ChildItem -Path $tmp -Recurse -Filter ffmpeg.exe | Select-Object -First 1
            $dest = Join-Path $PSScriptRoot 'ffmpeg\bin'
            New-Item -ItemType Directory -Force -Path $dest | Out-Null
            Copy-Item $bin.FullName (Join-Path $dest 'ffmpeg.exe') -Force
            Remove-Item $zip -Force -ErrorAction SilentlyContinue
            Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
            $ff = Find-Ffmpeg
            Write-Host "  Xong: $ff" -ForegroundColor Green
        } catch {
            Write-Host "  Tải ffmpeg thất bại: $($_.Exception.Message)" -ForegroundColor Red
            Write-Host "  Bạn có thể tự tải bản win64-gpl, chép ffmpeg.exe vào thư mục pc\ffmpeg\bin" -ForegroundColor Yellow
        }
    }
}

[UsbScreenShare]::DpiAware()
if ($ff) { [UsbScreenShare]::FfmpegPath = $ff }
if ($VirtualDisplay) { [UsbScreenShare]::WantVirtualDisplay($true) }
[UsbScreenShare]::StartCable($PhonePort, $Quality, $Scale, $Fps, $Screen, (-not $NoControl), $Bitrate, $Codec)

Write-Host ""
Write-Host "  ======================================================" -ForegroundColor Cyan
Write-Host "    TRUYỀN MÀN HÌNH PC -> APP iPHONE QUA CÁP (KHÔNG MẠNG)" -ForegroundColor Cyan
Write-Host "  ======================================================" -ForegroundColor Cyan
Write-Host ("  ffmpeg: {0}" -f $(if ($ff) { $ff } else { "KHÔNG CÓ → chế độ JPEG (chậm)" }))
Write-Host ("  FPS: {0}   Bitrate: {1}   Tỉ lệ: {2}   (đổi được trong app iPhone > Cài đặt)" -f $(if ($Fps -gt 0) { $Fps } else { "tự động = tần số quét Windows" }), $(if ($Bitrate -gt 0) { "$Bitrate Mbps" } else { "tự động" }), $Scale)
Write-Host ("  Điều khiển chuột/phím từ iPhone: {0}" -f $(if ($NoControl) { "TẮT" } else { "BẬT" }))
Write-Host ("  Quyền Admin: {0}" -f $(if (([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { "CÓ" } else { "không" }))
$screens = [UsbScreenShare]::ListScreens()
if ($screens.Length -gt 1) {
    Write-Host "  Các màn hình (chọn trong app iPhone > Cài đặt > Màn hình truyền):" -ForegroundColor DarkGray
    foreach ($s in $screens) { Write-Host "     $s" -ForegroundColor DarkGray }
}
Write-Host ""
Write-Host "  Nhấn Ctrl+C hoặc đóng cửa sổ này để dừng." -ForegroundColor DarkGray
Write-Host ""

# ---------- Kiểm tra driver màn hình ảo Parsec ----------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
function Get-VddDevices {
    @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
        $n = "$($_.FriendlyName) $($_.HardwareID -join ' ')"
        $n -like '*MttVDD*' -or $n -like '*IddSampleDriver*' -or $_.FriendlyName -like 'Virtual Display Driver*' })
}

function Install-VirtualDriver {
    $wg = Get-Command winget -ErrorAction SilentlyContinue
    if (-not $wg) {
        Write-Host "  Máy không có winget. Tự cài: tải 'Virtual Driver Control' tại github.com/VirtualDrivers/Virtual-Display-Driver/releases," -ForegroundColor Yellow
        Write-Host "  giải nén, chạy VDC và bấm Install. Xong chạy lại file này." -ForegroundColor Yellow
        return
    }
    if (-not $isAdmin) {
        Write-Host "  Cần quyền Admin để cài driver: hãy chạy 'Chay-Man-Hinh-Phu.bat' (tự xin quyền)." -ForegroundColor Yellow
        return
    }
    Write-Host "  [1/3] Cài thư viện Microsoft Visual C++ (driver cần)…" -ForegroundColor Cyan
    & winget install --id Microsoft.VCRedist.2015+.x64 -e --accept-source-agreements --accept-package-agreements --silent
    Write-Host "  [2/3] Cài lại Virtual Display Driver (bắt buộc cài lại vì lần trước chưa xong)…" -ForegroundColor Cyan
    & winget install --id=VirtualDrivers.Virtual-Display-Driver -e --force --accept-source-agreements --accept-package-agreements
    Write-Host "  [3/3] Kiểm tra driver…" -ForegroundColor Cyan
    $devs = @()
    for ($i = 0; $i -lt 10 -and $devs.Count -eq 0; $i++) { Start-Sleep -Seconds 2; $devs = Get-VddDevices }
    if ($devs.Count -eq 0) {
        Write-Host "  Winget đã chạy nhưng Windows vẫn chưa có thiết bị 'MttVDD Display Adapter'." -ForegroundColor Red
        Write-Host "  Cách chắc chắn: tải 'Virtual Driver Control' (VDC), giải nén, chạy VDC và bấm Install." -ForegroundColor Yellow
        $ans = Read-Host "  Mở trang tải VDC trong trình duyệt? (Y/N)"
        if ($ans -match '^[yYcC]') { Start-Process 'https://github.com/VirtualDrivers/Virtual-Display-Driver/releases' }
        return
    }
    foreach ($d in $devs) {
        Write-Host ("  • {0} | Trạng thái: {1}" -f $d.FriendlyName, $d.Status)
        if ($d.Status -ne 'OK') {
            try { Enable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction Stop } catch {}
        }
    }
    if (-not (Test-Path 'C:\VirtualDisplayDriver\vdd_settings.xml')) {
        Write-Host "  Lưu ý: chưa thấy C:\VirtualDisplayDriver\vdd_settings.xml (nếu không hiện màn hình, mở VDC để tạo cấu hình)." -ForegroundColor DarkYellow
    }
    try { Start-Process DisplaySwitch.exe -ArgumentList '/extend' -WindowStyle Hidden } catch {}
    Write-Host "  Chờ Windows bật màn hình ảo…" -ForegroundColor Cyan
    Start-Sleep -Seconds 5
    [UsbScreenShare]::RetryVirtualDisplay()
}

function Wait-VirtualScreen([int]$seconds) {
    for ($i = 0; $i -lt $seconds * 2; $i++) {
        if ([UsbScreenShare]::HasVirtualScreen()) { return $true }
        Start-Sleep -Milliseconds 500
    }
    return $false
}

# Virtual Display Driver đã cài: bật Mở rộng, nếu vẫn chưa có màn hình thì khởi động lại driver
function Start-VddMonitor($vdd) {
    Write-Host "  [1/3] Virtual Display Driver đã cài. Bật chế độ 'Mở rộng' (Extend)…" -ForegroundColor Cyan
    try { Start-Process DisplaySwitch.exe -ArgumentList '/extend' -WindowStyle Hidden } catch {}
    $ok = Wait-VirtualScreen 5
    if (-not $ok -and $isAdmin) {
        Write-Host "  [2/3] Chưa thấy màn hình ảo → khởi động lại driver…" -ForegroundColor Cyan
        foreach ($d in $vdd) {
            try {
                Disable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction Stop
                Start-Sleep -Seconds 2
                Enable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction Stop
            } catch { Write-Host "  Không khởi động lại được driver: $($_.Exception.Message)" -ForegroundColor Red }
        }
        $ok = Wait-VirtualScreen 10
        if (-not $ok) {
            try { Start-Process DisplaySwitch.exe -ArgumentList '/extend' -WindowStyle Hidden } catch {}
            $ok = Wait-VirtualScreen 6
        }
    }
    if ($ok) {
        Write-Host "  [3/3] Đã có màn hình ảo. Chuyển sang truyền màn hình phụ…" -ForegroundColor Green
        [UsbScreenShare]::RetryVirtualDisplay()
        for ($i = 0; $i -lt 20 -and -not [UsbScreenShare]::VddActive; $i++) { Start-Sleep -Milliseconds 500 }
        Write-Host ("  Màn hình phụ: {0}" -f [UsbScreenShare]::VddStatus) -ForegroundColor Magenta
    } else {
        Write-Host "  Driver chạy nhưng vẫn chưa tạo màn hình ảo. Thử trong app Virtual Driver Control (VDC):" -ForegroundColor Yellow
        Write-Host "   - Mục Displays: 'Virtual displays' để 1, chờ hết chữ 'applying…'" -ForegroundColor Yellow
        Write-Host "   - Mục GPU: chọn card Intel (card đang chạy màn hình laptop)" -ForegroundColor Yellow
        Write-Host "   - Mục Console: chụp màn hình gửi Claude nếu có lỗi đỏ" -ForegroundColor Yellow
        Write-Host "   Rồi nhấn Win+P, chọn 'Mở rộng' và chạy lại file này." -ForegroundColor Yellow
    }
}

$winBuild = [Environment]::OSVersion.Version.Build

# Windows 10: Virtual Display Driver bản mới cần Windows 11 → dùng Parsec VDD (chạy tốt trên Windows 10)
function Install-ParsecVdd {
    $url = 'https://github.com/nomi-san/parsec-vdd/releases/download/v0.45.1/ParsecVDisplay-v0.45-setup.exe'
    $exe = Join-Path $env:TEMP 'ParsecVDisplay-v0.45-setup.exe'
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $ProgressPreference = 'SilentlyContinue'
        Write-Host "  Đang tải ParsecVDisplay v0.45.1 (github.com/nomi-san/parsec-vdd, ~2,4 MB)…" -ForegroundColor Cyan
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $exe
    } catch {
        Write-Host "  Tải thất bại: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "  Tự tải tại: $url" -ForegroundColor Yellow
        return
    }
    Write-Host "  Bộ cài sẽ mở ra: bấm Next / Install cho đến khi xong (driver Parsec có ký số của Parsec)." -ForegroundColor Yellow
    Write-Host "  Lưu ý: file cài đặt KHÔNG có chữ ký số nên Windows có thể cảnh báo; chỉ tiếp tục nếu bạn đồng ý." -ForegroundColor Yellow
    try { Start-Process -FilePath $exe } catch { Write-Host "  Không mở được bộ cài: $($_.Exception.Message)" -ForegroundColor Red; return }
    Write-Host "  Đang chờ cài xong (tối đa 5 phút)…" -ForegroundColor Cyan
    $ready = $false
    for ($i = 0; $i -lt 150; $i++) {
        Start-Sleep -Seconds 2
        if ([UsbScreenShare]::ParsecReady() -or [UsbScreenShare]::HasVirtualScreen()) { $ready = $true; break }
    }
    if (-not $ready) { Write-Host "  Chưa thấy driver Parsec. Cài xong thì đóng cửa sổ này và chạy lại file .bat." -ForegroundColor Yellow; return }
    Write-Host "  Driver Parsec đã sẵn sàng. Đang tạo màn hình phụ…" -ForegroundColor Cyan
    Start-Sleep -Seconds 2
    [UsbScreenShare]::RetryVirtualDisplay()
    for ($i = 0; $i -lt 30 -and -not [UsbScreenShare]::VddActive; $i++) { Start-Sleep -Milliseconds 500 }
    Write-Host ("  Màn hình phụ: {0}" -f [UsbScreenShare]::VddStatus) -ForegroundColor Magenta
}

function Check-VirtualDriver {
    Write-Host ""
    Write-Host "  --- Kiểm tra driver màn hình ảo ---" -ForegroundColor Magenta
    $devs = @()
    try {
        $devs = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
            $n = "$($_.FriendlyName) $($_.HardwareID -join ' ')"
            $n -like '*Parsec*' -or $n -like '*Virtual Display*' -or $n -like '*IddSample*' -or $n -like '*MttVDD*' })
    } catch {}
    foreach ($d in $devs) {
        Write-Host ("  • {0}  | Trạng thái: {1} | Lớp: {2} | Có mặt: {3}" -f $d.FriendlyName, $d.Status, $d.Class, $d.Present)
    }
    $bad = @($devs | Where-Object { $_.Class -eq 'Display' -and $_.Present -and $_.Status -ne 'OK' })
    $good = @($devs | Where-Object { $_.Class -eq 'Display' -and $_.Present -and $_.Status -eq 'OK' })
    if ($bad.Count -gt 0) {
        if (-not $isAdmin) {
            Write-Host "  Driver màn hình ảo đang bị TẮT/lỗi. Chạy 'Chay-Man-Hinh-Phu.bat' (tự xin quyền Admin) để bật." -ForegroundColor Yellow
            return
        }
        $ans = Read-Host "  Driver màn hình ảo đang bị tắt/lỗi. Khởi động lại driver ngay? (Y/N)"
        if ($ans -match '^[yYcC]') {
            foreach ($d in $bad) {
                try {
                    # Tắt rồi bật lại: xoá trạng thái lỗi (DRIVER_ERROR / Code 43) mà không cần khởi động lại máy
                    try { Disable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction Stop } catch {}
                    Start-Sleep -Seconds 2
                    Enable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction Stop
                    Start-Sleep -Seconds 2
                    $now = Get-PnpDevice -InstanceId $d.InstanceId -ErrorAction SilentlyContinue
                    if ($now -and $now.Status -eq 'OK') { Write-Host "  Đã khởi động lại: $($d.FriendlyName) (OK)" -ForegroundColor Green }
                    else { Write-Host "  $($d.FriendlyName) vẫn lỗi → hãy KHỞI ĐỘNG LẠI MÁY rồi chạy lại file này." -ForegroundColor Red }
                }
                catch { Write-Host "  Không khởi động lại được: $($_.Exception.Message) → hãy khởi động lại máy." -ForegroundColor Red }
            }
            Start-Sleep -Seconds 3
            [UsbScreenShare]::RetryVirtualDisplay()
        }
        return
    }
    if ($winBuild -lt 22000) {
        Write-Host ("  Máy chạy Windows 10 (build {0}). Virtual Display Driver bản mới cần Windows 11 nên không tạo được màn hình." -f $winBuild) -ForegroundColor Yellow
        Write-Host "  Trên Windows 10 dùng driver Parsec VDD (ParsecVDisplay, mã nguồn mở) – chương trình này điều khiển trực tiếp được." -ForegroundColor Yellow
        $ans = Read-Host "  Tải và mở bộ cài ParsecVDisplay ngay? (Y/N)"
        if ($ans -match '^[yYcC]') { Install-ParsecVdd }
        Write-Host ""
        return
    }
    $vdd = @(Get-VddDevices | Where-Object { $_.Present -and $_.Status -eq 'OK' })
    if ($vdd.Count -gt 0) {
        Start-VddMonitor $vdd
        return
    }
    if ($good.Count -gt 0) {
        Write-Host "  Các driver trên thuộc app điều khiển từ xa (StarDesk, GameViewer…): chúng chỉ tạo màn hình" -ForegroundColor Yellow
        Write-Host "  khi app đó đang kết nối, chương trình này không dùng được." -ForegroundColor Yellow
    } else {
        Write-Host "  Máy chưa có driver màn hình ảo dùng được (thư mục Parsec cũ chỉ còn file gỡ cài đặt)." -ForegroundColor Yellow
    }
    Write-Host "  Có thể cài miễn phí 'Virtual Display Driver' (mã nguồn mở, github.com/VirtualDrivers) qua winget của Microsoft." -ForegroundColor Yellow
    $ans = Read-Host "  Cài ngay bây giờ? (Y/N)"
    if ($ans -match '^[yYcC]') { Install-VirtualDriver }
    Write-Host ""
}

$last = ""
$lastVd = ""
$checkedDriver = $false
try {
    while ($true) {
        Start-Sleep -Seconds 1
        $st = [UsbScreenShare]::CableStatus
        $f = [UsbScreenShare]::TakeFrameCount()
        $b = [UsbScreenShare]::TakeByteCount()
        $vd = [UsbScreenShare]::VddStatus
        if ($vd -and $vd -ne $lastVd) {
            Write-Host ("  [{0}] Màn hình phụ: {1}" -f (Get-Date -Format HH:mm:ss), $vd) -ForegroundColor Magenta
            $lastVd = $vd
            if (-not $checkedDriver -and [UsbScreenShare]::VddNeedsHelp) {
                $checkedDriver = $true
                Check-VirtualDriver
            }
        }
        if ($st -ne $last) {
            $color = if ($st -like 'ĐANG TRUYỀN*') { 'Green' } elseif ($st -like 'Lỗi*' -or $st -like 'Không*') { 'Red' } else { 'Yellow' }
            Write-Host ("  [{0}] {1}" -f (Get-Date -Format HH:mm:ss), $st) -ForegroundColor $color
            $last = $st
        }
        if ($st -like 'ĐANG TRUYỀN*') {
            $Host.UI.RawUI.WindowTitle = ("iPhone qua cáp: {0} fps · {1:N1} Mbps · {2}" -f $f, ($b * 8 / 1e6), [UsbScreenShare]::Encoder)
        } else {
            $Host.UI.RawUI.WindowTitle = "Truyền màn hình sang iPhone qua cáp USB"
        }
    }
} finally {
    [UsbScreenShare]::StopCable()
}
