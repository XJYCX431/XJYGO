import UIKit

/// 点顶栏「飞机状态」弹出的详情面板：把当前所有真实数据摊开（没收到就显示 --，不编数字）。
final class AircraftStatusViewController: UIViewController {

    /// 返航点（FlyViewController 在第一次拿到 GPS 时记下）
    var homeProvider: (() -> (Double, Double)?)?

    private let telemetry = TelemetryReceiver.shared
    private let video = VideoReceiver.shared
    private let fyd = FydControl.shared

    private let panel = UIView()
    private let titleLabel = makeLabel("飞机状态", size: 16, weight: .bold)
    private let closeBtn = GlassButton(iconName: nil, title: "关闭", size: 34)
    private let scroll = UIScrollView()

    private let rows: [(String, String)] = [
        ("st", "飞行状态"), ("mode", "飞行模式"), ("armed", "解锁状态"),
        ("alt", "高度 H"), ("climb", "垂直速度"), ("speed", "水平速度"), ("dist", "距返航点 D"),
        ("sats", "GPS 卫星数"), ("fix", "定位类型"), ("hdop", "水平精度 HDOP"), ("pos", "经纬度"),
        ("att", "姿态 roll/pitch/yaw"),
        ("thr", "油门（VFR_HUD）"), ("baro", "气压高度（HIGHRES_IMU）"),
        ("imu", "IMU 加速度"), ("gyro", "IMU 角速度"), ("mag", "IMU 磁场"),
        ("vbat", "电池电压"), ("soc", "剩余电量"), ("cur", "电流"), ("temp", "温度"), ("cells", "电芯电压"),
        ("ble", "蓝牙链路 RSSI"), ("air", "空中链路 RSSI"), ("loss", "空中链路丢包"),
        ("tstat", "遥测链路状态"), ("trx", "遥测 收包/帧/末条消息"),
        ("esp", "ESP32 传输 帧/CRC/丢/MTU"), ("rc", "遥控信号 RC_CHANNELS"),
        ("vsrc", "图传状态"), ("vfps", "图传 帧率/单帧大小"), ("vframe", "图传帧数"),
        ("hn", "相机 TCP 5252"), ("ctp", "相机 CTP 2222"), ("cambat", "相机电量"), ("camres", "相机分辨率"),
        ("rec", "相机录像"), ("fw", "固件消息"),
    ]

    private var nameLabels: [UILabel] = []
    private var valueLabels: [UILabel] = []
    private var timer: Timer?

