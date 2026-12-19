import UIKit
import AVFoundation

/// Cách hiển thị hình trên iPhone.
enum FitMode: Int, CaseIterable {
    case fit = 0, fill, stretch
    var title: String {
        switch self {
        case .fit: return "Vừa khít (giữ tỉ lệ)"
        case .fill: return "Lấp đầy (cắt viền)"
        case .stretch: return "Kéo giãn toàn màn"
        }
    }
    var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .fill: return .resizeAspectFill
        case .stretch: return .resize
        }
    }
    var contentMode: UIView.ContentMode {
        switch self {
        case .fit: return .scaleAspectFit
        case .fill: return .scaleAspectFill
        case .stretch: return .scaleToFill
        }
    }
}

enum OrientationLock: Int, CaseIterable {
    case auto = 0, landscape, portrait
    var title: String {
        switch self {
        case .auto: return "Tự xoay"
        case .landscape: return "Luôn nằm ngang"
        case .portrait: return "Luôn dọc"
        }
    }
    var mask: UIInterfaceOrientationMask {
        switch self {
        case .auto: return .allButUpsideDown
        case .landscape: return .landscape
        case .portrait: return .portrait
        }
    }
}

/// Màn hình của PC (do PC gửi sang).
struct PCScreen {
    let index: Int
    let width: Int
    let height: Int
    let hz: Int
    let primary: Bool
    var title: String {
        "Màn hình \(index + 1) – \(width)×\(height) @\(hz)Hz" + (primary ? " (chính)" : " (phụ)")
    }
}

/// Thông tin PC báo về.
struct PCInfo {
    var width = 0, height = 0, videoW = 0, videoH = 0
    var control = false
    var mode = "", encoder = "", note = ""
    var fps = 0, hz = 0, bitrate = 0, current = 0
    var ffmpeg = false
    var screens: [PCScreen] = []

    static func parse(_ s: String) -> PCInfo {
        var d: [String: String] = [:]
        for part in s.split(separator: "&") {
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let k = String(kv[0])
            let v = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
            d[k] = v
        }
        var i = PCInfo()
        i.width = Int(d["w"] ?? "") ?? 0
        i.height = Int(d["h"] ?? "") ?? 0
        i.videoW = Int(d["vw"] ?? "") ?? 0
        i.videoH = Int(d["vh"] ?? "") ?? 0
        i.control = d["control"] == "1"
        i.mode = d["mode"] ?? ""
        i.encoder = d["enc"] ?? ""
        i.note = d["note"] ?? ""
        i.fps = Int(d["fps"] ?? "") ?? 0
        i.hz = Int(d["hz"] ?? "") ?? 0
        i.bitrate = Int(d["br"] ?? "") ?? 0
        i.current = Int(d["cur"] ?? "") ?? 0
        i.ffmpeg = d["ffmpeg"] == "1"
        for item in (d["screens"] ?? "").split(separator: "|") {
            let f = item.split(separator: "~").map(String.init)
            guard f.count >= 4, let idx = Int(f[0]) else { continue }
            let wh = f[1].split(separator: "x").map { Int($0) ?? 0 }
            i.screens.append(PCScreen(index: idx, width: wh.first ?? 0, height: wh.count > 1 ? wh[1] : 0,
                                      hz: Int(f[2]) ?? 60, primary: f[3] == "1"))
        }
        return i
    }
}

/// Cài đặt lưu trên iPhone.
final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    private func int(_ k: String, _ def: Int) -> Int { d.object(forKey: k) as? Int ?? def }
    private func dbl(_ k: String, _ def: Double) -> Double { d.object(forKey: k) as? Double ?? def }
    private func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }

    // --- Gửi sang PC ---
    /// -1 = màn hình chính của PC
    var screen: Int { get { int("screen", -1) } set { d.set(newValue, forKey: "screen") } }
    /// 0 = tự động (bằng tần số quét Windows, tối đa bằng màn iPhone)
    var fps: Int { get { int("fps", 0) } set { d.set(newValue, forKey: "fps") } }
    /// Mbps, 0 = tự động
    var bitrate: Int { get { int("bitrate", 0) } set { d.set(newValue, forKey: "bitrate") } }
    var scale: Double { get { dbl("scale", 1.0) } set { d.set(newValue, forKey: "scale") } }
    /// "auto" (H.264) hoặc "jpeg"
    var codec: String { get { d.string(forKey: "codec") ?? "auto" } set { d.set(newValue, forKey: "codec") } }

    // --- Trên iPhone ---
    var fit: FitMode { get { FitMode(rawValue: int("fit", 0)) ?? .fit } set { d.set(newValue.rawValue, forKey: "fit") } }
    var orientation: OrientationLock {
        get { OrientationLock(rawValue: int("orient", 0)) ?? .auto }
        set { d.set(newValue.rawValue, forKey: "orient") }
    }
    var showStats: Bool { get { bool("showStats", true) } set { d.set(newValue, forKey: "showStats") } }
    var hideButtons: Bool { get { bool("hideButtons", false) } set { d.set(newValue, forKey: "hideButtons") } }
    var keepAwake: Bool { get { bool("keepAwake", true) } set { d.set(newValue, forKey: "keepAwake") } }
    var controlOnStart: Bool { get { bool("controlOnStart", false) } set { d.set(newValue, forKey: "controlOnStart") } }
    var naturalScroll: Bool { get { bool("naturalScroll", true) } set { d.set(newValue, forKey: "naturalScroll") } }
    /// 1 = chậm, 2 = vừa, 3 = nhanh
    var scrollSpeed: Int { get { int("scrollSpeed", 2) } set { d.set(newValue, forKey: "scrollSpeed") } }
    var allowZoom: Bool { get { bool("allowZoom", true) } set { d.set(newValue, forKey: "allowZoom") } }

    var maxPhoneFps: Int { max(30, UIScreen.main.maximumFramesPerSecond) }

    /// Chuỗi cài đặt gửi sang PC
    var remoteQuery: String {
        String(format: "screen=%ld&fps=%ld&br=%ld&scale=%.2f&codec=%@&maxfps=%ld",
               screen, fps, bitrate, scale, codec, maxPhoneFps)
    }

    /// Độ phân giải màn hình iPhone theo pixel, nằm ngang (gợi ý cho màn hình phụ)
    var nativeLandscape: CGSize {
        let b = UIScreen.main.nativeBounds.size
        return CGSize(width: max(b.width, b.height), height: min(b.width, b.height))
    }
}
