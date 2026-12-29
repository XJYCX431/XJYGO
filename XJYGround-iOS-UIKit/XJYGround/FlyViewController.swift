import UIKit
import Combine

/// 主界面（按 DJI Fly 相机页布局重画，全部是真实数据/真实指令）：
///
///  顶栏：XJY（不是 DJI）| 斜切状态牌（设备未连接 / 未定位 / 可以起飞 / 飞行中）
///        | 模式 N/A · GPS 信号条 · 遥控链路信号条 · HD 图传信号条 · 电量 N/A（绿色占位）
///        | •••（飞机状态 / 设置 / 图库 / 断开连接）
///  左侧：自动起飞（ARM + TAKEOFF 3m）· 自动返航（MAVLink RTL），点一下弹确认框再发
///  右侧：竖排数码变焦滑杆（1X/2X/4X 软件裁切）· 切换前后镜头（FYD 指令）· 快门（= 截图存相册）· 设置
///  左下：小地图（可切姿态球，点开全屏）
///  底部：D 距离 · H.S 水平速度 · H 高度 · V.S 垂直速度 · A 气压高度（没连接一律显示 N/A）
///  右下：图库（手机相册）
///
/// 两条链路固定分工：手机 WiFi 连图传（只做自研 FYD），手机蓝牙连 ESP32 收遥测（只走 BLE）。
final class FlyViewController: UIViewController {

    private let telemetry = TelemetryReceiver.shared
    private let video = VideoReceiver.shared
    private let fyd = FydControl.shared
    private let prefs = Prefs.shared
    private var bag = Set<AnyCancellable>()
    private var flightTimer: Timer?

    /// 图传（FYD）地址：手机连图传热点后的网关，默认 192.168.1.1
    private var fydHost = "192.168.1.1"

    // MARK: - 视频层
    private let fullMap = BingMapUIView(frame: .zero)
    private let videoView = UIImageView()
    private let videoBorder = UIView()
    private let placeholderLabel = makeLabel("设备未连接\n手机 WiFi 连相机热点（FYD 图传）· 蓝牙自动连 ESP32-FC-TELEM 收遥测",
                                            size: 13, color: UIColor.white.withAlphaComponent(0.5))

    // MARK: - 顶栏
    private let topShade = UIView()
    private let topShadeGrad = CAGradientLayer()
    private let topBar = UIView()
    private let logoLabel = makeLabel("XJY", size: 20, weight: .heavy)
    private let statusPill = SlantStatusControl(frame: .zero)
    private let modeIcon = UIImageView()
    private let modeLabel = makeLabel("N/A", size: 12, weight: .semibold)
    private let gpsIcon = UIImageView()
    private let gpsBars = UIImageView()
    private let rcIcon = UIImageView()
    private let rcBars = UIImageView()
    private let hdIcon = UIImageView()
    private let hdBars = UIImageView()
    private let battIcon = UIImageView()
    private let battLabel = makeLabel("N/A", size: 12, weight: .bold, mono: true)
    private let moreBtn = UIButton(type: .custom)

    // 顶栏图标组在当前屏幕宽度下是否放得下（竖屏窄了会逐个省掉）
    private var fitMode = true
    private var fitGPS = true
    private var fitRC = true
    private var fitHD = true

    // MARK: - 左侧指令按钮
    private let takeoffBtn = UIButton(type: .custom)
    private let rthBtn = UIButton(type: .custom)

    // MARK: - 右侧滑杆 / 快门 / 设置
    private let zoomRail = ZoomRailControl(frame: .zero)
    private let camSwitchBtn = UIButton(type: .custom)
    private let shutterBtn = UIButton(type: .custom)
    private let shutterInner = UIView()
    private let adjBtn = UIButton(type: .custom)
    private let galleryBtn = UIButton(type: .custom)

    // MARK: - 底部：小地图 / 姿态球 / 遥测大字
    private let miniMap = BingMapUIView(frame: .zero)
    private let ball = AttitudeBallUIView(frame: .zero)
    private let miniToggleBtn = UIButton(type: .custom)
    private let dCap = makeLabel("D", size: 11, weight: .medium, color: UIColor.white.withAlphaComponent(0.62))
    private let dVal = makeLabel("N/A", size: 27, weight: .ultraLight)
    private let hsCap = makeLabel("H.S", size: 11, weight: .medium, color: UIColor.white.withAlphaComponent(0.62))
    private let hsVal = makeLabel("N/A", size: 16, weight: .light)
    private let hCap = makeLabel("H", size: 11, weight: .medium, color: UIColor.white.withAlphaComponent(0.62))
    private let hVal = makeLabel("N/A", size: 27, weight: .ultraLight)
    private let vsCap = makeLabel("V.S", size: 11, weight: .medium, color: UIColor.white.withAlphaComponent(0.62))
    private let vsVal = makeLabel("N/A", size: 16, weight: .light)
    private let aCap = makeLabel("A", size: 11, weight: .medium, color: UIColor.white.withAlphaComponent(0.62))
    private let aVal = makeLabel("N/A", size: 16, weight: .light)
    private var metricViews: [UILabel] = []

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
    private var zoom: CGFloat = 1     // 数码变焦（软件中心裁切）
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
        setupLeftRail()
        setupRightRail()
        setupBottom()
        setupToast()
        bindData()
        startConnections()
        startTimer()

