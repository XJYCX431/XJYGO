import UIKit
import Combine

/// 按手绘稿重做的主界面（新地面站）：
///
///  顶栏：XJY | 设置 | 飞机状态(可点看详情) | 模式 | 图传/飞机 信号 | GPS:6 | 电量+电压
///  中间：图传（FYD 相机 WiFi，UDP 5555/2224 收帧 + TCP 5252/2222 握手心跳）
///  左下：小地图（返航点 / 飞机位置），可切姿态球；点小地图放大 → 图传变小窗
///  中下：H: 高度 + 垂直速度     D: 距返航点 + 水平速度
///  右栏：拍照/录像切换 · 快门 · 图库 · 数码变焦 1X/2X/4X
///
/// 遥测走蓝牙 BLE（BleLink → TelemetryReceiver → MavlinkParser），默认传输方式就是 BLE；
/// 手机 WiFi 留给相机热点，两条链路互不抢射频。
final class FlyViewController: UIViewController {

    private let telemetry = TelemetryReceiver.shared
    private let video = VideoReceiver.shared
    private let fyd = FydControl.shared
    private let prefs = Prefs.shared
    private var bag = Set<AnyCancellable>()
    private var flightTimer: Timer?

    /// 相机（FYD）地址：手机连相机热点后的网关，默认 192.168.1.1
    private var fydHost = "192.168.1.1"
    private var telemetryPort: UInt16 = 14550

    // MARK: - 视频层
    private let fullMap = BingMapUIView(frame: .zero)
    private let videoView = UIImageView()
    /// GoPro HERO3 WiFi 图传（HLS：http://10.5.5.9:8080/live/amba.m3u8，自解 H.264 或网页内核）
    private let goproView = GoProVideoView(frame: .zero)
    /// ESP32 中继图传（F1Link 固件，MPEG-TS over UDP）
    private let relayView = F1LinkVideoView(frame: .zero)
    private let videoBorder = UIView()
    /// 图传来源：0 = 自研 FYD，1 = GoPro HERO3 直连，2 = ESP32 中继（同 Prefs.videoSource）
    private var videoSource = 0
    /// GoPro 是否已收到「已出画面」状态（顶栏图传信号用）
    private var goproReady = false
    private let placeholderLabel = makeLabel("等待图传画面…\n手机 WiFi 连相机热点 · 遥测走蓝牙",
                                            size: 13, color: UIColor.white.withAlphaComponent(0.45))

    // MARK: - 顶栏
    private let topBar = UIView()
    private let logoLabel = makeLabel("XJY", size: 15, weight: .heavy, color: Theme.green)
    private let settingsButton = UIButton(type: .custom)
    private let statusButton = UIButton(type: .custom)
    private let modeLabel = makeLabel("--", size: 11, weight: .bold)
    private let sigVideoIcon = UIImageView()
    private let sigAirIcon = UIImageView()
    private let sigVideoCaption = makeLabel("图传", size: 8, weight: .semibold, color: UIColor.white.withAlphaComponent(0.75))
    private let sigAirCaption = makeLabel("飞机", size: 8, weight: .semibold, color: UIColor.white.withAlphaComponent(0.75))
    private let gpsIcon = UIImageView()
    private let gpsLabel = makeLabel("GPS:--", size: 10, weight: .semibold, mono: true)
    private let battIcon = UIImageView()
    private let battLabel = makeLabel("--", size: 10, weight: .semibold, mono: true)

    // MARK: - 底部：小地图 / 姿态球 / H D
    private let miniMap = BingMapUIView(frame: .zero)
    private let ball = AttitudeBallUIView(frame: .zero)
    private let miniToggleBtn = UIButton(type: .custom)
    private let hLabel = makeLabel("H: --", size: 12, weight: .semibold, mono: true)
    private let dLabel = makeLabel("D: --", size: 12, weight: .semibold, mono: true)

    // MARK: - 右栏
    private let modeSwitchBtn = UIButton(type: .custom)
    private let shutterBtn = UIButton(type: .custom)
    private let shutterInner = UIView()
    private let galleryBtn = GlassButton(iconName: "ic_fullscreen_bottombar_playback", title: nil, size: 42)
    private let zoomBtn = UIButton(type: .custom)

    // MARK: - 全屏地图
    private let mapCollapseBtn = UIButton(type: .custom)

    // MARK: - Toast / 拍照闪白
    private let toastLabel = makeLabel("", size: 13, weight: .semibold)
    private let toastBG = UIView()
    private let flashView = UIView()

