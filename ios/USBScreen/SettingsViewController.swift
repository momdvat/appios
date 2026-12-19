import UIKit

/// UISwitch gọi closure khi đổi.
final class ClosureSwitch: UISwitch {
    var handler: ((Bool) -> Void)?
    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(changed), for: .valueChanged)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func changed() { handler?(isOn) }
}

/// Trang Cài đặt.
final class SettingsViewController: UITableViewController {

    enum Kind {
        case choice(current: () -> String, options: [(String, () -> Void)], remote: Bool)
        case toggle(get: () -> Bool, set: (Bool) -> Void, remote: Bool)
        case info(() -> String)
        case action(() -> Void)
    }
    struct Row { let title: String; let kind: Kind }
    struct Section { let title: String; let footer: String?; let rows: [Row] }

    var info = PCInfo() { didSet { if isViewLoaded { rebuild() } } }
    /// remote = true khi cần gửi lại cài đặt sang PC
    var onChange: ((Bool) -> Void)?

    private var sections: [Section] = []
    private let s = Settings.shared

    init() {
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Cài đặt"
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Xong", style: .done, target: self, action: #selector(close))
        rebuild()
    }

    @objc private func close() { dismiss(animated: true) }

    private func changed(_ remote: Bool) {
        onChange?(remote)
        rebuild()
    }

    private func rebuild() {
        let s = self.s
        let info = self.info

        // ---- PC ----
        var screenOpts: [(String, () -> Void)] = [("Màn hình chính của PC", { s.screen = -1 })]
        for sc in info.screens {
            let idx = sc.index
            screenOpts.append((sc.title, { s.screen = idx }))
        }
        let screenNow: () -> String = {
            if s.screen < 0 { return "Màn hình chính" }
            if let sc = info.screens.first(where: { $0.index == s.screen }) { return "Màn hình \(sc.index + 1) (\(sc.width)×\(sc.height))" }
            return "Màn hình \(s.screen + 1)"
        }

        let hz = info.screens.first(where: { $0.index == info.current })?.hz ?? info.hz
        let autoFps = hz > 0 ? min(hz, s.maxPhoneFps) : s.maxPhoneFps
        var fpsOpts: [(String, () -> Void)] = [("Tự động = Windows (\(hz > 0 ? "\(hz)Hz" : "?") → \(autoFps) fps)", { s.fps = 0 })]
        for f in [30, 60, 90, 120, 144, 165, 240] where f <= max(hz, s.maxPhoneFps, 60) {
            fpsOpts.append(("\(f) fps", { s.fps = f }))
        }

        var brOpts: [(String, () -> Void)] = [("Tự động", { s.bitrate = 0 })]
        for b in [5, 8, 12, 20, 30, 40, 60] { brOpts.append(("\(b) Mbps", { s.bitrate = b })) }

        let scaleOpts: [(String, () -> Void)] = [
            ("100% (nét nhất)", { s.scale = 1.0 }),
            ("75%", { s.scale = 0.75 }),
            ("50% (mượt nhất, ít tốn pin)", { s.scale = 0.5 }),
        ]
        let codecOpts: [(String, () -> Void)] = [
            ("Video H.264 – mượt (khuyên dùng)", { s.codec = "auto" }),
            ("Ảnh JPEG – dự phòng", { s.codec = "jpeg" }),
        ]

        var pcRows: [Row] = [
            Row(title: "Màn hình truyền", kind: .choice(current: screenNow, options: screenOpts, remote: true)),
            Row(title: "FPS", kind: .choice(current: { s.fps == 0 ? "Tự động (\(autoFps))" : "\(s.fps)" }, options: fpsOpts, remote: true)),
            Row(title: "Chất lượng", kind: .choice(current: { s.bitrate == 0 ? "Tự động" : "\(s.bitrate) Mbps" }, options: brOpts, remote: true)),
            Row(title: "Độ phân giải", kind: .choice(current: { "\(Int(s.scale * 100))%" }, options: scaleOpts, remote: true)),
            Row(title: "Kiểu truyền", kind: .choice(current: { s.codec == "jpeg" ? "JPEG" : "Video H.264" }, options: codecOpts, remote: true)),
        ]
        if info.mode.isEmpty {
            pcRows.append(Row(title: "Đang chạy", kind: .info({ "Chưa kết nối" })))
        } else {
            let enc = info.mode == "h264" ? "H.264 · \(info.encoder)" : "JPEG"
            pcRows.append(Row(title: "Đang chạy", kind: .info({ "\(enc) · \(info.videoW)×\(info.videoH) · \(info.fps)fps" + (info.mode == "h264" ? " · \(info.bitrate)Mbps" : "") })))
        }
        if !info.note.isEmpty {
            pcRows.append(Row(title: "Lưu ý", kind: .info({ info.note })))
        }

        // ---- Hiển thị ----
        let fitOpts: [(String, () -> Void)] = FitMode.allCases.map { m in (m.title, { s.fit = m }) }
        let oriOpts: [(String, () -> Void)] = OrientationLock.allCases.map { o in (o.title, { s.orientation = o }) }
        let viewRows: [Row] = [
            Row(title: "Tỉ lệ khung hình", kind: .choice(current: { s.fit.title }, options: fitOpts, remote: false)),
            Row(title: "Chiều màn hình", kind: .choice(current: { s.orientation.title }, options: oriOpts, remote: false)),
            Row(title: "Ẩn thanh nút (toàn màn hình)", kind: .toggle(get: { s.hideButtons }, set: { s.hideButtons = $0 }, remote: false)),
            Row(title: "Hiện FPS và tốc độ", kind: .toggle(get: { s.showStats }, set: { s.showStats = $0 }, remote: false)),
            Row(title: "Cho phép chụm để phóng to", kind: .toggle(get: { s.allowZoom }, set: { s.allowZoom = $0 }, remote: false)),
            Row(title: "Giữ màn hình luôn sáng", kind: .toggle(get: { s.keepAwake }, set: { s.keepAwake = $0 }, remote: false)),
        ]

        // ---- Điều khiển ----
        let speedOpts: [(String, () -> Void)] = [("Chậm", { s.scrollSpeed = 1 }), ("Vừa", { s.scrollSpeed = 2 }), ("Nhanh", { s.scrollSpeed = 3 })]
        let ctlRows: [Row] = [
            Row(title: "Bật điều khiển khi mở app", kind: .toggle(get: { s.controlOnStart }, set: { s.controlOnStart = $0 }, remote: false)),
            Row(title: "Cuộn tự nhiên (giống iPhone)", kind: .toggle(get: { s.naturalScroll }, set: { s.naturalScroll = $0 }, remote: false)),
            Row(title: "Tốc độ cuộn 2 ngón", kind: .choice(current: { ["", "Chậm", "Vừa", "Nhanh"][max(1, min(3, s.scrollSpeed))] }, options: speedOpts, remote: false)),
        ]

        // ---- Màn hình phụ ----
        let nat = s.nativeLandscape
        let extRows: [Row] = [
            Row(title: "Độ phân giải iPhone", kind: .info({ "\(Int(nat.width))×\(Int(nat.height))" })),
            Row(title: "Gợi ý cho màn phụ", kind: .info({ "\(Int(nat.width / 2) & ~1)×\(Int(nat.height / 2) & ~1) hoặc \(Int(nat.width))×\(Int(nat.height))" })),
            Row(title: "Hướng dẫn tạo màn hình phụ…", kind: .action({ [weak self] in self?.showExtendHelp() })),
        ]

        sections = [
            Section(title: "Máy tính (PC)", footer: "Tự động = FPS bằng tần số quét của màn hình Windows, tối đa \(s.maxPhoneFps) fps (giới hạn của màn iPhone này).", rows: pcRows),
            Section(title: "Hiển thị", footer: "Khi ẩn thanh nút: chạm 3 ngón để hiện lại.", rows: viewRows),
            Section(title: "Điều khiển", footer: nil, rows: ctlRows),
            Section(title: "Dùng iPhone làm màn hình phụ", footer: "Tạo màn hình ảo trên Windows, sau đó chọn nó ở mục “Màn hình truyền” phía trên.", rows: extRows),
        ]
        tableView.reloadData()
    }