    private let rowH: CGFloat = 30

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.72)

        // 点空白处关闭
        let tap = UITapGestureRecognizer(target: self, action: #selector(closeTapped))
        tap.delegate = self
        view.addGestureRecognizer(tap)

        panel.backgroundColor = Theme.panel
        panel.layer.cornerRadius = 14
        panel.clipsToBounds = true
        view.addSubview(panel)

        titleLabel.textColor = .white
        panel.addSubview(titleLabel)

        closeBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        panel.addSubview(closeBtn)

        scroll.showsVerticalScrollIndicator = true
        scroll.alwaysBounceVertical = true
        panel.addSubview(scroll)

        for row in rows {
            let name = makeLabel(row.1, size: 12, weight: .medium, color: UIColor.white.withAlphaComponent(0.65))
            let value = makeLabel("--", size: 11, weight: .semibold, color: .white, mono: true)
            value.textAlignment = .right
            value.adjustsFontSizeToFitWidth = true
            value.minimumScaleFactor = 0.75
            value.numberOfLines = 1
            scroll.addSubview(name)
            scroll.addSubview(value)
            nameLabels.append(name)
            valueLabels.append(value)
        }

        timer = Timer.scheduledTimer(timeInterval: 1.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        refresh()
    }

    deinit { timer?.invalidate() }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = min(view.bounds.width - 24, 430)
        let h = min(view.bounds.height - 80, CGFloat(rows.count) * rowH + 46)
        let px = (view.bounds.width - w) / 2
        let py = max(view.safeAreaInsets.top + 10, (view.bounds.height - h) / 2)
        panel.frame = CGRect(x: px, y: py, width: w, height: h)
        titleLabel.frame = CGRect(x: 16, y: 6, width: 200, height: 32)
        closeBtn.frame = CGRect(x: w - 12 - 56, y: 5, width: 56, height: 34)
        scroll.frame = CGRect(x: 0, y: 46, width: w, height: h - 46)
        scroll.contentSize = CGSize(width: w, height: CGFloat(rows.count) * rowH)

        let leftW = w * 0.43
        let rightX = leftW + 6
        let rightW = w - rightX - 14
        for i in 0..<rows.count {
            let y = CGFloat(i) * rowH
            nameLabels[i].frame = CGRect(x: 14, y: y, width: leftW - 14, height: rowH)
            valueLabels[i].frame = CGRect(x: rightX, y: y, width: rightW, height: rowH)
            nameLabels[i].backgroundColor = i % 2 == 0 ? UIColor.white.withAlphaComponent(0.03) : .clear
            valueLabels[i].backgroundColor = nameLabels[i].backgroundColor
        }
    }

    @objc private func closeTapped() {
        dismiss(animated: true, completion: nil)
    }

    @objc private func tick() { refresh() }

    private func set(_ key: String, _ text: String) {
        guard let i = rows.firstIndex(where: { $0.0 == key }) else { return }
        if valueLabels[i].text != text { valueLabels[i].text = text }
    }

    private func refresh() {
        let t = telemetry.telemetry
        let fresh = telemetry.lastUpdate != nil && Date().timeIntervalSince(telemetry.lastUpdate!) < 5

        var st = "无遥测"
        if fresh {
            if t.armed == true { st = "飞行中" }
            else if (t.fix ?? 0) >= 3 && (t.sats ?? 0) >= 6 { st = "可以起飞" }
            else { st = "未定位" }
        }
        set("st", st)

        if let cm = t.customMode {
            set("mode", MavlinkParser.modeName(cm, armed: t.armed == true) + "（custom_mode \(cm)）")
        } else {
            set("mode", "--")
        }
        set("armed", t.armed == nil ? "--" : (t.armed! ? "已解锁" : "已锁定"))

        set("alt", t.alt == nil ? "--" : String(format: "%.1f m", t.alt!))
        set("climb", t.climb == nil ? "--" : String(format: "%+.1f m/s", t.climb!))
        set("speed", t.speed == nil ? "--" : String(format: "%.1f m/s", t.speed!))
        if let la = t.lat, let lo = t.lon, abs(la) > 0.01 || abs(lo) > 0.01 {
            if let home = homeProvider?() {
                set("dist", String(format: "%.0f m", AircraftStatusViewController.distance(home, (la, lo))))
            } else {
                set("dist", "无返航点")
            }
        } else {
            set("dist", "--")
        }

        set("sats", t.sats == nil ? "--" : "\(t.sats!)")
        set("fix", t.fix == nil ? "--" : "\(t.fix!)（\(fixName(t.fix!))）")
        set("hdop", t.hdop == nil ? "--" : String(format: "%.2f", t.hdop!))
        if let la = t.lat, let lo = t.lon {
            set("pos", String(format: "%.6f, %.6f", la, lo))
        } else {
            set("pos", "--")
        }
        if let r = t.roll, let p = t.pitch, let h = t.heading {
            set("att", String(format: "%.0f° / %.0f° / %.0f°", r, p, h))
        } else {
            set("att", "--")
        }
        set("thr", t.throttle == nil ? "--" : String(format: "%.0f %%", t.throttle!))
        set("baro", t.baroAlt == nil ? "--" : String(format: "%.1f m", t.baroAlt!))
        if let m = t.imu {
            let hi = (m.source == "HIGHRES_IMU")
            let fmt = hi ? "%.2f / %.2f / %.2f m/s²" : "%.0f / %.0f / %.0f（原始）"
            set("imu", String(format: fmt, m.ax, m.ay, m.az))
            let gfmt = hi ? "%.3f / %.3f / %.3f rad/s" : "%.0f / %.0f / %.0f（原始）"
            set("gyro", String(format: gfmt, m.gx, m.gy, m.gz))
            let mfmt = hi ? "%.1f / %.1f / %.1f G" : "%.0f / %.0f / %.0f（原始）"
            set("mag", String(format: mfmt, m.mx, m.my, m.mz))
        } else {
            set("imu", "--")
            set("gyro", "--")
            set("mag", "--")
        }

        set("vbat", t.vbat == nil ? "--" : String(format: "%.2f V", t.vbat!))
        set("soc", t.soc == nil ? "--" : "\(t.soc!)%")
        set("cur", t.currentA == nil ? "--" : String(format: "%.1f A", t.currentA!))
        set("temp", t.tempC == nil ? "--" : String(format: "%.1f ℃", t.tempC!))
        if let c = t.cells, !c.isEmpty {
            set("cells", c.map { String(format: "%.2f", $0) }.joined(separator: " / ") + " V")
        } else {
            set("cells", "--")
        }
        set("ble", telemetry.bleRssi == nil ? "--" : "\(telemetry.bleRssi!) dBm")
        set("air", t.linkRssi == nil ? "--" : "\(t.linkRssi!) dBm")
        set("loss", t.linkLoss == nil ? "--" : String(format: "%.0f%%", t.linkLoss!))
        set("tstat", telemetry.statusText)
        set("trx", "\(telemetry.rxDatagrams) / \(telemetry.rxFrames) / \(telemetry.lastMsgName)")
        if let e = t.esp, e.rxBytes > 0 || e.frames > 0 || e.lastJsonAt != nil {
            set("esp", "\(e.frames)帧 CRC\(e.crcErrors) 丢\(e.bleDrop)B MTU\(e.mtu)")
        } else {
            set("esp", "--")
        }
        set("rc", t.rcRssi == nil ? "--" : "\(t.rcRssi!)%")

        set("vsrc", "\(video.mode.rawValue) · \(video.statusText)")
        set("vfps", "\(video.fps) fps · \(video.frameSizeText)")
        set("vframe", "\(video.frameCount)")
        set("hn", fyd.hnStatus)
        set("ctp", fyd.ctpStatus)
        set("cambat", fyd.batteryFromCamera == nil ? "--" : "\(fyd.batteryFromCamera!)%")
        set("camres", fyd.cameraResolution)
        set("rec", fyd.recording ? "录像中" : "未录像")
        set("fw", t.firmwareText ?? "--")
    }

    private func fixName(_ f: Int) -> String {
        switch f {
        case 0: return "无 GPS"
        case 1: return "无定位"
        case 2: return "2D"
        case 3: return "3D"
        default: return "其他"
        }
    }

    /// 平面近似够用（几百米~几公里）：1° 纬度 ≈ 111320 m
    static func distance(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let dy = (b.0 - a.0) * 111320.0
        let dx = (b.1 - a.1) * 111320.0 * cos(a.0 * Double.pi / 180.0)
        return sqrt(dx * dx + dy * dy)
    }
}

extension AircraftStatusViewController: UIGestureRecognizerDelegate {
    /// 只有点到面板外面的遮罩才关闭，点面板内部不关
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        return touch.view === view
    }
}
