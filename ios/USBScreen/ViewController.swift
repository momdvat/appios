import UIKit
import AVFoundation

/// Ô nhập ẩn để mở bàn phím iPhone; báo khi bấm xoá lúc ô đang trống.
final class KeyField: UITextField {
    var onEmptyBackspace: (() -> Void)?
    override func deleteBackward() {
        if (text ?? "").isEmpty { onEmptyBackspace?() }
        super.deleteBackward()
    }
}

final class ViewController: UIViewController, UIScrollViewDelegate, UITextFieldDelegate {
    private let server = FrameServer(port: 5555)
    private let settings = Settings.shared

    private let scroll = UIScrollView()
    private let container = UIView()
    private let imageView = UIImageView()
    private let videoView = VideoView()
    private lazy var renderer = H264Renderer(layer: videoView.displayLayer)

    private let statusLabel = UILabel()
    private let statsLabel = UILabel()
    private let bar = UIStackView()
    private let setButton = UIButton(type: .system)
    private let kbButton = UIButton(type: .system)
    private let ctlButton = UIButton(type: .system)
    private let hideButton = UIButton(type: .system)
    private let keyField = KeyField()

    private var info = PCInfo()
    private var connected = false
    private var sentSettings = false
    private var controlMode = false
    private var barVisible = true
    private weak var settingsVC: SettingsViewController?

    private var frames = 0
    private var bytes = 0
    private var sentText = ""
    private var lastMove: CFTimeInterval = 0
    private var lastWheelY: CGFloat = 0
    private var wheelAccum: CGFloat = 0

    private var safeConstraints: [NSLayoutConstraint] = []
    private var bleedConstraints: [NSLayoutConstraint] = []

    private var tapG: UITapGestureRecognizer!
    private var longG: UILongPressGestureRecognizer!
    private var dragG: UIPanGestureRecognizer!
    private var wheelG: UIPanGestureRecognizer!
    private var viewTapG: UITapGestureRecognizer!

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { settings.orientation.mask }

    // MARK: - Giao diện

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.delegate = self
        scroll.minimumZoomScale = 1
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = .black
        view.addSubview(scroll)

        container.clipsToBounds = true
        container.backgroundColor = .black
        scroll.addSubview(container)

        imageView.backgroundColor = .black
        imageView.isHidden = true
        container.addSubview(imageView)
        videoView.backgroundColor = .black
        videoView.isHidden = true
        container.addSubview(videoView)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.textColor = UIColor(white: 0.8, alpha: 1)
        statusLabel.font = .systemFont(ofSize: 16)
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.text = FrameServer.waitingText
        view.addSubview(statusLabel)

        statsLabel.translatesAutoresizingMaskIntoConstraints = false
        statsLabel.textColor = UIColor(red: 0.6, green: 1, blue: 0.6, alpha: 1)
        statsLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statsLabel.backgroundColor = UIColor(white: 0, alpha: 0.55)
        statsLabel.layer.cornerRadius = 5
        statsLabel.clipsToBounds = true
        view.addSubview(statsLabel)

