import UIKit
import Combine

/// 主界面（按最新 DJI Fly 相机页截图 667×375pt「设备未连接」状态 1:1 复刻布局；全部是真实数据/真实指令）：
///
///  顶栏（36pt 纯黑）：XJY 标志（绝不是 DJI）| 左斜切灰白渐变状态牌（设备未连接 / 未定位 / 可以起飞 / 飞行中）
///        | 右侧：模式 N/A · GPS 信号条 · 视觉图标 · 遥控链路信号条 · HD 信号条 · 电量绿色 N/A · 竖分隔线 · ••• 三个圆点
///  相机参数条：ISO / SHUTTER / EV / WB 与 SD / CAPACITY 两排黑底小条，全部 N/A 占位（FYD 不回报这些参数）+ AE 框
///  左侧：自动起飞（ARM + TAKEOFF 3m）· 自动返航（RTL），白色原图图标，点一下先弹确认框再发
///  右侧：竖排变焦滑杆（1X/2X/4X 软件裁切，无文字纯刻度+蓝点）· 切换前后镜头（FYD 指令）· 快门（= 截图存相册，断开灰）· 设置
///  左下：16:9 小地图（160×90pt，实时 Bing 瓦片），叠航向圆标/定位/放大+/图层/比例尺；长按地图可切姿态球，点开全屏
///  底部：D 距离 · H.S 水平速度 · H 高度 · V.S 垂直速度 · 人物+A 气压高度（自绘截图同款几何 N/A，没连接一律 N/A）
///  右下：图库（手机相册，断开灰）
///
/// 两条链路固定分工：手机 WiFi 连图传（只做自研 FYD），手机蓝牙连 ESP32 收遥测（只走 BLE MSP/MAVLink）。
final class FlyViewController: UIViewController {

    private let telemetry = TelemetryReceiver.shared
    private let video = VideoReceiver.shared
    private let fyd = FydControl.shared
    private let prefs = Prefs.shared
    private var bag = Set<AnyCancellable>()
    private var flightTimer: Timer?

    /// 图传（FYD）地址：手机连图传热点后的网关，默认 192.168.1.1
    private var fydHost = "192.168.1.1"

    // 设计基准（截图 1334×750 px @2x → 667×375 pt）
    private let refW: CGFloat = 667
    private let refH: CGFloat = 375

    // MARK: - 背景（未连接时按截图的竖向灰黑渐变；有图传时被画面盖住）
    private let bgView = UIView()
    private let bgGrad = CAGradientLayer()

    // MARK: - 视频层
    private let fullMap = BingMapUIView(frame: .zero)
    private let videoView = UIImageView()
    private let videoBorder = UIView()

    // MARK: - 顶栏
    private let topShade = UIView()
    private let topShadeGrad = CAGradientLayer()
    private let topBar = UIView()
    private let logoLabel = makeLabel("XJY", size: 20, weight: .heavy)
    private let statusPill = SlantStatusControl(frame: .zero)
    private let modeIcon = UIImageView()
    private let modeLabel = makeLabel("N/A", size: 12, weight: .medium)
    private let gpsIcon = UIImageView()
    private let gpsBars = UIImageView()
    private let visualIcon = UIImageView()
    private let rcIcon = UIImageView()
    private let rcBars = UIImageView()
    private let hdIcon = UIImageView()
    private let hdBars = UIImageView()
    private let battIcon = UIImageView()
    private let battLabel = makeLabel("N/A", size: 12, weight: .semibold, mono: true)
    private let topDivider = UIView()
    private let moreBtn = MoreDotsButton(frame: .zero)

    // 顶栏图标组在当前屏幕宽度下是否放得下（竖屏/窄屏会逐个省掉）
    private var fitMode = true
    private var fitGPS = true
    private var fitVisual = true
    private var fitRC = true
    private var fitHD = true

    // MARK: - 左侧指令按钮
    private let takeoffBtn = UIButton(type: .custom)
    private let rthBtn = UIButton(type: .custom)

    // MARK: - 右侧滑杆 / 快门 / 设置
    private let zoomRail = ZoomRailControl(frame: .zero)
    private let camSwitchBtn = UIButton(type: .custom)
    private let shootModeLabel = makeLabel("拍照", size: 8.5, weight: .bold)
    private let shutterBtn = UIButton(type: .custom)
    private let shutterInner = UIView()
    private let recorder = LocalVideoRecorder()
    /// 0 = 拍照（快门截图存相册），1 = 录像（快门开始/停止，FYD 指令 + 手机本地 MP4 存相册）
    private var shootMode = 0
    private let adjBtn = UIButton(type: .custom)
    private let galleryBtn = UIButton(type: .custom)

    // MARK: - 底部：小地图 / 姿态球 / 遥测大字
    private let miniMap = BingMapUIView(frame: .zero)
    private let ball = AttitudeBallUIView(frame: .zero)
    private let mapCompass = MapCompassBadge(frame: .zero)
    private let mapLocateBtn = UIButton(type: .custom)
    private let mapZoomBtn = MapZoomButton(frame: .zero)
    private let mapLayersBtn = UIButton(type: .custom)
    private let mapScaleView = MapScaleView(frame: .zero)
    private var mapOverlays: [UIView] = []
    private let dCap = makeLabel("D", size: 10.5, weight: .medium, color: UIColor(white: 0.72, alpha: 1))
    private let hCap = makeLabel("H", size: 10.5, weight: .medium, color: UIColor(white: 0.72, alpha: 1))
    private let hsCap = makeLabel("H.S", size: 10.5, weight: .medium, color: UIColor(white: 0.72, alpha: 1))
    private let vsCap = makeLabel("V.S", size: 10.5, weight: .medium, color: UIColor(white: 0.72, alpha: 1))
    private let dVal = NAValueView(frame: .zero)
    private let hVal = NAValueView(frame: .zero)
    private let hsVal = NAValueView(frame: .zero)
    private let vsVal = NAValueView(frame: .zero)
    private let aVal = NAValueView(frame: .zero)
    private let aPersonIcon = UIImageView()
    private var metricViews: [UIView] = []
    private var hideAColumn = false
    private var mapStyle = "h"          // h 混合 / r 道路 / a 卫星

    // MARK: - 全屏地图
    private let mapCollapseBtn = UIButton(type: .custom)

    // MARK: - Toast / 警告提示条 / 拍照闪白
    private let toastLabel = makeLabel("", size: 13, weight: .semibold)
    private let toastBG = UIView()
    private let flashView = UIView()
    /// 截图同款提示消息窗：深色半透明底 + 黄色三角感叹号 + 黄色文字（未连接/起飞/返航/低电量）
    private let warnBanner = UIView()
    private let warnIcon = UIImageView()
    private let warnLabel = makeLabel("", size: 15, weight: .medium, color: UIColor(red: 1.0, green: 0.82, blue: 0.16, alpha: 1.0))
    private var warnHideWork: DispatchWorkItem?
    /// 低电量提示去重：0 正常 / 1 低电量 / 2 严重低电量（只在等级变化时弹一次）
    private var lastBatteryWarnLevel = 0
    // MARK: - 异常检测状态（蓝牙失联 / 电池异常 / 图传丢失）
    private var wasTelemetryFresh = false
    private var batteryMissingSince: Date?
    private var batteryAbnormalShown = false
    private var wasVideoReceiving = false
    private var videoLossAlertShown = false
    private var anomalyMuteUntil = Date.distantPast
    // 电池过热 / GPS 丢失 / 链路弱 提示状态
    private var batteryOverheatShown = false
    private var gpsWasLocked = false
    private var gpsLostSince: Date?
    private var gpsLostShown = false
    private var weakLinkSince: Date?
    private var weakLinkShown = false

    // MARK: - 状态
    private var homeCoord: (Double, Double)?
    private var wasArmed = false
    private let phoneLocation = LocationService.shared
    private var phoneCoord: (Double, Double)?     // 手机原始 WGS84 坐标（CLLocation）
    private var track: [(Double, Double)] = []
    private var lastTrack: (Double, Double)?
    private var miniMode = 0          // 0 = 小地图，1 = 姿态球（长按小地图切换）
    private var zoom: CGFloat = 1     // 数码变焦（软件中心裁切）
    private var latestFrame: UIImage?
    private var hudHidden = false
    private var mapExpanded = false
    private var lastFirmwareText: String?
    /// 设置菜单覆盖层（作为子控制器嵌在图传画面上，不另开窗口）
    private var settingsOverlayVC: SettingsViewController?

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
        setupPhoneLocation()
        startTimer()
        updateCameraChrome()

