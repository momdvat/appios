# ============================================================
#  Truyền màn hình PC sang app iPhone "Màn hình PC" qua CÁP USB
#  Không cần WiFi, không cần Điểm truy cập cá nhân, không cần Internet.
#  Chạy bằng: Chay-Truyen-Qua-Cap.bat
#  Tuỳ chọn: -Quality 60 -Scale 1.0 -Fps 30 -Screen 0 -NoControl
# ============================================================
param(
    [int]$Quality = 60,
    [double]$Scale = 1.0,
    [int]$Fps = 30,
    [int]$Screen = 0,
    [int]$PhonePort = 5555,
    [switch]$NoControl
)

try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
$Host.UI.RawUI.WindowTitle = "Truyền màn hình sang iPhone qua cáp USB"
$ErrorActionPreference = 'Stop'

$cs = @'
using System;
using System.Collections.Generic;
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

// ===== Truyền qua cáp USB bằng kênh usbmux của Apple (không cần mạng) =====
public static partial class UsbScreenShare
{
    static volatile bool cableRunning;
    static int phonePort = 5555;
    static volatile string cableStatus = "Đang khởi động…";
    static int sentFrames;
    static long sentBytes;
    public static string MuxHost = "127.0.0.1";
    public static int MuxPort = 27015;

    public static string CableStatus { get { return cableStatus; } }
    public static int TakeFrameCount() { return Interlocked.Exchange(ref sentFrames, 0); }
    public static long TakeByteCount() { return Interlocked.Exchange(ref sentBytes, 0); }

    public static void StartCable(int iphonePort, int quality, double sc, int fps, int screenIndex, bool control)
    {
        phonePort = iphonePort;
        Configure(quality, sc, fps, screenIndex, control);
        cableRunning = true;
        running = true;
        Thread t = new Thread(CableLoop);
        t.IsBackground = true;
        t.Start();
    }

