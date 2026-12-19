# ============================================================
#  Truyền màn hình PC sang app iPhone "Màn hình PC" qua CÁP USB
#  Không cần WiFi, không cần Điểm truy cập cá nhân, không cần Internet.
#  Chạy bằng: Chay-Truyen-Qua-Cap.bat
#  Tuỳ chọn (mặc định đều TỰ ĐỘNG, có thể đổi ngay trong app iPhone > Cài đặt):
#    -Fps 60 -Bitrate 12 -Scale 0.75 -Screen 1 -Codec jpeg -Quality 60 -NoControl
# ============================================================
param(
    [int]$Fps = 0,
    [int]$Bitrate = 0,
    [double]$Scale = 1.0,
    [int]$Screen = -1,
    [string]$Codec = "auto",
    [int]$Quality = 60,
    [int]$PhonePort = 5555,
    [switch]$NoControl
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

    public static void DpiAware() { try { SetProcessDPIAware(); } catch { } }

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
    public static int RefreshRate(int screenIndex)
    {
        try
        {
            Screen[] all = Screen.AllScreens;
            if (screenIndex < 0 || screenIndex >= all.Length) return 60;
            DEVMODE dm = new DEVMODE();
            dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
            if (EnumDisplaySettings(all[screenIndex].DeviceName, -1, ref dm) && dm.dmDisplayFrequency > 1)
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
    }

    static int PrimaryIndex()
    {
        Screen[] all = Screen.AllScreens;
        for (int i = 0; i < all.Length; i++) if (all[i].Primary) return i;
        return 0;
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
        Screen[] all = Screen.AllScreens;
        for (int i = 0; i < all.Length; i++)
        {
            if (i > 0) sb.Append('|');
            sb.Append(i).Append('~').Append(all[i].Bounds.Width).Append('x').Append(all[i].Bounds.Height)
              .Append('~').Append(RefreshRate(i)).Append('~').Append(all[i].Primary ? 1 : 0);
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
                    cableStatus = string.Format("ĐANG TRUYỀN video H.264 ({0}) {1}x{2} @{3}fps {4}Mbps – màn hình {5}",
                        encoderName, curW, curH, curFps, curBitrate, curScreen + 1);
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
        Screen[] all = Screen.AllScreens;
        if (scr < 0 || scr >= all.Length) scr = PrimaryIndex();
        curScreen = scr;
        bounds = all[scr].Bounds;
        curHz = RefreshRate(scr);
        int maxFps = phoneMaxFps > 0 ? phoneMaxFps : 60;
        curFps = fps > 0 ? fps : Math.Min(curHz, maxFps);
        curFps = Math.Max(10, Math.Min(240, curFps));
        curW = Math.Max(2, ((int)(bounds.Width * sc)) & ~1);
        curH = Math.Max(2, ((int)(bounds.Height * sc)) & ~1);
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
        Screen[] all = Screen.AllScreens;
        if (!FindDxgiOutput(all[curScreen].DeviceName, out adapter, out output)) { adapter = 0; output = curScreen; }
        bool scaled = curW != (bounds.Width & ~1) || curH != (bounds.Height & ~1);
        List<string> variants = CaptureVariants(adapter, output, curFps, curW, curH, scaled);
        string common = " -an " + EncArgs(encoderName, curFps, curBitrate) +
                        " -bsf:v h264_metadata=aud=insert -flush_packets 1 -f h264 pipe:1";

        int start = (goodVariant >= 0 && goodVariant < variants.Count) ? goodVariant : 0;
        for (int i = start; i < variants.Count; i++)
        {
            if (variants[i] == null) continue;
            string args = "-hide_banner -loglevel error -fflags nobuffer " + variants[i] + common;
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
        (Join-Path $PSScriptRoot 'ffmpeg.exe')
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
[UsbScreenShare]::StartCable($PhonePort, $Quality, $Scale, $Fps, $Screen, (-not $NoControl), $Bitrate, $Codec)

Write-Host ""
Write-Host "  ======================================================" -ForegroundColor Cyan
Write-Host "    TRUYỀN MÀN HÌNH PC -> APP iPHONE QUA CÁP (KHÔNG MẠNG)" -ForegroundColor Cyan
Write-Host "  ======================================================" -ForegroundColor Cyan
Write-Host ("  ffmpeg: {0}" -f $(if ($ff) { $ff } else { "KHÔNG CÓ → chế độ JPEG (chậm)" }))
Write-Host ("  FPS: {0}   Bitrate: {1}   Tỉ lệ: {2}   (đổi được trong app iPhone > Cài đặt)" -f $(if ($Fps -gt 0) { $Fps } else { "tự động = tần số quét Windows" }), $(if ($Bitrate -gt 0) { "$Bitrate Mbps" } else { "tự động" }), $Scale)
Write-Host ("  Điều khiển chuột/phím từ iPhone: {0}" -f $(if ($NoControl) { "TẮT" } else { "BẬT" }))
$screens = [UsbScreenShare]::ListScreens()
if ($screens.Length -gt 1) {
    Write-Host "  Các màn hình (chọn trong app iPhone > Cài đặt > Màn hình truyền):" -ForegroundColor DarkGray
    foreach ($s in $screens) { Write-Host "     $s" -ForegroundColor DarkGray }
}
Write-Host ""
Write-Host "  Nhấn Ctrl+C hoặc đóng cửa sổ này để dừng." -ForegroundColor DarkGray
Write-Host ""

$last = ""
try {
    while ($true) {
        Start-Sleep -Seconds 1
        $st = [UsbScreenShare]::CableStatus
        $f = [UsbScreenShare]::TakeFrameCount()
        $b = [UsbScreenShare]::TakeByteCount()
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