        NotificationCenter.default.addObserver(self, selector: #selector(onForeground),
                                               name: UIApplication.willEnterForegroundNotification,
                                               object: nil)
    }

    @objc private func onForeground() {
        telemetry.start()
        video.start()
        fyd.start(host: fydHost)
    }

    deinit { flightTimer?.invalidate() }

    // MARK: - 搭建

    private func addLabelShadow(_ l: UILabel) {
        l.layer.shadowColor = UIColor.black.cgColor
        l.layer.shadowOpacity = 0.85
        l.layer.shadowRadius = 2
        l.layer.shadowOffset = CGSize(width: 0, height: 1)
    }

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
        // 顶栏下方渐隐黑色遮罩（让白字在亮画面上也看得清）
        topShade.isUserInteractionEnabled = false
        topShadeGrad.colors = [UIColor.black.withAlphaComponent(0.88).cgColor,
                               UIColor.black.withAlphaComponent(0.45).cgColor,
                               UIColor.black.withAlphaComponent(0.0).cgColor]
        topShadeGrad.locations = [0.0, 0.62, 1.0]
        topShade.layer.addSublayer(topShadeGrad)
        view.addSubview(topShade)

        topBar.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        view.addSubview(topBar)

        // 左上角：XJY 标志（注意：是 XJY，不是 DJI）
        logoLabel.textColor = .white
        logoLabel.textAlignment = .left
        topBar.addSubview(logoLabel)

        // 斜切状态牌（点它看飞机状态详情）
        statusPill.addTarget(self, action: #selector(openStatusDetail), for: .touchUpInside)
        topBar.addSubview(statusPill)

        // 右上角图标组
        for iv in [modeIcon, gpsIcon, rcIcon, hdIcon, battIcon] {
            iv.contentMode = .scaleAspectFit
            iv.tintColor = .white
            topBar.addSubview(iv)
        }
        modeIcon.image = AssetLoader.templateImage("fpv_topbar_mode_nor")
        gpsIcon.image = AssetLoader.templateImage("fpv_topbar_gps_nor")
        rcIcon.image = AssetLoader.templateImage("fpv_topbar_remote_nor")
        hdIcon.image = AssetLoader.templateImage("fpv_topbar_hd_nor")
        battIcon.image = AssetLoader.templateImage("fpv_topbar_battery_nor")
        battIcon.tintColor = .white

        for bv in [gpsBars, rcBars, hdBars] {
            bv.contentMode = .scaleAspectFit
            bv.image = AssetLoader.templateImage("fpv_topbar_signal_level_0")
            bv.tintColor = UIColor.white.withAlphaComponent(0.35)
            topBar.addSubview(bv)
        }

        modeLabel.textColor = .white
        modeLabel.textAlignment = .left
        modeLabel.adjustsFontSizeToFitWidth = true
        modeLabel.minimumScaleFactor = 0.7
        topBar.addSubview(modeLabel)

        battLabel.textColor = Theme.green
        battLabel.textAlignment = .right
        topBar.addSubview(battLabel)

        moreBtn.setTitle("•••", for: .normal)
        moreBtn.setTitleColor(.white, for: .normal)
        moreBtn.titleLabel?.font = Theme.text(15, .bold)
        moreBtn.addTarget(self, action: #selector(openMoreMenu), for: .touchUpInside)
        topBar.addSubview(moreBtn)
    }

    private func setupLeftRail() {
        // 按键只放图标（ic_takeoff / ic_rth），白色 + 阴影，和截图左列一致
        for (btn, name, action) in [(takeoffBtn, "ic_takeoff", #selector(takeoffTapped)),
                                    (rthBtn, "ic_rth", #selector(rthTapped))] {
            btn.setImage(AssetLoader.templateImage(name), for: .normal)
            btn.tintColor = .white
            btn.imageView?.contentMode = .scaleAspectFit
            btn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
            btn.layer.shadowColor = UIColor.black.cgColor
            btn.layer.shadowOpacity = 0.7
            btn.layer.shadowRadius = 3
            btn.layer.shadowOffset = CGSize(width: 0, height: 1)
            btn.addTarget(self, action: action, for: .touchUpInside)
            view.addSubview(btn)
        }
    }

    private func setupRightRail() {
        // 竖排变焦滑杆：拖动连续变焦，松手吸附 1X / 2X / 4X
        zoomRail.onChange = { [weak self] z in
            guard let self = self else { return }
            self.zoom = min(4, max(1, z))
            if let f = self.latestFrame { self.videoView.image = self.zoomed(f, zoom: self.zoom) }
        }
        zoomRail.onCommit = { [weak self] z in
            guard let self = self else { return }
            self.zoom = z
            if let f = self.latestFrame { self.videoView.image = self.zoomed(f, zoom: self.zoom) }
            if z <= 1.01 {
                self.flashToast("数码变焦 1X（原始画面）")
            } else {
                self.flashToast("数码变焦 \(Int(round(z)))X（软件裁切画面中心）")
            }
        }
        view.addSubview(zoomRail)

        camSwitchBtn.setImage(AssetLoader.templateImage("ic_cam_switch"), for: .normal)
        camSwitchBtn.tintColor = .white
        camSwitchBtn.imageView?.contentMode = .scaleAspectFit
        camSwitchBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        camSwitchBtn.layer.shadowColor = UIColor.black.cgColor
        camSwitchBtn.layer.shadowOpacity = 0.7
        camSwitchBtn.layer.shadowRadius = 3
        camSwitchBtn.layer.shadowOffset = CGSize(width: 0, height: 1)
        camSwitchBtn.addTarget(self, action: #selector(cameraSwitchTapped), for: .touchUpInside)
        view.addSubview(camSwitchBtn)

        // 快门 = 把当前画面「截图」存进手机相册（图库也是读手机相册）
        shutterBtn.layer.borderWidth = 3
        shutterBtn.layer.borderColor = UIColor.white.cgColor
        shutterBtn.backgroundColor = UIColor.black.withAlphaComponent(0.12)
        shutterBtn.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)
        shutterInner.isUserInteractionEnabled = false
        shutterInner.backgroundColor = .white
        shutterBtn.addSubview(shutterInner)
        view.addSubview(shutterBtn)

        adjBtn.setImage(AssetLoader.templateImage("ic_adj"), for: .normal)
        adjBtn.tintColor = .white
        adjBtn.imageView?.contentMode = .scaleAspectFit
        adjBtn.contentEdgeInsets = UIEdgeInsets(top: 7, left: 7, bottom: 7, right: 7)
        adjBtn.layer.shadowColor = UIColor.black.cgColor
        adjBtn.layer.shadowOpacity = 0.7
        adjBtn.layer.shadowRadius = 3
        adjBtn.layer.shadowOffset = CGSize(width: 0, height: 1)
        adjBtn.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        view.addSubview(adjBtn)

        galleryBtn.setImage(AssetLoader.templateImage("ic_fullscreen_bottombar_playback"), for: .normal)
        galleryBtn.tintColor = .white
        galleryBtn.imageView?.contentMode = .scaleAspectFit
        galleryBtn.contentEdgeInsets = UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        galleryBtn.layer.shadowColor = UIColor.black.cgColor
        galleryBtn.layer.shadowOpacity = 0.7
        galleryBtn.layer.shadowRadius = 3
        galleryBtn.layer.shadowOffset = CGSize(width: 0, height: 1)
        galleryBtn.addTarget(self, action: #selector(openGallery), for: .touchUpInside)
        view.addSubview(galleryBtn)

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

    private func setupBottom() {
        miniMap.backgroundColor = UIColor(white: 0.12, alpha: 0.85)
        miniMap.layer.cornerRadius = 4
        miniMap.clipsToBounds = true
        miniMap.layer.borderWidth = 1
        miniMap.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        miniMap.onSingleTap = { [weak self] in self?.openFullMap() }
        view.addSubview(miniMap)

        ball.backgroundColor = UIColor(white: 0.10, alpha: 0.85)
        ball.layer.cornerRadius = 4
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

        metricViews = [dCap, dVal, hsCap, hsVal, hCap, hVal, vsCap, vsVal, aCap, aVal]
        for l in metricViews {
            l.adjustsFontSizeToFitWidth = true
            l.minimumScaleFactor = 0.55
            l.numberOfLines = 1
            l.lineBreakMode = .byClipping
            addLabelShadow(l)
            view.addSubview(l)
        }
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
        let safeL = view.safeAreaInsets.left
        let safeR = view.safeAreaInsets.right
        let compact = w < 520

        fullMap.frame = view.bounds
        flashView.frame = view.bounds

        let barH: CGFloat = compact ? 40 : 44
        layoutTopBar(w: w, safeTop: safeTop, safeL: safeL, safeR: safeR, barH: barH, compact: compact)
        layoutVideoAndMap(w: w, h: h, safeTop: safeTop, safeBottom: safeBottom, barH: barH)
        layoutLeftRail(w: w, h: h, safeTop: safeTop, safeBottom: safeBottom, safeL: safeL, compact: compact)
        layoutRightRail(w: w, h: h, safeTop: safeTop, safeBottom: safeBottom, safeR: safeR, compact: compact)
        layoutBottom(w: w, h: h, safeBottom: safeBottom, safeL: safeL, safeR: safeR, compact: compact)
        placeholderLabel.frame = CGRect(x: 20, y: h / 2 - 30, width: w - 40, height: 60)
        placeholderLabel.textAlignment = .center
        placeholderLabel.numberOfLines = 2
        applyHudVisibility()
    }

    private func layoutTopBar(w: CGFloat, safeTop: CGFloat, safeL: CGFloat, safeR: CGFloat,
                              barH: CGFloat, compact: Bool) {
        topBar.frame = CGRect(x: 0, y: 0, width: w, height: safeTop + barH)
        topShade.frame = CGRect(x: 0, y: 0, width: w, height: safeTop + barH + (compact ? 34 : 46))
        topShadeGrad.frame = topShade.bounds

        let cy = safeTop + barH / 2

        // ---- 左侧：XJY 标志 + 斜切状态牌 ----
        logoLabel.frame = CGRect(x: safeL + 12, y: safeTop, width: compact ? 40 : 48, height: barH)

        statusPill.font = Theme.text(compact ? 12 : 15, .bold)
        let pillH: CGFloat = compact ? 26 : 30
        let maxPillW = max(60, w * 0.30)
        let pillW = min(maxPillW, max(64, statusPill.intrinsicWidth))
        statusPill.frame = CGRect(x: logoLabel.frame.maxX + 4, y: cy - pillH / 2, width: pillW, height: pillH)
        let leftLimit = statusPill.frame.maxX + 6

        // ---- 右侧：从右往左排（••• / 电量 / HD / 遥控 / GPS / 模式），放不下就依次省掉 ----
        var rx = w - safeR - 4
        let moreW: CGFloat = compact ? 34 : 40
        moreBtn.frame = CGRect(x: rx - moreW, y: safeTop, width: moreW, height: barH)
        rx -= moreW

        let battSize: CGFloat = compact ? 21 : 24
        battLabel.sizeToFit()
        let battW: CGFloat = max(compact ? 30 : 38, min(52, battLabel.bounds.width + 4))
        battLabel.frame = CGRect(x: rx - battW, y: safeTop, width: battW, height: barH)
        rx -= battW + 2
        battIcon.frame = CGRect(x: rx - battSize, y: cy - battSize / 2, width: battSize, height: battSize)
        rx -= battSize + (compact ? 4 : 8)

        let gapAfter: CGFloat = compact ? 6 : 9
        let barW: CGFloat = compact ? 15 : 18
        let barHh: CGFloat = 12
        let iconS: CGFloat = compact ? 20 : 22

        func placeGroup(icon: UIImageView, bars: UIImageView?, label: UILabel?, iconW: CGFloat, labelW: CGFloat) -> Bool {
            let barsTotal = bars != nil ? (barW + 2) : 0
            let total = iconW + barsTotal + labelW + gapAfter
            if rx - total < leftLimit { return false }
            rx -= gapAfter
            if let l = label {
                l.frame = CGRect(x: rx - labelW, y: safeTop, width: labelW, height: barH)
                rx -= labelW + 2
            }
            if let b = bars {
                b.frame = CGRect(x: rx - barW, y: cy - barHh / 2, width: barW, height: barHh)
                rx -= barW + 2
            }
            icon.frame = CGRect(x: rx - iconW, y: cy - iconW / 2, width: iconW, height: iconW)
            rx -= iconW
            return true
        }

        // 从右到左：HD → 遥控链路 → GPS → 模式（窄屏最先省掉最左边的模式）
        fitHD = placeGroup(icon: hdIcon, bars: hdBars, label: nil, iconW: compact ? 24 : 27, labelW: 0)
        fitRC = placeGroup(icon: rcIcon, bars: rcBars, label: nil, iconW: iconS, labelW: 0)
        fitGPS = placeGroup(icon: gpsIcon, bars: gpsBars, label: nil, iconW: iconS, labelW: 0)

        modeLabel.sizeToFit()
        let modeW = min(compact ? 34 : 44, max(26, ceil(modeLabel.bounds.width) + 2))
        fitMode = placeGroup(icon: modeIcon, bars: nil, label: modeLabel, iconW: iconS, labelW: modeW)

        // 放不下的组整组隐藏
        for (v, ok) in [(hdIcon, fitHD), (hdBars, fitHD), (rcIcon, fitRC), (rcBars, fitRC),
                        (gpsIcon, fitGPS), (gpsBars, fitGPS), (modeIcon, fitMode), (modeLabel, fitMode)] {
            v.isHidden = !ok
        }
    }

    private func layoutVideoAndMap(w: CGFloat, h: CGFloat, safeTop: CGFloat, safeBottom: CGFloat, barH: CGFloat) {
        let barBottom = safeTop + barH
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
    }

    private func layoutLeftRail(w: CGFloat, h: CGFloat, safeTop: CGFloat, safeBottom: CGFloat,
                                safeL: CGFloat, compact: Bool) {
        let usableH = max(1, h - safeTop - safeBottom)
        let side: CGFloat = compact ? 42 : 46
        let cx = safeL + (compact ? 26 : 30)
        let y1 = safeTop + usableH * 0.33
        let y2 = safeTop + usableH * 0.56
        takeoffBtn.frame = CGRect(x: cx - side / 2, y: y1 - side / 2, width: side, height: side)
        rthBtn.frame = CGRect(x: cx - side / 2, y: y2 - side / 2, width: side, height: side)
    }

    private func layoutRightRail(w: CGFloat, h: CGFloat, safeTop: CGFloat, safeBottom: CGFloat,
                                 safeR: CGFloat, compact: Bool) {
        let usableH = max(1, h - safeTop - safeBottom)
        let cx = w - safeR - (compact ? 28 : 40)
        let cyS = safeTop + usableH * 0.50

        let shutterS: CGFloat = compact ? 56 : 64
        shutterBtn.frame = CGRect(x: cx - shutterS / 2, y: cyS - shutterS / 2, width: shutterS, height: shutterS)
        shutterBtn.layer.cornerRadius = shutterS / 2
        layoutShutterInner()

        let railW: CGFloat = compact ? 44 : 50
        let railH: CGFloat = compact ? 150 : 180
        let railCX = cx - (compact ? 58 : 76)
        zoomRail.frame = CGRect(x: railCX - railW / 2, y: safeTop + (compact ? 52 : 64), width: railW, height: railH)

        let camS: CGFloat = compact ? 38 : 42
        camSwitchBtn.frame = CGRect(x: cx - camS / 2, y: zoomRail.frame.minY - camS / 2 + 6, width: camS, height: camS)

        let adjS: CGFloat = compact ? 40 : 44
        let adjY = min(shutterBtn.frame.maxY + (compact ? 40 : 54), h - safeBottom - (compact ? 150 : 140))
        adjBtn.frame = CGRect(x: cx - adjS / 2, y: adjY, width: adjS, height: adjS)

        let galS: CGFloat = compact ? 42 : 46
        galleryBtn.frame = CGRect(x: w - safeR - galS - 8, y: h - safeBottom - galS - 10, width: galS, height: galS)
    }

    private func layoutShutterInner() {
        let s = shutterBtn.bounds.width
        guard s > 1 else { return }
        let side = s * 0.76
        shutterInner.frame = CGRect(x: (s - side) / 2, y: (s - side) / 2, width: side, height: side)
        shutterInner.layer.cornerRadius = side / 2
    }

    private func layoutBottom(w: CGFloat, h: CGFloat, safeBottom: CGFloat, safeL: CGFloat, safeR: CGFloat,
                              compact: Bool) {
        let miniW: CGFloat = compact ? 102 : 116
        let miniH: CGFloat = miniW * 0.68
        let miniX = safeL + 10
        let miniY = h - safeBottom - 10 - miniH
        miniMap.frame = CGRect(x: miniX, y: miniY, width: miniW, height: miniH)
        ball.frame = miniMap.frame
        miniToggleBtn.frame = CGRect(x: miniX, y: miniY - 26, width: 62, height: 22)

        // 底部大字遥测：D / H.S | H / V.S | A
        let colW: CGFloat = compact ? 78 : 108
        let x1 = miniMap.frame.maxX + (compact ? 10 : 16)
        let x2 = x1 + colW
        let x3 = x2 + colW
        let bottomRowBottom = miniMap.frame.maxY - 1
        let rowH = compact ? 20 : 22
        let bigH: CGFloat = compact ? 26 : 32

        let capSmallH: CGFloat = 14
        let capW1: CGFloat = compact ? 24 : 28
        let capW2: CGFloat = compact ? 24 : 28
        let capW3: CGFloat = compact ? 12 : 14

        // 第二行（小字）：H.S / V.S / A
        hsCap.frame = CGRect(x: x1, y: bottomRowBottom - capSmallH - 3, width: capW1, height: capSmallH)
        hsVal.frame = CGRect(x: x1 + capW1 + 3, y: bottomRowBottom - rowH, width: max(30, colW - capW1 - 8), height: rowH)

        vsCap.frame = CGRect(x: x2, y: bottomRowBottom - capSmallH - 3, width: capW2, height: capSmallH)
        vsVal.frame = CGRect(x: x2 + capW2 + 3, y: bottomRowBottom - rowH, width: max(30, colW - capW2 - 8), height: rowH)

        let xA = min(x3, w - safeR - 60 - capW3 - 70)
        aCap.frame = CGRect(x: xA, y: bottomRowBottom - capSmallH - 3, width: capW3, height: capSmallH)
        aVal.frame = CGRect(x: xA + capW3 + 3, y: bottomRowBottom - rowH, width: max(34, compact ? 56 : 72), height: rowH)

        // 第一行（大字）：D / H
        let bigBottom = bottomRowBottom - rowH - (compact ? 1 : 2)
        let capBigH: CGFloat = 14
        dCap.frame = CGRect(x: x1, y: bigBottom - 10, width: capW1, height: capBigH)
        dVal.frame = CGRect(x: x1 + capW1 + 3, y: bigBottom - bigH, width: max(40, colW - capW1 - 8), height: bigH)

        hCap.frame = CGRect(x: x2, y: bigBottom - 10, width: capW2, height: capBigH)
        hVal.frame = CGRect(x: x2 + capW2 + 3, y: bigBottom - bigH, width: max(40, colW - capW2 - 8), height: bigH)

        // 底部右角留给图库按钮，大字不越过它
        let limitX = galleryBtn.frame.minX - 4
        if vsVal.frame.maxX > limitX {
            vsVal.frame.size.width = max(24, limitX - vsVal.frame.minX)
        }
        if hVal.frame.maxX > limitX {
            hVal.frame.size.width = max(24, limitX - hVal.frame.minX)
        }
    }

    private func applyHudVisibility() {
        let hideForMap = mapExpanded || hudHidden
        // 顶栏（地图展开时仍保留顶栏，沿用旧行为）
        topBar.isHidden = hudHidden
        topShade.isHidden = hudHidden

        for v in [takeoffBtn, rthBtn, zoomRail, camSwitchBtn, shutterBtn, adjBtn, galleryBtn, miniToggleBtn] {
            v.isHidden = hideForMap
        }
        for l in metricViews {
            l.isHidden = hideForMap
        }
        let showMini = !mapExpanded && !hudHidden
        miniMap.isHidden = !(showMini && miniMode == 0)
        ball.isHidden = !(showMini && miniMode == 1)

        fullMap.isHidden = !mapExpanded
        placeholderLabel.isHidden = (latestFrame != nil) || mapExpanded
    }

    // MARK: - 连接

    private func startConnections() {
        fydHost = prefs.fydHost
        // 固定分工：WiFi 只连图传（自研 FYD：UDP 5555/2224 收帧 + TCP 5252/2222 握手心跳），蓝牙只收遥测
        telemetry.start()
        video.start()
        fyd.start(host: fydHost)
        applyTelemetry(telemetry.telemetry)
        view.setNeedsLayout()
    }

    private func reconnect(host newHost: String) {
        fydHost = newHost
        prefs.fydHost = newHost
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
        SoundFX.shared.disconnect()
        flashToast("已断开连接")
        applyTelemetry(telemetry.telemetry)
    }

    // MARK: - 数据绑定

    private func bindData() {
        telemetry.$telemetry
            .receive(on: DispatchQueue.main)
            .sink { [weak self] t in self?.applyTelemetry(t) }
            .store(in: &bag)

        telemetry.$statusText
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                self.applyTelemetry(self.telemetry.telemetry)
            }
            .store(in: &bag)

        telemetry.$bleRssi
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                self.applyTelemetry(self.telemetry.telemetry)
            }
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
                guard let self = self else { return }
                self.fyd.onVideoModeDetected(mode)
                self.applyTelemetry(self.telemetry.telemetry)
            }
            .store(in: &bag)

        video.$fps
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                self.applyTelemetry(self.telemetry.telemetry)
            }
            .store(in: &bag)
    }

    // MARK: - 遥测 → HUD（DJI Fly 风格；没连接一律 N/A / 设备未连接）

    private func isFresh() -> Bool {
        guard let t = telemetry.lastUpdate else { return false }
        return Date().timeIntervalSince(t) < 5
    }

    private func applyTelemetry(_ t: Telemetry) {
        let fresh = isFresh()

        // 斜切状态牌
        if !fresh {
            setPill("设备未连接", color: .white)
        } else if t.armed == true {
            setPill("飞行中", color: .white)
        } else if (t.fix ?? 0) >= 3 && (t.sats ?? 0) >= 6 {
            setPill("可以起飞", color: .white)
        } else {
            setPill("未定位", color: Theme.yellow)
        }

        // 飞行模式：MAVLink/JSON 用 custom_mode（P-GPS / RTH …）；MSP 用 flightModeFlags（ANGLE / HORIZON / ALTHOLD / ACRO）；没连上 N/A
        if fresh {
            var m: String? = nil
            if let cm = t.customMode {
                m = MavlinkParser.modeName(cm, armed: t.armed == true)
            } else if let sm = t.mode, !sm.isEmpty {
                m = sm
            }
            let shown = m ?? "N/A"
            if modeLabel.text != shown {
                modeLabel.text = shown
                view.setNeedsLayout()
            }
        } else if modeLabel.text != "N/A" {
            modeLabel.text = "N/A"
            view.setNeedsLayout()
        }

        // 姿态球
        ball.rollDeg = fresh ? t.roll : nil
        ball.pitchDeg = fresh ? t.pitch : nil

        // 顶栏：GPS 信号条（按卫星数分 0–5 级）
        let sats = fresh ? (t.sats ?? 0) : 0
        var gLevel = 0
        if sats >= 12 { gLevel = 5 }
        else if sats >= 9 { gLevel = 4 }
        else if sats >= 6 { gLevel = 3 }
        else if sats >= 4 { gLevel = 2 }
        else if sats >= 1 { gLevel = 1 }
        gpsBars.image = AssetLoader.templateImage("fpv_topbar_signal_level_\(gLevel)")
        gpsBars.tintColor = sats == 0 ? UIColor.white.withAlphaComponent(0.32) : (gLevel >= 3 ? .white : Theme.yellow)

        // 顶栏：遥控/遥测链路信号条（优先空中链路 RSSI，其次蓝牙 RSSI）
        let dbm: Int? = fresh ? (t.linkRssi ?? telemetry.bleRssi) : nil
        var rLevel = 0
        if let d = dbm {
            if d >= -55 { rLevel = 5 }
            else if d >= -65 { rLevel = 4 }
            else if d >= -75 { rLevel = 3 }
            else if d >= -85 { rLevel = 2 }
            else { rLevel = 1 }
        }
        rcBars.image = AssetLoader.templateImage("fpv_topbar_signal_level_\(rLevel)")
        rcBars.tintColor = dbm == nil ? UIColor.white.withAlphaComponent(0.32)
            : (rLevel >= 3 ? .white : (rLevel >= 1 ? Theme.yellow : Theme.red))

        // 顶栏：HD（FYD 图传）信号条（按 fps 分 0–5 级）
        var vLevel = 0
        if video.fps >= 15 { vLevel = 5 }
        else if video.fps >= 10 { vLevel = 4 }
        else if video.fps >= 5 { vLevel = 3 }
        else if video.fps > 0 { vLevel = 2 }
        else if video.frame != nil { vLevel = 1 }
        hdBars.image = AssetLoader.templateImage("fpv_topbar_signal_level_\(vLevel)")
        hdBars.tintColor = vLevel >= 3 ? .white : (vLevel >= 1 ? Theme.yellow : UIColor.white.withAlphaComponent(0.32))

        // 顶栏：电量（没连上显示绿色 N/A 占位）
        var soc: Int? = fresh ? t.soc : nil
        if fresh, soc == nil { soc = fyd.batteryFromCamera }
        if let s = soc {
            battLabel.text = "\(s)%"
            if s <= prefs.severeSoc {
                battLabel.textColor = Theme.red
                battIcon.image = AssetLoader.templateImage("fpv_topbar_battery_dangerous")
                battIcon.tintColor = Theme.red
            } else if s <= prefs.lowSoc {
                battLabel.textColor = Theme.yellow
                battIcon.image = AssetLoader.templateImage("fpv_topbar_battery_nor")
                battIcon.tintColor = Theme.yellow
            } else {
                battLabel.textColor = Theme.green
                battIcon.image = AssetLoader.templateImage("fpv_topbar_battery_nor")
                battIcon.tintColor = .white
            }
        } else if fresh, let v = t.vbat {
            // 走 MSP（INAV 1.7.3）时没有电量百分比，只有 MSP_ANALOG 的电池电压（×0.1V）
            battLabel.text = String(format: "%.1fV", v)
            if v < 10.5 {
                battLabel.textColor = Theme.red
                battIcon.image = AssetLoader.templateImage("fpv_topbar_battery_dangerous")
                battIcon.tintColor = Theme.red
            } else if v < 11.2 {
                battLabel.textColor = Theme.yellow
                battIcon.image = AssetLoader.templateImage("fpv_topbar_battery_nor")
                battIcon.tintColor = Theme.yellow
            } else {
                battLabel.textColor = Theme.green
                battIcon.image = AssetLoader.templateImage("fpv_topbar_battery_nor")
                battIcon.tintColor = .white
            }
        } else {
            battLabel.textColor = Theme.green
            if battLabel.text != "N/A" { battLabel.text = "N/A" }
            battIcon.image = AssetLoader.templateImage("fpv_topbar_battery_nor")
            battIcon.tintColor = .white
        }

        // 底部大字：D 距返航点
        if fresh, let la = t.lat, let lo = t.lon, abs(la) > 0.01 || abs(lo) > 0.01 {
            if homeCoord == nil { homeCoord = (la, lo) }
            if let home = homeCoord {
                setText(dVal, String(format: "%.0fm", AircraftStatusViewController.distance(home, (la, lo))))
            } else {
                setText(dVal, "N/A")
            }
        } else {
            setText(dVal, "N/A")
        }

        // 底部：H.S 水平速度
        if fresh, let sp = t.speed {
            setText(hsVal, String(format: "%.1fm/s", sp))
        } else {
            setText(hsVal, "N/A")
        }

        // 底部：H 高度
        if fresh, let a = t.alt {
            setText(hVal, String(format: "%.0fm", a))
        } else {
            setText(hVal, "N/A")
        }

        // 底部：V.S 垂直速度（VFR_HUD climb）
        if fresh, let c = t.climb {
            setText(vsVal, String(format: "%.1fm/s", c))
        } else {
            setText(vsVal, "N/A")
        }

        // 底部：A 气压高度（ESP32 JSON hri.pa）
        if fresh, let b = t.baroAlt {
            setText(aVal, String(format: "%.0fm", b))
        } else {
            setText(aVal, "N/A")
        }

        updateMapData(t, fresh: fresh)
    }

    private func setPill(_ text: String, color: UIColor) {
        if statusPill.text != text {
            statusPill.set(text, color: color)
            view.setNeedsLayout()
        } else {
            statusPill.set(text, color: color)
        }
    }

    private func setText(_ label: UILabel, _ s: String) {
        if label.text != s { label.text = s }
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

    // MARK: - 图传画面

    private func applyFrame(_ img: UIImage?) {
        latestFrame = img
        if let i = img {
            videoView.image = zoomed(i, zoom: zoom)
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

    // MARK: - 定时（每秒刷一次，保证 5 秒无遥测能自动变回「设备未连接」）

    private func startTimer() {
        flightTimer = Timer.scheduledTimer(timeInterval: 1.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
    }

    @objc private func tick() {
        applyTelemetry(telemetry.telemetry)
    }

    // MARK: - 左侧：自动起飞 / 自动返航（真实 MAVLink COMMAND_LONG，经 BLE 写 ESP32 → 飞控）

    @objc private func takeoffTapped() {
        SoundFX.shared.click()
        guard isFresh() else {
            flashToast("设备未连接：起飞指令未发送")
            SoundFX.shared.warn()
            return
        }
        guard !telemetry.mspActive else {
            flashToast("当前是 MSP 转发飞控（INAV 1.7.3）：起飞指令暂未接入 MSP，未发送")
            SoundFX.shared.warn()
            return
        }
        let alert = UIAlertController(
            title: "自动起飞",
            message: "将向飞控发送 ARM + TAKEOFF（目标高度 3 米）。请确认桨叶已展开、周围无人。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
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

    @objc private func rthTapped() {
        SoundFX.shared.click()
        guard isFresh() else {
            flashToast("设备未连接：返航指令未发送")
            SoundFX.shared.warn()
            return
        }
        guard !telemetry.mspActive else {
            flashToast("当前是 MSP 转发飞控（INAV 1.7.3）：返航指令暂未接入 MSP，未发送")
            SoundFX.shared.warn()
            return
        }
        let alert = UIAlertController(
            title: "自动返航",
            message: "将向飞控发送 MAVLink RTL（MAV_CMD_NAV_RETURN_TO_LAUNCH）。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "确认返航", style: .destructive, handler: { [weak self] _ in
            guard let self = self else { return }
            SoundFX.shared.confirm()
            self.telemetry.send(MavlinkCommands.rtl())
            SoundFX.shared.goHome()
            self.flashToast("已发送返航指令（RTL）")
        }))
        present(alert, animated: true, completion: nil)
    }

    /// 切换前后镜头（FYD HN 指令 26；图传没画面时不发）
    @objc private func cameraSwitchTapped() {
        SoundFX.shared.click()
        guard video.frame != nil else {
            flashToast("图传未连接：无法切换镜头")
            SoundFX.shared.warn()
            return
        }
        fyd.switchCamera()
        flashToast("切换前后镜头（FYD 指令已发送）")
    }

    // MARK: - 动作

    @objc private func openMoreMenu() {
        SoundFX.shared.click()
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "飞机状态", style: .default, handler: { [weak self] _ in
            self?.openStatusDetail()
        }))
        sheet.addAction(UIAlertAction(title: "设置", style: .default, handler: { [weak self] _ in
            self?.openSettings()
        }))
        sheet.addAction(UIAlertAction(title: "图库（手机相册）", style: .default, handler: { [weak self] _ in
            self?.openGallery()
        }))
        sheet.addAction(UIAlertAction(title: "断开连接", style: .destructive, handler: { [weak self] _ in
            self?.disconnectAll()
        }))
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        if let pc = sheet.popoverPresentationController {
            pc.sourceView = moreBtn
            pc.sourceRect = moreBtn.bounds
        }
        present(sheet, animated: true, completion: nil)
    }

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

    /// 快门 = 截图：把当前显示的那一帧图传（含数码变焦裁切）存进手机相册。
    /// FYD 图传模块没有内存卡卡槽，相机侧没有可存照片的地方，也不发拍照指令。
    @objc private func shutterTapped() {
        guard let f = latestFrame else {
            SoundFX.shared.click()
            flashToast("还没有图传画面，无法截图")
            return
        }
        let img = zoomed(f, zoom: zoom)
        SoundFX.shared.shutter()
        flashShot()
        // 回调 selector 必须是系统写死的 image:didFinishSavingWithError:contextInfo:（方法名就叫 image）
        UIImageWriteToSavedPhotosAlbum(img, self,
            #selector(image(_:didFinishSavingWithError:contextInfo:)), nil)
    }

    /// UIImageWriteToSavedPhotosAlbum 的回调（系统首次会自动弹「允许添加照片到相册」）
    @objc private func image(_ image: UIImage, didFinishSavingWithError error: Error?, contextInfo: UnsafeMutableRawPointer?) {
        if let e = error {
            flashToast("截图保存失败：\(e.localizedDescription)")
        } else {
            flashToast("已截图，保存到手机相册")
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
        vc.onApply = { [weak self] newHost in
            self?.reconnect(host: newHost)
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
        // 不再读相机 SD 卡（FTP）：直接看手机相册
        let vc = PhotoGalleryViewController()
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