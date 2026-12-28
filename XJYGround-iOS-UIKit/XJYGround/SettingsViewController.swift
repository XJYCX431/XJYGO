import UIKit
import Combine

/// 把 target/action 包成闭包，避免一堆 @objc 方法
final class ClosureTarget: NSObject {
    private let handler: (Any) -> Void
    init(_ h: @escaping (Any) -> Void) { handler = h }
    @objc func fire(_ sender: Any) { handler(sender) }
}

/// 设置面板：仿 DJI GO 4 的七页结构（状态 / 参数 / 遥控 / 图传 / 电池 / 相机 / 通用）
/// 每一项都绑定真实遥测或真实指令，没有数据时显示「--」
final class SettingsViewController: UIViewController {

    private var goproField: UITextField?
    private var relayPortField: UITextField?
    var host: String = "192.168.1.1"
    var telemetryPort: UInt16 = 14550
    var onApply: ((String, UInt16) -> Void)?
    var onDisconnect: (() -> Void)?

    private let telemetry = TelemetryReceiver.shared
    private let video = VideoReceiver.shared
    private let fyd = FydControl.shared
    private let prefs = Prefs.shared

    private let header = UIView()
    private let titleLabel = makeLabel("设置", size: 16, weight: .bold)
    private let closeButton = GlassButton(iconName: nil, title: "关闭", size: 34)
    private let segmented = UISegmentedControl(items: ["状态", "参数", "遥控", "图传", "电池", "相机", "通用"])
    private let scroll = UIScrollView()
    private let stack = UIStackView()

    private var live: [String: UILabel] = [:]
    private var liveProgress: [String: UIProgressView] = [:]
    private var targets: [ClosureTarget] = []
    private var chart: BitrateChartView?
    private var timer: Timer?
    private var bag = Set<AnyCancellable>()

    private var hostField: UITextField?
    private var portField: UITextField?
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
                guard let self = self else { return }
                guard Prefs.shared.telemetryMode == 2 else { return }
                self.bleStatusLabel?.text = text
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
        portField = nil
        paramNameField = nil
        paramValueField = nil