    // MARK: - 状态
    private var homeCoord: (Double, Double)?
    private var track: [(Double, Double)] = []
    private var lastTrack: (Double, Double)?
    private var miniMode = 0          // 0 = 小地图，1 = 姿态球
    private var shootMode = 0         // 0 = 拍照，1 = 录像
    private let zoomLevels: [CGFloat] = [1, 2, 4]
    private var zoomIdx = 0
    private var latestFrame: UIImage?
    private var hudHidden = false
    private var mapExpanded = false
    private var lastFirmwareText: String?

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        setupVideoAndMap()
        setupTopBar()
        setupBottom()
        setupRail()
        setupToast()
        bindData()
        startConnections()
        startTimer()

        NotificationCenter.default.addObserver(self, selector: #selector(onForeground),
                                               name: UIApplication.willEnterForegroundNotification,
                                               object: nil)
    }

    @objc private func onForeground() {
        telemetry.start(host: fydHost, port: telemetryPort, transport: FlyViewController.currentTransport())
        applyVideoSource()
    }

    deinit { flightTimer?.invalidate() }

    // MARK: - 搭建

    private func setupVideoAndMap() {
        // 全屏地图在最底层；展开时图传缩成小窗浮在它上面
        fullMap.isHidden = true
        fullMap.backgroundColor = .black
        view.addSubview(fullMap)

        videoView.contentMode = .scaleAspectFill
        videoView.clipsToBounds = true
        videoView.backgroundColor = .black
        videoView.isUserInteractionEnabled = true
        view.addSubview(videoView)

        goproView.isHidden = true
        goproView.backgroundColor = .black
        goproView.clipsToBounds = true
        view.addSubview(goproView)

        relayView.isHidden = true
        relayView.clipsToBounds = true
        view.addSubview(relayView)

        videoBorder.layer.borderColor = UIColor.white.cgColor
        videoBorder.layer.borderWidth = 1.5
        videoBorder.isHidden = true
        videoBorder.isUserInteractionEnabled = false
        view.addSubview(videoBorder)

        // 长按画面：隐藏/显示 HUD；展开地图时点小窗：收起地图
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(toggleHUD))
        videoView.addGestureRecognizer(lp)
        let tap = UITapGestureRecognizer(target: self, action: #selector(videoTapped))
        videoView.addGestureRecognizer(tap)

        view.addSubview(placeholderLabel)
    }

    private func setupTopBar() {
        topBar.backgroundColor = UIColor.black.withAlphaComponent(0.32)
        view.addSubview(topBar)

        topBar.addSubview(logoLabel)

        settingsButton.setTitle("设置", for: .normal)
        settingsButton.setTitleColor(.white, for: .normal)
        settingsButton.titleLabel?.font = Theme.text(11, .semibold)
        settingsButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        topBar.addSubview(settingsButton)

        statusButton.setTitle("无遥测", for: .normal)
        statusButton.setTitleColor(Theme.yellow, for: .normal)
        statusButton.titleLabel?.font = Theme.text(11, .bold)
        statusButton.addTarget(self, action: #selector(openStatusDetail), for: .touchUpInside)
        topBar.addSubview(statusButton)

        modeLabel.textColor = .white
        topBar.addSubview(modeLabel)

        for icon in [sigVideoIcon, sigAirIcon, gpsIcon, battIcon] {
            icon.contentMode = .scaleAspectFit
            icon.tintColor = .white
            topBar.addSubview(icon)
        }
        sigVideoIcon.image = AssetLoader.templateImage("fmd_osd_signal_level_0")
        sigAirIcon.image = AssetLoader.templateImage("fmd_osd_signal_level_0")
        gpsIcon.image = AssetLoader.templateImage("fmd_osd_gps")
        battIcon.image = AssetLoader.templateImage("fmd_osd_battery_nor")

        topBar.addSubview(sigVideoCaption)
        topBar.addSubview(sigAirCaption)
        topBar.addSubview(gpsLabel)
        topBar.addSubview(battLabel)
    }

    private func setupBottom() {
        miniMap.backgroundColor = UIColor(white: 0.12, alpha: 0.85)
        miniMap.layer.cornerRadius = 10
        miniMap.clipsToBounds = true
        miniMap.layer.borderWidth = 1
        miniMap.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        miniMap.onSingleTap = { [weak self] in self?.openFullMap() }
        view.addSubview(miniMap)

        ball.backgroundColor = UIColor(white: 0.10, alpha: 0.85)
        ball.layer.cornerRadius = 10
        ball.clipsToBounds = true
        ball.isHidden = true
        view.addSubview(ball)

        miniToggleBtn.setTitle("姿态球", for: .normal)
        miniToggleBtn.setTitleColor(.white, for: .normal)
        miniToggleBtn.titleLabel?.font = Theme.text(10, .semibold)
        miniToggleBtn.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        miniToggleBtn.layer.cornerRadius = 11
        miniToggleBtn.layer.borderWidth = 0.5
        miniToggleBtn.layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        miniToggleBtn.addTarget(self, action: #selector(toggleMiniMode), for: .touchUpInside)
        view.addSubview(miniToggleBtn)

        for l in [hLabel, dLabel] {
            l.textColor = .white
            l.layer.shadowColor = UIColor.black.cgColor
            l.layer.shadowOpacity = 0.9
            l.layer.shadowRadius = 1.5
            l.layer.shadowOffset = CGSize(width: 0, height: 1)
            view.addSubview(l)
        }
    }

    private func setupRail() {
        modeSwitchBtn.setTitle("拍照", for: .normal)
        modeSwitchBtn.setTitleColor(.white, for: .normal)
        modeSwitchBtn.titleLabel?.font = Theme.text(11, .bold)
        modeSwitchBtn.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        modeSwitchBtn.layer.cornerRadius = 21
        modeSwitchBtn.layer.borderWidth = 1
        modeSwitchBtn.layer.borderColor = UIColor.white.withAlphaComponent(0.5).cgColor
        modeSwitchBtn.addTarget(self, action: #selector(cycleShootMode), for: .touchUpInside)
        view.addSubview(modeSwitchBtn)

        shutterBtn.layer.borderWidth = 3
        shutterBtn.layer.borderColor = UIColor.white.cgColor
        shutterBtn.backgroundColor = UIColor.white.withAlphaComponent(0.15)
        shutterBtn.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)
        shutterInner.isUserInteractionEnabled = false
        shutterInner.backgroundColor = .white
        shutterBtn.addSubview(shutterInner)
        view.addSubview(shutterBtn)

        galleryBtn.addTarget(self, action: #selector(openGallery), for: .touchUpInside)
        view.addSubview(galleryBtn)

        zoomBtn.setTitle("1X", for: .normal)
        zoomBtn.setTitleColor(.white, for: .normal)
        zoomBtn.titleLabel?.font = Theme.text(11, .bold)
        zoomBtn.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        zoomBtn.layer.cornerRadius = 20
        zoomBtn.layer.borderWidth = 1.5
        zoomBtn.layer.borderColor = UIColor.white.withAlphaComponent(0.7).cgColor
        zoomBtn.addTarget(self, action: #selector(cycleZoom), for: .touchUpInside)
        view.addSubview(zoomBtn)

        // 全屏地图上的「收起地图」
        mapCollapseBtn.setTitle("收起地图", for: .normal)
        mapCollapseBtn.setTitleColor(.white, for: .normal)
        mapCollapseBtn.titleLabel?.font = Theme.text(12, .bold)
        mapCollapseBtn.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        mapCollapseBtn.layer.cornerRadius = 16
        mapCollapseBtn.isHidden = true
        mapCollapseBtn.addTarget(self, action: #selector(collapseMap), for: .touchUpInside)
        view.addSubview(mapCollapseBtn)
    }

    private func setupToast() {
        flashView.backgroundColor = .white
        flashView.alpha = 0
        flashView.isUserInteractionEnabled = false
        view.addSubview(flashView)

        toastBG.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        toastBG.layer.cornerRadius = 16
        toastBG.alpha = 0
        toastBG.isUserInteractionEnabled = false
        toastLabel.textColor = .white
        toastLabel.textAlignment = .center
        toastLabel.numberOfLines = 2
        toastLabel.alpha = 0
        view.addSubview(toastBG)
        view.addSubview(toastLabel)
    }

    // MARK: - 布局

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        let h = view.bounds.height
        let safeTop = view.safeAreaInsets.top
        let safeBottom = view.safeAreaInsets.bottom

        fullMap.frame = view.bounds
        flashView.frame = view.bounds

        layoutTopBar(w: w, safeTop: safeTop)
        layoutVideoAndMap(w: w, h: h, safeTop: safeTop, safeBottom: safeBottom)
        layoutBottom(w: w, h: h, safeBottom: safeBottom)
        layoutRail(w: w, h: h)
        layoutToast(w: w, h: h)
        applyHudVisibility()
    }

    private func layoutTopBar(w: CGFloat, safeTop: CGFloat) {
        let barH: CGFloat = 32
        topBar.frame = CGRect(x: 0, y: 0, width: w, height: safeTop + barH)

        // ---- 先排右侧（电量 → GPS → 飞机信号 → 图传信号），右侧是固定要显示的信息 ----
        var rx = w - 8
        battLabel.sizeToFit()
        let bw = max(46, battLabel.bounds.width + 2)
        battLabel.frame = CGRect(x: rx - bw, y: safeTop, width: bw, height: barH)
        rx -= bw + 2
        let iconSide: CGFloat = 14
        battIcon.frame = CGRect(x: rx - iconSide, y: safeTop + (barH - iconSide) / 2, width: iconSide, height: iconSide)
        rx -= iconSide + 6

        gpsLabel.sizeToFit()
        let gw = gpsLabel.bounds.width + 2
        gpsLabel.frame = CGRect(x: rx - gw, y: safeTop, width: gw, height: barH)
        rx -= gw + 2
        gpsIcon.frame = CGRect(x: rx - 12, y: safeTop + (barH - 12) / 2, width: 12, height: 12)
        rx -= 12 + 6

        // 两个信号块：上面 14pt 电平图标，下面 8pt 小字「图传」「飞机」
        let sigW: CGFloat = 20
        let sigBlock = sigW + 2
        rx -= sigBlock
        sigAirIcon.frame = CGRect(x: rx + (sigW - 14) / 2, y: safeTop + 1, width: 14, height: 14)
        sigAirCaption.sizeToFit()
        sigAirCaption.frame = CGRect(x: rx + (sigW - sigAirCaption.bounds.width) / 2, y: safeTop + 15,
                                     width: sigAirCaption.bounds.width, height: 12)
        rx -= sigBlock
        sigVideoIcon.frame = CGRect(x: rx + (sigW - 14) / 2, y: safeTop + 1, width: 14, height: 14)
        sigVideoCaption.sizeToFit()
        sigVideoCaption.frame = CGRect(x: rx + (sigW - sigVideoCaption.bounds.width) / 2, y: safeTop + 15,
                                       width: sigVideoCaption.bounds.width, height: 12)
        let rightStart = rx

        // ---- 再排左侧（XJY / 设置 / 飞机状态 / 模式），放不下就压缩模式，再放不下就藏模式 ----
        let avail = rightStart - 6
        var x: CGFloat = 8
        logoLabel.frame = CGRect(x: x, y: safeTop, width: 30, height: barH)
        x += 31

        settingsButton.frame = CGRect(x: x, y: safeTop, width: 30, height: barH)
        x += 33

        statusButton.titleLabel?.sizeToFit()
        var stW = max(46, min(68, (statusButton.titleLabel?.bounds.width ?? 46) + 10))
        var mdW: CGFloat = 0
        modeLabel.sizeToFit()
        if let tl = modeLabel.text, !tl.isEmpty, tl != "--" {
            mdW = min(50, modeLabel.bounds.width + 4)
        } else {
            mdW = 0
        }
        let room = avail - x
        if room < stW {
            stW = max(30, room)
            mdW = 0
        } else if room - stW - 2 < mdW {
            mdW = max(0, room - stW - 2)
            if mdW < 22 { mdW = 0 }
        }
        statusButton.frame = CGRect(x: x, y: safeTop, width: stW, height: barH)
        x += stW + 2
        modeLabel.isHidden = (mdW <= 0)
        modeLabel.frame = CGRect(x: x, y: safeTop, width: mdW, height: barH)
    }

    private func layoutVideoAndMap(w: CGFloat, h: CGFloat, safeTop: CGFloat, safeBottom: CGFloat) {
        let barBottom = safeTop + 32
        if mapExpanded {
            let pixelW: CGFloat = min(118, w * 0.32)
            let pixelH = pixelW * 0.72
            videoView.frame = CGRect(x: 10, y: barBottom + 8, width: pixelW, height: pixelH)
            videoBorder.frame = videoView.frame.insetBy(dx: -1.5, dy: -1.5)
            videoBorder.isHidden = false
            mapCollapseBtn.isHidden = false
            mapCollapseBtn.frame = CGRect(x: (w - 96) / 2, y: h - safeBottom - 44, width: 96, height: 32)
        } else {
            videoView.frame = view.bounds
            videoBorder.frame = .zero
            videoBorder.isHidden = true
            mapCollapseBtn.isHidden = true
        }
        // GoPro / 中继图层跟图传区域同尺寸（放大成小窗时一起缩）
        goproView.frame = videoView.frame
        relayView.frame = videoView.frame
    }

    private func layoutBottom(w: CGFloat, h: CGFloat, safeBottom: CGFloat) {
        let miniW: CGFloat = 116
        let miniH: CGFloat = 86
        let miniY = h - safeBottom - 10 - miniH
        miniMap.frame = CGRect(x: 8, y: miniY, width: miniW, height: miniH)
        ball.frame = miniMap.frame
        miniToggleBtn.frame = CGRect(x: 8, y: miniY - 26, width: 62, height: 22)

        hLabel.sizeToFit()
        dLabel.sizeToFit()
        let maxW = max(40, w - miniMap.frame.maxX - 16)
        let lw = min(maxW, max(hLabel.bounds.width, dLabel.bounds.width) + 4)
        dLabel.frame = CGRect(x: miniMap.frame.maxX + 10, y: miniMap.frame.maxY - 18, width: lw, height: 18)
        hLabel.frame = CGRect(x: miniMap.frame.maxX + 10, y: miniMap.frame.maxY - 38, width: lw, height: 18)
    }

    private func layoutRail(w: CGFloat, h: CGFloat) {
        let cx = w - 36
        let shutterS: CGFloat = 62
        let shutterY = h * 0.50
        shutterBtn.frame = CGRect(x: cx - shutterS / 2, y: shutterY, width: shutterS, height: shutterS)
        shutterBtn.layer.cornerRadius = shutterS / 2
        layoutShutterInner()
        modeSwitchBtn.frame = CGRect(x: cx - 21, y: shutterY - 54, width: 42, height: 42)
        galleryBtn.frame = CGRect(x: cx - 21, y: shutterY + shutterS + 12, width: 42, height: 42)
        zoomBtn.frame = CGRect(x: shutterBtn.frame.minX - 52, y: shutterBtn.frame.midY - 20, width: 40, height: 40)
    }

    private func layoutToast(w: CGFloat, h: CGFloat) {
        placeholderLabel.frame = CGRect(x: 20, y: h / 2 - 30, width: w - 40, height: 60)
        placeholderLabel.textAlignment = .center
        placeholderLabel.numberOfLines = 2
    }

    private func layoutShutterInner() {
        let s = shutterBtn.bounds.width
        guard s > 1 else { return }
        if shootMode == 1 {
            // 录像：红色圆角方块
            let side = s * 0.40
            shutterInner.frame = CGRect(x: (s - side) / 2, y: (s - side) / 2, width: side, height: side)
            shutterInner.layer.cornerRadius = 5
            shutterInner.backgroundColor = Theme.red
        } else {
            let side = s * 0.74
            shutterInner.frame = CGRect(x: (s - side) / 2, y: (s - side) / 2, width: side, height: side)
            shutterInner.layer.cornerRadius = side / 2
            shutterInner.backgroundColor = .white
        }
    }

    private func applyHudVisibility() {
        let showMini = !mapExpanded && !hudHidden
        let fydActive = (videoSource == 0)
        miniMap.isHidden = !(showMini && miniMode == 0)
        ball.isHidden = !(showMini && miniMode == 1)
        miniToggleBtn.isHidden = !showMini
        hLabel.isHidden = !showMini
        dLabel.isHidden = !showMini
        // 画面层三选一（互斥）；GoPro / 中继没有 FYD 的拍照、录像、图库、变焦私有指令 → 直接藏掉，不做假控件
        videoView.isHidden = !fydActive
        goproView.isHidden = (videoSource != 1)
        relayView.isHidden = (videoSource != 2)
        for v in [modeSwitchBtn, shutterBtn, galleryBtn, zoomBtn] {
            v.isHidden = mapExpanded || hudHidden || !fydActive
        }
        fullMap.isHidden = !mapExpanded
        topBar.isHidden = hudHidden
        placeholderLabel.isHidden = !fydActive || (latestFrame != nil) || mapExpanded
    }

    // MARK: - 连接

    private func startConnections() {
        fydHost = prefs.fydHost
        telemetry.start(host: fydHost, port: telemetryPort, transport: FlyViewController.currentTransport())
        applyVideoSource()
    }

    /// 图传来源三选一（设置 → 图传 → 图传来源，切完点「应用并连接」生效）：
    ///   0 = 自研 FYD：手机连相机热点，UDP 5555/2224 收帧 + TCP 5252/2222 握手心跳
    ///   1 = GoPro HERO3 直连：手机连 GoPro 的 WiFi（10.5.5.x），拉 8080 的 amba.m3u8
    ///   2 = ESP32 中继：手机连 F1-GS 热点，收 F1Link 固件转发的 MPEG-TS（UDP 5600）
    /// 遥测始终走 BLE，跟图传用哪条 WiFi 无关。
    private func applyVideoSource() {
        videoSource = prefs.videoSource
        goproReady = false

        if videoSource == 0 {
            goproView.stop()
            relayView.stop()
            video.start()
            fyd.start(host: fydHost)
        } else {
            video.stop()
            fyd.stop()
            if videoSource == 1 {
                relayView.stop()
                goproView.onStatus = { [weak self] text in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        if text.contains("已出画面") { self.goproReady = true }
                        self.flashToast("GoPro：\(text)")
                        self.updateSignals()
                    }
                }
                goproView.start(urlString: prefs.goproURL)
            } else {
                goproView.stop()
                relayView.onStatus = { [weak self] text in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.flashToast("中继：\(text)")
                        self.updateSignals()
                    }
                }
                let p = prefs.relayPort
                relayView.start(port: UInt16(p > 0 && p < 65536 ? p : 5600))
            }
        }
        updateSignals()
        view.setNeedsLayout()
    }

    static func currentTransport() -> TelemetryReceiver.Transport {
        switch Prefs.shared.telemetryMode {
        case 1: return .tcp
        case 2: return .ble
        default: return .udp
        }
    }

    private func reconnect(host newHost: String, port: UInt16) {
        fydHost = newHost
        telemetryPort = port
        prefs.fydHost = newHost
        telemetry.stop()
        video.stop()
        fyd.stop()
        goproView.stop()
        relayView.stop()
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
            .sink { [weak self] _ in self?.updateSignals() }
            .store(in: &bag)

        telemetry.$bleRssi
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateSignals() }
            .store(in: &bag)

        telemetry.$telemetry
            .receive(on: DispatchQueue.main)
            .sink { [weak self] t in
                guard let text = t.firmwareText, !text.isEmpty, text != self?.lastFirmwareText else { return }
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
                self?.updateSignals()
            }
            .store(in: &bag)

        video.$fps
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateSignals() }
            .store(in: &bag)

        fyd.$recording
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.layoutShutterInner() }
            .store(in: &bag)

        fyd.$lastAction
            .receive(on: DispatchQueue.main)
            .dropFirst()
            .sink { [weak self] text in
                if !text.isEmpty { self?.flashToast(text) }
            }
            .store(in: &bag)
    }

    // MARK: - 遥测 → HUD

    private func applyTelemetry(_ t: Telemetry) {
        let fresh = telemetry.lastUpdate != nil && Date().timeIntervalSince(telemetry.lastUpdate!) < 5

        // 飞行状态（"可以起飞"）
        if !fresh {
            setStatusButton("无遥测", color: UIColor.white.withAlphaComponent(0.55))
        } else if t.armed == true {
            setStatusButton("飞行中", color: Theme.green)
        } else if (t.fix ?? 0) >= 3 && (t.sats ?? 0) >= 6 {
            setStatusButton("可以起飞", color: Theme.green)
        } else {
            setStatusButton("未定位", color: Theme.yellow)
        }

        // 飞行模式：P-GPS / P-ATTI / RTH / WP / ANGLE
        if fresh, let cm = t.customMode {
            let m = MavlinkParser.modeName(cm, armed: t.armed == true)
            if modeLabel.text != m { modeLabel.text = m }
            modeLabel.textColor = Theme.green
        } else {
            if modeLabel.text != "--" { modeLabel.text = "--" }
            modeLabel.textColor = UIColor.white.withAlphaComponent(0.45)
        }

        // 姿态球
        ball.rollDeg = fresh ? t.roll : nil
        ball.pitchDeg = fresh ? t.pitch : nil

        // 电池：百分比 + 电压（例：16% 10.0V）
        var soc = t.soc
        if soc == nil { soc = fyd.batteryFromCamera }
        var bt = "--"
        if let s = soc { bt = "\(s)%" }
        if let v = t.vbat { bt += String(format: " %.1fV", v) }
        if battLabel.text != bt { battLabel.text = bt }
        if let s = soc {
            battLabel.textColor = s <= prefs.severeSoc ? Theme.red : (s <= prefs.lowSoc ? Theme.yellow : .white)
            battIcon.image = AssetLoader.templateImage(s <= prefs.lowSoc ? "fmd_osd_battery1_low" : "fmd_osd_battery_nor")
        } else {
            battLabel.textColor = .white
            battIcon.image = AssetLoader.templateImage("fmd_osd_battery_nor")
        }

        // GPS 卫星数
        let gt = t.sats == nil ? "GPS:--" : "GPS:\(t.sats!)"
        if gpsLabel.text != gt { gpsLabel.text = gt }
        gpsLabel.textColor = (t.sats ?? 0) >= 6 ? .white : Theme.yellow

        // H：高度 + 垂直速度（VFR_HUD climb）
        if fresh, let a = t.alt {
            var s = String(format: "H: %.0fm", a)
            if let c = t.climb {
                s += String(format: "  %+.1fm/s", c)
            } else {
                s += "  --"
            }
            if hLabel.text != s { hLabel.text = s }
        } else if hLabel.text != "H: --" {
            hLabel.text = "H: --"
        }

        // D：距返航点 + 水平速度
        if fresh, let la = t.lat, let lo = t.lon, abs(la) > 0.01 || abs(lo) > 0.01 {
            if homeCoord == nil { homeCoord = (la, lo) }
            var s = "D: --"
            if let home = homeCoord {
                s = String(format: "D: %.0fm", AircraftStatusViewController.distance(home, (la, lo)))
            }
            if let sp = t.speed { s += String(format: "  %.1fm/s", sp) } else { s += "  --" }
            if dLabel.text != s { dLabel.text = s }
        } else if dLabel.text != "D: --" {
            dLabel.text = "D: --"
        }

        updateMapData(t, fresh: fresh)
        updateSignals()
    }

    private func setStatusButton(_ text: String, color: UIColor) {
        if statusButton.title(for: .normal) != text {
            statusButton.setTitle(text, for: .normal)
            view.setNeedsLayout()
        }
        statusButton.setTitleColor(color, for: .normal)
    }

    private func updateMapData(_ t: Telemetry, fresh: Bool) {
        guard fresh, let la = t.lat, let lo = t.lon, abs(la) > 0.01 || abs(lo) > 0.01 else { return }
        if let last = lastTrack {
            if AircraftStatusViewController.distance(last, (la, lo)) >= 2.0 {
                track.append((la, lo))
                lastTrack = (la, lo)
                if track.count > 600 { track.removeFirst() }
            }
        } else {
            lastTrack = (la, lo)
            track.append((la, lo))
        }
        miniMap.apply(lat: la, lon: lo, zoom: 16, style: "h", follow: true)
        miniMap.setShowTrack(prefs.showTrack)
        miniMap.setOverlay(heading: t.heading, home: homeCoord, track: track)
        fullMap.apply(lat: la, lon: lo, zoom: 16, style: "h", follow: true)
        fullMap.setShowTrack(prefs.showTrack)
        fullMap.setOverlay(heading: t.heading, home: homeCoord, track: track)
    }

    /// 顶栏两个信号：图传（按 fps 判健康度）+ 飞机（空中链路 RSSI，没上报就退回蓝牙 RSSI）
    private func updateSignals() {
        // 图传：FYD 按 fps 分 0–5 级；GoPro 出了画面算 4 级；中继在收包算 3 级
        var vLevel = 0
        if videoSource == 0 {
            if video.fps >= 15 { vLevel = 5 }
            else if video.fps >= 10 { vLevel = 4 }
            else if video.fps >= 5 { vLevel = 3 }
            else if video.fps > 0 { vLevel = 2 }
            else if video.frame != nil { vLevel = 1 }
        } else if videoSource == 1 {
            vLevel = goproReady ? 4 : (goproView.isStreaming ? 1 : 0)
        } else {
            vLevel = relayView.isStreaming ? 3 : 0
        }
        sigVideoIcon.image = AssetLoader.templateImage("fmd_osd_signal_level_\(vLevel)")
        sigVideoIcon.tintColor = vLevel >= 3 ? .white : (vLevel >= 1 ? Theme.yellow : Theme.red)

        // 飞机：优先固件上报的空中链路，其次蓝牙 RSSI
        let dbm = telemetry.telemetry.linkRssi ?? telemetry.bleRssi
        var aLevel = 0
        if let d = dbm {
            if d >= -55 { aLevel = 5 }
            else if d >= -65 { aLevel = 4 }
            else if d >= -75 { aLevel = 3 }
            else if d >= -85 { aLevel = 2 }
            else { aLevel = 1 }
        }
        sigAirIcon.image = AssetLoader.templateImage("fmd_osd_signal_level_\(aLevel)")
        sigAirIcon.tintColor = dbm == nil ? UIColor.white.withAlphaComponent(0.45)
            : (aLevel >= 3 ? .white : (aLevel >= 1 ? Theme.yellow : Theme.red))
    }

    // MARK: - 图传画面

    private func applyFrame(_ img: UIImage?) {
        latestFrame = img
        guard videoSource == 0 else { return }
        if let i = img {
            videoView.image = zoomed(i, zoom: zoomLevels[zoomIdx])
        } else {
            videoView.image = nil
        }
        placeholderLabel.isHidden = (img != nil) || mapExpanded
    }

    /// 数码变焦：中心裁 1/zoom 再拉回整屏（纯软件裁切，不改相机）
    private func zoomed(_ img: UIImage, zoom: CGFloat) -> UIImage {
        guard zoom > 1.001, let cg = img.cgImage else { return img }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        let cw = w / zoom
        let ch = h / zoom
        let rect = CGRect(x: (w - cw) / 2, y: (h - ch) / 2, width: cw, height: ch).integral
        guard let cropped = cg.cropping(to: rect) else { return img }
        return UIImage(cgImage: cropped, scale: img.scale, orientation: img.imageOrientation)
    }

    // MARK: - 定时（每秒刷一次，保证 5 秒无遥测能自动变"无遥测"）

    private func startTimer() {
        flightTimer = Timer.scheduledTimer(timeInterval: 1.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
    }

    @objc private func tick() {
        applyTelemetry(telemetry.telemetry)
    }

    // MARK: - 动作

    @objc private func toggleMiniMode() {
        miniMode = miniMode == 0 ? 1 : 0
        miniToggleBtn.setTitle(miniMode == 0 ? "姿态球" : "地图", for: .normal)
        SoundFX.shared.click()
        view.setNeedsLayout()
    }

    @objc private func openFullMap() {
        guard !mapExpanded else { return }
        SoundFX.shared.popup()
        mapExpanded = true
        view.setNeedsLayout()
    }

    @objc private func collapseMap() {
        guard mapExpanded else { return }
        SoundFX.shared.click()
        mapExpanded = false
        view.setNeedsLayout()
    }

    @objc private func videoTapped() {
        if mapExpanded { collapseMap() }
    }

    @objc private func toggleHUD() {
        hudHidden = !hudHidden
        view.setNeedsLayout()
    }

    @objc private func cycleZoom() {
        zoomIdx = (zoomIdx + 1) % zoomLevels.count
        let z = zoomLevels[zoomIdx]
        zoomBtn.setTitle(z == 1 ? "1X" : "\(Int(z))X", for: .normal)
        SoundFX.shared.click()
        if let f = latestFrame {
            videoView.image = zoomed(f, zoom: z)
        }
        flashToast(z == 1 ? "数码变焦 1X（原始画面）" : "数码变焦 \(Int(z))X（软件裁切画面中心）")
    }

    @objc private func cycleShootMode() {
        shootMode = shootMode == 0 ? 1 : 0
        modeSwitchBtn.setTitle(shootMode == 0 ? "拍照" : "录像", for: .normal)
        layoutShutterInner()
        SoundFX.shared.click()
        flashToast(shootMode == 0 ? "已切到拍照模式（按快门发拍照指令）" : "已切到录像模式（按快门开始/停止录像）")
    }

    @objc private func shutterTapped() {
        if shootMode == 0 {
            fyd.takePhoto()
            SoundFX.shared.shutter()
            flashShot()
            flashToast("拍照指令已发送")
        } else {
            let starting = !fyd.recording
            fyd.toggleRecording()
            SoundFX.shared.click()
            flashToast(starting ? "录像中…" : "录像已停止")
        }
    }

    private func flashShot() {
        flashView.alpha = 0.85
        UIView.animate(withDuration: 0.28, animations: { self.flashView.alpha = 0 }, completion: nil)
    }

    @objc private func openSettings() {
        SoundFX.shared.click()
        let vc = SettingsViewController()
        vc.host = fydHost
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

    @objc private func openStatusDetail() {
        SoundFX.shared.click()
        let vc = AircraftStatusViewController()
        vc.homeProvider = { [weak self] in self?.homeCoord }
        vc.modalPresentationStyle = .overFullScreen
        vc.modalTransitionStyle = .crossDissolve
        present(vc, animated: true, completion: nil)
    }

    @objc private func openGallery() {
        SoundFX.shared.click()
        let vc = GalleryViewController(host: fydHost)
        vc.modalPresentationStyle = .fullScreen
        present(vc, animated: true, completion: nil)
    }

    // MARK: - Toast

    func flashToast(_ text: String) {
        let w = view.bounds.width
        let h = view.bounds.height
        guard w > 1, h > 1 else { return }
        toastLabel.text = text
        toastLabel.sizeToFit()
        let lw = min(w - 32, toastLabel.bounds.width)
        toastLabel.frame = CGRect(x: (w - lw) / 2, y: h * 0.36, width: lw, height: toastLabel.bounds.height)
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
}