        style(setButton, "⚙︎ Cài đặt")
        style(kbButton, "⌨︎")
        style(ctlButton, "Điều khiển")
        style(hideButton, "Ẩn")
        setButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        kbButton.addTarget(self, action: #selector(showKeyboard), for: .touchUpInside)
        ctlButton.addTarget(self, action: #selector(toggleControl), for: .touchUpInside)
        hideButton.addTarget(self, action: #selector(hideBar), for: .touchUpInside)
        bar.axis = .horizontal
        bar.spacing = 8
        bar.translatesAutoresizingMaskIntoConstraints = false
        [setButton, kbButton, ctlButton, hideButton].forEach { bar.addArrangedSubview($0) }
        view.addSubview(bar)

        keyField.frame = CGRect(x: -100, y: -100, width: 10, height: 10)
        keyField.autocorrectionType = .no
        keyField.autocapitalizationType = .none
        keyField.spellCheckingType = .no
        keyField.smartQuotesType = .no
        keyField.smartDashesType = .no
        keyField.smartInsertDeleteType = .no
        keyField.returnKeyType = .send
        keyField.delegate = self
        keyField.addTarget(self, action: #selector(textChanged), for: .editingChanged)
        keyField.onEmptyBackspace = { [weak self] in self?.cmd("key", extra: "k=back") }
        keyField.inputAccessoryView = makeKeyBar()
        view.addSubview(keyField)

        let g = view.safeAreaLayoutGuide
        safeConstraints = [
            scroll.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: g.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: g.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: g.bottomAnchor),
        ]
        bleedConstraints = [
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ]
        NSLayoutConstraint.activate(settings.fullBleed ? bleedConstraints : safeConstraints)
        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: g.widthAnchor, constant: -40),
            bar.topAnchor.constraint(equalTo: g.topAnchor, constant: 6),
            bar.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -6),
            statsLabel.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 6),
            statsLabel.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -6),
        ])

        setupGestures()
        hookServer()
        applyLocalSettings()
        setControl(settings.controlOnStart)

        NotificationCenter.default.addObserver(self, selector: #selector(becameActive),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)

        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tickStats() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyOrientation()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if scroll.zoomScale == 1 {
            container.frame = scroll.bounds
            scroll.contentSize = scroll.bounds.size
        }
        imageView.frame = container.bounds
        videoView.frame = container.bounds
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        scroll.setZoomScale(1, animated: false)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { container }

    private func style(_ b: UIButton, _ title: String) {
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        b.setTitleColor(.white, for: .normal)
        b.backgroundColor = UIColor(white: 0.16, alpha: 0.85)
        b.layer.cornerRadius = 9
        b.contentEdgeInsets = UIEdgeInsets(top: 7, left: 12, bottom: 7, right: 12)
    }

    private func makeKeyBar() -> UIView {
        let v = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        v.barStyle = .black
        func item(_ t: String, _ k: String) -> UIBarButtonItem {
            let b = UIBarButtonItem(title: t, style: .plain, target: self, action: #selector(specialKey(_:)))
            b.accessibilityIdentifier = k
            b.tintColor = .white
            return b
        }
        let flex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        let done = UIBarButtonItem(title: "Xong", style: .done, target: self, action: #selector(hideKeyboard))
        v.items = [item("Esc", "esc"), item("Tab", "tab"), item("Del", "del"),
                   item("←", "left"), item("↑", "up"), item("↓", "down"), item("→", "right"), flex, done]
        return v
    }

    // MARK: - Kết nối với PC

    private func hookServer() {
        renderer.onNeedKeyframe = { [weak self] in self?.server.requestKeyframe() }

        server.onStatus = { [weak self] text, isConnected in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.connected = isConnected
                if !isConnected {
                    self.sentSettings = false
                    self.info = PCInfo()
                    self.settingsVC?.info = self.info
                    self.statusLabel.text = text
                    self.statusLabel.isHidden = false
                    self.imageView.image = nil
                    self.imageView.isHidden = true
                    self.videoView.isHidden = true
                    self.renderer.reset()
                }
            }
        }

        server.onInfo = { [weak self] text in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.info = PCInfo.parse(text)
                if !self.sentSettings {
                    self.sentSettings = true
                    self.server.sendSettings(self.settings.remoteQuery)
                }
                if self.info.fps > 0 { self.renderer.fps = self.info.fps }
                let isVideo = self.info.mode == "h264"
                self.videoView.isHidden = !isVideo
                self.imageView.isHidden = isVideo
                if isVideo { self.renderer.reset() }
                self.ctlButton.isHidden = !self.info.control
                self.kbButton.isHidden = !self.info.control
                if !self.info.control { self.setControl(false) }
                self.settingsVC?.info = self.info
            }
        }

        server.onVideo = { [weak self] data in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.videoView.isHidden { self.videoView.isHidden = false; self.imageView.isHidden = true }
                self.renderer.enqueue(data)
                self.statusLabel.isHidden = true
                self.frames += 1
                self.bytes += data.count
            }
        }

        server.onFrame = { [weak self] data in
            // Ảnh JPEG: giải mã trên luồng nhận để không giật giao diện
            var img = UIImage(data: data)
            if #available(iOS 15.0, *) { img = img?.preparingForDisplay() ?? img }
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let img = img {
                    self.imageView.image = img
                    self.imageView.isHidden = false
                    self.videoView.isHidden = true
                    self.statusLabel.isHidden = true
                }
                self.frames += 1
                self.bytes += data.count
                self.server.sendAck()
            }
        }
        server.start()
    }

    @objc private func becameActive() {
        UIApplication.shared.isIdleTimerDisabled = settings.keepAwake
        // Quay lại từ nền: bộ giải mã cần khung gốc mới
        renderer.reset()
        if connected { server.requestKeyframe() }
    }

    private func tickStats() {
        let mbps = Double(bytes) * 8 / 1_000_000
        if connected && !info.mode.isEmpty {
            let kind = info.mode == "h264" ? "H.264 \(info.encoder)" : "JPEG"
            statsLabel.text = String(format: " %ld fps · %.1f Mbps · %@%@ ", frames, mbps, kind, controlMode ? " · ĐIỀU KHIỂN" : "")
        } else {
            statsLabel.text = " chưa kết nối "
        }
        frames = 0
        bytes = 0
    }

    // MARK: - Cài đặt

    @objc private func openSettings() {
        let vc = SettingsViewController()
        vc.info = info
        vc.onChange = { [weak self] remote in
            guard let self = self else { return }
            self.applyLocalSettings()
            if remote && self.connected { self.server.sendSettings(self.settings.remoteQuery) }
        }
        settingsVC = vc
        let nav = UINavigationController(rootViewController: vc)
        present(nav, animated: true)
    }

    private func applyLocalSettings() {
        if settings.fullBleed {
            NSLayoutConstraint.deactivate(safeConstraints)
            NSLayoutConstraint.activate(bleedConstraints)
        } else {
            NSLayoutConstraint.deactivate(bleedConstraints)
            NSLayoutConstraint.activate(safeConstraints)
        }
        scroll.setZoomScale(1, animated: false)
        view.setNeedsLayout()
        renderer.smooth = settings.smoothMs > 0
        renderer.bufferDelay = Double(max(settings.smoothMs, 30)) / 1000.0
        renderer.reset()
        if connected { server.requestKeyframe() }
        let fit = settings.fit
        imageView.contentMode = fit.contentMode
        videoView.displayLayer.videoGravity = fit.gravity
        statsLabel.isHidden = !settings.showStats
        scroll.maximumZoomScale = settings.allowZoom ? 5 : 1
        if !settings.allowZoom { scroll.setZoomScale(1, animated: false) }
        UIApplication.shared.isIdleTimerDisabled = settings.keepAwake
        setBar(visible: !settings.hideButtons, animated: false)
        applyOrientation()
    }

    private func applyOrientation() {
        let lock = settings.orientation
        if #available(iOS 16.0, *) {
            setNeedsUpdateOfSupportedInterfaceOrientations()
            if lock != .auto, let scene = view.window?.windowScene {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: lock.mask)) { _ in }
            }
        } else {
            if lock != .auto {
                let target: UIInterfaceOrientation = lock == .portrait ? .portrait : .landscapeRight
                UIDevice.current.setValue(target.rawValue, forKey: "orientation")
            }
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    // MARK: - Chế độ

    @objc private func toggleControl() { setControl(!controlMode) }

    private func setControl(_ on: Bool) {
        controlMode = on && (info.control || !connected)
        ctlButton.backgroundColor = controlMode ? UIColor.systemBlue : UIColor(white: 0.16, alpha: 0.85)
        scroll.panGestureRecognizer.isEnabled = !controlMode
        scroll.pinchGestureRecognizer?.isEnabled = !controlMode
        let gs: [UIGestureRecognizer?] = [tapG, longG, dragG, wheelG]
        gs.forEach { $0?.isEnabled = controlMode }
        viewTapG?.isEnabled = !controlMode
    }

    @objc private func hideBar() { setBar(visible: false, animated: true) }

    private func setBar(visible: Bool, animated: Bool) {
        barVisible = visible
        bar.isUserInteractionEnabled = visible
        let apply = { self.bar.alpha = visible ? 1 : 0 }
        if animated { UIView.animate(withDuration: 0.2, animations: apply) } else { apply() }
    }

    // MARK: - Cảm ứng -> chuột

    private func setupGestures() {
        longG = UILongPressGestureRecognizer(target: self, action: #selector(onLong(_:)))
        longG.minimumPressDuration = 0.5
        tapG = UITapGestureRecognizer(target: self, action: #selector(onTap(_:)))
        tapG.require(toFail: longG)
        dragG = UIPanGestureRecognizer(target: self, action: #selector(onDrag(_:)))
        dragG.minimumNumberOfTouches = 1
        dragG.maximumNumberOfTouches = 1
        wheelG = UIPanGestureRecognizer(target: self, action: #selector(onWheel(_:)))
        wheelG.minimumNumberOfTouches = 2
        wheelG.maximumNumberOfTouches = 2
        let gs: [UIGestureRecognizer] = [longG, tapG, dragG, wheelG]
        gs.forEach { container.addGestureRecognizer($0) }

        viewTapG = UITapGestureRecognizer(target: self, action: #selector(onViewTap))
        container.addGestureRecognizer(viewTapG)

        // Chạm 3 ngón ở mọi chế độ: hiện/ẩn thanh nút
        let three = UITapGestureRecognizer(target: self, action: #selector(onThree))
        three.numberOfTouchesRequired = 3
        view.addGestureRecognizer(three)
    }

    @objc private func onViewTap() { setBar(visible: !barVisible, animated: true) }
    @objc private func onThree() { setBar(visible: !barVisible, animated: true) }

    /// Kích thước nội dung (pixel) đang hiển thị
    private var contentSize: CGSize {
        if !videoView.isHidden {
            if renderer.videoSize.width > 0 { return renderer.videoSize }
            if info.videoW > 0 { return CGSize(width: info.videoW, height: info.videoH) }
        }
        if let img = imageView.image { return img.size }
        if info.width > 0 { return CGSize(width: info.width, height: info.height) }
        return .zero
    }

    /// Vùng hình thật sự được vẽ trong container (theo chế độ tỉ lệ)
    private func contentRect() -> CGRect? {
        let size = contentSize
        let b = container.bounds
        guard size.width > 0, size.height > 0, b.width > 0, b.height > 0 else { return nil }
        switch settings.fit {
        case .fit:
            return AVMakeRect(aspectRatio: size, insideRect: b)
        case .fill:
            let s = max(b.width / size.width, b.height / size.height)
            let w = size.width * s, h = size.height * s
            return CGRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h)
        case .stretch:
            return b
        }
    }

    private func norm(_ p: CGPoint) -> (Double, Double)? {
        guard let r = contentRect(), r.width > 0, r.height > 0 else { return nil }
        let x = min(max((p.x - r.minX) / r.width, 0), 1)
        let y = min(max((p.y - r.minY) / r.height, 0), 1)
        return (Double(x), Double(y))
    }

    private func cmd(_ t: String, at p: CGPoint? = nil, extra: String = "") {
        var s = "t=" + t
        if let p = p {
            guard let n = norm(p) else { return }
            s += String(format: "&x=%.5f&y=%.5f", n.0, n.1)
        }
        if !extra.isEmpty { s += "&" + extra }
        server.sendCommand(s)
    }

    @objc private func onTap(_ g: UITapGestureRecognizer) {
        cmd("click", at: g.location(in: container))   // chạm 2 lần nhanh = Windows hiểu là nhấp đúp
    }

    @objc private func onLong(_ g: UILongPressGestureRecognizer) {
        if g.state == .began {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            cmd("right", at: g.location(in: container))
        }
    }

    @objc private func onDrag(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: container)
        switch g.state {
        case .began:
            let t = g.translation(in: container)
            cmd("down", at: CGPoint(x: p.x - t.x, y: p.y - t.y))
            cmd("move", at: p)
        case .changed:
            let now = CACurrentMediaTime()
            if now - lastMove > 0.012 { lastMove = now; cmd("move", at: p) }
        case .ended, .cancelled, .failed:
            cmd("up", at: p)
        default:
            break
        }
    }

    @objc private func onWheel(_ g: UIPanGestureRecognizer) {
        let y = g.translation(in: view).y
        switch g.state {
        case .began:
            lastWheelY = y
            wheelAccum = 0
        case .changed:
            wheelAccum += y - lastWheelY
            lastWheelY = y
            let steps: [CGFloat] = [18, 18, 12, 6]
            let step = steps[max(1, min(3, settings.scrollSpeed))]
            if abs(wheelAccum) >= step {
                let n = Int(wheelAccum / step)
                let dir = settings.naturalScroll ? 1 : -1
                cmd("wheel", extra: "d=\(n * 40 * dir)")
                wheelAccum -= CGFloat(n) * step
            }
        default:
            break
        }
    }

    // MARK: - Bàn phím (gõ được tiếng Việt Telex/VNI của iPhone)

    @objc private func showKeyboard() {
        keyField.text = ""
        sentText = ""
        keyField.becomeFirstResponder()
    }

    @objc private func hideKeyboard() { keyField.resignFirstResponder() }

    private static let urlSafe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~")

    @objc private func textChanged() {
        let v = keyField.text ?? ""
        let a = Array(v), b = Array(sentText)
        var i = 0
        while i < a.count && i < b.count && a[i] == b[i] { i += 1 }
        let del = b.count - i
        let add = String(a[i...])
        if del > 0 { cmd("key", extra: "k=back&n=\(del)") }
        if !add.isEmpty {
            let enc = add.addingPercentEncoding(withAllowedCharacters: ViewController.urlSafe) ?? ""
            cmd("text", extra: "s=" + enc)
        }
        sentText = v
        if v.count > 30 && v.hasSuffix(" ") {
            keyField.text = ""
            sentText = ""
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        cmd("key", extra: "k=enter")
        keyField.text = ""
        sentText = ""
        return false
    }

    @objc private func specialKey(_ sender: UIBarButtonItem) {
        guard let k = sender.accessibilityIdentifier else { return }
        cmd("key", extra: "k=" + k)
        keyField.text = ""
        sentText = ""
    }
}