    private func showExtendHelp() {
        let nat = s.nativeLandscape
        let msg = """
        1. Trên PC cài “Virtual Display Driver” (mở PowerShell với quyền Admin và chạy):
        winget install --id=VirtualDrivers.Virtual-Display-Driver -e

        2. Mở Cài đặt Windows > Hệ thống > Màn hình. Chọn màn hình ảo, đặt độ phân giải gần với \(Int(nat.width / 2))×\(Int(nat.height / 2)) (hoặc tỉ lệ ~\(String(format: "%.2f", nat.width / max(nat.height, 1))):1), chọn “Mở rộng các màn hình này” (Extend).

        3. Quay lại đây, mục “Màn hình truyền” chọn màn hình phụ.

        Kéo cửa sổ sang phải (hoặc trái) của màn hình chính để đưa sang iPhone.
        """
        let a = UIAlertController(title: "Màn hình phụ", message: msg, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        present(a, animated: true)
    }

    // MARK: - Bảng

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].rows[indexPath.row]
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.textLabel?.text = row.title
        cell.textLabel?.numberOfLines = 0
        cell.detailTextLabel?.numberOfLines = 0
        switch row.kind {
        case .choice(let current, _, _):
            cell.detailTextLabel?.text = current()
            cell.accessoryType = .disclosureIndicator
        case .toggle(let get, let set, let remote):
            let sw = ClosureSwitch(frame: .zero)
            sw.isOn = get()
            sw.handler = { [weak self] on in
                set(on)
                self?.onChange?(remote)
            }
            cell.accessoryView = sw
            cell.selectionStyle = .none
        case .info(let text):
            cell.detailTextLabel?.text = text()
            cell.selectionStyle = .none
        case .action:
            cell.textLabel?.textColor = .systemBlue
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let row = sections[indexPath.section].rows[indexPath.row]
        switch row.kind {
        case .choice(_, let options, let remote):
            let sheet = UIAlertController(title: row.title, message: nil, preferredStyle: .actionSheet)
            for (title, apply) in options {
                sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                    apply()
                    self?.changed(remote)
                })
            }
            sheet.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
            if let pop = sheet.popoverPresentationController, let cell = tableView.cellForRow(at: indexPath) {
                pop.sourceView = cell
                pop.sourceRect = cell.bounds
            }
            present(sheet, animated: true)
        case .action(let run):
            run()
        default:
            break
        }
    }
}
