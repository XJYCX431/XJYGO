import UIKit
import Combine

/// 飞行主界面（QGC Fly 视图思路：中心图传 + 左姿态/高度速度 + 底部动作区 + 右侧相机按钮）
final class FlyViewController: UIViewController {

    // MARK: - 数据源

    private let telemetry = TelemetryReceiver.shared
    private let video = VideoReceiver.shared
    private let fyd = FydControl.shared
    private let prefs = Prefs.shared
    private var bag = Set<AnyCancellable>()

    private var host = "192.168.4.1"
    private var telemetryPort: UInt16 = 14550

    // MARK: - 视图

    private let videoView = UIImageView()
    private let placeholderLabel = makeLabel("等待图传画面…", size: 13, color: UIColor.white.withAlphaComponent(0.4))
    private let goproView = GoProVideoView(frame: .zero)
    /// ESP32 中继图传（F1Link 固件：MPEG-TS over UDP 5600）
    private let relayView = F1LinkVideoView(frame: .zero)
    private var lastFirmwareText: String?

    /// F1Link.ino 只把 MSP 读出来发 MAVLink，完全不解析手机发回去的 MAVLink；
    /// 所以在这种中继下点起飞/返航不会有任何效果。宁可禁用按钮，也不做假控件。
    private var commandsUnavailable: Bool { Prefs.shared.videoSource == 2 }

    private let topBar = UIView()
    private let modeLabel = makeLabel("无数据", size: 12, weight: .bold)
    private let statusLabel = makeLabel("未连接", size: 11, weight: .semibold, color: UIColor.white.withAlphaComponent(0.7))
    private let battIcon = UIImageView()
    private let battLabel = makeLabel("--", size: 11, weight: .semibold, mono: true)
    private let gpsIcon = UIImageView()
    private let gpsLabel = makeLabel("--", size: 11, weight: .semibold, mono: true)
    private let rcIcon = UIImageView()
    private let rcLabel = makeLabel("--", size: 11, weight: .semibold, mono: true)
    /// 蓝牙模式下的两条链路：手机↔地面板（BLE）、机上↔地面（WiFi 那一跳）
    private let linkLabel = makeLabel("", size: 10, weight: .semibold,
                                      color: UIColor.white.withAlphaComponent(0.85), mono: true)

    private let ball = AttitudeBallUIView(frame: .zero)
    private let vsLabel = makeLabel("--", size: 11, weight: .semibold, color: UIColor.white.withAlphaComponent(0.8), mono: true)
    private let timeLabel = makeLabel("00:00", size: 11, weight: .semibold, color: UIColor.white.withAlphaComponent(0.6), mono: true)

    private let altTape = TapeView(frame: .zero)
    private let spdTape = TapeView(frame: .zero)

    private let gearButton = GlassButton(iconName: "ic_fullscreen_bottombar_setting", title: nil, size: 40)
    private let mapButton = GlassButton(iconName: "ic_fullscreen", title: nil, size: 40)
    private let photoButton = GlassButton(iconName: "fmd_camera_icon", title: nil, size: 50)
    private let recordButton = GlassButton(iconName: nil, title: "REC", size: 50, tint: Theme.red)
    private let camButton = GlassButton(iconName: "ic_cam_switch", title: nil, size: 40)
    private let rthButton = GlassButton(iconName: "ic_rth", title: nil, size: 40)

    private let miniMap = BingMapUIView(frame: .zero)
    private let slide = SlideConfirmControl(frame: .zero)

    private let toastLabel = makeLabel("", size: 13, weight: .semibold)
    private let toastBG = UIView()

    private var fullMapOverlay: UIView?
    private var fullMapClose: GlassButton?
    private var fullMapControls: UIView?
    private var fullMap: BingMapUIView?

    // MARK: - 状态

    private var flightSeconds = 0
    private var flightTimer: Timer?
    private var lastAltSample: (Date, Double)?
    private var verticalSpeed: Double = 0

    private var homeCoord: (Double, Double)?
    private var track: [(Double, Double)] = []
    private var lastTrack: (Double, Double)?

    private var lowWarnLevel = 0
    private var lastSevereWarnAt = Date.distantPast
    private var autoRtlSent = false
    private var lastBatteryPercent: Int?