    public static void StopCable() { cableRunning = false; running = false; }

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
        WriteLE(h, 4, 1);   // version: plist
        WriteLE(h, 8, 8);   // message: plist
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
        XmlNode n = dict.FirstChild;
        while (n != null)
        {
            if (n.NodeType == XmlNodeType.Element && n.Name == "key" && n.InnerText == key)
            {
                XmlNode v = n.NextSibling;
                while (v != null && v.NodeType != XmlNodeType.Element) v = v.NextSibling;
                return v;
            }
            n = n.NextSibling;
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

    // Trả về DeviceID của iPhone cắm qua USB, -1 nếu không có
    static int FindDevice(out string info)
    {
        info = "";
        using (TcpClient c = MuxOpen())
        {
            NetworkStream s = c.GetStream();
            s.ReadTimeout = 5000;
            MuxSend(s, PlistMsg("ListDevices", ""), 1);
            XmlNode root = RootDict(MuxRead(s));
            XmlNode arr = DictGet(root, "DeviceList");
            if (arr == null) return -1;
            foreach (XmlNode d in arr.ChildNodes)
            {
                if (d.NodeType != XmlNodeType.Element || d.Name != "dict") continue;
                XmlNode props = DictGet(d, "Properties");
                XmlNode type = DictGet(props, "ConnectionType");
                XmlNode id = DictGet(d, "DeviceID") ?? DictGet(props, "DeviceID");
                if (id == null) continue;
                if (type != null && type.InnerText != "USB") continue;
                XmlNode sn = DictGet(props, "SerialNumber");
                info = sn != null ? sn.InnerText : "";
                return int.Parse(id.InnerText, CultureInfo.InvariantCulture);
            }
        }
        return -1;
    }

    // Mở đường hầm tới cổng của app trên iPhone; null nếu app chưa mở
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
            XmlNode root = RootDict(MuxRead(s));
            XmlNode num = DictGet(root, "Number");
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
                string serial;
                int dev;
                try { dev = FindDevice(out serial); }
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
                cableStatus = "ĐANG TRUYỀN màn hình sang iPhone.";
                StreamTo(tunnel);
                cableStatus = "Mất kết nối với app, đang thử lại…";
            }
            catch (Exception ex) { cableStatus = "Lỗi: " + ex.Message + " – đang thử lại…"; }
            finally { if (tunnel != null) try { tunnel.Close(); } catch { } }
            Thread.Sleep(800);
        }
    }

    static void WritePacket(Stream s, byte type, byte[] payload)
    {
        byte[] h = new byte[5];
        int n = payload.Length;
        h[0] = (byte)(n >> 24); h[1] = (byte)(n >> 16); h[2] = (byte)(n >> 8); h[3] = (byte)n; h[4] = type;
        s.Write(h, 0, 5);
        if (n > 0) s.Write(payload, 0, n);
        s.Flush();
    }

    static void StreamTo(TcpClient c)
    {
        c.NoDelay = true;
        c.SendBufferSize = 1 << 20;
        NetworkStream ns = c.GetStream();
        object lk = new object();
        int inflight = 0;
        bool alive = true;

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
                    if (h[4] == 10)
                    {
                        lock (lk) { if (inflight > 0) inflight--; Monitor.PulseAll(lk); }
                    }
                    else if (h[4] == 11 && allowControl)
                    {
                        try { DoInput(ParseQuery(Encoding.UTF8.GetString(p))); } catch { }
                    }
                }
            }
            catch { }
            lock (lk) { alive = false; Monitor.PulseAll(lk); }
        });
        reader.IsBackground = true;
        reader.Start();

        try
        {
            WritePacket(ns, 2, Encoding.ASCII.GetBytes(bounds.Width + "x" + bounds.Height + (allowControl ? ";control" : "")));
            while (cableRunning)
            {
                lock (lk)
                {
                    DateTime waitStart = DateTime.UtcNow;
                    while (alive && inflight >= 2)
                    {
                        Monitor.Wait(lk, 1000);
                        // App bị treo / chạy nền quá lâu: bỏ qua khung đang chờ để không kẹt
                        if ((DateTime.UtcNow - waitStart).TotalSeconds > 5) { inflight = 0; break; }
                    }
                    if (!alive) break;
                }
                byte[] f = Capture();
                if (f == null) { Thread.Sleep(100); continue; }
                WritePacket(ns, 1, f);
                lock (lk) { inflight++; }
                Interlocked.Increment(ref sentFrames);
                Interlocked.Add(ref sentBytes, f.Length);
            }
        }
        catch { }
        finally { try { c.Close(); } catch { } }
    }
}
'@

try {
    Add-Type -TypeDefinition $cs -ReferencedAssemblies System.Drawing, System.Windows.Forms, System.Xml
} catch {
    Write-Host "Lỗi biên dịch: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

[UsbScreenShare]::DpiAware()
[UsbScreenShare]::StartCable($PhonePort, $Quality, $Scale, $Fps, $Screen, (-not $NoControl))

Write-Host ""
Write-Host "  ======================================================" -ForegroundColor Cyan
Write-Host "    TRUYỀN MÀN HÌNH PC -> APP iPHONE QUA CÁP (KHÔNG MẠNG)" -ForegroundColor Cyan
Write-Host "  ======================================================" -ForegroundColor Cyan
Write-Host ("  Màn hình: {0}   Chất lượng: {1}   Tỉ lệ: {2}   FPS tối đa: {3}" -f [UsbScreenShare]::ScreenSize, $Quality, $Scale, $Fps)
Write-Host ("  Điều khiển chuột/phím từ iPhone: {0}" -f $(if ($NoControl) { "TẮT" } else { "BẬT" }))
$screens = [UsbScreenShare]::ListScreens()
if ($screens.Length -gt 1) {
    Write-Host "  Các màn hình (chọn bằng -Screen số):" -ForegroundColor DarkGray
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
            $Host.UI.RawUI.WindowTitle = ("iPhone qua cáp: {0} fps · {1:N1} Mbps" -f $f, ($b * 8 / 1e6))
        } else {
            $Host.UI.RawUI.WindowTitle = "Truyền màn hình sang iPhone qua cáp USB"
        }
    }
} finally {
    [UsbScreenShare]::StopCable()
}
