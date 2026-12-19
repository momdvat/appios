import Foundation
import Darwin

/// Máy chủ TCP chạy trên iPhone, chỉ nghe ở 127.0.0.1.
/// PC kết nối tới qua kênh usbmux của Apple (dây cáp), không đi qua mạng.
///
/// Gói tin (hai chiều): [4 byte độ dài, big-endian][1 byte loại][dữ liệu]
///   PC -> iPhone: 1 = ảnh JPEG, 2 = thông tin (query string), 3 = 1 khung video H.264 (Annex B)
///   iPhone -> PC: 10 = đã hiện xong 1 ảnh JPEG, 11 = lệnh chuột/phím "t=click&x=..&y=..",
///                 12 = cài đặt "fps=60&br=0&scale=1&screen=-1&codec=auto&maxfps=120", 13 = xin khung gốc
final class FrameServer {
    let port: UInt16
    var onFrame: ((Data) -> Void)?
    var onVideo: ((Data) -> Void)?
    var onInfo: ((String) -> Void)?
    var onStatus: ((String, Bool) -> Void)?

    private var listenFD: Int32 = -1
    private var clientFD: Int32 = -1
    private let lock = NSLock()
    private let sendQueue = DispatchQueue(label: "usbscreen.send")
    private var running = false

    init(port: UInt16) { self.port = port }

    func start() {
        if running { return }
        running = true
        let t = Thread { [weak self] in self?.acceptLoop() }
        t.name = "usbscreen.accept"
        t.start()
    }

    private func status(_ s: String, _ connected: Bool) {
        onStatus?(s, connected)
    }

    private func makeListener() -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return -1 }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa -> Int32 in
                return bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if bound != 0 || listen(fd, 4) != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    private func acceptLoop() {
        while running {
            if listenFD < 0 {
                listenFD = makeListener()
                if listenFD < 0 {
                    status("Không mở được cổng \(port), đang thử lại…", false)
                    Thread.sleep(forTimeInterval: 1)
                    continue
                }
                if !isConnected { status(FrameServer.waitingText, false) }
            }
            var caddr = sockaddr()
            var len = socklen_t(MemoryLayout<sockaddr>.size)
            let c = accept(listenFD, &caddr, &len)
            if c < 0 {
                if errno == EINTR { continue }
                // Socket bị hệ thống thu hồi (app chạy nền) -> mở lại
                close(listenFD)
                listenFD = -1
                Thread.sleep(forTimeInterval: 0.5)
                continue
            }
            var one: Int32 = 1
            setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var rcv: Int32 = 1 << 20
            setsockopt(c, SOL_SOCKET, SO_RCVBUF, &rcv, socklen_t(MemoryLayout<Int32>.size))

            lock.lock()
            if clientFD >= 0 { shutdown(clientFD, SHUT_RDWR) }
            clientFD = c
            lock.unlock()
            status("Đã kết nối với máy tính", true)

            let t = Thread { [weak self] in self?.readLoop(c) }
            t.name = "usbscreen.read"
            t.start()
        }
    }

    static let waitingText = "Đang chờ máy tính…\n\n1. Cắm cáp iPhone vào PC\n2. Chạy “Chay-Truyen-Qua-Cap.bat” trên PC"

    var isConnected: Bool {
        lock.lock(); defer { lock.unlock() }
        return clientFD >= 0
    }

    private func readFully(_ fd: Int32, _ count: Int) -> Data? {
        if count == 0 { return Data() }
        var data = Data(count: count)
        let ok = data.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) -> Bool in
            guard let base = buf.baseAddress else { return false }
            var got = 0
            while got < count {
                let n = recv(fd, base + got, count - got, 0)
                if n <= 0 { return false }
                got += n
            }
            return true
        }
        return ok ? data : nil
    }

    private func readLoop(_ fd: Int32) {
        while running {
            guard let hdr = readFully(fd, 5) else { break }
            let b = [UInt8](hdr)
            let len = Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
            let type = b[4]
            if len < 0 || len > 60_000_000 { break }
            guard let payload = readFully(fd, len) else { break }
            switch type {
            case 1: onFrame?(payload)
            case 3: onVideo?(payload)
            case 2: onInfo?(String(data: payload, encoding: .utf8) ?? "")
            default: break
            }
        }
        lock.lock()
        let wasCurrent = (clientFD == fd)
        if wasCurrent { clientFD = -1 }
        lock.unlock()
        close(fd)
        if wasCurrent { status("Mất kết nối.\n\n" + FrameServer.waitingText, false) }
    }

    func send(type: UInt8, payload: Data = Data()) {
        sendQueue.async { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let fd = self.clientFD
            self.lock.unlock()
            if fd < 0 { return }
            var packet = Data(capacity: 5 + payload.count)
            let n = UInt32(payload.count)
            packet.append(contentsOf: [UInt8(truncatingIfNeeded: n >> 24), UInt8(truncatingIfNeeded: n >> 16),
                                       UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n), type])
            packet.append(payload)
            packet.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
                guard let base = buf.baseAddress else { return }
                var sent = 0
                while sent < buf.count {
                    let r = Darwin.send(fd, base + sent, buf.count - sent, 0)
                    if r <= 0 { break }
                    sent += r
                }
            }
        }
    }

    func sendAck() { send(type: 10) }

    func sendCommand(_ s: String) { send(type: 11, payload: Data(s.utf8)) }

    func sendSettings(_ s: String) { send(type: 12, payload: Data(s.utf8)) }

    func requestKeyframe() { send(type: 13) }
}