        NotificationCenter.default.addObserver(self, selector: #selector(onForeground),
                                               name: UIApplication.willEnterForegroundNotification,
                                               object: nil)
    }

    @objc private func onForeground() {
        telemetry.start()
        video.start()
        fyd.start(host: fydHost)
        phoneLocation.requestPermissionAndStart()
    }

    deinit { flightTimer?.invalidate() }

    // MARK: - 搭建

    private func addLabelShadow(_ l: UIView) {
        l.layer.shadowColor = UIColor.black.cgColor
        l.layer.shadowOpacity = 0.85
        l.layer.shadowRadius = 2
        l.layer.shadowOffset = CGSize(width: 0, height: 1)
    }

    private func setupVideoAndMap() {
        // 最底：未连接时的竖向灰黑渐变底（和截图一致：上 #090909 → 下 ~#4E4E4E，最底部略暗）
        bgView.backgroundColor = .black
        bgView.isUserInteractionEnabled = false
        bgGrad.colors = [UIColor(white: 0.035, alpha: 1).cgColor,
                         UIColor(white: 0.14, alpha: 1).cgColor,
                         UIColor(white: 0.255, alpha: 1).cgColor,
                         UIColor(white: 0.305, alpha: 1).cgColor,
                         UIColor(white: 0.255, alpha: 1).cgColor]
        bgGrad.locations = [0.0, 0.25, 0.55, 0.88, 1.0]
        bgGrad.startPoint = CGPoint(x: 0.5, y: 0)
        bgGrad.endPoint = CGPoint(x: 0.5, y: 1)
        bgView.layer.addSublayer(bgGrad)
        view.addSubview(bgView)

        // 全屏地图在最底层；展开时图传缩成小窗浮在它上面
        fullMap.isHidden = true
        fullMap.backgroundColor = .black
        view.addSubview(fullMap)

        videoView.contentMode = .scaleAspectFill
        videoView.clipsToBounds = true
        videoView.backgroundColor = .clear     // 没画面时透出灰黑渐变底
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
    }

    private func setupTopBar() {
        // 顶栏下方渐隐黑色遮罩（有图传画面时让白字看得清；未连接时基本看不出来）
        topShade.isUserInteractionEnabled = false
        topShadeGrad.colors = [UIColor.black.withAlphaComponent(0.42).cgColor,
                               UIColor.black.withAlphaComponent(0.16).cgColor,
                               UIColor.black.withAlphaComponent(0.0).cgColor]
        topShadeGrad.locations = [0.0, 0.55, 1.0]
        topShade.layer.addSublayer(topShadeGrad)
        view.addSubview(topShade)

        // 顶栏：截图里是 36pt 纯黑（#000）
        topBar.backgroundColor = .black
        view.addSubview(topBar)

        // 左上角：XJY 标志（注意：是 XJY，不是 DJI）
        logoLabel.textColor = .white
        logoLabel.textAlignment = .left
        topBar.addSubview(logoLabel)

        // 左斜切渐变状态牌（通向右边的淡出渐变；点文字看飞机状态详情）
        statusPill.addTarget(self, action: #selector(openStatusDetail), for: .touchUpInside)
        topBar.addSubview(statusPill)

        // 右上角图标组
        for iv in [modeIcon, gpsIcon, visualIcon, rcIcon, hdIcon, battIcon] {
            iv.contentMode = .scaleAspectFit
            iv.tintColor = .white
            topBar.addSubview(iv)
        }
        modeIcon.image = AssetLoader.templateImage("fpv_topbar_mode_nor")
        gpsIcon.image = AssetLoader.templateImage("fpv_topbar_gps_nor")
        visualIcon.image = AssetLoader.templateImage("fpv_topbar_visual_nor")
        rcIcon.image = AssetLoader.templateImage("fpv_topbar_remote_nor")
        hdIcon.image = AssetLoader.templateImage("fpv_topbar_hd_nor")
        battIcon.image = AssetLoader.templateImage("fpv_topbar_battery_nor")
        battIcon.tintColor = .white

        for bv in [gpsBars, rcBars, hdBars] {
            bv.contentMode = .scaleAspectFit
            bv.image = AssetLoader.templateImage("fpv_topbar_signal_level_0")
            bv.tintColor = UIColor.white.withAlphaComponent(0.14)
            topBar.addSubview(bv)
        }

        modeLabel.textColor = .white
        modeLabel.textAlignment = .left
        modeLabel.adjustsFontSizeToFitWidth = true
        modeLabel.minimumScaleFactor = 0.55
        topBar.addSubview(modeLabel)

        battLabel.textColor = Theme.green
        battLabel.textAlignment = .left
        topBar.addSubview(battLabel)

        topDivider.backgroundColor = UIColor.white.withAlphaComponent(0.22)
        topDivider.isUserInteractionEnabled = false
        topBar.addSubview(topDivider)

        moreBtn.addTarget(self, action: #selector(openMoreMenu), for: .touchUpInside)
        topBar.addSubview(moreBtn)
    }

    private func setupLeftRail() {
        // 按键只放图标（ic_takeoff / ic_rth），白色原图 + 阴影，和截图左列一致
        for (btn, name, action) in [(takeoffBtn, "ic_takeoff", #selector(takeoffTapped)),
                                    (rthBtn, "ic_rth", #selector(rthTapped))] {
            btn.setImage(AssetLoader.templateImage(name), for: .normal)
            btn.tintColor = .white
            btn.imageView?.contentMode = .scaleAspectFit
            btn.layer.shadowColor = UIColor.black.cgColor
            btn.layer.shadowOpacity = 0.55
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

        // 这个圆形箭头相机图标改成「拍照/录像」模式切换（恢复被吞掉的录像入口）；切前后镜头挪到 ••• 菜单
        camSwitchBtn.setImage(AssetLoader.templateImage("ic_cam_switch"), for: .normal)
        camSwitchBtn.tintColor = .white
        camSwitchBtn.imageView?.contentMode = .scaleAspectFit
        camSwitchBtn.layer.shadowColor = UIColor.black.cgColor
        camSwitchBtn.layer.shadowOpacity = 0.45
        camSwitchBtn.layer.shadowRadius = 3
        camSwitchBtn.layer.shadowOffset = CGSize(width: 0, height: 1)
        camSwitchBtn.addTarget(self, action: #selector(shootModeTapped), for: .touchUpInside)
        view.addSubview(camSwitchBtn)

        shootModeLabel.text = "拍照"
        shootModeLabel.textAlignment = .center
        shootModeLabel.textColor = .white
        shootModeLabel.isUserInteractionEnabled = false
        addLabelShadow(shootModeLabel)
        view.addSubview(shootModeLabel)

        // 快门 = 把当前画面「截图」存进手机相册（图库也是读手机相册）；断开时环+盘都是灰色 #ACACAC
        shutterBtn.layer.borderColor = UIColor(white: 0.675, alpha: 1).cgColor
        shutterBtn.backgroundColor = .clear
        shutterBtn.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)
        shutterInner.isUserInteractionEnabled = false
        shutterInner.backgroundColor = UIColor(white: 0.675, alpha: 1)
        shutterBtn.addSubview(shutterInner)
        view.addSubview(shutterBtn)

        adjBtn.setImage(AssetLoader.templateImage("ic_adj"), for: .normal)
        adjBtn.tintColor = .white
        adjBtn.imageView?.contentMode = .scaleAspectFit
        adjBtn.layer.shadowColor = UIColor.black.cgColor
        adjBtn.layer.shadowOpacity = 0.45
        adjBtn.layer.shadowRadius = 3
        adjBtn.layer.shadowOffset = CGSize(width: 0, height: 1)
        adjBtn.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        view.addSubview(adjBtn)

        galleryBtn.setImage(AssetLoader.templateImage("ic_fullscreen_bottombar_playback"), for: .normal)
        galleryBtn.tintColor = UIColor(white: 0.745, alpha: 1)
        galleryBtn.imageView?.contentMode = .scaleAspectFit
        galleryBtn.layer.shadowColor = UIColor.black.cgColor
        galleryBtn.layer.shadowOpacity = 0.45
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
        // 小地图：截图里 160×90pt（16:9）贴左下，圆角很小、无明显边框
        miniMap.backgroundColor = UIColor(white: 0.12, alpha: 0.85)
        miniMap.layer.cornerRadius = 1.5
        miniMap.clipsToBounds = true
        miniMap.onSingleTap = { [weak self] in self?.openFullMap() }
        miniMap.onZoomChanged = { [weak self] _ in self?.refreshMapScale() }
        view.addSubview(miniMap)

        // 地图上叠 4 个控件（照截图）：左上航向圆标 / 右上定位 / 左下放大+ / 右下图层
        mapCompass.isHidden = false
        mapCompass.isUserInteractionEnabled = true
        // 点左上角指南针：小地图 ↔ 姿态球切换
        let compassTap = UITapGestureRecognizer(target: self, action: #selector(toggleMiniModeTapped))
        mapCompass.addGestureRecognizer(compassTap)
        view.addSubview(mapCompass)

        mapLocateBtn.setImage(AssetLoader.image("ic_locate"), for: .normal)
        mapLocateBtn.imageView?.contentMode = .scaleAspectFit
        mapLocateBtn.addTarget(self, action: #selector(locateTapped), for: .touchUpInside)
        view.addSubview(mapLocateBtn)

        mapZoomBtn.addTarget(self, action: #selector(mapZoomTapped), for: .touchUpInside)
        view.addSubview(mapZoomBtn)

        mapLayersBtn.setImage(AssetLoader.image("ic_layers"), for: .normal)
        mapLayersBtn.imageView?.contentMode = .scaleAspectFit
        mapLayersBtn.addTarget(self, action: #selector(mapLayersTapped), for: .touchUpInside)
        view.addSubview(mapLayersBtn)

        view.addSubview(mapScaleView)
        mapOverlays = [mapLocateBtn, mapZoomBtn, mapLayersBtn, mapScaleView] as [UIView]

        ball.backgroundColor = UIColor(white: 0.10, alpha: 0.85)
        ball.layer.cornerRadius = 1.5
        ball.clipsToBounds = true
        ball.isHidden = true
        view.addSubview(ball)
        // 姿态球盖在小地图上面，但左上角指南针要留在最上层可点击（点它切回小地图）
        view.bringSubviewToFront(mapCompass)

        // 长按小地图：切到姿态球 / 切回小地图
        let miniLP = UILongPressGestureRecognizer(target: self, action: #selector(toggleMiniMode(_:)))
        miniLP.minimumPressDuration = 0.65
        miniMap.addGestureRecognizer(miniLP)

        // 姿态球上也可以点一下切回小地图（除了点左上角指南针）
        let ballTap = UITapGestureRecognizer(target: self, action: #selector(toggleMiniModeTapped))
        ball.addGestureRecognizer(ballTap)

        // 底部遥测（截图字体自绘）：第一行 D / H，第二行 H.S / V.S，第三列 人物+A 气压高度
        for l in [dCap, hCap, hsCap, vsCap] {
            l.adjustsFontSizeToFitWidth = true
            l.minimumScaleFactor = 0.6
            l.numberOfLines = 1
            l.textColor = UIColor(white: 0.72, alpha: 1)
            addLabelShadow(l)
            view.addSubview(l)
        }
        for v in [dVal, hVal, hsVal, vsVal, aVal] {
            v.textColor = .white
            addLabelShadow(v)
            view.addSubview(v)
        }
        aPersonIcon.image = AssetLoader.image("ic_time")
        aPersonIcon.contentMode = .scaleAspectFit
        aPersonIcon.alpha = 0.92
        addLabelShadow(aPersonIcon)
        view.addSubview(aPersonIcon)

        metricViews = [dCap, hCap, hsCap, vsCap, dVal, hVal, hsVal, vsVal, aVal, aPersonIcon] as [UIView]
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

        // 截图里画圈指向的提示窗：黑灰半透明矩形 + 黄色警告三角 + 黄色文字
        let warnYellow = UIColor(red: 1.0, green: 0.82, blue: 0.16, alpha: 1.0)
        warnBanner.backgroundColor = UIColor(white: 0.07, alpha: 0.82)
        warnBanner.layer.cornerRadius = 3
        warnBanner.alpha = 0
        warnBanner.isUserInteractionEnabled = false
        if #available(iOS 13.0, *) {
            let cfg = UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
            warnIcon.image = UIImage(systemName: "exclamationmark.triangle.fill", withConfiguration: cfg)
        } else {
            warnIcon.image = nil
        }
        warnIcon.tintColor = warnYellow
        warnIcon.contentMode = .scaleAspectFit
        warnIcon.isUserInteractionEnabled = false
        warnLabel.textColor = warnYellow
        warnLabel.textAlignment = .left
        warnLabel.numberOfLines = 1
        warnLabel.adjustsFontSizeToFitWidth = true
        warnLabel.minimumScaleFactor = 0.7
        warnBanner.addSubview(warnIcon)
        warnBanner.addSubview(warnLabel)
        view.addSubview(warnBanner)
    }

    // MARK: - 布局（以 667×375pt 截图为基准等比缩放，四边按安全区锚定）

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        let h = view.bounds.height
        let insets = view.safeAreaInsets
        let safeTop = insets.top
        let safeBottom = insets.bottom
        let safeL = insets.left
        let safeR = insets.right
        let landscape = w >= h
        // 横屏 16:9 正好 1:1（667×375 → 1334×750）；更宽的刘海屏按高度缩放；竖屏按宽度缩放并留一点余量
        let s: CGFloat = landscape ? min(h / refH, w / refW) : min(w / refW * 1.45, h / refH)
        let barH = 36 * s

        bgView.frame = view.bounds
        bgGrad.frame = bgView.bounds
        fullMap.frame = view.bounds
        flashView.frame = view.bounds

        layoutTopBar(w: w, h: h, safeTop: safeTop, safeL: safeL, safeR: safeR, s: s, barH: barH)
        layoutWarningBanner(w: w, safeL: safeL, safeTop: safeTop, barH: barH, s: s)
        layoutVideoAndMap(w: w, h: h, safeTop: safeTop, safeBottom: safeBottom, barH: barH, s: s)
        layoutLeftRail(w: w, h: h, safeL: safeL, s: s)
        layoutRightRail(w: w, h: h, safeBottom: safeBottom, safeR: safeR, s: s)
        layoutBottom(w: w, h: h, safeBottom: safeBottom, safeL: safeL, safeR: safeR, s: s)
        applyHudVisibility()
        refreshMapScale()
    }

    private func layoutTopBar(w: CGFloat, h: CGFloat, safeTop: CGFloat, safeL: CGFloat, safeR: CGFloat,
                              s: CGFloat, barH: CGFloat) {
        let totalBarH = safeTop + barH
        topBar.frame = CGRect(x: 0, y: 0, width: w, height: totalBarH)
        topShade.frame = CGRect(x: 0, y: totalBarH - 1, width: w, height: 34 * s)
        topShadeGrad.frame = topShade.bounds

        let cy = safeTop + 18.25 * s

        // ---- 左上：XJY 标志 ----
        logoLabel.font = UIFont.systemFont(ofSize: 17 * s, weight: .heavy)
        logoLabel.frame = CGRect(x: safeL + 22 * s, y: safeTop, width: 38 * s, height: barH)

        // ---- 斜切渐变状态牌：x=60 → 400（渐变淡出到透明），高撑满顶栏 ----
        statusPill.font = UIFont.systemFont(ofSize: 14.5 * s, weight: .semibold)
        statusPill.frame = CGRect(x: safeL + 60 * s, y: safeTop, width: 340 * s, height: barH)
        // 状态牌渐变会延伸到右侧图标下方（截图就是这样），文字自身约在 x=60..150，用文字宽度判断碰撞
        let statusTextW = ((statusPill.text) as NSString).size(withAttributes: [.font: statusPill.font]).width
        let leftLimit = safeL + 60 * s + 18.5 * s + statusTextW + 10 * s

        // 右锚定坐标换算（design x → view x）
        func RX(_ v: CGFloat) -> CGFloat { return w - safeR - (refW - v) * s }

        // ---- 最右：••• 三个圆点 ----
        let dotsS = 30 * s
        moreBtn.frame = CGRect(x: RX(634.25) - dotsS / 2, y: cy - dotsS / 2, width: dotsS, height: dotsS)

        // 竖分隔线（x=602，贯穿 36pt 顶栏）
        topDivider.frame = CGRect(x: RX(602) - 0.5 * s, y: safeTop, width: max(1, 0.9 * s), height: barH)

        // ---- 电量：电池图标 + 绿色 N/A（x=541..585） ----
        let battS = 17.5 * s
        battIcon.frame = CGRect(x: RX(548.5) - battS / 2, y: cy - battS / 2, width: battS, height: battS)
        battLabel.font = UIFont.systemFont(ofSize: 14.5 * s, weight: .semibold)
        battLabel.adjustsFontSizeToFitWidth = true
        battLabel.minimumScaleFactor = 0.6
        battLabel.frame = CGRect(x: RX(562.5), y: cy - 8 * s, width: 32 * s, height: 20 * s)

        // ---- 从右往左放三组“图标+信号条”和模式组，放不下就整组省掉 ----
        let sigS = 23 * s
        func placeGroup(icon: UIImageView, bars: UIImageView?, iconCenterX: CGFloat, barsCenterX: CGFloat,
                        iconSize: CGFloat, barsSize: CGFloat) -> Bool {
            let groupLeft = RX(iconCenterX - iconSize / s / 2)
            if groupLeft < leftLimit { return false }
            icon.frame = CGRect(x: RX(iconCenterX) - iconSize / 2, y: cy - iconSize / 2, width: iconSize, height: iconSize)
            if let b = bars {
                b.frame = CGRect(x: RX(barsCenterX) - barsSize / 2, y: cy + 0.3 * s - barsSize / 2,
                                 width: barsSize, height: barsSize)
            }
            return true
        }

        // HD 组：HD 字图标 x≈494–509.5，信号条 x≈514–527
        fitHD = placeGroup(icon: hdIcon, bars: hdBars, iconCenterX: 501.75, barsCenterX: 520.5,
                           iconSize: 18 * s, barsSize: sigS)
        // 遥控链路：双摇杆图标 x≈450–462.5，信号条 x≈468–481
        fitRC = placeGroup(icon: rcIcon, bars: rcBars, iconCenterX: 456.25, barsCenterX: 474.5,
                           iconSize: 17.5 * s, barsSize: sigS)
        // 视觉图标（圆点+三道波）x≈417–436
        fitVisual = placeGroup(icon: visualIcon, bars: nil, iconCenterX: 426, barsCenterX: 0,
                               iconSize: 20 * s, barsSize: 0)
        // GPS 卫星 x≈373.5–387.5，信号条 x≈392.5–410
        fitGPS = placeGroup(icon: gpsIcon, bars: gpsBars, iconCenterX: 380.5, barsCenterX: 401.5,
                            iconSize: 17.5 * s, barsSize: sigS)

        // 模式组：无人机图标 x=318.5 起 + 「N/A」文字 x≈338..360
        modeLabel.font = UIFont.systemFont(ofSize: 14.5 * s, weight: .medium)
        let modeW = max(26 * s, min(34 * s, (("N/A" as NSString).size(withAttributes: [.font: modeLabel.font]).width + 6 * s)))
        if RX(318.5) >= leftLimit {
            fitMode = true
            modeIcon.frame = CGRect(x: RX(318.5), y: cy - 8.75 * s, width: 17.5 * s, height: 17.5 * s)
            modeLabel.frame = CGRect(x: RX(338), y: cy - 8 * s, width: modeW, height: 20 * s)
        } else {
            fitMode = false
        }

        let topVis: [(UIView, Bool)] = [(hdIcon, fitHD), (hdBars, fitHD), (rcIcon, fitRC), (rcBars, fitRC),
                                        (visualIcon, fitVisual), (gpsIcon, fitGPS), (gpsBars, fitGPS),
                                        (modeIcon, fitMode), (modeLabel, fitMode)]
        for (v, ok) in topVis {
            v.isHidden = !ok
        }
    }

    /// 警告提示条位置：按截图放在顶栏下方左侧（667×375 基准 x=68, y=74, 高 46pt）
    private func layoutWarningBanner(w: CGFloat, safeL: CGFloat, safeTop: CGFloat, barH: CGFloat, s: CGFloat) {
        let x = safeL + 68 * s
        let y = safeTop + barH + 38 * s
        let font = UIFont.systemFont(ofSize: 15 * s, weight: .medium)
        let textW = ((warnLabel.text ?? "") as NSString).size(withAttributes: [.font: font]).width
        let maxW = max(120 * s, w - x - 16 * s)
        let bw = min(maxW, max(206 * s, textW + 62 * s))
        let bh = 46 * s
        warnBanner.frame = CGRect(x: x, y: y, width: bw, height: bh)
        warnIcon.frame = CGRect(x: 12 * s, y: (bh - 22 * s) / 2, width: 24 * s, height: 22 * s)
        warnLabel.font = font
        warnLabel.frame = CGRect(x: 43 * s, y: 0, width: bw - 55 * s, height: bh)
    }

    private func layoutVideoAndMap(w: CGFloat, h: CGFloat, safeTop: CGFloat, safeBottom: CGFloat,
                                   barH: CGFloat, s: CGFloat) {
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

    private func layoutLeftRail(w: CGFloat, h: CGFloat, safeL: CGFloat, s: CGFloat) {
        // 截图：起飞中心 (32.5, 118.5)、返航中心 (32.5, 207.75)，相对屏幕竖直中线 -69 / +20.25pt
        // 素材画布 78×80 里图形只占左侧 50×49，按比例把「可见图形」对准截图坐标（见布局测量）
        let side = 46 * s
        let cx = safeL + 39 * s
        let midY = h / 2
        takeoffBtn.frame = CGRect(x: cx - side / 2, y: midY - 61.5 * s - side / 2, width: side, height: side)
        rthBtn.frame = CGRect(x: cx - side / 2, y: midY + 26.5 * s - side / 2, width: side, height: side)
        for b in [takeoffBtn, rthBtn] {
            b.contentEdgeInsets = UIEdgeInsets(top: 3 * s, left: 3 * s, bottom: 3 * s, right: 3 * s)
        }
    }

    private func layoutRightRail(w: CGFloat, h: CGFloat, safeBottom: CGFloat, safeR: CGFloat, s: CGFloat) {
        let midY = h / 2

        // 快门：圆心 (634.5, 187.5)=屏幕竖直中线，外径 49pt、环线宽 2pt、内盘 38pt
        let shutterD = 49 * s
        let shutterX = w - safeR - (refW - 634.5) * s
        shutterBtn.frame = CGRect(x: shutterX - shutterD / 2, y: midY - shutterD / 2, width: shutterD, height: shutterD)
        shutterBtn.layer.cornerRadius = shutterD / 2
        shutterBtn.layer.borderWidth = max(1.5, 2 * s)
        layoutShutterInner()

        // 变焦轨道：圆心 x=592.5，空心圆 y=116.5 → 260.5，整条高 144pt（控件含上下 pad 共 160pt）
        let railW = 32 * s
        let railH = 160 * s
        let railCX = w - safeR - (refW - 592.5) * s
        zoomRail.frame = CGRect(x: railCX - railW / 2, y: midY + 1 * s - railH / 2, width: railW, height: railH)

        // 切镜头：素材 82×80 图形偏左上，按可见图形中心 (634.25, 121) 反推按钮框中心 (638.4, 125.9)
        let camS = 45 * s
        let camCX = w - safeR - (refW - 638.4) * s
        let camCY = midY - 61.6 * s
        camSwitchBtn.frame = CGRect(x: camCX - camS / 2, y: camCY - camS / 2, width: camS, height: camS)
        camSwitchBtn.contentEdgeInsets = UIEdgeInsets(top: 3 * s, left: 3 * s, bottom: 3 * s, right: 3 * s)
        shootModeLabel.font = UIFont.systemFont(ofSize: max(6, 8.5 * s), weight: .bold)
        shootModeLabel.frame = CGRect(x: camCX - 24 * s, y: camSwitchBtn.frame.maxY - 2 * s,
                                      width: 48 * s, height: 11 * s)

        // 设置：素材 80×66 图形偏左，按可见中心 (634, 253.25) 反推按钮框中心 (636, 255.5)
        let adjS = 43 * s
        let adjCX = w - safeR - (refW - 638) * s
        let adjCY = midY + 68 * s
        adjBtn.frame = CGRect(x: adjCX - adjS / 2, y: adjCY - adjS / 2, width: adjS, height: adjS)
        adjBtn.contentEdgeInsets = UIEdgeInsets(top: 2 * s, left: 2 * s, bottom: 2 * s, right: 2 * s)

        // 图库播放：可见图形中心 (633.75, 341.75)，素材 90×90 里图形居中略偏左上
        let galS = 40 * s
        let galCX = w - safeR - (refW - 634.3) * s
        let galCY = h - safeBottom - (refH - 342.7) * s
        galleryBtn.frame = CGRect(x: galCX - galS / 2, y: galCY - galS / 2, width: galS, height: galS)
        galleryBtn.contentEdgeInsets = UIEdgeInsets(top: 3.5 * s, left: 3.5 * s, bottom: 3.5 * s, right: 3.5 * s)
    }

    private func layoutShutterInner() {
        let b = shutterBtn.bounds
        guard b.width > 1 else { return }
        if shootMode == 1 {
            // 录像：红色圆角方块（和旧版一致）
            let side = b.width * 0.40
            shutterInner.frame = CGRect(x: (b.width - side) / 2, y: (b.height - side) / 2,
                                        width: side, height: side)
            shutterInner.layer.cornerRadius = side * 0.22
        } else {
            // 拍照：白色圆盘
            let side = b.width * (38.0 / 49.0)
            shutterInner.frame = CGRect(x: (b.width - side) / 2, y: (b.height - side) / 2,
                                        width: side, height: side)
            shutterInner.layer.cornerRadius = side / 2
        }
    }

    private func layoutBottom(w: CGFloat, h: CGFloat, safeBottom: CGFloat, safeL: CGFloat, safeR: CGFloat,
                              s: CGFloat) {
        // 小地图：x=12、宽 160、高 90，底边距底 16pt
        let miniW = 160 * s
        let miniH = 90 * s
        let miniX = safeL + 12 * s
        let mapBottom = h - safeBottom - 16 * s
        miniMap.frame = CGRect(x: miniX, y: mapBottom - miniH, width: miniW, height: miniH)
        ball.frame = miniMap.frame

        // 地图叠加控件（照截图位置）
        mapCompass.frame = CGRect(x: miniMap.frame.minX + 3 * s, y: miniMap.frame.minY + 3 * s, width: 22 * s, height: 22 * s)
        mapLocateBtn.frame = CGRect(x: miniMap.frame.maxX - 23 * s - 2 * s, y: miniMap.frame.minY + 2 * s, width: 23 * s, height: 23 * s)
        mapZoomBtn.frame = CGRect(x: miniMap.frame.minX + 4 * s, y: miniMap.frame.maxY - 22 * s - 3 * s, width: 22 * s, height: 22 * s)
        mapLayersBtn.frame = CGRect(x: miniMap.frame.maxX - 23 * s - 2 * s, y: miniMap.frame.maxY - 23 * s - 2 * s, width: 23 * s, height: 23 * s)
        mapScaleView.frame = CGRect(x: miniMap.frame.midX - 30 * s, y: miniMap.frame.maxY - 20 * s, width: 60 * s, height: 17 * s)

        // 底部遥测（按截图像素实测，锚定在地图底边 y=359pt）：
        //  第一行：大字 N/A 高 16.5pt、宽 53pt，顶 y=321.5；标签 D/H 高 8.5pt，底边与大 N/A 基线对齐
        let bigTop = mapBottom - 37.5 * s
        let bigH = 16.5 * s
        let bigW = 54 * s
        dVal.frame = CGRect(x: safeL + 213.5 * s, y: bigTop, width: bigW, height: bigH)
        hVal.frame = CGRect(x: safeL + 313.5 * s, y: bigTop, width: bigW, height: bigH)
        dCap.frame = CGRect(x: safeL + 198.5 * s, y: mapBottom - 33 * s, width: 20 * s, height: 14 * s)
        hCap.frame = CGRect(x: safeL + 298.5 * s, y: mapBottom - 33 * s, width: 20 * s, height: 14 * s)

        //  第二行小字：N/A 高 9.5pt、宽 30pt，顶 y=348.5；标签 H.S / V.S 高 8.5pt
        let row2Top = mapBottom - 10.5 * s
        let row2H = 9.5 * s
        let row2W = 32 * s
        hsCap.frame = CGRect(x: safeL + 198.5 * s, y: mapBottom - 12.5 * s, width: 30 * s, height: 13 * s)
        hsVal.frame = CGRect(x: safeL + 228.5 * s, y: row2Top, width: row2W, height: row2H)
        vsCap.frame = CGRect(x: safeL + 318.5 * s, y: mapBottom - 12.5 * s, width: 30 * s, height: 13 * s)
        vsVal.frame = CGRect(x: safeL + 350.5 * s, y: row2Top, width: row2W, height: row2H)

        //  第三列：人物+A 图标 x=432..443.5，值 x=447.5..477
        aPersonIcon.frame = CGRect(x: safeL + 430.5 * s, y: mapBottom - 14 * s, width: 15 * s, height: 16 * s)
        aVal.frame = CGRect(x: safeL + 447 * s, y: row2Top, width: row2W, height: row2H)

        let capFont = UIFont.systemFont(ofSize: 11.5 * s, weight: .medium)
        for c in [dCap, hCap, hsCap, vsCap] { c.font = capFont }

        // 窄屏（竖屏等）第三列如果会撞到右下角图库按钮，就整列藏起来（不留半截）
        hideAColumn = aVal.frame.maxX > galleryBtn.frame.minX - 3 * s
        aPersonIcon.isHidden = hideAColumn
        aVal.isHidden = hideAColumn
    }

    private func refreshMapScale() {
        let w = view.bounds.width
        let h = view.bounds.height
        let landscape = w >= h
        let s: CGFloat = landscape ? min(h / refH, w / refW) : min(w / refW * 1.45, h / refH)
        mapScaleView.update(zoom: miniMap.zoom, lat: miniMap.centerLat, maxWidth: 60 * s)
    }

    private func applyHudVisibility() {
        let hideForMap = mapExpanded || hudHidden
        // 顶栏（地图展开时仍保留顶栏，沿用旧行为）
        topBar.isHidden = hudHidden
        topShade.isHidden = hudHidden

        for v in [takeoffBtn, rthBtn, zoomRail, camSwitchBtn, shootModeLabel, shutterBtn, adjBtn, galleryBtn] {
            v.isHidden = hideForMap
        }
        for l in metricViews {
            l.isHidden = hideForMap
        }
        if hideForMap && !hideAColumn {
            aPersonIcon.isHidden = true
            aVal.isHidden = true
        } else if !hideForMap {
            aPersonIcon.isHidden = hideAColumn
            aVal.isHidden = hideAColumn
        }
        let showMini = !mapExpanded && !hudHidden
        miniMap.isHidden = !(showMini && miniMode == 0)
        ball.isHidden = !(showMini && miniMode == 1)
        // 指南针两种模式都保留在左上角，点它即可在小地图/姿态球之间切换
        mapCompass.isHidden = !showMini
        for v in mapOverlays {
            v.isHidden = !(showMini && miniMode == 0)
        }

        fullMap.isHidden = !mapExpanded
    }

    /// 快门/模式/图库的配色：「有图传=白，没图传=截图同款灰」；录像模式/录像中用红色标记
    private func updateCameraChrome() {
        let live = video.frame != nil
        let gray = UIColor(white: 0.675, alpha: 1)
        let recording = shootMode == 1 && (fyd.recording || recorder.isRecording)

        if shootMode == 1 {
            shootModeLabel.text = recording ? "录像中" : "录像"
            let active = live ? (recording ? Theme.red : UIColor.white) : gray
            camSwitchBtn.tintColor = active
            shootModeLabel.textColor = active
            shutterBtn.layer.borderColor = active.cgColor
            shutterInner.backgroundColor = live ? (recording ? Theme.red : Theme.red.withAlphaComponent(0.85)) : gray
        } else {
            shootModeLabel.text = "拍照"
            camSwitchBtn.tintColor = live ? .white : gray
            shootModeLabel.textColor = live ? .white : gray
            shooterColorApply(live ? .white : gray)
        }
        galleryBtn.tintColor = live ? .white : UIColor(white: 0.745, alpha: 1)
    }

    private func shooterColorApply(_ color: UIColor) {
        shutterBtn.layer.borderColor = color.cgColor
        shutterInner.backgroundColor = color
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

    // MARK: - 手机定位（用于地图初始位置/飞机没 GPS 时的地图显示）

    private func setupPhoneLocation() {
        phoneLocation.onUpdate = { [weak self] loc in
            guard let self = self else { return }
            let la = loc.coordinate.latitude
            let lo = loc.coordinate.longitude
            self.phoneCoord = (la, lo)
            // 手机 CLLocation 是 WGS84，Bing 中国地图瓦片按 GCJ02 显示，先纠偏再画
            let p = MapCoordinate.gcj02FromWGS84(lat: la, lon: lo)
            let t = self.telemetry.telemetry
            let hasLat = abs(t.lat ?? 0) > 0.01 || abs(t.lon ?? 0) > 0.01
            let aircraftHasGPS = self.isFresh() && t.lat != nil && t.lon != nil && hasLat
            if !aircraftHasGPS {
                self.miniMap.apply(lat: p.lat, lon: p.lon, zoom: self.miniMap.zoom, style: self.mapStyle, follow: true)
                self.fullMap.apply(lat: p.lat, lon: p.lon, zoom: self.fullMap.zoom, style: "h", follow: true)
                self.refreshMapScale()
            }
        }
        phoneLocation.requestPermissionAndStart()
    }

    private func reconnect(host newHost: String) {
        fydHost = newHost
        prefs.fydHost = newHost
        resetAnomalyState(mute: 3.0)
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

    private func resetAnomalyState(mute: TimeInterval) {
        anomalyMuteUntil = Date().addingTimeInterval(mute)
        wasTelemetryFresh = false
        batteryMissingSince = nil
        batteryAbnormalShown = false
        wasVideoReceiving = false
        videoLossAlertShown = false
        lastBatteryWarnLevel = 0
        batteryOverheatShown = false
        gpsWasLocked = false
        gpsLostSince = nil
        gpsLostShown = false
        weakLinkSince = nil
        weakLinkShown = false
    }

    private func disconnectAll() {
        resetAnomalyState(mute: 3.0)
        if fyd.recording { fyd.toggleRecording() }
        if recorder.isRecording {
            recorder.stop { [weak self] _, msg in
                self?.flashToast(msg)
            }
        }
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

        fyd.$recording
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateCameraChrome() }
            .store(in: &bag)
    }

    // MARK: - 遥测 → HUD（照截图；没连接一律 N/A / 设备未连接）

    private func isFresh() -> Bool {
        guard let t = telemetry.lastUpdate else { return false }
        return Date().timeIntervalSince(t) < 5
    }

    private func applyTelemetry(_ t: Telemetry) {
        let fresh = isFresh()

        // 蓝牙遥测断开：之前连上过，现在收不到新帧或 BLE 已断 → 「信号丢失，已触发失控保护」
        if fresh {
            wasTelemetryFresh = true
        } else if wasTelemetryFresh {
            wasTelemetryFresh = false
            if Date() >= anomalyMuteUntil {
                showWarning("信号丢失，已触发失控保护")
                SoundFX.shared.failsafe()
                SoundFX.shared.warn()
            }
        }

        // 解锁瞬间把当前位置记为返航点（INAV 也是解锁时定 Home），修正「App 连上时飞机已经飞走导致 D 恒为 0」
        if fresh, let armed = t.armed {
            if armed && !wasArmed, let la = t.lat, let lo = t.lon,
               abs(la) > 0.01 || abs(lo) > 0.01 {
                homeCoord = (la, lo)
            }
            wasArmed = armed
        } else if !fresh {
            wasArmed = false
        }

        // 斜切状态牌：没定到位 = 谨慎飞行（视觉定位）黄底；有 GPS = P-GPS 模式绿底；触发 RTH 也显示绿底
        let gpsLocked = fresh && (t.fix ?? 0) >= 3 && (t.sats ?? 0) >= 6
        let cautionYellow = UIColor(red: 1.0, green: 0.80, blue: 0.0, alpha: 1.0)  // 素材 main_battery_progress_yellow 的 #FFCC00
        let gpsGreen = UIColor(red: 0.039, green: 0.933, blue: 0.541, alpha: 1.0)  // 素材 main_battery_progress_green 的 #0AEE8B
        if !fresh {
            setPill("设备未连接", color: .white, background: nil)
        } else if isRTHActive(t) {
            setPill("RTH 模式", color: .white, background: gpsGreen)
        } else if gpsLocked {
            setPill("P-GPS 模式", color: .white, background: gpsGreen)
        } else {
            setPill("谨慎飞行（视觉定位）", color: .black, background: cautionYellow)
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
        mapCompass.heading = fresh ? (t.heading ?? 0) : 0

        // 顶栏：GPS 信号条（按卫星数分 0–5 级）
        let sats = fresh ? (t.sats ?? 0) : 0
        var gLevel = 0
        if sats >= 12 { gLevel = 5 }
        else if sats >= 9 { gLevel = 4 }
        else if sats >= 6 { gLevel = 3 }
        else if sats >= 4 { gLevel = 2 }
        else if sats >= 1 { gLevel = 1 }
        gpsBars.image = AssetLoader.templateImage("fpv_topbar_signal_level_\(gLevel)")
        gpsBars.tintColor = sats == 0 ? UIColor.white.withAlphaComponent(0.14) : (gLevel >= 3 ? .white : Theme.yellow)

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
        rcBars.tintColor = dbm == nil ? UIColor.white.withAlphaComponent(0.14)
            : (rLevel >= 3 ? .white : (rLevel >= 1 ? Theme.yellow : Theme.red))

        // 顶栏：HD（FYD 图传）信号条（按 fps 分 0–5 级）
        var vLevel = 0
        if video.fps >= 15 { vLevel = 5 }
        else if video.fps >= 10 { vLevel = 4 }
        else if video.fps >= 5 { vLevel = 3 }
        else if video.fps > 0 { vLevel = 2 }
        else if video.frame != nil { vLevel = 1 }
        hdBars.image = AssetLoader.templateImage("fpv_topbar_signal_level_\(vLevel)")
        hdBars.tintColor = vLevel >= 3 ? .white : (vLevel >= 1 ? Theme.yellow : UIColor.white.withAlphaComponent(0.14))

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

        // 低电量提示条：只在等级变化时弹一次（低电量→严重低电量→恢复正常后可再次触发）
        var battWarnLevel = 0
        if fresh {
            if let s = soc {
                if s <= prefs.severeSoc { battWarnLevel = 2 }
                else if s <= prefs.lowSoc { battWarnLevel = 1 }
            } else if let v = t.vbat {
                if v < 10.5 { battWarnLevel = 2 }
                else if v < 11.2 { battWarnLevel = 1 }
            }
        }
        if battWarnLevel != lastBatteryWarnLevel {
            lastBatteryWarnLevel = battWarnLevel
            if battWarnLevel == 2 {
                showWarning("严重低电量，请立即返航")
                SoundFX.shared.seriousLowBattery()
            } else if battWarnLevel == 1 {
                showWarning("低电量，请尽快返航")
                SoundFX.shared.lowBattery()
            }
        }

        // 电池异常：遥测已连上但连续 3 秒读不到电池信息（电量/电压/电芯都没有）→ 弹提示 + 播「电池异常」
        if fresh {
            let hasBatteryInfo = (t.soc != nil)
                || ((t.vbat ?? 0) > 0.1)
                || ((t.cells?.contains(where: { $0 > 0.1 })) ?? false)
            if hasBatteryInfo {
                batteryMissingSince = nil
                batteryAbnormalShown = false
            } else if Date() >= anomalyMuteUntil {
                if batteryMissingSince == nil { batteryMissingSince = Date() }
                if !batteryAbnormalShown, let since = batteryMissingSince,
                   Date().timeIntervalSince(since) >= 3.0 {
                    batteryAbnormalShown = true
                    showWarning("电池异常")
                    SoundFX.shared.batteryError()
                }
            }
        } else {
            batteryMissingSince = nil
            batteryAbnormalShown = false
        }

        // 电池过热：BATTERY_STATUS 温度 > 60℃ 提示并播「电池温度过高」；回落到 55℃ 以下后重置
        if fresh, let temp = t.tempC {
            if temp > 60.0 {
                if !batteryOverheatShown && Date() >= anomalyMuteUntil {
                    batteryOverheatShown = true
                    showWarning("电池温度过高")
                    SoundFX.shared.batteryOverheating()
                    SoundFX.shared.warn()
                }
            } else if temp < 55.0 {
                batteryOverheatShown = false
            }
        } else if !fresh {
            batteryOverheatShown = false
        }

        // GPS 定位丢失：之前有 3D 定位（fix≥3 且卫星≥6），现在连续 3 秒不满足 → 提示「GPS 信号丢失」
        if fresh {
            let locked = (t.fix ?? 0) >= 3 && (t.sats ?? 0) >= 6
            if locked {
                gpsWasLocked = true
                gpsLostSince = nil
                gpsLostShown = false
            } else if gpsWasLocked {
                if gpsLostSince == nil { gpsLostSince = Date() }
                if !gpsLostShown, let since = gpsLostSince,
                   Date().timeIntervalSince(since) >= 3.0, Date() >= anomalyMuteUntil {
                    gpsLostShown = true
                    showWarning("GPS 信号丢失")
                    SoundFX.shared.warn()
                }
            } else {
                gpsLostSince = nil
            }
        } else {
            gpsWasLocked = false
            gpsLostSince = nil
            gpsLostShown = false
        }

        // 遥控/蓝牙链路信号弱：RSSI 连续 3 秒低于 -85dBm → 提示「遥控链路信号弱」；回到 -80dBm 以上重置
        if fresh, let d = dbm {
            if d < -85 {
                if weakLinkSince == nil { weakLinkSince = Date() }
                if !weakLinkShown, let since = weakLinkSince,
                   Date().timeIntervalSince(since) >= 3.0, Date() >= anomalyMuteUntil {
                    weakLinkShown = true
                    showWarning("遥控链路信号弱")
                    SoundFX.shared.warn()
                }
            } else {
                weakLinkSince = nil
                if weakLinkShown && d >= -80 { weakLinkShown = false }
            }
        } else {
            weakLinkSince = nil
            weakLinkShown = false
        }

        // 图传信号丢失：之前有图传画面，现在超过 2 秒收不到帧 → 提示并询问是否返航
        let videoReceiving = video.isReceiving
        if videoReceiving {
            wasVideoReceiving = true
            videoLossAlertShown = false
        } else if wasVideoReceiving && Date() >= anomalyMuteUntil {
            wasVideoReceiving = false
            if !videoLossAlertShown {
                videoLossAlertShown = true
                handleVideoSignalLost()
            }
        }

        // 底部大字：D 距返航点
        // 优先用飞控 MSP_COMP_GPS 直接回报的 distanceToHome（真实返航点距离，不依赖 App 自己把首帧当返航点）；
        // 没收到 107 时退回用经纬度估算；已连接但还没 GPS 时显示 0m（不再显示 N/A）
        if fresh {
            if let d = t.distanceToHome {
                setReadout(dVal, String(format: "%.0fm", max(0, d)))
            } else if let la = t.lat, let lo = t.lon, abs(la) > 0.01 || abs(lo) > 0.01 {
                if homeCoord == nil { homeCoord = (la, lo) }
                if let home = homeCoord {
                    setReadout(dVal, String(format: "%.0fm", AircraftStatusViewController.distance(home, (la, lo))))
                } else {
                    setReadout(dVal, "0m")
                }
            } else {
                setReadout(dVal, "0m")
            }
        } else {
            setReadout(dVal, nil)
        }

        // 底部：H.S 水平速度
        if fresh, let sp = t.speed {
            setReadout(hsVal, String(format: "%.1fm/s", sp))
        } else {
            setReadout(hsVal, nil)
        }

        // 底部：H 高度
        if fresh, let a = t.alt {
            setReadout(hVal, String(format: "%.0fm", a))
        } else {
            setReadout(hVal, nil)
        }

        // 底部：V.S 垂直速度（VFR_HUD climb）
        if fresh, let c = t.climb {
            setReadout(vsVal, String(format: "%.1fm/s", c))
        } else {
            setReadout(vsVal, nil)
        }

        // 底部：A 气压高度（ESP32 JSON hri.pa）
        if fresh, let b = t.baroAlt {
            setReadout(aVal, String(format: "%.0fm", b))
        } else {
            setReadout(aVal, nil)
        }

        updateMapData(t, fresh: fresh)
    }

    private func setPill(_ text: String, color: UIColor, background: UIColor? = nil) {
        if statusPill.text != text {
            statusPill.set(text, color: color, background: background)
            view.setNeedsLayout()
        } else {
            statusPill.set(text, color: color, background: background)
        }
    }

    /// 是否处于返航模式：MAVLink custom_mode=6 / 模式名含 RTH/RTL/RETURN / 固件文本含返航
    private func isRTHActive(_ t: Telemetry) -> Bool {
        if let cm = t.customMode, cm == 6 { return true }
        if let m = t.mode?.uppercased() {
            if m.contains("RTH") || m.contains("RTL") || m.contains("RETURN") { return true }
        }
        if let m = t.mode, m.contains("返航") { return true }
        if let ft = t.firmwareText?.uppercased(), ft.contains("RTH") || ft.contains("RTL") { return true }
        return false
    }

    private func setText(_ label: UILabel, _ s: String) {
        if label.text != s { label.text = s }
    }

    private func setReadout(_ view: NAValueView, _ s: String?) {
        if view.value != s { view.value = s }
    }

    private func updateMapData(_ t: Telemetry, fresh: Bool) {
        guard fresh, let la = t.lat, let lo = t.lon, abs(la) > 0.01 || abs(lo) > 0.01 else { return }
        // 飞控 GPS 是 WGS84，Bing 中国地图瓦片按 GCJ02 显示，统一纠偏后再画到地图上
        let mapPos = MapCoordinate.gcj02FromWGS84(lat: la, lon: lo)
        if let last = lastTrack {
            if AircraftStatusViewController.distance(last, (la, lo)) >= 2.0 {
                track.append((mapPos.lat, mapPos.lon))
                lastTrack = (la, lo)
                if track.count > 600 { track.removeFirst() }
            }
        } else {
            lastTrack = (la, lo)
            track.append((mapPos.lat, mapPos.lon))
        }
        let mapHome: (Double, Double)? = homeCoord.map {
            let h = MapCoordinate.gcj02FromWGS84(lat: $0.0, lon: $0.1)
            return (h.lat, h.lon)
        }
        miniMap.apply(lat: mapPos.lat, lon: mapPos.lon, zoom: 16, style: mapStyle, follow: true)
        miniMap.setShowTrack(prefs.showTrack)
        miniMap.setOverlay(heading: t.heading, home: mapHome, track: track)
        fullMap.apply(lat: mapPos.lat, lon: mapPos.lon, zoom: 16, style: "h", follow: true)
        fullMap.setShowTrack(prefs.showTrack)
        fullMap.setOverlay(heading: t.heading, home: mapHome, track: track)
    }

    // MARK: - 图传画面

    private func applyFrame(_ img: UIImage?) {
        latestFrame = img
        if let i = img {
            if recorder.isRecording { recorder.append(frame: i) }
            videoView.image = zoomed(i, zoom: zoom)
        } else {
            videoView.image = nil
        }
        updateCameraChrome()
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
            showWarning("飞行器未连接")
            SoundFX.shared.warn()
            return
        }
        guard !telemetry.mspActive else {
            showWarning("当前是 MSP 转发飞控：起飞指令暂未接入，未发送")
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
            self.showWarning("起飞指令已发送")
        }))
        present(alert, animated: true, completion: nil)
    }

    @objc private func rthTapped() {
        SoundFX.shared.click()
        guard isFresh() else {
            showWarning("飞行器未连接")
            SoundFX.shared.warn()
            return
        }
        guard !telemetry.mspActive else {
            showWarning("当前是 MSP 转发飞控：返航指令暂未接入，未发送")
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
            self?.performRTL()
        }))
        present(alert, animated: true, completion: nil)
    }

    /// 真正下发返航指令（用于确认返航 / 无图传信号弹窗选择返航）
    private func performRTL() {
        guard isFresh() else {
            showWarning("飞行器未连接")
            SoundFX.shared.warn()
            return
        }
        guard !telemetry.mspActive else {
            showWarning("当前是 MSP 转发飞控：返航指令暂未接入，未发送")
            SoundFX.shared.warn()
            return
        }
        SoundFX.shared.confirm()
        telemetry.send(MavlinkCommands.rtl())
        SoundFX.shared.goHome()
        showWarning("返航指令已发送")
    }

    /// 图传信号消失：提示「无图传信号，是否返航？」并弹出返航确认
    private func handleVideoSignalLost() {
        SoundFX.shared.noSignal()
        showWarning("无图传信号，是否返航？")
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(
            title: "无图传信号",
            message: "图传信号已消失，是否立即返航？",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "暂不返航", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "返航", style: .destructive, handler: { [weak self] _ in
            self?.performRTL()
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

    // MARK: - 小地图按钮动作

    /// 右上定位按钮：回到飞机当前位置（没有 GPS 就提示）
    @objc private func locateTapped() {
        SoundFX.shared.click()
        let t = telemetry.telemetry
        if isFresh(), let la = t.lat, let lo = t.lon, abs(la) > 0.01 || abs(lo) > 0.01 {
            let p = MapCoordinate.gcj02FromWGS84(lat: la, lon: lo)
            miniMap.resetZoom(16)
            miniMap.apply(lat: p.lat, lon: p.lon, zoom: 16, style: mapStyle, follow: true)
            miniMap.setNeedsDisplay()
            flashToast("已回到飞机位置")
            return
        }
        if let pc = phoneCoord {
            let p = MapCoordinate.gcj02FromWGS84(lat: pc.0, lon: pc.1)
            miniMap.resetZoom(16)
            miniMap.apply(lat: p.lat, lon: p.lon, zoom: 16, style: mapStyle, follow: true)
            miniMap.setNeedsDisplay()
            flashToast("飞机还没有定位，已回到手机位置")
            return
        }
        flashToast("还没有定位，无法回到飞机位置")
        SoundFX.shared.warn()
    }

    /// 左下放大镜 +：地图放大一级（真改 Bing 瓦片级别，比例尺同步刷新）
    @objc private func mapZoomTapped() {
        SoundFX.shared.click()
        miniMap.setZoom(min(miniMap.zoom + 1, 19))
        refreshMapScale()
        flashToast("地图放大到 \(miniMap.zoom) 级")
    }

    /// 右下图层：循环 混合 → 道路 → 卫星（真切换瓦片风格，比例尺不变）
    @objc private func mapLayersTapped() {
        SoundFX.shared.click()
        if mapStyle == "h" {
            mapStyle = "r"
        } else if mapStyle == "r" {
            mapStyle = "a"
        } else {
            mapStyle = "h"
        }
        miniMap.style = mapStyle
        miniMap.setNeedsDisplay()
        let name = mapStyle == "h" ? "混合" : (mapStyle == "r" ? "道路" : "卫星")
        flashToast("小地图图层：\(name)")
    }

    // MARK: - 动作

    /// 右上角 •••：直接把设置菜单以覆盖层显示在图传画面上，不再弹 actionSheet / 新窗口
    @objc private func openMoreMenu() {
        openSettings()
    }

    /// 长按小地图切换「姿态球 / 小地图」
    @objc private func toggleMiniMode(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        toggleMiniModeTapped()
    }

    /// 点左上角指南针（或姿态球）切换：小地图 ↔ 姿态球
    @objc private func toggleMiniModeTapped() {
        miniMode = miniMode == 0 ? 1 : 0
        SoundFX.shared.click()
        flashToast(miniMode == 0 ? "小地图" : "姿态球（点左上角指南针可切回）")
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

    /// 圆形箭头相机图标：切换 拍照 / 录像 模式（录像中禁止切换，先按快门停止）
    @objc private func shootModeTapped() {
        SoundFX.shared.click()
        if fyd.recording || recorder.isRecording {
            flashToast("正在录像：先按快门停止录像，再切换模式")
            return
        }
        shootMode = shootMode == 0 ? 1 : 0
        layoutShutterInner()
        updateCameraChrome()
        if shootMode == 0 {
            flashToast("已切到拍照模式（按快门截图存手机相册）")
        } else {
            flashToast("已切到录像模式（按快门开始/停止录像）")
        }
    }

    /// 快门：
    /// - 拍照模式 = 把当前显示的那一帧图传（含数码变焦裁切）截图存进手机相册
    /// - 录像模式 = 开始/停止：同时向 FYD 发记录像指令 + 手机本地录 MP4 存相册（模块没 SD 卡，本地录一份才存得住）
    @objc private func shutterTapped() {
        if shootMode == 1 {
            shutterTappedInVideoMode()
            return
        }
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

    private func shutterTappedInVideoMode() {
        let isOn = fyd.recording || recorder.isRecording
        if isOn {
            // 停止：FYD 停止录像指令 + 本地 MP4 收尾存相册
            if fyd.recording { fyd.toggleRecording() }
            SoundFX.shared.click()
            if recorder.isRecording {
                flashToast("正在保存录像到手机相册…")
                recorder.stop { [weak self] ok, msg in
                    self?.flashToast(msg)
                    self?.updateCameraChrome()
                }
            } else {
                flashToast("录像已停止")
            }
            updateCameraChrome()
        } else {
            guard let f = latestFrame else {
                SoundFX.shared.click()
                flashToast("还没有图传画面，无法录像")
                return
            }
            let started = recorder.start(firstFrame: f)
            SoundFX.shared.click()
            if started {
                fyd.toggleRecording()
                flashToast("录像中…（按快门停止）")
            } else {
                flashToast("开始录像失败：本地编码器不可用")
            }
            updateCameraChrome()
        }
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
        if settingsOverlayVC != nil { return }
        SoundFX.shared.click()
        showSettingsOverlay()
    }

    /// 把设置菜单作为子控制器直接盖在当前图传画面上（左侧压暗露出图传，右侧深色面板）
    private func showSettingsOverlay() {
        guard settingsOverlayVC == nil else { return }
        let vc = SettingsViewController()
        vc.host = fydHost
        vc.onClose = { [weak self] in
            self?.hideSettingsOverlay()
        }
        vc.onApply = { [weak self] newHost in
            self?.reconnect(host: newHost)
        }
        vc.onDisconnect = { [weak self] in
            self?.disconnectAll()
        }
        vc.onCameraSwitch = { [weak self] in
            self?.cameraSwitchTapped()
        }
        vc.onOpenLivePreview = { [weak self] in
            self?.openLivePreview()
        }
        addChild(vc)
        vc.view.frame = view.bounds
        vc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(vc.view)
        vc.didMove(toParent: self)
        settingsOverlayVC = vc
        vc.view.alpha = 0
        UIView.animate(withDuration: 0.18, animations: {
            vc.view.alpha = 1
        }, completion: nil)
    }

    private func hideSettingsOverlay() {
        guard let vc = settingsOverlayVC else { return }
        settingsOverlayVC = nil
        vc.willMove(toParent: nil)
        vc.view.removeFromSuperview()
        vc.removeFromParent()
    }

    /// 供任意实例直接调用：弹出全屏实时预览（FYD 图传画面）
    @objc func openLivePreview() {
        SoundFX.shared.click()
        LivePreviewViewController.present(from: self)
    }

    /// 生成一个可直接塞进 UIWindow 实例的实时预览控制器
    static func livePreviewInstance() -> LivePreviewViewController {
        return LivePreviewViewController()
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

    // MARK: - 提示条 / Toast

    /// 弹出截图同款黄字警告提示条（自动消失；重复调用会重置计时）
    func showWarning(_ text: String) {
        guard view.bounds.width > 1 else {
            flashToast(text)
            return
        }
        warnLabel.text = text
        view.setNeedsLayout()
        warnHideWork?.cancel()
        warnBanner.layer.removeAllAnimations()
        warnBanner.alpha = 0
        warnBanner.transform = CGAffineTransform(translationX: -8 * max(0.4, view.bounds.width / 667.0), y: 0)
        UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut], animations: {
            self.warnBanner.alpha = 1
            self.warnBanner.transform = .identity
        }, completion: nil)
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25, animations: { self?.warnBanner.alpha = 0 }, completion: nil)
        }
        warnHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8, execute: work)
    }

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
