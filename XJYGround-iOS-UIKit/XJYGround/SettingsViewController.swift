import UIKit
import Combine

/// 把 target/action 包成闭包，避免一堆 @objc 方法
final class ClosureTarget: NSObject {
    private let handler: (Any) -> Void
    init(_ h: @escaping (Any) -> Void) { handler = h }
    @objc func fire(_ sender: Any) { handler(sender) }
}

/// 设置面板：六页结构（状态 / 参数 / 遥控 / 图传 / 电池 / 通用）。
/// 不再有「相机」页和任何相机设置：图传固定用自研 FYD，遥测固定走蓝牙 BLE，手机 WiFi 只管图传。
/// 每一项都绑定真实遥测，没有数据时显示「--」
final class SettingsViewController: UIViewController {

    var host: String = "192.168.1.1"
    /// 应用并连接：只回传图传地址（遥测固定蓝牙，没有端口可配）
    var onApply: ((String) -> Void)?
    var onDisconnect: (() -> Void)?

    private let telemetry = TelemetryReceiver.shared
    private let video = VideoReceiver.shared
    private let fyd = FydControl.shared
    private let prefs = Prefs.shared

    private let header = UIView()
    private let titleLabel = makeLabel("设置", size: 16, weight: .bold)
    private let closeButton = GlassButton(iconName: nil, title: "关闭", size: 34)
    private let segmented = UISegmentedControl(items: ["状态", "参数", "遥控", "图传", "电池", "通用"])
    private let scroll = UIScrollView()
    private let stack = UIStackView()

    private var live: [String: UILabel] = [:]
    private var liveProgress: [String: UIProgressView] = [:]
    private var targets: [ClosureTarget] = []
    private var chart: BitrateChartView?
    private var timer: Timer?
    private var bag = Set<AnyCancellable>()