        switch segmented.selectedSegmentIndex {
        case 0: buildStatusPage()
        case 1: buildParamPage()
        case 2: buildRCPage()
        case 3: buildVideoPage()
        case 4: buildBatteryPage()
        case 5: buildCameraPage()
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

    private func buildParamPage() {
        stack.addArrangedSubview(sectionTitle("读 / 写参数（PARAM_REQUEST_READ / PARAM_SET）"))

        let (row1, nameField) = fieldRow("参数名", value: "ANGLE_MAX")
        paramNameField = nameField
        let (row2, valueField) = fieldRow("参数值（写入时使用）", value: "3000", keyboard: .decimalPad)
        paramValueField = valueField
        stack.addArrangedSubview(card([row1, row2]))

        let readBtn = actionButton("读取（PARAM_REQUEST_READ）") { [weak self] in
            guard let self = self, let name = self.paramNameField?.text, !name.isEmpty else { return }
            SoundFX.shared.click()
            self.telemetry.send(MavlinkCommands.paramRequestRead(name: name))
        }
        let writeBtn = actionButton("写入（PARAM_SET）", color: Theme.yellow) { [weak self] in
            guard let self = self, let name = self.paramNameField?.text, !name.isEmpty else { return }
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
        rows.append(infoRow("bt", "蓝牙链路（手机 ↔ 地面板）"))
        rows.append(infoRow("air", "空中链路（机上 ↔ 地面）"))
        stack.addArrangedSubview(card(rows))
        stack.addArrangedSubview(hint("通道值来自 MAVLink RC_CHANNELS (65)。飞控/中继未转发该消息时显示「--」。蓝牙链路由 iOS 自己 readRSSI 读取；空中链路靠固件用 NAMED_VALUE_FLOAT(251) 上报 \"wl_rssi\" / \"wl_loss\"，没上报就显示「--」。"))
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

        stack.addArrangedSubview(sectionTitle("图传指令（HN 5252）"))
        let hd = actionButton("切高清（CH1）") { SoundFX.shared.click(); FydControl.shared.setResolution(hd: true) }
        let sd = actionButton("切标清（CH2）", color: Theme.yellow) { SoundFX.shared.click(); FydControl.shared.setResolution(hd: false) }
        stack.addArrangedSubview(card([hd, sd]))

        stack.addArrangedSubview(toggleRow("语音对讲", isOn: fyd.voiceOn) { on in
            SoundFX.shared.click()
            FydControl.shared.setVoice(on)
        })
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
            infoRow("cambat", "相机回报电量"),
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

    // MARK: - 页 5：相机

    private func buildCameraPage() {
        stack.addArrangedSubview(sectionTitle("相机状态"))
        stack.addArrangedSubview(card([
            infoRow("camres", "分辨率", value: fyd.cameraResolution),
            infoRow("rec", "录像", value: fyd.recording ? "录制中" : "未录制"),
            infoRow("voice", "语音对讲", value: fyd.voiceOn ? "开" : "关"),
            infoRow("lastact", "最近动作", value: fyd.lastAction),
        ]))

        stack.addArrangedSubview(sectionTitle("操作"))
        let photo = actionButton("拍照") {
            SoundFX.shared.shutter()
            FydControl.shared.takePhoto()
        }
        let rec = actionButton("开始 / 停止录像", color: Theme.red) {
            SoundFX.shared.click()
            FydControl.shared.toggleRecording()
        }
        let cam = actionButton("切换镜头", color: Theme.yellow) {
            SoundFX.shared.click()
            FydControl.shared.switchCamera()
        }
        let hd = actionButton("分辨率：高清") {
            SoundFX.shared.click()
            FydControl.shared.setResolution(hd: true)
        }
        let sd = actionButton("分辨率：标清", color: Theme.yellow) {
            SoundFX.shared.click()
            FydControl.shared.setResolution(hd: false)
        }
        stack.addArrangedSubview(card([photo, rec, cam, hd, sd]))
    }

    // MARK: - 页 6：通用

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

        stack.addArrangedSubview(sectionTitle("图传来源"))
        let srcSeg = UISegmentedControl(items: ["自研 FYD", "GoPro 直连", "ESP32 中继"])
        let srcIdx = Prefs.shared.videoSource
        srcSeg.selectedSegmentIndex = (srcIdx >= 0 && srcIdx <= 2) ? srcIdx : 0
        srcSeg.selectedSegmentTintColor = Theme.green
        srcSeg.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let srcTarget = ClosureTarget { sender in
            if let s = sender as? UISegmentedControl {
                SoundFX.shared.click()
                Prefs.shared.videoSource = s.selectedSegmentIndex
            }
        }
        targets.append(srcTarget)
        srcSeg.addTarget(srcTarget, action: #selector(ClosureTarget.fire(_:)), for: .valueChanged)
        stack.addArrangedSubview(card([
            makeLabel("图传来源", size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.85)),
            srcSeg,
            makeLabel("自研 FYD：手机连相机热点，UDP 5555/2224。GoPro 直连：手机连相机热点，拉 8080 的 m3u8。ESP32 中继：手机连 F1-GS 热点，收固件转发的 MPEG-TS（UDP 5600）。切换后点「应用并连接」生效。",
                      size: 11, weight: .regular, color: UIColor.white.withAlphaComponent(0.5)),
        ]))

        let (grow, gf) = fieldRow("GoPro 直播地址", value: Prefs.shared.goproURL, keyboard: .URL)
        goproField = gf
        let (rrow, rpf) = fieldRow("中继图传 UDP 端口", value: "\(Prefs.shared.relayPort)", keyboard: .numberPad)
        relayPortField = rpf
        stack.addArrangedSubview(card([
            grow,
            rrow,
            makeLabel("中继端口要和 F1Link.ino 里的 VIDEO_UDP_PORT 一致（默认 5600）；固件开了 USE_MUX 就把端口填 5601，但那种模式本 App 暂不解复用。",
                      size: 11, weight: .regular, color: UIColor.white.withAlphaComponent(0.5)),
        ]))

        let engSeg = UISegmentedControl(items: ["自解 H.264", "网页内核"])
        engSeg.selectedSegmentIndex = Prefs.shared.goproEngine == 1 ? 1 : 0
        engSeg.selectedSegmentTintColor = Theme.green
        engSeg.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let engTarget = ClosureTarget { sender in
            if let seg = sender as? UISegmentedControl {
                SoundFX.shared.click()
                Prefs.shared.goproEngine = seg.selectedSegmentIndex
            }
        }
        targets.append(engTarget)
        engSeg.addTarget(engTarget, action: #selector(ClosureTarget.fire(_:)), for: .valueChanged)
        stack.addArrangedSubview(card([
            makeLabel("GoPro 播放内核", size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.85)),
            engSeg,
            makeLabel("自解 H.264：只取视频轨自己硬解，HUD 能叠。网页内核：WKWebView 播 m3u8，等同 Safari，画面出不来时当备胎。",
                      size: 11, weight: .regular, color: UIColor.white.withAlphaComponent(0.5)),
        ]))

        let fillSeg = UISegmentedControl(items: ["等比留黑边", "铺满裁边"])
        fillSeg.selectedSegmentIndex = Prefs.shared.goproFill ? 1 : 0
        fillSeg.selectedSegmentTintColor = Theme.green
        fillSeg.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let fillTarget = ClosureTarget { sender in
            if let seg = sender as? UISegmentedControl {
                SoundFX.shared.click()
                Prefs.shared.goproFill = (seg.selectedSegmentIndex == 1)
            }
        }
        targets.append(fillTarget)
        fillSeg.addTarget(fillTarget, action: #selector(ClosureTarget.fire(_:)), for: .valueChanged)
        stack.addArrangedSubview(card([
            makeLabel("GoPro 画面填充", size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.85)),
            fillSeg,
            makeLabel("相机推 320x240（4:3），16:9 手机上等比会上下留黑边；想满屏切铺满。改完退出飞行页重进生效。",
                      size: 11, weight: .regular, color: UIColor.white.withAlphaComponent(0.5)),
        ]))

        stack.addArrangedSubview(sectionTitle("遥测链路"))
        let trSeg = UISegmentedControl(items: ["UDP 监听", "TCP 连接", "蓝牙 BLE"])
        let modeIdx = min(max(Prefs.shared.telemetryMode, 0), 2)
        trSeg.selectedSegmentIndex = modeIdx
        trSeg.selectedSegmentTintColor = Theme.green
        trSeg.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let trTarget = ClosureTarget { sender in
            if let s = sender as? UISegmentedControl {
                SoundFX.shared.click()
                Prefs.shared.telemetryMode = s.selectedSegmentIndex
            }
        }
        targets.append(trTarget)
        trSeg.addTarget(trTarget, action: #selector(ClosureTarget.fire(_:)), for: .valueChanged)
        let bleStatus = makeLabel("蓝牙：未启动", size: 11, weight: .medium, color: UIColor.white.withAlphaComponent(0.7))
        bleStatusLabel = bleStatus
        let rescan = actionButton("重新扫描蓝牙") { [weak self] in
            SoundFX.shared.click()
            guard Prefs.shared.telemetryMode == 2 else {
                self?.bleStatusLabel?.text = "先把上面的遥测方式切到「蓝牙 BLE」"
                return
            }
            TelemetryReceiver.shared.restartBLE()
        }
        stack.addArrangedSubview(card([
            makeLabel("MAVLink 遥测方式", size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.85)),
            trSeg,
            makeLabel("UDP 监听：飞控/中继往手机发（QGC 默认 14550）。TCP 连接：App 主动连对端（SITL / mavlink-router 常 5760）。蓝牙 BLE：ESP32 走 GATT 把 MAVLink 转过来，手机 WiFi 就能专心连图传相机。",
                      size: 11, weight: .regular, color: UIColor.white.withAlphaComponent(0.5)),
            bleStatus,
            rescan,
        ]))

        stack.addArrangedSubview(sectionTitle("连接设置"))
        let (row1, hf) = fieldRow("相机/图传地址（手机连相机热点后的网关）", value: host)
        let (row2, pf) = fieldRow("遥测 UDP 端口", value: "\(telemetryPort)", keyboard: .numberPad)
        hostField = hf
        portField = pf
        stack.addArrangedSubview(card([row1, row2]))

        let apply = actionButton("应用并连接") { [weak self] in
            guard let self = self else { return }
            SoundFX.shared.confirm()
            let h = (self.hostField?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let p = (self.portField?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let newHost = h.isEmpty ? "192.168.1.1" : h
            let newPort = UInt16(p.isEmpty ? "14550" : p) ?? 14550
            self.host = newHost
            self.telemetryPort = newPort
            if let g = self.goproField?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !g.isEmpty {
                Prefs.shared.goproURL = g
            }
            if let rp = self.relayPortField?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
               let v = Int(rp), v > 0, v < 65536 {
                Prefs.shared.relayPort = v
            }
            self.onApply?(newHost, newPort)
            self.dismiss(animated: true, completion: nil)
        }
        let off = actionButton("断开连接", color: Theme.red) { [weak self] in
            SoundFX.shared.disconnect()
            self?.onDisconnect?()
            self?.dismiss(animated: true, completion: nil)
        }
        stack.addArrangedSubview(card([apply, off]))

        stack.addArrangedSubview(hint("F1Link 固件接法：手机连它开的热点 F1-GS（密码 f1ground），ESP32 自己用 STA 连相机热点。遥测收 UDP 14550（MAVLink v1），图传收 MPEG-TS UDP 5600（可在上面改）。地站侧会每秒发一次 MAVLink 心跳，固件靠它学手机 IP；没收到之前固件只会往 192.168.4.255 广播。自研 FYD 那套端口（图传 5555/2224、控制 5252/2222）只在「自研 FYD」模式下用。小地图瓦片来自 Bing，首次加载需联网。"))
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
        set("cambat", fyd.batteryFromCamera == nil ? "--" : "\(fyd.batteryFromCamera!)%")
        set("rssi", t.rcRssi == nil ? "--" : "\(t.rcRssi!)%")
        set("bt", telemetry.bleRssi == nil ? "--" : "\(telemetry.bleRssi!) dBm")
        if let air = t.linkRssi {
            let loss = t.linkLoss == nil ? "" : String(format: " / 丢 %.0f%%", t.linkLoss!)
            set("air", "\(air) dBm" + loss)
        } else {
            set("air", "--")
        }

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

        set("camres", fyd.cameraResolution)
        set("rec", fyd.recording ? "录制中" : "未录制")
        set("voice", fyd.voiceOn ? "开" : "关")
        set("lastact", fyd.lastAction.isEmpty ? "--" : fyd.lastAction)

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