    private var hudHidden = false
    private var showTrack: Bool { return prefs.showTrack }
    private var hudViews: [UIView] = []

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupVideo()
        setupTopBar()
        setupLeftRail()
        setupRightRail()
        setupBottom()
        setupToast()
        bindData()
        startConnections()
        startFlightTimer()

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(onForeground),
                                               name: UIApplication.willEnterForegroundNotification,
                                               object: nil)
    }

    @objc private func onForeground() {
        // 从后台回来时把连接重新拉起来（AppDelegate 在进入后台时断开了）
        telemetry.start(host: host, port: telemetryPort, transport: FlyViewController.currentTransport())
        video.start()
        fyd.start(host: host)
    }

    deinit {
        flightTimer?.invalidate()
    }

    // MARK: - 视图搭建

    private func setupVideo() {
        videoView.contentMode = .scaleAspectFit
        videoView.backgroundColor = .black
        videoView.isUserInteractionEnabled = true
        view.addSubview(videoView)
        goproView.isHidden = true
        view.addSubview(goproView)
        relayView.isHidden = true
        view.addSubview(relayView)
        view.addSubview(placeholderLabel)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(toggleHUD))
        videoView.addGestureRecognizer(longPress)

        // 没画面的情况下用渐变底，模拟 DJI 的上黑下灰
        let gradient = CAGradientLayer()
        gradient.colors = [UIColor.black.cgColor, UIColor(white: 0.37, alpha: 1).cgColor]
        gradient.frame = UIScreen.main.bounds
        videoView.layer.insertSublayer(gradient, at: 0)
    }

    private func setupTopBar() {
        topBar.backgroundColor = UIColor.black.withAlphaComponent(0.28)
        topBar.layer.cornerRadius = 10
        view.addSubview(topBar)

        modeLabel.textColor = Theme.green
        modeLabel.textAlignment = .center
        statusLabel.textAlignment = .center
        topBar.addSubview(modeLabel)
        topBar.addSubview(statusLabel)

        for (icon, name) in [(battIcon, "fmd_osd_battery_nor"), (gpsIcon, "fmd_osd_gps"), (rcIcon, "fmd_osd_rc")] {
            icon.image = AssetLoader.templateImage(name)
            icon.tintColor = UIColor.white.withAlphaComponent(0.85)
            icon.contentMode = .scaleAspectFit
            topBar.addSubview(icon)
        }
        for l in [battLabel, gpsLabel, rcLabel] {
            l.textColor = .white
            topBar.addSubview(l)
        }

        linkLabel.isHidden = true
        // 压在画面上，加个描边影，白字才看得清
        linkLabel.layer.shadowColor = UIColor.black.cgColor
        linkLabel.layer.shadowOpacity = 0.9
        linkLabel.layer.shadowRadius = 1.5
        linkLabel.layer.shadowOffset = CGSize(width: 0, height: 1)
        view.addSubview(linkLabel)

        hudViews.append(contentsOf: [topBar, modeLabel, statusLabel, battIcon, battLabel, gpsIcon, gpsLabel, rcIcon, rcLabel, linkLabel])
    }

    private func setupLeftRail() {
        view.addSubview(ball)
        view.addSubview(vsLabel)
        view.addSubview(timeLabel)
        hudViews.append(contentsOf: [ball, vsLabel, timeLabel])
    }

    private func setupRightRail() {
        altTape.caption = "高度"
        altTape.stepSpan = 20
        spdTape.caption = "速度"
        spdTape.stepSpan = 10
        view.addSubview(altTape)
        view.addSubview(spdTape)
        hudViews.append(contentsOf: [altTape, spdTape])

        gearButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        mapButton.addTarget(self, action: #selector(openFullMap), for: .touchUpInside)
        photoButton.addTarget(self, action: #selector(takePhoto), for: .touchUpInside)
        recordButton.addTarget(self, action: #selector(toggleRecord), for: .touchUpInside)
        camButton.addTarget(self, action: #selector(switchCamera), for: .touchUpInside)
        rthButton.addTarget(self, action: #selector(confirmRTH), for: .touchUpInside)

        for b in [gearButton, mapButton, photoButton, recordButton, camButton, rthButton] {
            view.addSubview(b)
            hudViews.append(b)
        }
    }

    private func setupBottom() {
        miniMap.layer.cornerRadius = 10
        miniMap.clipsToBounds = true
        miniMap.layer.borderWidth = 1
        miniMap.layer.borderColor = UIColor.white.withAlphaComponent(0.2).cgColor
        miniMap.onSingleTap = { [weak self] in
            self?.openFullMap()
        }
        view.addSubview(miniMap)

        slide.title = "滑动起飞"
        slide.knobIconName = "ic_takeoff"
        slide.tint = Theme.green
        slide.addTarget(self, action: #selector(slideTriggered), for: .primaryActionTriggered)
        view.addSubview(slide)

        hudViews.append(contentsOf: [miniMap, slide])
    }

    private func setupToast() {
        toastBG.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        toastBG.layer.cornerRadius = 16
        toastBG.alpha = 0
        toastLabel.textColor = .white
        toastLabel.textAlignment = .center
        toastLabel.numberOfLines = 2
        view.addSubview(toastBG)
        view.addSubview(toastLabel)
    }

    // MARK: - 布局

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        let h = view.bounds.height
        let safeTop: CGFloat = view.safeAreaInsets.top
        let safeBottom: CGFloat = view.safeAreaInsets.bottom
        let landscape = w > h

        videoView.frame = view.bounds
        // GoPro 图层与视频区同尺寸。之前这里漏了，goproView 一直是 .zero（0x0），
        // 于是音频在放、videoWidth 也有值，但画面层尺寸为零 —— 表现为"有声无画"。
        goproView.frame = view.bounds
        relayView.frame = view.bounds

        // ------- 顶栏（横竖屏共用） -------
        let barH: CGFloat = landscape ? 30 : 34
        topBar.frame = CGRect(x: 8, y: safeTop + 2, width: w - 16, height: barH)
        modeLabel.frame = CGRect(x: 8, y: 0, width: landscape ? 84 : 92, height: barH)
        let iconW: CGFloat = 15
        var x = topBar.bounds.width - 8
        for (icon, label) in [(rcIcon, rcLabel), (gpsIcon, gpsLabel), (battIcon, battLabel)] {
            label.sizeToFit()
            label.frame = CGRect(x: x - label.bounds.width, y: 0, width: label.bounds.width, height: barH)
            x = label.frame.minX - 3
            icon.frame = CGRect(x: x - iconW, y: (barH - iconW) / 2, width: iconW, height: iconW)
            x = icon.frame.minX - 10
        }
        let statusRight = x
        statusLabel.frame = CGRect(x: modeLabel.frame.maxX + 6, y: 0,
                                   width: max(0, statusRight - modeLabel.frame.maxX - 10), height: barH)

        // 链路行（只在蓝牙模式下显示，压着画面走，不占布局）
        linkLabel.frame = CGRect(x: topBar.frame.minX + 4, y: topBar.frame.maxY + 2,
                                 width: w - 24, height: 14)

        if landscape {
            layoutLandscape(w: w, h: h, safeBottom: safeBottom)
        } else {
            layoutPortrait(w: w, h: h, safeBottom: safeBottom)
        }

        // ------- Toast（共用） -------
        toastLabel.frame = CGRect(x: 40, y: h * 0.36, width: w - 80, height: 40)
        toastLabel.sizeToFit()
        toastLabel.frame = CGRect(x: (w - toastLabel.bounds.width) / 2,
                                  y: h * 0.36,
                                  width: toastLabel.bounds.width,
                                  height: toastLabel.bounds.height)
        toastBG.frame = toastLabel.frame.insetBy(dx: -14, dy: -8)

        fullMapOverlay?.frame = view.bounds
        fullMap?.frame = view.bounds
        if fullMapOverlay != nil {
            layoutFullMapChrome(frame: view.bounds, safeTop: safeTop)
        }
    }

    /// 竖屏：左列姿态球 + 上下两条刻度带，右列竖排按钮
    private func layoutPortrait(w: CGFloat, h: CGFloat, safeBottom: CGFloat) {
        let ballSide: CGFloat = 100
        ball.frame = CGRect(x: 8, y: topBar.frame.maxY + 10, width: ballSide, height: ballSide)
        vsLabel.frame = CGRect(x: 8, y: ball.frame.maxY + 6, width: 110, height: 16)
        timeLabel.frame = CGRect(x: 8, y: vsLabel.frame.maxY + 2, width: 110, height: 16)

        let btnX = w - 56
        gearButton.frame = CGRect(x: btnX, y: topBar.frame.maxY + 10, width: 40, height: 40)
        mapButton.frame = CGRect(x: btnX, y: gearButton.frame.maxY + 8, width: 40, height: 40)
        photoButton.frame = CGRect(x: btnX - 5, y: mapButton.frame.maxY + 14, width: 50, height: 50)
        recordButton.frame = CGRect(x: btnX - 5, y: photoButton.frame.maxY + 10, width: 50, height: 50)
        camButton.frame = CGRect(x: btnX, y: recordButton.frame.maxY + 8, width: 40, height: 40)
        rthButton.frame = CGRect(x: btnX, y: camButton.frame.maxY + 8, width: 40, height: 40)

        let tapeW: CGFloat = 104
        let tapeH: CGFloat = 112
        let tapeY = timeLabel.frame.maxY + 12
        altTape.frame = CGRect(x: 8, y: tapeY, width: tapeW, height: tapeH)
        spdTape.frame = CGRect(x: 8, y: tapeY + tapeH + 8, width: tapeW, height: tapeH)

        let bottomY = h - safeBottom - 96
        miniMap.frame = CGRect(x: 8, y: bottomY - 34, width: 118, height: 86)
        slide.frame = CGRect(x: w / 2 - 105, y: bottomY + 6, width: 210, height: 52)
    }

    /// 横屏：竖向空间只有 300 出头，必须压缩。
    /// 左列姿态球缩到 76，两条刻度带改成并排横放（各 96×86）；
    /// 右列按钮整体缩小并收紧间距；底部滑动条与地图贴近安全区。
    private func layoutLandscape(w: CGFloat, h: CGFloat, safeBottom: CGFloat) {
        let ballSide: CGFloat = 76
        ball.frame = CGRect(x: 8, y: topBar.frame.maxY + 6, width: ballSide, height: ballSide)
        vsLabel.frame = CGRect(x: 8, y: ball.frame.maxY + 4, width: 104, height: 15)
        timeLabel.frame = CGRect(x: 8, y: vsLabel.frame.maxY + 1, width: 104, height: 15)

        let tapeW: CGFloat = 96
        let tapeH: CGFloat = 84
        let tapeY = timeLabel.frame.maxY + 6
        altTape.frame = CGRect(x: 8, y: tapeY, width: tapeW, height: tapeH)
        spdTape.frame = CGRect(x: 8 + tapeW + 6, y: tapeY, width: tapeW, height: tapeH)

        // 右列：小按钮 34，快门 44，总高约 34*4 + 44*2 + 间距 ≈ 250
        let s1: CGFloat = 34
        let s2: CGFloat = 44
        let btnX = w - 56
        var y = topBar.frame.maxY + 6
        gearButton.frame = CGRect(x: btnX, y: y, width: s1, height: s1)
        y = gearButton.frame.maxY + 5
        mapButton.frame = CGRect(x: btnX, y: y, width: s1, height: s1)
        y = mapButton.frame.maxY + 8
        photoButton.frame = CGRect(x: btnX - 5, y: y, width: s2, height: s2)
        y = photoButton.frame.maxY + 6
        recordButton.frame = CGRect(x: btnX - 5, y: y, width: s2, height: s2)
        y = recordButton.frame.maxY + 5
        camButton.frame = CGRect(x: btnX, y: y, width: s1, height: s1)
        y = camButton.frame.maxY + 5
        rthButton.frame = CGRect(x: btnX, y: y, width: s1, height: s1)

        // 底部：地图靠左下，滑动条居中偏下，都给安全区留 6pt
        let mapW: CGFloat = 104
        let mapH: CGFloat = 76
        miniMap.frame = CGRect(x: 8, y: h - safeBottom - mapH - 6, width: mapW, height: mapH)
        slide.frame = CGRect(x: w / 2 - 95, y: h - safeBottom - 50, width: 190, height: 44)
    }

    // MARK: - 连接

    private func startConnections() {
        telemetry.start(host: host, port: telemetryPort, transport: FlyViewController.currentTransport())
        applyVideoSource()
        SoundFX.shared.connect()
    }

    /// 设置页选的可执行链路：0 UDP / 1 TCP / 2 蓝牙
    static func currentTransport() -> TelemetryReceiver.Transport {
        switch Prefs.shared.telemetryMode {
        case 1: return .tcp
        case 2: return .ble
        default: return .udp
        }
    }

    /// 图传来源三选一：
    ///   0 = 自研 FYD（自己拆 JPEG）
    ///   1 = GoPro HERO3 直连（手机连相机热点，拉 8080 的 m3u8）
    ///   2 = ESP32 中继（手机连 F1-GS 热点，收 F1Link 固件转发来的 MPEG-TS，UDP 5600）
    private func applyVideoSource() {
        let src = Prefs.shared.videoSource
        let gopro = (src == 1)
        let relay = (src == 2)
        let selfStream = !(gopro || relay)

        if selfStream {
            video.start()
            fyd.start(host: host)
        } else {
            video.stop()
            fyd.stop()
        }

        // 画面层：三选一，互斥
        goproView.isHidden = !gopro
        relayView.isHidden = !relay
        videoView.isHidden = !selfStream
        placeholderLabel.isHidden = !selfStream
        // 中继模式下指令按钮置灰（固件不解析 MAVLink 指令）
        rthButton.alpha = relay ? 0.35 : 1.0
        // FYD 专有按钮：GoPro / 中继没有这些私有指令，直接藏掉，不做假控件
        photoButton.isHidden = !selfStream
        recordButton.isHidden = !selfStream
        camButton.isHidden = !selfStream

        if gopro {
            relayView.stop()
            goproView.onStatus = { [weak self] text in
                self?.flashToast(text)
            }
            goproView.start(urlString: Prefs.shared.goproURL)
        } else if relay {
            goproView.stop()
            relayView.onStatus = { [weak self] text in
                self?.flashToast(text)
            }
            let p = Prefs.shared.relayPort
            relayView.start(port: UInt16(p > 0 && p < 65536 ? p : 5600))
        } else {
            goproView.stop()
            relayView.stop()
        }
    }

    private func reconnect(host newHost: String, port: UInt16) {
        host = newHost
        telemetryPort = port
        telemetry.stop()
        video.stop()
        fyd.stop()
        homeCoord = nil
        track.removeAll()
        lastTrack = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.startConnections()
        }
    }

    private func disconnectAll() {
        telemetry.stop()
        video.stop()
        fyd.stop()
        goproView.stop()
        relayView.stop()
        SoundFX.shared.disconnect()
        flashToast("已断开连接")
    }

    // MARK: - 数据绑定

    private func bindData() {
        telemetry.$telemetry
            .receive(on: DispatchQueue.main)
            .sink { [weak self] t in self?.applyTelemetry(t) }
            .store(in: &bag)

        telemetry.$statusText
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusLine() }
            .store(in: &bag)

        // 固件 STATUSTEXT：F1Link 用它报 "CAM: 直播中" 这类事件，直接弹到 HUD 上
        telemetry.$telemetry
            .receive(on: DispatchQueue.main)
            .sink { [weak self] t in
                guard let text = t.firmwareText, text != self?.lastFirmwareText else { return }
                self?.lastFirmwareText = text
                self?.flashToast("固件：\(text)")
            }
            .store(in: &bag)

        video.$frame
            .receive(on: DispatchQueue.main)
            .sink { [weak self] img in self?.applyFrame(img) }
            .store(in: &bag)

        video.$mode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mode in
                self?.fyd.onVideoModeDetected(mode)
                self?.updateStatusLine()
            }
            .store(in: &bag)

        video.$fps
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusLine() }
            .store(in: &bag)

        fyd.$hnStatus
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusLine() }
            .store(in: &bag)

        fyd.$recording
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in self?.recordButton.setTint(on ? Theme.red : UIColor.white) }
            .store(in: &bag)

        prefs.$metric
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshUnits() }
            .store(in: &bag)

        prefs.$showTrack
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in
                self?.miniMap.setShowTrack(on)
                self?.fullMap?.setShowTrack(on)
            }
            .store(in: &bag)

        telemetry.$bleRssi
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateLinkHUD() }
            .store(in: &bag)

        prefs.$soundOn
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in self?.applySoundSetting(on) }
            .store(in: &bag)
    }

    private func applySoundSetting(_ on: Bool) {
        SoundFX.shared.enabled = on
    }

    // MARK: - 应用数据

    private func applyTelemetry(_ t: Telemetry) {
        let started = (telemetry.lastUpdate != nil && Date().timeIntervalSince(telemetry.lastUpdate!) < 5)

        // 模式
        if let m = t.mode, !m.isEmpty {
            modeLabel.text = m
            modeLabel.textColor = Theme.green
        } else {
            modeLabel.text = started ? "无模式数据" : "无数据"
            modeLabel.textColor = UIColor.white.withAlphaComponent(0.45)
        }

        // 姿态
        ball.rollDeg = t.roll
        ball.pitchDeg = t.pitch

        // 高度 / 速度
        if let a = t.alt {
            altTape.value = prefs.metric ? a : a * 3.28084
            altTape.unit = prefs.metric ? "m" : "ft"
        } else {
            altTape.value = nil
        }
        if let s = t.speed {
            spdTape.value = prefs.metric ? s : s * 2.23694
            spdTape.unit = prefs.metric ? "m/s" : "mph"
        } else {
            spdTape.value = nil
        }

        // 垂直速度：用高度采样算
        if let a = t.alt {
            if let (lastDate, lastAlt) = lastAltSample {
                let dt = Date().timeIntervalSince(lastDate)
                if dt > 0.2 {
                    verticalSpeed = (a - lastAlt) / dt
                    lastAltSample = (Date(), a)
                }
            } else {
                lastAltSample = (Date(), a)
            }
        } else {
            lastAltSample = nil
            verticalSpeed = 0
        }
        vsLabel.text = String(format: "V.S %@%@",
                              prefs.metric ? String(format: "%.1f", verticalSpeed) : String(format: "%.1f", verticalSpeed * 3.28084),
                              prefs.metric ? "m/s" : "ft/s")
        vsLabel.textColor = UIColor.white.withAlphaComponent(0.85)

        // 电量
        var pct: Int? = t.soc
        if pct == nil { pct = fyd.batteryFromCamera }
        if let p = pct {
            lastBatteryPercent = p
            battLabel.text = "\(p)%"
            battLabel.textColor = p <= prefs.severeSoc ? Theme.red : (p <= prefs.lowSoc ? Theme.yellow : .white)
            battIcon.image = AssetLoader.templateImage(p <= prefs.lowSoc ? "fmd_osd_battery1_low" : "fmd_osd_battery_nor")
            handleBattery(p)
        } else {
            battLabel.text = t.vbat == nil ? "--" : String(format: "%.1fV", t.vbat!)
            battLabel.textColor = .white
        }
        battLabel.sizeToFit()

        // GPS
        if let sats = t.sats {
            gpsLabel.text = "\(sats)"
            gpsLabel.textColor = sats >= 6 ? .white : Theme.yellow
        } else {
            gpsLabel.text = "--"
        }
        gpsLabel.sizeToFit()

        // RC
        if let rssi = t.rcRssi {
            rcLabel.text = "\(rssi)%"
            rcLabel.textColor = rssi > 40 ? .white : Theme.yellow
        } else {
            rcLabel.text = "--"
        }
        rcLabel.sizeToFit()

        // 地图 / 航迹 / 返航点
        updateMapData(t, started: started)
        updateStatusLine()
        view.setNeedsLayout()
    }

    private func updateMapData(_ t: Telemetry, started: Bool) {
        guard let la = t.lat, let lo = t.lon, abs(la) > 0.01 || abs(lo) > 0.01 else { return }

        if homeCoord == nil {
            homeCoord = (la, lo)
            SoundFX.shared.homePointUpdated()
        }

        if let last = lastTrack {
            let d = distanceMeters(last, (la, lo))
            if d >= 2.0 {
                track.append((la, lo))
                lastTrack = (la, lo)
                if track.count > 600 { track.removeFirst() }
            }
        } else {
            lastTrack = (la, lo)
            track.append((la, lo))
        }

        miniMap.apply(lat: la, lon: lo, zoom: 16, style: "h", follow: true)
        miniMap.setShowTrack(self.showTrack)
        miniMap.setOverlay(heading: t.heading, home: homeCoord, track: track)
        fullMap?.apply(lat: la, lon: lo, zoom: 16, style: "h", follow: true)
        fullMap?.setOverlay(heading: t.heading, home: homeCoord, track: track)
    }

    /// 蓝牙模式下画两条链路强度：蓝牙（手机↔地面板）和空链（机上↔地面 WiFi）。
    /// 空链手机测不到，靠固件用 NAMED_VALUE_FLOAT("wl_rssi") 上报；没上报就显示「--」，不编数字。
    private func updateLinkHUD() {
        let bleMode = Prefs.shared.telemetryMode == 2
        linkLabel.isHidden = !bleMode
        guard bleMode else { return }
        let bt = telemetry.bleRssi
        let air = telemetry.telemetry.linkRssi
        var text = bt == nil ? "蓝牙 ---- --" : "蓝牙 \(bars(bt!)) \(bt!)dBm"
        text += air == nil ? "    空链 ---- --" : "    空链 \(bars(air!)) \(air!)dBm"
        if let loss = telemetry.telemetry.linkLoss {
            text += String(format: "  丢 %.0f%%", loss)
        }
        linkLabel.text = text
    }

    /// dBm → 五格条（数值自负，越接近 0 越好）
    private func bars(_ dbm: Int) -> String {
        let n: Int
        if dbm >= -55 { n = 5 }
        else if dbm >= -65 { n = 4 }
        else if dbm >= -75 { n = 3 }
        else if dbm >= -85 { n = 2 }
        else { n = 1 }
        return String(repeating: "▮", count: n) + String(repeating: "▯", count: 5 - n)
    }

    private func updateStatusLine() {
        let telOK = telemetry.lastUpdate != nil && Date().timeIntervalSince(telemetry.lastUpdate!) < 5
        let vidOK = video.frame != nil || goproView.isStreaming || relayView.isStreaming
        var parts: [String] = []
        if telOK {
            parts.append("遥测 ✓")
        } else if telemetry.rxDatagrams == 0 {
            parts.append("遥测 -- 0 包")           // 网络层面就没通
        } else if telemetry.rxFrames == 0 {
            parts.append("遥测 -- \(telemetry.rxDatagrams) 包 0 帧")   // 端口/帧格式不对
        } else {
            parts.append("遥测 -- \(telemetry.rxFrames) 帧 · \(telemetry.lastMsgName)")
        }
        parts.append(vidOK ? "图传 ✓ \(video.fps)fps" : "图传 --")
        if !fyd.hnStatus.isEmpty && fyd.hnStatus != "未连接" {
            parts.append("控制 \(fyd.hnStatus)")
        }
        statusLabel.text = parts.joined(separator: "  ·  ")
        statusLabel.textColor = (telOK || vidOK) ? UIColor.white.withAlphaComponent(0.8) : UIColor.white.withAlphaComponent(0.45)
        updateLinkHUD()
    }

    private func applyFrame(_ img: UIImage?) {
        videoView.image = img
        placeholderLabel.isHidden = (img != nil)
        miniMap.isHidden = false
    }

    private func refreshUnits() {
        if let last = telemetry.telemetry.alt {
            altTape.value = prefs.metric ? last : last * 3.28084
        }
        if let s = telemetry.telemetry.speed {
            spdTape.value = prefs.metric ? s : s * 2.23694
        }
    }

    // MARK: - 电量逻辑（真实阈值 + 真实 RTL）

    private func handleBattery(_ pct: Int) {
        let started = telemetry.lastUpdate != nil

        if pct <= prefs.severeSoc {
            if lowWarnLevel < 2 {
                lowWarnLevel = 2
                lastSevereWarnAt = Date()
                SoundFX.shared.seriousLowBattery()
            }
            if prefs.smartRth && !autoRtlSent && started {
                autoRtlSent = true
                telemetry.send(MavlinkCommands.rtl())
                SoundFX.shared.goHome()
                flashToast("严重低电量：已自动发送返航指令（RTL）")
            }
        } else if pct <= prefs.lowSoc {
            if lowWarnLevel < 1 {
                lowWarnLevel = 1
                lastSevereWarnAt = .distantPast
                SoundFX.shared.lowBattery()
            }
        } else {
            lowWarnLevel = 0
            lastSevereWarnAt = .distantPast
            autoRtlSent = false
        }

        // 严重低电量时每 10 秒重播一次
        if lowWarnLevel == 2 && Date().timeIntervalSince(lastSevereWarnAt) >= 10 {
            lastSevereWarnAt = Date()
            SoundFX.shared.seriousLowBattery()
        }
    }

    // MARK: - 计时

    private func startFlightTimer() {
        flightTimer = Timer.scheduledTimer(timeInterval: 1.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
    }

    @objc private func tick() {
        updateStatusLine()
        guard telemetry.lastUpdate != nil, Date().timeIntervalSince(telemetry.lastUpdate!) < 5 else {
            timeLabel.text = "00:00"
            return
        }
        flightSeconds += 1
        timeLabel.text = String(format: "%02d:%02d", flightSeconds / 60, flightSeconds % 60)

        // 电量超时重播检查（没收到新遥测时也能跑）
        if let p = lastBatteryPercent, p <= prefs.severeSoc, Date().timeIntervalSince(lastSevereWarnAt) >= 10 {
            lastSevereWarnAt = Date()
            SoundFX.shared.seriousLowBattery()
        }
    }

    // MARK: - 动作

    @objc private func openSettings() {
        SoundFX.shared.click()
        let vc = SettingsViewController()
        vc.host = host
        vc.telemetryPort = telemetryPort
        vc.onApply = { [weak self] newHost, newPort in
            self?.reconnect(host: newHost, port: newPort)
        }
        vc.onDisconnect = { [weak self] in
            self?.disconnectAll()
        }
        vc.modalPresentationStyle = .fullScreen
        present(vc, animated: true, completion: nil)
    }

    @objc private func openFullMap() {
        SoundFX.shared.popup()
        if fullMapOverlay != nil { return }

        let overlay = UIView(frame: view.bounds)
        overlay.backgroundColor = .black
        overlay.alpha = 0

        let map = BingMapUIView(frame: view.bounds)
        map.zoom = 16
        map.follow = true
        map.showTrack = self.showTrack
        overlay.addSubview(map)

        let close = GlassButton(iconName: "ic_close", title: "关闭", size: 44)
        close.addTarget(self, action: #selector(closeFullMap), for: .touchUpInside)
        overlay.addSubview(close)
        fullMapClose = close

        // 缩放组：+ / - / 回到跟随
        let controls = UIView(frame: .zero)
        let plus = GlassButton(iconName: nil, title: "+", size: 44)
        plus.addTarget(self, action: #selector(mapZoomIn), for: .touchUpInside)
        let minus = GlassButton(iconName: nil, title: "−", size: 44)
        minus.addTarget(self, action: #selector(mapZoomOut), for: .touchUpInside)
        let reset = GlassButton(iconName: nil, title: "复位", size: 44)
        reset.addTarget(self, action: #selector(mapZoomReset), for: .touchUpInside)
        plus.frame = CGRect(x: 0, y: 0, width: 52, height: 52)
        minus.frame = CGRect(x: 0, y: 58, width: 52, height: 52)
        reset.frame = CGRect(x: 0, y: 116, width: 52, height: 52)
        controls.addSubview(plus)
        controls.addSubview(minus)
        controls.addSubview(reset)
        overlay.addSubview(controls)
        fullMapControls = controls

        map.onZoomChanged = { [weak self] z in
            self?.flashToast("地图缩放 \(z) 级")
        }
        layoutFullMapChrome(frame: view.bounds, safeTop: view.safeAreaInsets.top)

        view.addSubview(overlay)
        fullMapOverlay = overlay
        fullMap = map

        if let la = telemetry.telemetry.lat, let lo = telemetry.telemetry.lon {
            map.apply(lat: la, lon: lo, zoom: 16, style: "h", follow: true)
            map.setOverlay(heading: telemetry.telemetry.heading, home: homeCoord, track: track)
        }

        UIView.animate(withDuration: 0.2) {
            overlay.alpha = 1
        }
    }

    @objc private func closeFullMap() {
        SoundFX.shared.click()
        guard let overlay = fullMapOverlay else { return }
        UIView.animate(withDuration: 0.18, animations: {
            overlay.alpha = 0
        }, completion: { _ in
            overlay.removeFromSuperview()
        })
        fullMapOverlay = nil
        fullMap = nil
        fullMapClose = nil
        fullMapControls = nil
    }

    @objc private func mapZoomIn() {
        SoundFX.shared.click()
        guard let m = fullMap else { return }
        m.setZoom(m.zoom + 1)
    }

    @objc private func mapZoomOut() {
        SoundFX.shared.click()
        guard let m = fullMap else { return }
        m.setZoom(m.zoom - 1)
    }

    @objc private func mapZoomReset() {
        SoundFX.shared.click()
        fullMap?.resetZoom(16)
        flashToast("已回到跟随模式 · 16 级")
    }

    /// 全屏地图上的「关闭 / 缩放」按钮位置（横竖屏都算一遍）
    private func layoutFullMapChrome(frame: CGRect, safeTop: CGFloat) {
        let rightEdge = frame.width - 60
        fullMapClose?.frame = CGRect(x: rightEdge, y: safeTop + 8, width: 52, height: 52)
        fullMapControls?.frame = CGRect(x: rightEdge, y: safeTop + 68, width: 52, height: 174)
    }

    @objc private func slideTriggered() {
        guard isStarted else {
            flashToast("未连接：指令未发送")
            SoundFX.shared.warn()
            return
        }
        guard !commandsUnavailable else {
            flashToast("F1Link 固件只转发遥测，不收 MAVLink 指令，起飞按钮已禁用")
            SoundFX.shared.warn()
            return
        }
        SoundFX.shared.popup()
        let alert = UIAlertController(
            title: "自动起飞",
            message: "将对飞控发送 ARM + TAKEOFF（目标高度 3 米）。请确认桨叶已展开、周围无人。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: { _ in
            SoundFX.shared.click()
        }))
        alert.addAction(UIAlertAction(title: "确认起飞", style: .destructive, handler: { [weak self] _ in
            guard let self = self else { return }
            SoundFX.shared.confirm()
            for frame in MavlinkCommands.takeoffSequence(altMeters: 3.0) {
                self.telemetry.send(frame)
            }
            SoundFX.shared.takeoff()
            self.flashToast("已发送起飞指令（ARM + TAKEOFF 3m）")
        }))
        present(alert, animated: true, completion: nil)
    }

    @objc private func confirmRTH() {
        guard isStarted else {
            flashToast("未连接：指令未发送")
            SoundFX.shared.warn()
            return
        }
        guard !commandsUnavailable else {
            flashToast("F1Link 固件只转发遥测，不收 MAVLink 指令，返航按钮已禁用")
            SoundFX.shared.warn()
            return
        }
        SoundFX.shared.popup()
        let alert = UIAlertController(
            title: "自动返航",
            message: "将向飞控发送 MAVLink RTL（MAV_CMD_NAV_RETURN_TO_LAUNCH）。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: { _ in
            SoundFX.shared.click()
        }))
        alert.addAction(UIAlertAction(title: "确认返航", style: .destructive, handler: { [weak self] _ in
            guard let self = self else { return }
            SoundFX.shared.confirm()
            self.telemetry.send(MavlinkCommands.rtl())
            SoundFX.shared.goHome()
            self.flashToast("已发送返航指令（RTL）")
        }))
        present(alert, animated: true, completion: nil)
    }

    @objc private func takePhoto() {
        SoundFX.shared.shutter()
        fyd.takePhoto()
        flashToast("拍照指令已发送")
    }

    @objc private func toggleRecord() {
        SoundFX.shared.click()
        fyd.toggleRecording()
        flashToast(fyd.recording ? "开始录像" : "停止录像")
    }

    @objc private func switchCamera() {
        SoundFX.shared.click()
        fyd.switchCamera()
        flashToast("切换相机")
    }

    @objc private func toggleHUD() {
        hudHidden.toggle()
        UIView.animate(withDuration: 0.2) {
            for v in self.hudViews {
                v.alpha = self.hudHidden ? 0 : 1
            }
        }
    }

    private var isStarted: Bool {
        guard let t = telemetry.lastUpdate else { return false }
        return Date().timeIntervalSince(t) < 5
    }

    // MARK: - 提示

    func flashToast(_ text: String) {
        toastLabel.text = text
        toastLabel.sizeToFit()
        let w = view.bounds.width
        toastLabel.frame = CGRect(x: (w - toastLabel.bounds.width) / 2,
                                  y: view.bounds.height * 0.36,
                                  width: toastLabel.bounds.width,
                                  height: toastLabel.bounds.height)
        toastBG.frame = toastLabel.frame.insetBy(dx: -14, dy: -8)
        toastBG.alpha = 0
        toastLabel.alpha = 0
        UIView.animate(withDuration: 0.15, animations: {
            self.toastBG.alpha = 1
            self.toastLabel.alpha = 1
        }, completion: { _ in
            UIView.animate(withDuration: 0.25, delay: 1.6, options: [], animations: {
                self.toastBG.alpha = 0
                self.toastLabel.alpha = 0
            }, completion: nil)
        })
    }

    // MARK: - 工具

    private func distanceMeters(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let dy = (b.0 - a.0) * 111320.0
        let dx = (b.1 - a.1) * 111320.0 * cos(a.0 * Double.pi / 180.0)
        return sqrt(dx * dx + dy * dy)
    }
}