    private var hostField: UITextField?
    private var paramNameField: UITextField?
    private var paramValueField: UITextField?
    private var bleStatusLabel: UILabel?

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.panel
        setupHeader()
        setupScroll()
        segmented.selectedSegmentIndex = 0
        segmented.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)
        rebuildPage()

        timer = Timer.scheduledTimer(timeInterval: 1.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)

        video.$bitrateHistory
            .receive(on: DispatchQueue.main)
            .sink { [weak self] h in self?.chart?.history = h }
            .store(in: &bag)

        // 蓝牙状态实时回显：扫到没有、连上没、收没收到包，一眼能看出来
        telemetry.$statusText
            .receive(on: DispatchQueue.main)
            .sink { [weak self] text in
                self?.bleStatusLabel?.text = text
            }
            .store(in: &bag)
    }

    deinit {
        timer?.invalidate()
    }

    private func setupHeader() {
        header.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        view.addSubview(header)
        header.addSubview(titleLabel)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        header.addSubview(closeButton)

        segmented.selectedSegmentTintColor = Theme.green
        view.addSubview(segmented)
    }

    private func setupScroll() {
        scroll.alwaysBounceVertical = true
        view.addSubview(scroll)

        stack.axis = .vertical
        stack.spacing = 10
        stack.alignment = .fill
        scroll.addSubview(stack)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        let top = view.safeAreaInsets.top
        header.frame = CGRect(x: 0, y: 0, width: w, height: top + 44)
        titleLabel.frame = CGRect(x: 16, y: top + 10, width: 120, height: 24)
        closeButton.frame = CGRect(x: w - 74, y: top + 5, width: 62, height: 34)
        segmented.frame = CGRect(x: 12, y: header.frame.maxY + 8, width: w - 24, height: 32)
        let scrollTop = segmented.frame.maxY + 8
        scroll.frame = CGRect(x: 0, y: scrollTop, width: w, height: view.bounds.height - scrollTop)

        let contentW = w - 24
        let fit = stack.systemLayoutSizeFitting(CGSize(width: contentW, height: 0),
                                                withHorizontalFittingPriority: .required,
                                                verticalFittingPriority: .fittingSizeLevel)
        stack.frame = CGRect(x: 12, y: 8, width: contentW, height: fit.height)
        scroll.contentSize = CGSize(width: w, height: fit.height + 32)
    }

    @objc private func closeTapped() {
        SoundFX.shared.click()
        dismiss(animated: true, completion: nil)
    }

    @objc private func segmentChanged() {
        SoundFX.shared.click()
        rebuildPage()
    }

    // MARK: - 页面切换

    private func rebuildPage() {
        for v in stack.arrangedSubviews {
            stack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        live.removeAll()
        liveProgress.removeAll()
        targets.removeAll()
        chart = nil
        hostField = nil
        paramNameField = nil
        paramValueField = nil

        switch segmented.selectedSegmentIndex {
        case 0: buildStatusPage()
        case 1: buildParamPage()
        case 2: buildRCPage()
        case 3: buildVideoPage()
        case 4: buildBatteryPage()
        default: buildGeneralPage()
        }

        view.setNeedsLayout()
        view.layoutIfNeeded()
        refreshLive()
    }

    // MARK: - 行组件

    /// 卡片：用 UIStackView 自带 intrinsic size，避免约束打架
    private func card(_ views: [UIView]) -> UIStackView {
        let s = UIStackView(arrangedSubviews: views)
        s.axis = .vertical
        s.spacing = 8
        s.backgroundColor = Theme.card
        s.layer.cornerRadius = 10
        s.layoutMargins = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        s.isLayoutMarginsRelativeArrangement = true
        return s
    }

    private func sectionTitle(_ text: String) -> UILabel {
        return makeLabel(text, size: 12, weight: .semibold, color: Theme.green)
    }

    private func hint(_ text: String) -> UILabel {
        let l = makeLabel(text, size: 11, color: UIColor.white.withAlphaComponent(0.42))
        l.numberOfLines = 0
        return l
    }

    private func infoRow(_ key: String, _ title: String, value: String = "--") -> UIView {
        let l = makeLabel(title, size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.55))
        let v = makeLabel(value, size: 12, weight: .semibold, mono: true)
        v.textAlignment = .right
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let s = UIStackView(arrangedSubviews: [l, v])
        s.axis = .horizontal
        s.spacing = 8
        s.alignment = .center
        live[key] = v
        return s
    }

    private func toggleRow(_ title: String, isOn: Bool, onChange: @escaping (Bool) -> Void) -> UIView {
        let l = makeLabel(title, size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.85))
        l.numberOfLines = 0
        let sw = UISwitch()
        sw.isOn = isOn
        sw.onTintColor = Theme.green
        let target = ClosureTarget { sender in
            if let s = sender as? UISwitch { onChange(s.isOn) }
        }
        targets.append(target)
        sw.addTarget(target, action: #selector(ClosureTarget.fire(_:)), for: .valueChanged)
        let s = UIStackView(arrangedSubviews: [l, sw])
        s.axis = .horizontal
        s.spacing = 8
        s.alignment = .center
        return s
    }

    private func sliderRow(_ title: String, min: Float, max: Float, value: Float, unit: String,
                           onChange: @escaping (Float) -> Void) -> UIView {
        let l = makeLabel(title, size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.85))
        let v = makeLabel("\(Int(value))\(unit)", size: 12, weight: .semibold, mono: true)
        v.textAlignment = .right
        let top = UIStackView(arrangedSubviews: [l, v])
        top.axis = .horizontal
        top.spacing = 8
        top.alignment = .center

        let slider = UISlider()
        slider.minimumValue = min
        slider.maximumValue = max
        slider.value = value
        slider.minimumTrackTintColor = Theme.green
        let target = ClosureTarget { sender in
            guard let s = sender as? UISlider else { return }
            v.text = "\(Int(s.value))\(unit)"
            onChange(s.value)
        }
        targets.append(target)
        slider.addTarget(target, action: #selector(ClosureTarget.fire(_:)), for: .valueChanged)

        let s = UIStackView(arrangedSubviews: [top, slider])
        s.axis = .vertical
        s.spacing = 2
        return s
    }

    // Swift 5.1 的尾随闭包只匹配最后一个参数，所以 action 必须放最后
    private func actionButton(_ title: String, color: UIColor = Theme.green, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.setTitleColor(color, for: .normal)
        b.titleLabel?.font = Theme.text(13, .semibold)
        b.backgroundColor = color.withAlphaComponent(0.14)
        b.layer.cornerRadius = 9
        b.heightAnchor.constraint(equalToConstant: 40).isActive = true
        let target = ClosureTarget { _ in action() }
        targets.append(target)
        b.addTarget(target, action: #selector(ClosureTarget.fire(_:)), for: .touchUpInside)
        return b
    }

    private func fieldRow(_ title: String, value: String, keyboard: UIKeyboardType = .default) -> (UIView, UITextField) {
        let l = makeLabel(title, size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.55))
        let f = UITextField()
        f.text = value
        f.textColor = .white
        f.font = Theme.mono(13, .semibold)
        f.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        f.layer.cornerRadius = 7
        f.keyboardType = keyboard
        f.autocapitalizationType = .none
        f.autocorrectionType = .no
        f.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 8, height: 1))
        f.leftViewMode = .always
        f.heightAnchor.constraint(equalToConstant: 34).isActive = true
        let s = UIStackView(arrangedSubviews: [l, f])
        s.axis = .vertical
        s.spacing = 4
        return (s, f)
    }

    // MARK: - 页 0：状态

    private func buildStatusPage() {
        stack.addArrangedSubview(sectionTitle("链路"))
        stack.addArrangedSubview(card([
            infoRow("tel", "遥测", value: telemetry.statusText),
            infoRow("vid", "图传", value: video.statusText),
            infoRow("hn", "HN 控制 5252", value: fyd.hnStatus),
            infoRow("ctp", "杰理 CTP 2222", value: fyd.ctpStatus),
            infoRow("vidmode", "图传模式", value: video.mode.shortName),
        ]))

        stack.addArrangedSubview(sectionTitle("飞控"))
        stack.addArrangedSubview(card([
            infoRow("mode", "模式"),
            infoRow("armed", "解锁状态"),
            infoRow("sats", "GPS 卫星"),
            infoRow("fix", "定位质量"),
            infoRow("coord", "坐标"),
            infoRow("alt", "高度"),
            infoRow("hs", "地速"),
            infoRow("att", "姿态 R / P / Y"),
        ]))

        stack.addArrangedSubview(sectionTitle("电源"))
        stack.addArrangedSubview(card([
            infoRow("vbat", "电压"),
            infoRow("soc", "电量"),
            infoRow("cur", "电流"),
            infoRow("cells", "电芯"),
            infoRow("temp", "温度"),
        ]))
    }

    // MARK: - 页 1：飞控参数

    /// 新开发板转发 MSP 应答时：MAVLink 的 PARAM_REQUEST_READ / PARAM_SET 发进 MSP 串口只会变成噪声，直接拦住并说明
    private func mspBlocked() -> Bool {
        guard telemetry.mspActive else { return false }
        SoundFX.shared.warn()
        let a = UIAlertController(title: "当前是 MSP 转发模式",
                                  message: "参数读 / 写走的是 MAVLink PARAM_REQUEST_READ / PARAM_SET；新开发板转发的是 MSP 应答，App 暂未接入 MSP 参数读写，未发送。",
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default, handler: nil))
        present(a, animated: true, completion: nil)
        return true
    }

    private func buildParamPage() {
        stack.addArrangedSubview(sectionTitle("读 / 写参数（PARAM_REQUEST_READ / PARAM_SET）"))

        let (row1, nameField) = fieldRow("参数名", value: "ANGLE_MAX")
        paramNameField = nameField
        let (row2, valueField) = fieldRow("参数值（写入时使用）", value: "3000", keyboard: .decimalPad)
        paramValueField = valueField
        stack.addArrangedSubview(card([row1, row2]))

        let readBtn = actionButton("读取（PARAM_REQUEST_READ）") { [weak self] in
            guard let self = self, let name = self.paramNameField?.text, !name.isEmpty else { return }
            guard !self.mspBlocked() else { return }
            SoundFX.shared.click()
            self.telemetry.send(MavlinkCommands.paramRequestRead(name: name))
        }
        let writeBtn = actionButton("写入（PARAM_SET）", color: Theme.yellow) { [weak self] in
            guard let self = self, let name = self.paramNameField?.text, !name.isEmpty else { return }
            guard !self.mspBlocked() else { return }
            let v = Float(self.paramValueField?.text ?? "") ?? 0
            SoundFX.shared.confirm()
            self.telemetry.send(MavlinkCommands.paramSet(name: name, value: v))
        }
        stack.addArrangedSubview(card([readBtn, writeBtn]))

        stack.addArrangedSubview(sectionTitle("已收到的参数"))
        let l = makeLabel("暂无参数回传", size: 12, color: UIColor.white.withAlphaComponent(0.55))
        l.numberOfLines = 0
        live["paramlist"] = l
        stack.addArrangedSubview(card([l]))
    }

    // MARK: - 页 2：遥控器

    private func buildRCPage() {
        stack.addArrangedSubview(sectionTitle("RC_CHANNELS（实时原始值）"))

        var rows: [UIView] = []
        for i in 0..<8 {
            let l = makeLabel("CH\(i + 1)", size: 11, weight: .semibold, color: UIColor.white.withAlphaComponent(0.6), mono: true)
            l.widthAnchor.constraint(equalToConstant: 38).isActive = true
            let bar = UIProgressView(progressViewStyle: .default)
            bar.progressTintColor = Theme.green
            bar.trackTintColor = UIColor.white.withAlphaComponent(0.15)
            bar.heightAnchor.constraint(equalToConstant: 4).isActive = true
            let v = makeLabel("--", size: 11, weight: .semibold, mono: true)
            v.textAlignment = .right
            v.widthAnchor.constraint(equalToConstant: 46).isActive = true
            let s = UIStackView(arrangedSubviews: [l, bar, v])
            s.axis = .horizontal
            s.spacing = 8
            s.alignment = .center
            live["ch\(i)"] = v
            liveProgress["chb\(i)"] = bar
            rows.append(s)
        }
        rows.append(infoRow("rssi", "信号强度（RC_CHANNELS）"))
        rows.append(infoRow("bt", "蓝牙链路（手机 ↔ ESP32）"))
        stack.addArrangedSubview(card(rows))
        stack.addArrangedSubview(hint("通道值来自 MAVLink RC_CHANNELS (65)，只有 NUS 原始流里才有；飞控没发该消息时显示「--」。蓝牙链路由 iOS 自己 readRSSI 读取。遥测固定走蓝牙，不再有 WiFi 中继那一跳。"))
    }

    // MARK: - 页 3：图传

    private func buildVideoPage() {
        stack.addArrangedSubview(sectionTitle("图传状态"))
        stack.addArrangedSubview(card([
            infoRow("vidmode", "模式", value: video.mode.shortName),
            infoRow("fps", "帧率"),
            infoRow("size", "单帧大小"),
            infoRow("res", "分辨率"),
            infoRow("kbps", "码率"),
            infoRow("count", "累计帧数"),
        ]))

        stack.addArrangedSubview(sectionTitle("码率历史（最近 30 秒）"))
        let c = BitrateChartView(frame: .zero)
        c.heightAnchor.constraint(equalToConstant: 96).isActive = true
        c.history = video.bitrateHistory
        chart = c
        stack.addArrangedSubview(card([c]))

        stack.addArrangedSubview(hint("图传固定用自研 FYD，不提供任何相机设置/图传指令：手机 WiFi 连图传热点（默认 192.168.1.1）自动收画面，快门把当前画面截图存手机相册。"))
    }

    // MARK: - 页 4：电池

    private func buildBatteryPage() {
        stack.addArrangedSubview(sectionTitle("电池实时数据"))
        stack.addArrangedSubview(card([
            infoRow("vbat", "总电压"),
            infoRow("soc", "剩余电量"),
            infoRow("cur", "电流"),
            infoRow("cells", "电芯电压"),
            infoRow("temp", "温度"),
        ]))

        stack.addArrangedSubview(sectionTitle("告警阈值（真实影响语音与自动返航）"))
        stack.addArrangedSubview(card([
            sliderRow("严重低电量", min: 5, max: 30, value: Float(prefs.severeSoc), unit: "%") { v in
                Prefs.shared.severeSoc = Int(v)
            },
            sliderRow("低电量", min: 15, max: 60, value: Float(prefs.lowSoc), unit: "%") { v in
                Prefs.shared.lowSoc = Int(v)
            },
            toggleRow("严重低电量时自动返航（发送 RTL）", isOn: prefs.smartRth) { on in
                SoundFX.shared.click()
                Prefs.shared.smartRth = on
            },
        ]))
    }

    // MARK: - 页 5：通用

    private func buildGeneralPage() {
        stack.addArrangedSubview(sectionTitle("显示"))
        let unitSeg = UISegmentedControl(items: ["公制", "英制"])
        unitSeg.selectedSegmentIndex = prefs.metric ? 0 : 1
        unitSeg.selectedSegmentTintColor = Theme.green
        unitSeg.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let unitTarget = ClosureTarget { sender in
            if let s = sender as? UISegmentedControl {
                SoundFX.shared.click()
                Prefs.shared.metric = (s.selectedSegmentIndex == 0)
            }
        }
        targets.append(unitTarget)
        unitSeg.addTarget(unitTarget, action: #selector(ClosureTarget.fire(_:)), for: .valueChanged)
        stack.addArrangedSubview(card([
            makeLabel("单位制", size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.85)),
            unitSeg,
        ]))

        stack.addArrangedSubview(toggleRow("在地图上显示航线", isOn: prefs.showTrack) { on in
            SoundFX.shared.click()
            Prefs.shared.showTrack = on
        })
        stack.addArrangedSubview(toggleRow("界面音效与语音播报", isOn: prefs.soundOn) { on in
            Prefs.shared.soundOn = on
            SoundFX.shared.enabled = on
            SoundFX.shared.click()
        })

        stack.addArrangedSubview(sectionTitle("蓝牙遥测"))
        let bleStatus = makeLabel("蓝牙：未启动", size: 11, weight: .medium, color: UIColor.white.withAlphaComponent(0.7))
        bleStatusLabel = bleStatus
        // 手动重扫：BLE 是 iOS 上唯一不用 MFi 认证的第三方蓝牙通道（经典蓝牙 SPP 需要 MFi），
        // 所以手机侧固定走 BLE 扫描 + 自动连接；连不上时点这里清掉旧连接重扫
        let rescan = actionButton("重新扫描蓝牙") {
            SoundFX.shared.click()
            TelemetryReceiver.shared.restartBLE()
        }
        // 第一次启动会弹系统「蓝牙 / 扫描周边设备」权限框；如果之前点了拒绝，这里一键去系统设置打开
        let openPerm = actionButton("打开系统设置（蓝牙 / 扫描周边设备权限）", color: Theme.yellow) {
            SoundFX.shared.click()
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
        }
        stack.addArrangedSubview(card([
            makeLabel("遥测固定走蓝牙 BLE（扫描并连接 ESP32：旧固件 ESP32-FC-TELEM / 新 MSP 开发板 ESP32-FC-BT）", size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.85)),
            makeLabel("首次启动会请求蓝牙权限，之后 App 自动扫描并连接 ESP32。同一条 BLE NUS 通道上：新开发板转发飞控的 MSP（INAV 1.7.3）应答，旧固件发 MAVLink 原始流 + JSON 结构化遥测，三种 App 都自动识别。手机 WiFi 只用来连图传，没有 UDP / TCP / 中继选项。",
                      size: 11, weight: .regular, color: UIColor.white.withAlphaComponent(0.5)),
            bleStatus,
            rescan,
            openPerm,
        ]))

        stack.addArrangedSubview(sectionTitle("图传连接"))
        let (row1, hf) = fieldRow("图传地址（手机连图传热点后的网关）", value: host)
        hostField = hf
        stack.addArrangedSubview(card([row1]))

        let apply = actionButton("应用并连接") { [weak self] in
            guard let self = self else { return }
            SoundFX.shared.confirm()
            let h = (self.hostField?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let newHost = h.isEmpty ? "192.168.1.1" : h
            self.host = newHost
            self.onApply?(newHost)
            self.dismiss(animated: true, completion: nil)
        }
        let off = actionButton("断开连接", color: Theme.red) { [weak self] in
            SoundFX.shared.disconnect()
            self?.onDisconnect?()
            self?.dismiss(animated: true, completion: nil)
        }
        stack.addArrangedSubview(card([apply, off]))

        stack.addArrangedSubview(hint("两条链路固定分工：手机 WiFi 只连图传（自研 FYD，默认 192.168.1.1），手机蓝牙只收遥测（ESP32_MAVLink_BLE.ino）。相机侧没有任何可调参数——图传模块没有内存卡，拍照=主界面快门截图存手机相册，图库=读手机相册。小地图瓦片来自 Bing，首次加载需联网。"))
    }

    // MARK: - 实时刷新

    @objc private func tick() {
        refreshLive()
    }

    private func refreshLive() {
        let t = telemetry.telemetry

        set("tel", telemetry.statusText)
        set("vid", video.statusText)
        set("hn", fyd.hnStatus)
        set("ctp", fyd.ctpStatus)
        set("vidmode", video.mode.shortName)

        set("mode", t.mode ?? "--")
        set("armed", t.armed == nil ? "--" : (t.armed! ? "已解锁" : "未解锁"))
        set("sats", t.sats == nil ? "--" : "\(t.sats!) 颗")

        if let f = t.fix {
            let name: String
            switch f {
            case 0, 1: name = "无定位"
            case 2: name = "2D"
            case 3: name = "3D"
            case 4: name = "DGPS"
            case 5: name = "RTK Float"
            default: name = "RTK Fixed"
            }
            if let hd = t.hdop {
                set("fix", "\(name) · ±\(String(format: "%.1f", hd))m")
            } else {
                set("fix", name)
            }
        } else {
            set("fix", "--")
        }

        if let la = t.lat, let lo = t.lon {
            set("coord", String(format: "%.6f, %.6f", la, lo))
        } else {
            set("coord", "--")
        }

        if let a = t.alt {
            set("alt", prefs.metric ? String(format: "%.1fm", a) : String(format: "%.1fft", a * 3.28084))
        } else {
            set("alt", "--")
        }

        if let s = t.speed {
            set("hs", prefs.metric ? String(format: "%.1fm/s", s) : String(format: "%.1fmph", s * 2.23694))
        } else {
            set("hs", "--")
        }

        if let r = t.roll, let p = t.pitch, let y = t.heading {
            set("att", String(format: "%.0f° / %.0f° / %.0f°", r, p, y))
        } else {
            set("att", "--")
        }

        set("vbat", t.vbat == nil ? "--" : String(format: "%.2fV", t.vbat!))
        set("soc", t.soc == nil ? "--" : "\(t.soc!)%")
        set("cur", t.currentA == nil ? "--" : String(format: "%.1fA", t.currentA!))

        if let cells = t.cells, !cells.isEmpty {
            let s = cells.map { String(format: "%.2f", $0) }.joined(separator: " / ")
            set("cells", s + " V")
        } else {
            set("cells", "--")
        }

        set("temp", t.tempC == nil ? "--" : String(format: "%.1f℃", t.tempC!))
        set("rssi", t.rcRssi == nil ? "--" : "\(t.rcRssi!)%")
        set("bt", telemetry.bleRssi == nil ? "--" : "\(telemetry.bleRssi!) dBm")

        if let raw = t.rcRaw, raw.count >= 8 {
            for i in 0..<8 {
                let v = raw[i]
                set("ch\(i)", "\(v)")
                let p = Float(max(0, min(2000, v)) - 1000) / 1000.0
                liveProgress["chb\(i)"]?.setProgress(p, animated: false)
            }
        } else {
            for i in 0..<8 {
                set("ch\(i)", "--")
                liveProgress["chb\(i)"]?.setProgress(0, animated: false)
            }
        }

        set("fps", "\(video.fps) fps")
        set("size", video.frameSizeText)
        set("res", video.frameWidth > 0 ? "\(video.frameWidth)×\(video.frameHeight)" : "--")
        set("kbps", "\(video.bitrateKbps) kbps")
        set("count", "\(video.frameCount)")

        if let l = live["paramlist"] {
            if t.params.isEmpty {
                l.text = "暂无参数回传"
            } else {
                let lines = t.params.keys.sorted().map { "\($0) = \(String(format: "%.3f", t.params[$0]!))" }
                l.text = lines.joined(separator: "\n")
            }
        }

        chart?.history = video.bitrateHistory
    }

    private func set(_ key: String, _ text: String) {
        if let l = live[key], l.text != text {
            l.text = text
        }
    }
}
