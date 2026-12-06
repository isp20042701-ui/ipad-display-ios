import UIKit

final class DisplayViewController: UIViewController, StreamClientDelegate, UITextFieldDelegate {
    private let videoView = H264DecoderView()
    private let cursorView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 20))
    private let connectPanel = UIView()
    private let statusLabel = UILabel()
    private let ipField = UITextField()
    private let wifiButton = UIButton(type: .system)

    private let menuButton = UIButton(type: .system)
    private let menuPanel = UIView()
    private let infoLabel = UILabel()
    private let touchSwitch = UISwitch()

    private let client = StreamClient()

    private var remoteWidth: CGFloat = 1024
    private var remoteHeight: CGFloat = 768
    private var videoRect: CGRect = .zero
    private var isConnected = false
    private var modeName = ""

    private var frameCounter = 0
    private var statsTimer: Timer?

    // Состояние жестов
    private var activeTouchStart: CGPoint = .zero
    private var activeNorm: (x: Double, y: Double) = (0, 0)
    private var isDragging = false
    private var longPressTimer: Timer?
    private var longPressFired = false
    private var lastMoveSent: TimeInterval = 0
    private var twoFingerLast: CGPoint = .zero
    private var twoFingerStartTime: TimeInterval = 0
    private var twoFingerMoved = false
    private var scrollAccX: CGFloat = 0
    private var scrollAccY: CGFloat = 0

    override var prefersStatusBarHidden: Bool { return true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { return .all }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.isMultipleTouchEnabled = true

        videoView.frame = view.bounds
        videoView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(videoView)

        setupCursor()
        setupConnectPanel()
        setupMenu()
        updateVideoRect()

        client.delegate = self
        client.startUSBListener()

        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let fps = self.frameCounter
            self.frameCounter = 0
            if self.isConnected {
                self.infoLabel.text = "\(self.modeName) · \(Int(self.remoteWidth))×\(Int(self.remoteHeight)) · \(fps) к/с"
            } else {
                self.infoLabel.text = "Нет активного потока"
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateVideoRect()
        connectPanel.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        menuButton.frame = CGRect(x: view.bounds.width - 42, y: 8, width: 34, height: 34)
        menuPanel.frame = CGRect(x: view.bounds.width - 258, y: 48, width: 250, height: 175)
    }

    private func updateVideoRect() {
        let vw = view.bounds.width
        let vh = view.bounds.height
        guard vw > 0, vh > 0, remoteWidth > 0, remoteHeight > 0 else { return }
        let scale = min(vw / remoteWidth, vh / remoteHeight)
        let w = remoteWidth * scale
        let h = remoteHeight * scale
        videoRect = CGRect(x: (vw - w) * 0.5, y: (vh - h) * 0.5, width: w, height: h)
    }

    private func setupCursor() {
        cursorView.isUserInteractionEnabled = false
        cursorView.isHidden = true
        let arrow = CAShapeLayer()
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: 16))
        path.addLine(to: CGPoint(x: 4.5, y: 12.5))
        path.addLine(to: CGPoint(x: 7.5, y: 19))
        path.addLine(to: CGPoint(x: 10, y: 18))
        path.addLine(to: CGPoint(x: 7, y: 11.5))
        path.addLine(to: CGPoint(x: 12.5, y: 11.5))
        path.close()
        arrow.path = path.cgPath
        arrow.fillColor = UIColor.white.cgColor
        arrow.strokeColor = UIColor.black.cgColor
        arrow.lineWidth = 1.2
        cursorView.layer.addSublayer(arrow)
        view.addSubview(cursorView)
    }

    private func setupConnectPanel() {
        connectPanel.frame = CGRect(x: 0, y: 0, width: 360, height: 220)
        connectPanel.backgroundColor = UIColor(white: 0.14, alpha: 0.94)
        connectPanel.layer.cornerRadius = 16

        let title = UILabel(frame: CGRect(x: 20, y: 18, width: 320, height: 26))
        title.text = "Экран ПК (60 FPS)"
        title.textColor = .white
        title.font = UIFont.boldSystemFont(ofSize: 20)
        title.textAlignment = .center
        connectPanel.addSubview(title)

        statusLabel.frame = CGRect(x: 20, y: 48, width: 320, height: 42)
        statusLabel.text = "Подключите кабель USB к ноутбуку\nили введите адрес для Wi-Fi:"
        statusLabel.textColor = UIColor(white: 0.78, alpha: 1.0)
        statusLabel.font = UIFont.systemFont(ofSize: 14)
        statusLabel.numberOfLines = 2
        statusLabel.textAlignment = .center
        connectPanel.addSubview(statusLabel)

        let savedIP = UserDefaults.standard.string(forKey: "pc_wifi_addr") ?? "192.168.1.20:23457"
        ipField.frame = CGRect(x: 24, y: 100, width: 312, height: 40)
        ipField.backgroundColor = UIColor(white: 0.24, alpha: 1.0)
        ipField.textColor = .white
        ipField.layer.cornerRadius = 8
        ipField.textAlignment = .center
        ipField.keyboardType = .numbersAndPunctuation
        ipField.autocorrectionType = .no
        ipField.autocapitalizationType = .none
        ipField.text = savedIP
        ipField.delegate = self
        connectPanel.addSubview(ipField)

        wifiButton.frame = CGRect(x: 24, y: 152, width: 312, height: 44)
        wifiButton.backgroundColor = UIColor(red: 0.23, green: 0.44, blue: 0.97, alpha: 1.0)
        wifiButton.setTitle("Подключиться по Wi-Fi", for: .normal)
        wifiButton.setTitleColor(.white, for: .normal)
        wifiButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 16)
        wifiButton.layer.cornerRadius = 10
        wifiButton.addTarget(self, action: #selector(onTapWiFi), for: .touchUpInside)
        connectPanel.addSubview(wifiButton)

        view.addSubview(connectPanel)
    }

    private func setupMenu() {
        menuButton.setTitle("⋯", for: .normal)
        menuButton.setTitleColor(UIColor(white: 1.0, alpha: 0.7), for: .normal)
        menuButton.backgroundColor = UIColor(white: 0.25, alpha: 0.4)
        menuButton.layer.cornerRadius = 17
        menuButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 20)
        menuButton.addTarget(self, action: #selector(toggleMenu), for: .touchUpInside)
        view.addSubview(menuButton)

        menuPanel.backgroundColor = UIColor(white: 0.12, alpha: 0.95)
        menuPanel.layer.cornerRadius = 12
        menuPanel.isHidden = true

        infoLabel.frame = CGRect(x: 14, y: 12, width: 222, height: 20)
        infoLabel.textColor = UIColor(white: 0.75, alpha: 1.0)
        infoLabel.font = UIFont.systemFont(ofSize: 12)
        infoLabel.text = "Ожидание..."
        menuPanel.addSubview(infoLabel)

        let touchLbl = UILabel(frame: CGRect(x: 14, y: 42, width: 160, height: 31))
        touchLbl.text = "Касания = мышь"
        touchLbl.textColor = .white
        touchLbl.font = UIFont.systemFont(ofSize: 14)
        menuPanel.addSubview(touchLbl)

        touchSwitch.frame = CGRect(x: 185, y: 42, width: 51, height: 31)
        touchSwitch.isOn = true
        menuPanel.addSubview(touchSwitch)

        let refreshBtn = UIButton(type: .system)
        refreshBtn.frame = CGRect(x: 14, y: 84, width: 222, height: 36)
        refreshBtn.backgroundColor = UIColor(white: 0.25, alpha: 1.0)
        refreshBtn.setTitle("Обновить кадр", for: .normal)
        refreshBtn.setTitleColor(.white, for: .normal)
        refreshBtn.layer.cornerRadius = 8
        refreshBtn.addTarget(self, action: #selector(onRefreshIDR), for: .touchUpInside)
        menuPanel.addSubview(refreshBtn)

        let discBtn = UIButton(type: .system)
        discBtn.frame = CGRect(x: 14, y: 128, width: 222, height: 36)
        discBtn.backgroundColor = UIColor(red: 0.75, green: 0.22, blue: 0.22, alpha: 1.0)
        discBtn.setTitle("Отключиться", for: .normal)
        discBtn.setTitleColor(.white, for: .normal)
        discBtn.layer.cornerRadius = 8
        discBtn.addTarget(self, action: #selector(onDisconnect), for: .touchUpInside)
        menuPanel.addSubview(discBtn)

        view.addSubview(menuPanel)
    }

    @objc private func onTapWiFi() {
        ipField.resignFirstResponder()
        let addr = ipField.text ?? ""
        UserDefaults.standard.set(addr, forKey: "pc_wifi_addr")
        statusLabel.text = "Подключение к \(addr)…"
        client.connectWiFi(hostPort: addr)
    }

    @objc private func toggleMenu() {
        menuPanel.isHidden.toggle()
    }

    @objc private func onRefreshIDR() {
        videoView.reset()
        client.requestKeyframe()
        menuPanel.isHidden = true
    }

    @objc private func onDisconnect() {
        client.disconnectActive()
        menuPanel.isHidden = true
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        onTapWiFi()
        return true
    }

    // MARK: - StreamClientDelegate
    func streamDidConnect(mode: String) {
        isConnected = true
        modeName = mode
        ipField.resignFirstResponder()
        connectPanel.isHidden = true
        menuPanel.isHidden = true
        videoView.reset()
    }

    func streamDidDisconnect() {
        isConnected = false
        cursorView.isHidden = true
        connectPanel.isHidden = false
        statusLabel.text = "Соединение закрыто.\nЖду USB-кабель или нажмите Wi-Fi:"
    }

    func streamDidUpdateConfig(width: Int, height: Int, fps: Int) {
        remoteWidth = CGFloat(max(1, width))
        remoteHeight = CGFloat(max(1, height))
        updateVideoRect()
    }

    func streamDidReceiveH264(_ data: Data) {
        frameCounter += 1
        videoView.decodeAnnexB(data)
    }

    func streamDidUpdateCursor(x: Int, y: Int, visible: Bool) {
        guard visible, videoRect.width > 0, videoRect.height > 0 else {
            cursorView.isHidden = true
            return
        }
        let sx = videoRect.minX + (CGFloat(x) / remoteWidth) * videoRect.width
        let sy = videoRect.minY + (CGFloat(y) / remoteHeight) * videoRect.height
        cursorView.isHidden = false
        cursorView.frame.origin = CGPoint(x: sx, y: sy)
    }

    // MARK: - Обработка касаний и Apple Pencil
    private func normalizedPoint(_ pt: CGPoint) -> (x: Double, y: Double) {
        guard videoRect.width > 0, videoRect.height > 0 else { return (0, 0) }
        let nx = Double((pt.x - videoRect.minX) / videoRect.width)
        let ny = Double((pt.y - videoRect.minY) / videoRect.height)
        return (max(0.0, min(1.0, nx)), max(0.0, min(1.0, ny)))
    }

    private func isTouchInUI(_ touch: UITouch) -> Bool {
        let p = touch.location(in: view)
        if !connectPanel.isHidden && connectPanel.frame.contains(p) { return true }
        if menuButton.frame.insetBy(dx: -8, dy: -8).contains(p) { return true }
        if !menuPanel.isHidden && menuPanel.frame.contains(p) { return true }
        return false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isConnected, touchSwitch.isOn else { return }
        if let first = touches.first, isTouchInUI(first) { return }
        if !menuPanel.isHidden { menuPanel.isHidden = true }

        let all = event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled } ?? touches
        if all.count >= 2 {
            longPressTimer?.invalidate()
            if isDragging {
                client.sendInput(action: 3, button: 0, xNorm: activeNorm.x, yNorm: activeNorm.y)
                isDragging = false
            }
            let arr = Array(all)
            let p1 = arr[0].location(in: view)
            let p2 = arr[1].location(in: view)
            twoFingerLast = CGPoint(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
            twoFingerStartTime = ProcessInfo.processInfo.systemUptime
            twoFingerMoved = false
            scrollAccX = 0
            scrollAccY = 0
            return
        }

        guard let t = touches.first else { return }
        let pt = t.location(in: view)
        activeTouchStart = pt
        activeNorm = normalizedPoint(pt)
        isDragging = false
        longPressFired = false
        client.sendInput(action: 1, button: 0, xNorm: activeNorm.x, yNorm: activeNorm.y)

        longPressTimer?.invalidate()
        longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            guard let self = self, !self.isDragging else { return }
            self.longPressFired = true
            self.client.sendInput(action: 4, button: 1, xNorm: self.activeNorm.x, yNorm: self.activeNorm.y)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isConnected, touchSwitch.isOn else { return }
        let all = event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled } ?? touches

        if all.count >= 2 {
            let arr = Array(all)
            let p1 = arr[0].location(in: view)
            let p2 = arr[1].location(in: view)
            let mid = CGPoint(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
            scrollAccX += mid.x - twoFingerLast.x
            scrollAccY += mid.y - twoFingerLast.y
            twoFingerLast = mid

            let step: CGFloat = 10
            var dy: Int16 = 0
            var dx: Int16 = 0
            while abs(scrollAccY) >= step {
                let s: Int16 = scrollAccY > 0 ? 1 : -1
                dy += s * 40
                scrollAccY -= CGFloat(s) * step
            }
            while abs(scrollAccX) >= step {
                let s: Int16 = scrollAccX > 0 ? 1 : -1
                dx -= s * 40
                scrollAccX -= CGFloat(s) * step
            }
            if dy != 0 || dx != 0 {
                twoFingerMoved = true
                client.sendInput(action: 5, dx: dx, dy: dy)
            }
            return
        }

        guard let t = touches.first, !longPressFired else { return }
        let pt = t.location(in: view)
        let norm = normalizedPoint(pt)
        if !isDragging {
            if abs(pt.x - activeTouchStart.x) + abs(pt.y - activeTouchStart.y) < 8 { return }
            longPressTimer?.invalidate()
            isDragging = true
            client.sendInput(action: 2, button: 0, xNorm: activeNorm.x, yNorm: activeNorm.y)
        }
        activeNorm = norm
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastMoveSent >= 0.014 {
            lastMoveSent = now
            client.sendInput(action: 1, button: 0, xNorm: norm.x, yNorm: norm.y)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isConnected, touchSwitch.isOn else { return }
        let remaining = event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled } ?? []
        if !remaining.isEmpty { return }

        longPressTimer?.invalidate()
        if twoFingerStartTime > 0 {
            let dt = ProcessInfo.processInfo.systemUptime - twoFingerStartTime
            twoFingerStartTime = 0
            if !twoFingerMoved && dt < 0.35 {
                client.sendInput(action: 4, button: 1, xNorm: activeNorm.x, yNorm: activeNorm.y)
            }
            return
        }

        if isDragging {
            client.sendInput(action: 3, button: 0, xNorm: activeNorm.x, yNorm: activeNorm.y)
            isDragging = false
        } else if !longPressFired {
            client.sendInput(action: 4, button: 0, xNorm: activeNorm.x, yNorm: activeNorm.y)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        longPressTimer?.invalidate()
        twoFingerStartTime = 0
        if isDragging {
            client.sendInput(action: 3, button: 0, xNorm: activeNorm.x, yNorm: activeNorm.y)
            isDragging = false
        }
    }
}
