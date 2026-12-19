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

    private let scroll = UIScrollView()
    private let imageView = UIImageView()
    private let statusLabel = UILabel()
    private let fpsLabel = UILabel()
    private let bar = UIStackView()
    private let ctlButton = UIButton(type: .system)
    private let kbButton = UIButton(type: .system)
    private let hideButton = UIButton(type: .system)
    private let keyField = KeyField()

    private var controlMode = false
    private var controlAllowed = false
    private var frames = 0
    private var bytes = 0
    private var sentText = ""
    private var lastMove: CFTimeInterval = 0
    private var lastWheelY: CGFloat = 0
    private var wheelAccum: CGFloat = 0

    private var tapG: UITapGestureRecognizer!
    private var longG: UILongPressGestureRecognizer!
    private var dragG: UIPanGestureRecognizer!
    private var wheelG: UIPanGestureRecognizer!
    private var viewTapG: UITapGestureRecognizer!

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    // MARK: - Giao diện

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.delegate = self
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = .black
        view.addSubview(scroll)

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.backgroundColor = .black
        scroll.addSubview(imageView)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.textColor = UIColor(white: 0.8, alpha: 1)
        statusLabel.font = .systemFont(ofSize: 16)
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.text = FrameServer.waitingText
        view.addSubview(statusLabel)

        fpsLabel.translatesAutoresizingMaskIntoConstraints = false
        fpsLabel.textColor = UIColor(red: 0.6, green: 1, blue: 0.6, alpha: 1)
        fpsLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        fpsLabel.backgroundColor = UIColor(white: 0, alpha: 0.55)
        fpsLabel.layer.cornerRadius = 5
        fpsLabel.clipsToBounds = true
        view.addSubview(fpsLabel)

        style(ctlButton, "Điều khiển")
        style(kbButton, "⌨︎")
        style(hideButton, "Ẩn")
        ctlButton.addTarget(self, action: #selector(toggleControl), for: .touchUpInside)
        kbButton.addTarget(self, action: #selector(showKeyboard), for: .touchUpInside)
        hideButton.addTarget(self, action: #selector(hideBar), for: .touchUpInside)
        ctlButton.isHidden = true
        kbButton.isHidden = true
        bar.axis = .horizontal
        bar.spacing = 8
        bar.translatesAutoresizingMaskIntoConstraints = false
        [kbButton, ctlButton, hideButton].forEach { bar.addArrangedSubview($0) }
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
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: g.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: g.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: g.bottomAnchor),
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: g.widthAnchor, constant: -40),
            bar.topAnchor.constraint(equalTo: g.topAnchor, constant: 6),
            bar.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -6),
            fpsLabel.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 6),
            fpsLabel.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -6),
        ])

        setupGestures()
        setControl(false)

        server.onStatus = { [weak self] text, connected in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if !connected {
                    self.statusLabel.text = text
                    self.statusLabel.isHidden = false
                    self.imageView.image = nil
                }
            }
        }
        server.onInfo = { [weak self] info in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.controlAllowed = info.contains("control")
                self.ctlButton.isHidden = !self.controlAllowed
                self.kbButton.isHidden = !self.controlAllowed
                if !self.controlAllowed { self.setControl(false) }
            }
        }
        server.onFrame = { [weak self] data in
            // Giải mã ảnh ngay trên luồng nhận để không làm giật giao diện
            var img = UIImage(data: data)
            if #available(iOS 15.0, *) { img = img?.preparingForDisplay() ?? img }
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let img = img {
                    self.imageView.image = img
                    self.statusLabel.isHidden = true
                }
                self.frames += 1
                self.bytes += data.count
                self.server.sendAck()
            }
        }
        server.start()

        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let mbps = Double(self.bytes) * 8 / 1_000_000
            self.fpsLabel.text = self.server.isConnected
                ? String(format: " %ld fps · %.1f Mbps%@ ", self.frames, mbps, self.controlMode ? " · ĐIỀU KHIỂN" : "")
                : " chưa kết nối "
            self.frames = 0
            self.bytes = 0
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if scroll.zoomScale == 1 {
            imageView.frame = scroll.bounds
            scroll.contentSize = scroll.bounds.size
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        scroll.setZoomScale(1, animated: false)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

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

    // MARK: - Chế độ

    @objc private func toggleControl() { setControl(!controlMode) }

    private func setControl(_ on: Bool) {
        controlMode = on && controlAllowed
        ctlButton.backgroundColor = controlMode ? UIColor.systemBlue : UIColor(white: 0.16, alpha: 0.85)
        scroll.panGestureRecognizer.isEnabled = !controlMode
        scroll.pinchGestureRecognizer?.isEnabled = !controlMode
        let gs: [UIGestureRecognizer?] = [tapG, longG, dragG, wheelG]
        gs.forEach { $0?.isEnabled = controlMode }
        viewTapG?.isEnabled = !controlMode
    }

    @objc private func hideBar() { setBar(hidden: true) }

    private func setBar(hidden: Bool) {
        UIView.animate(withDuration: 0.2) { self.bar.alpha = hidden ? 0 : 1 }
        bar.isUserInteractionEnabled = !hidden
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
        gs.forEach { imageView.addGestureRecognizer($0) }

        viewTapG = UITapGestureRecognizer(target: self, action: #selector(onViewTap))
        imageView.addGestureRecognizer(viewTapG)

        // Chạm 3 ngón ở bất kỳ chế độ nào: hiện/ẩn thanh nút
        let three = UITapGestureRecognizer(target: self, action: #selector(onThree))
        three.numberOfTouchesRequired = 3
        view.addGestureRecognizer(three)
    }

    @objc private func onViewTap() { setBar(hidden: bar.alpha > 0.5) }
    @objc private func onThree() { setBar(hidden: bar.alpha > 0.5) }

    private func norm(_ p: CGPoint) -> (Double, Double)? {
        guard let img = imageView.image, img.size.width > 0 else { return nil }
        let r = AVMakeRect(aspectRatio: img.size, insideRect: imageView.bounds)
        guard r.width > 0, r.height > 0 else { return nil }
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
        cmd("click", at: g.location(in: imageView))   // chạm 2 lần nhanh = Windows hiểu là nhấp đúp
    }

    @objc private func onLong(_ g: UILongPressGestureRecognizer) {
        if g.state == .began {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            cmd("right", at: g.location(in: imageView))
        }
    }

    @objc private func onDrag(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: imageView)
        switch g.state {
        case .began:
            let t = g.translation(in: imageView)
            cmd("down", at: CGPoint(x: p.x - t.x, y: p.y - t.y))
            cmd("move", at: p)
        case .changed:
            let now = CACurrentMediaTime()
            if now - lastMove > 0.025 { lastMove = now; cmd("move", at: p) }
        case .ended, .cancelled, .failed:
            cmd("up", at: p)
        default: break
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
            let step: CGFloat = 12
            if abs(wheelAccum) >= step {
                let n = Int(wheelAccum / step)
                cmd("wheel", extra: "d=\(n * 40)")
                wheelAccum -= CGFloat(n) * step
            }
        default: break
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
