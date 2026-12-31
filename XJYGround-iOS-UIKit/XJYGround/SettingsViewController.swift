import UIKit
import Combine

/// 把 target/action 包成闭包，避免一堆 @objc 方法
final class ClosureTarget: NSObject {
    private let handler: (Any) -> Void
    init(_ h: @escaping (Any) -> Void) { handler = h }
    @objc func fire(_ sender: Any) { handler(sender) }
}

// MARK: - 设置页配色（按截图取色）

enum SettingsStyle {
    /// 截图里的选中蓝 #3698D4
    static let blue = UIColor(red: 0.212, green: 0.596, blue: 0.835, alpha: 1.0)
    /// 截图里的开启绿 #0AEE8A
    static let switchGreen = UIColor(red: 0.039, green: 0.933, blue: 0.541, alpha: 1.0)
    static let sectionGray = UIColor(white: 0.60, alpha: 1.0)
    static let divider = UIColor(white: 0.20, alpha: 1.0)
    static let softWhite = UIColor(white: 0.86, alpha: 1.0)
    static let iconDim = UIColor(white: 0.72, alpha: 1.0)
}

// MARK: - 左侧栏图标按钮

final class SideTabButton: UIButton {
    private let iconView = UIImageView()
    private let dotViews: [UIView] = [UIView(), UIView(), UIView()]
    private let dotsMode: Bool

    override var isSelected: Bool {
        didSet { updateTint() }
    }

    init(iconName: String?, dotsMode: Bool = false) {
        self.dotsMode = dotsMode
        super.init(frame: .zero)
        backgroundColor = .clear
        adjustsImageWhenHighlighted = false
        if dotsMode {
            for d in dotViews {
                d.backgroundColor = .white
                d.layer.cornerRadius = 2
                addSubview(d)
            }
        } else {
            iconView.image = AssetLoader.templateImage(iconName ?? "")
            iconView.contentMode = .scaleAspectFit
            iconView.isUserInteractionEnabled = false
            addSubview(iconView)
        }
        updateTint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateTint() {
        let c: UIColor = isSelected ? SettingsStyle.blue : .white
        iconView.tintColor = c
        for d in dotViews { d.backgroundColor = c }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let cy = bounds.midY
        if dotsMode {
            let d: CGFloat = 3.6
            let gap: CGFloat = 5.2
            let total = d * 3 + gap * 2
            var x = (bounds.width - total) / 2
            for dot in dotViews {
                dot.frame = CGRect(x: x, y: cy - d / 2, width: d, height: d)
                dot.layer.cornerRadius = d / 2
                x += d + gap
            }
        } else {
            let side: CGFloat = 23
            iconView.frame = CGRect(x: (bounds.width - side) / 2, y: cy - side / 2, width: side, height: side)
        }
    }
}

// MARK: - 通用设置页（截图 1）

final class GeneralSettingsPageView: UIView {
    private let unitSection = makeLabel("单位", size: 12.5, color: SettingsStyle.sectionGray)
    private let metricTitle = makeLabel("参数单位", size: 16, color: .white)
    private let metricButton = UIButton(type: .system)
    private let div1 = UIView()
    private let liveSection = makeLabel("视频直播", size: 12.5, color: SettingsStyle.sectionGray)
    private let liveRow = UIButton(type: .custom)
    private let liveTitle = makeLabel("选择直播平台", size: 16, color: .white)
    private let liveChevron = UIImageView()
    private let div2 = UIView()
    private let mapSection = makeLabel("地图", size: 12.5, color: SettingsStyle.sectionGray)
    private let trackTitle = makeLabel("显示航线", size: 16, color: .white)
    private let trackSwitch = UISwitch()
    private let div3 = UIView()
    private var targets: [ClosureTarget] = []

    var onLivePlatformTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true

        addSubview(unitSection)
        addSubview(metricTitle)
        metricButton.backgroundColor = .clear
        metricButton.setTitleColor(SettingsStyle.blue, for: .normal)
        metricButton.layer.borderColor = SettingsStyle.blue.cgColor
        metricButton.layer.borderWidth = 1
        metricButton.layer.cornerRadius = 5
        metricButton.addTarget(self, action: #selector(metricTapped), for: .touchUpInside)
        addSubview(metricButton)
        div1.backgroundColor = SettingsStyle.divider
        addSubview(div1)

        addSubview(liveSection)
        liveRow.backgroundColor = .clear
        liveRow.addTarget(self, action: #selector(liveTapped), for: .touchUpInside)
        addSubview(liveRow)
        addSubview(liveTitle)
        if #available(iOS 13.0, *) {
            let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            liveChevron.image = UIImage(systemName: "chevron.right", withConfiguration: cfg)
            liveChevron.tintColor = UIColor(white: 0.62, alpha: 1)
        }
        liveChevron.contentMode = .scaleAspectFit
        liveChevron.isUserInteractionEnabled = false
        addSubview(liveChevron)
        div2.backgroundColor = SettingsStyle.divider
        addSubview(div2)

        addSubview(mapSection)
        addSubview(trackTitle)
        trackSwitch.onTintColor = SettingsStyle.switchGreen
        trackSwitch.addTarget(self, action: #selector(trackChanged), for: .valueChanged)
        addSubview(trackSwitch)
        div3.backgroundColor = SettingsStyle.divider
        addSubview(div3)

        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refresh() {
        let p = Prefs.shared
        metricButton.setTitle(p.metric ? "公制 (km/h)" : "英制 (mph)", for: .normal)
        trackSwitch.isOn = p.showTrack
    }

    @objc private func metricTapped() {
        SoundFX.shared.click()
        Prefs.shared.metric = !Prefs.shared.metric
        refresh()
    }

    @objc private func liveTapped() {
        SoundFX.shared.click()
        onLivePlatformTap?()
    }

    @objc private func trackChanged() {
        SoundFX.shared.click()
        Prefs.shared.showTrack = trackSwitch.isOn
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let s = max(0.1, bounds.height / 375.0)
        let w = bounds.width
        let padL = 20 * s
        let padR = 22 * s
        let rowW = w - padL - padR

        unitSection.font = Theme.text(12.5 * s, .regular)
        unitSection.frame = CGRect(x: padL, y: 68 * s, width: 220 * s, height: 18 * s)

        metricTitle.font = Theme.text(16 * s, .regular)
        metricTitle.frame = CGRect(x: padL, y: 113 * s, width: rowW - 132 * s, height: 30 * s)
        metricButton.titleLabel?.font = Theme.text(13 * s, .regular)
        metricButton.layer.cornerRadius = 5 * s
        metricButton.frame = CGRect(x: w - padR - 120 * s, y: 113 * s, width: 120 * s, height: 30 * s)
        div1.frame = CGRect(x: padL, y: 155 * s, width: rowW, height: 1)

        liveSection.font = Theme.text(12.5 * s, .regular)
        liveSection.frame = CGRect(x: padL, y: 181 * s, width: 220 * s, height: 18 * s)
        liveRow.frame = CGRect(x: padL, y: 218 * s, width: rowW, height: 52 * s)
        liveTitle.font = Theme.text(16 * s, .regular)
        liveTitle.frame = CGRect(x: padL, y: 230 * s, width: rowW - 30 * s, height: 28 * s)
        liveChevron.frame = CGRect(x: w - padR - 14 * s, y: 238 * s, width: 10 * s, height: 14 * s)
        div2.frame = CGRect(x: padL, y: 272 * s, width: rowW, height: 1)

        mapSection.font = Theme.text(12.5 * s, .regular)
        mapSection.frame = CGRect(x: padL, y: 296 * s, width: 220 * s, height: 18 * s)
        trackTitle.font = Theme.text(16 * s, .regular)
        trackTitle.frame = CGRect(x: padL, y: 343 * s, width: rowW - 70 * s, height: 28 * s)
        trackSwitch.transform = .identity
        trackSwitch.bounds = CGRect(x: 0, y: 0, width: 51, height: 31)
        trackSwitch.center = CGPoint(x: w - 45 * s, y: 357 * s)
        trackSwitch.transform = CGAffineTransform(scaleX: 0.86 * s, y: 0.86 * s)
        div3.frame = CGRect(x: padL, y: 374 * s, width: rowW, height: 1)
    }
}


// MARK: - 图传延迟波段图（只用真实收帧耗时，不模拟数据）

final class LatencyWaveChartView: UIView {
    /// 最近 24 帧的实测延迟（ms），由 VideoReceiver 按真实收帧时间统计
    var samples: [Double] = [] { didSet { setNeedsDisplay() } }
    /// 图传最近 2 秒是否正在收帧
    var isReceiving: Bool = false { didSet { setNeedsDisplay() } }
    private let capacity = 24
    private let maxMs: CGFloat = 240

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func color(for ms: Double) -> UIColor {
        if ms < 100 { return UIColor(red: 0.45, green: 0.90, blue: 0.20, alpha: 1) }
        if ms <= 200 { return UIColor(red: 1.0, green: 0.80, blue: 0.0, alpha: 1) }
        return UIColor(red: 0.92, green: 0.24, blue: 0.23, alpha: 1)
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 1, bounds.height > 1 else { return }
        let w = bounds.width
        let inset: CGFloat = 4
        let plotW = max(1, w - inset * 2)

        // 背景横向刻度线（0 / 60 / 120 / 180 / 240 ms）
        ctx.setStrokeColor(UIColor(white: 1, alpha: 0.10).cgColor)
        ctx.setLineWidth(1)
        for i in 0...4 {
            let y = bounds.height - CGFloat(i) / 4.0 * bounds.height
            ctx.move(to: CGPoint(x: inset, y: y))
            ctx.addLine(to: CGPoint(x: w - inset, y: y))
        }
        ctx.strokePath()

        let visible = Array(samples.suffix(capacity))
        guard isReceiving, !visible.isEmpty else {
            let text = "等待图传画面…"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: Theme.text(12, .regular),
                .foregroundColor: UIColor(white: 1, alpha: 0.48)
            ]
            let size = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: CGPoint(x: (w - size.width) / 2, y: (bounds.height - size.height) / 2),
                                    withAttributes: attrs)
            return
        }

        let step = plotW / CGFloat(max(1, capacity - 1))
        let startSlot = capacity - visible.count
        var pts: [CGPoint] = []
        for (i, ms) in visible.enumerated() {
            let v = max(0, min(Double(maxMs), ms))
            let x = inset + CGFloat(startSlot + i) * step
            let y = bounds.height - CGFloat(v) / maxMs * bounds.height
            pts.append(CGPoint(x: x, y: y))
        }

        // 波段曲线：相邻点用二次贝塞尔平滑连接
        let line = UIBezierPath()
        if pts.count == 1 {
            line.move(to: pts[0])
            line.addLine(to: CGPoint(x: pts[0].x + 0.1, y: pts[0].y))
        } else {
            line.move(to: pts[0])
            for i in 1..<pts.count {
                let prev = pts[i - 1]
                let cur = pts[i]
                let mid = CGPoint(x: (prev.x + cur.x) / 2, y: (prev.y + cur.y) / 2)
                line.addQuadCurve(to: mid, controlPoint: prev)
            }
            line.addQuadCurve(to: pts[pts.count - 1], controlPoint: pts[pts.count - 1])
        }

        // 曲线下方填充淡蓝，形成波段感
        let area = line.copy() as! UIBezierPath
        area.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: bounds.height))
        area.addLine(to: CGPoint(x: pts[0].x, y: bounds.height))
        area.close()
        SettingsStyle.blue.withAlphaComponent(0.20).setFill()
        area.fill()

        SettingsStyle.blue.setStroke()
        line.lineWidth = 2.0
        line.lineJoinStyle = .round
        line.lineCapStyle = .round
        line.stroke()

        // 最新一帧的圆点按当前延迟着色：绿=较低，黄=一般，红=较高
        let latest = visible[visible.count - 1]
        let dot = UIBezierPath(ovalIn: CGRect(x: pts[pts.count - 1].x - 3.6, y: pts[pts.count - 1].y - 3.6,
                                              width: 7.2, height: 7.2))
        color(for: latest).setFill()
        dot.fill()
    }
}

// MARK: - 图传设置页（截图 2 布局；下方改为真实图传延迟波段图）

final class RelaySettingsPageView: UIView {
    private let modeTitle = makeLabel("信道模式", size: 16, color: .white)
    private let autoButton = UIButton(type: .system)
    private let customButton = UIButton(type: .system)
    private let div1 = UIView()
    private let latencyValue = makeLabel("当前延迟 N/A", size: 12.5, color: SettingsStyle.softWhite)
    private let noiseTitle = UILabel()
    private let dbmLabel = UILabel()
    private let noiseChart = LatencyWaveChartView(frame: .zero)
    private var yTicks: [UILabel] = []
    private var xTicks: [UILabel] = []
    private let legendBars: [UIView] = [UIView(), UIView(), UIView()]
    private let legendLabels: [UILabel] = [
        makeLabel("当前延迟", size: 12.5, color: .white),
        makeLabel("延迟较低 <100ms", size: 12.5, color: .white),
        makeLabel("延迟较高 >200ms", size: 12.5, color: .white),
    ]
    private let div2 = UIView()
    private var targets: [ClosureTarget] = []

    var onModeUnavailable: ((String) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true

        addSubview(modeTitle)
        for b in [autoButton, customButton] {
            b.backgroundColor = .clear
            b.layer.borderWidth = 1
            b.layer.cornerRadius = 5
            b.addTarget(self, action: #selector(modeTapped(_:)), for: .touchUpInside)
            addSubview(b)
        }
        div1.backgroundColor = SettingsStyle.divider
        addSubview(div1)

        latencyValue.textAlignment = .right
        addSubview(latencyValue)

        noiseTitle.numberOfLines = 2
        noiseTitle.textAlignment = .center
        noiseTitle.textColor = .white
        noiseTitle.text = "延\n迟"
        addSubview(noiseTitle)

        dbmLabel.text = "(ms)"
        dbmLabel.textColor = .white
        dbmLabel.textAlignment = .center
        addSubview(dbmLabel)

        addSubview(noiseChart)

        for t in ["240", "180", "120", "60", "0"] {
            let l = makeLabel(t, size: 12.5, color: .white)
            l.textAlignment = .right
            yTicks.append(l)
            addSubview(l)
        }
        for t in ["-24s", "-20s", "-16s", "-12s", "-8s", "-4s", "现在"] {
            let l = makeLabel(t, size: 10.5, color: .white)
            l.textAlignment = .center
            xTicks.append(l)
            addSubview(l)
        }

        let colors: [UIColor] = [SettingsStyle.blue,
                                 UIColor(red: 0.45, green: 0.90, blue: 0.20, alpha: 1),
                                 UIColor(red: 0.92, green: 0.24, blue: 0.23, alpha: 1)]
        for (i, bar) in legendBars.enumerated() {
            bar.backgroundColor = colors[i]
            addSubview(bar)
            addSubview(legendLabels[i])
        }
        div2.backgroundColor = SettingsStyle.divider
        addSubview(div2)
        setSelected(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 每秒刷新：读取 VideoReceiver 按真实收帧耗时统计的延迟，不填任何模拟信道数据
    func refresh(video: VideoReceiver) {
        let receiving = video.isReceiving
        noiseChart.samples = Array(video.latencyHistory.suffix(24))
        noiseChart.isReceiving = receiving
        if receiving, let ms = video.latencyMs {
            latencyValue.text = String(format: "当前延迟 %.0f ms", ms)
            let c: UIColor
            if ms < 100 {
                c = UIColor(red: 0.45, green: 0.90, blue: 0.20, alpha: 1)
            } else if ms <= 200 {
                c = UIColor(red: 1.0, green: 0.80, blue: 0.0, alpha: 1)
            } else {
                c = UIColor(red: 0.92, green: 0.24, blue: 0.23, alpha: 1)
            }
            latencyValue.textColor = c
        } else {
            latencyValue.text = "当前延迟 N/A"
            latencyValue.textColor = SettingsStyle.softWhite
        }
    }

    private func setSelected(_ custom: Bool) {
        let sel = SettingsStyle.blue
        let white = UIColor.white
        autoButton.setTitle("自动选择", for: .normal)
        customButton.setTitle("自定义", for: .normal)
        autoButton.setTitleColor(custom ? white : sel, for: .normal)
        customButton.setTitleColor(custom ? sel : white, for: .normal)
        autoButton.layer.borderColor = (custom ? white : sel).cgColor
        customButton.layer.borderColor = (custom ? sel : white).cgColor
        autoButton.tag = custom ? 0 : 1 // 1 = selected
        customButton.tag = custom ? 1 : 0
    }

    @objc private func modeTapped(_ sender: UIButton) {
        SoundFX.shared.click()
        let name = (sender === autoButton) ? "自动选择" : "自定义"
        // FYD 图传只提供视频流，没有信道切换指令 -> 如实提示，不做假切换
        setSelected(false)
        onModeUnavailable?(name)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let s = max(0.1, bounds.height / 375.0)
        let w = bounds.width
        let padL = 20 * s

        modeTitle.font = Theme.text(16 * s, .regular)
        modeTitle.frame = CGRect(x: padL, y: 69 * s, width: 220 * s, height: 28 * s)

        let bw = 69.5 * s
        let bh = 29.5 * s
        let by = 68 * s
        let right = w - 36 * s
        customButton.titleLabel?.font = Theme.text(13 * s, .regular)
        autoButton.titleLabel?.font = Theme.text(13 * s, .regular)
        customButton.layer.cornerRadius = 5 * s
        autoButton.layer.cornerRadius = 5 * s
        customButton.frame = CGRect(x: right - bw, y: by, width: bw, height: bh)
        autoButton.frame = CGRect(x: right - bw * 2 - 20.5 * s, y: by, width: bw, height: bh)

        div1.frame = CGRect(x: padL, y: 111.5 * s, width: w - padL - 22 * s, height: 1)

        latencyValue.font = Theme.text(12.5 * s, .regular)
        latencyValue.frame = CGRect(x: w - 22 * s - 210 * s, y: 120 * s, width: 210 * s, height: 20 * s)

        noiseTitle.font = Theme.text(13 * s, .regular)
        noiseTitle.frame = CGRect(x: 12 * s, y: 136 * s, width: 22 * s, height: 44 * s)
        dbmLabel.font = Theme.text(12 * s, .regular)
        dbmLabel.transform = .identity
        dbmLabel.bounds = CGRect(x: 0, y: 0, width: 54 * s, height: 18 * s)
        dbmLabel.center = CGPoint(x: 23 * s, y: 199 * s)
        dbmLabel.transform = CGAffineTransform(rotationAngle: -CGFloat.pi / 2)
        noiseChart.frame = CGRect(x: 95 * s, y: 148 * s, width: 317.5 * s, height: 72 * s)

        let tickYs: [CGFloat] = [148, 166.5, 184, 202, 220]
        for (i, l) in yTicks.enumerated() {
            l.font = Theme.text(12.5 * s, .regular)
            l.frame = CGRect(x: 38 * s, y: (tickYs[i] - 8) * s, width: 38 * s, height: 16 * s)
        }
        let startX: CGFloat = 99
        let endX: CGFloat = 404
        let stepX: CGFloat = xTicks.count > 1 ? (endX - startX) / CGFloat(xTicks.count - 1) : 0
        for (i, l) in xTicks.enumerated() {
            l.font = Theme.text(10.5 * s, .regular)
            let cx = (startX + CGFloat(i) * stepX) * s
            l.frame = CGRect(x: cx - 18 * s, y: 223 * s, width: 36 * s, height: 18 * s)
        }

        let barXs: [CGFloat] = [45, 180, 319]
        let labelOffsets: [CGFloat] = [10, 10, 10]
        for i in 0..<3 {
            legendBars[i].frame = CGRect(x: barXs[i] * s, y: 258 * s, width: 1.6 * s, height: 7.5 * s)
            legendLabels[i].font = Theme.text(11.5 * s, .regular)
            legendLabels[i].frame = CGRect(x: (barXs[i] + labelOffsets[i]) * s, y: 254 * s, width: 140 * s, height: 18 * s)
        }
        div2.frame = CGRect(x: padL, y: 297 * s, width: w - padL - 22 * s, height: 1)
    }
}

// MARK: - 智能电池设置页（截图 3）

final class BatterySettingsPageView: UIView {
    private var cellBoxes: [UIView] = []
    private var cellLabels: [UILabel] = []
    private let vCaption = makeLabel("电压", size: 14, color: SettingsStyle.softWhite)
    private let tCaption = makeLabel("温度", size: 14, color: SettingsStyle.softWhite)
    private let vValue = makeLabel("N/A", size: 16, color: .white)
    private let tValue = makeLabel("N/A", size: 16, color: .white)
    private let vLine = UIView()
    private let div1 = UIView()
    private let severeTitle = makeLabel("严重低电量警报", size: 16, color: .white)
    private let severeSlider = UISlider()
    private let severeValue = makeLabel("N/A", size: 16, color: .white)
    private let div2 = UIView()
    private let lowTitle = makeLabel("低电量警报", size: 16, color: .white)
    private let lowSlider = UISlider()
    private let lowValue = makeLabel("N/A", size: 16, color: .white)
    private let div3 = UIView()
    private let rthTitle = makeLabel("低电量智能返航", size: 16, color: .white)
    private let rthSwitch = UISwitch()
    private let div4 = UIView()
    private let flightTitle = makeLabel("飞行时间", size: 16, color: .white)
    private let flightValue = makeLabel("N/A", size: 16, color: .white)
    private let div5 = UIView()
    private var targets: [ClosureTarget] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true

        for _ in 0..<4 {
            let box = UIView()
            box.backgroundColor = .clear
            box.layer.borderColor = UIColor(white: 0.55, alpha: 1).cgColor
            box.layer.borderWidth = 1
            box.layer.cornerRadius = 6
            addSubview(box)
            cellBoxes.append(box)
            let l = makeLabel("N/A", size: 13, color: .white)
            l.textAlignment = .center
            addSubview(l)
            cellLabels.append(l)
        }
        addSubview(vCaption)
        addSubview(tCaption)
        vCaption.textAlignment = .center
        tCaption.textAlignment = .center
        vValue.textAlignment = .center
        tValue.textAlignment = .center
        addSubview(vValue)
        addSubview(tValue)
        vLine.backgroundColor = SettingsStyle.divider
        addSubview(vLine)
        div1.backgroundColor = SettingsStyle.divider
        addSubview(div1)

        severeTitle.font = Theme.text(16, .regular)
        severeValue.textAlignment = .right
        severeValue.text = "N/A"
        lowTitle.font = Theme.text(16, .regular)
        lowValue.textAlignment = .right
        lowValue.text = "N/A"
        flightValue.textAlignment = .right
        addSubview(severeTitle)
        addSubview(severeSlider)
        addSubview(severeValue)
        div2.backgroundColor = SettingsStyle.divider
        addSubview(div2)
        addSubview(lowTitle)
        addSubview(lowSlider)
        addSubview(lowValue)
        div3.backgroundColor = SettingsStyle.divider
        addSubview(div3)
        addSubview(rthTitle)
        addSubview(rthSwitch)
        div4.backgroundColor = SettingsStyle.divider
        addSubview(div4)
        addSubview(flightTitle)
        addSubview(flightValue)
        div5.backgroundColor = SettingsStyle.divider
        addSubview(div5)

        for sl in [severeSlider, lowSlider] {
            sl.minimumTrackTintColor = UIColor(white: 0.23, alpha: 1)
            sl.maximumTrackTintColor = UIColor(white: 0.16, alpha: 1)
            sl.thumbTintColor = UIColor(white: 0.60, alpha: 1)
            sl.isContinuous = true
        }
        severeSlider.minimumValue = 5
        severeSlider.maximumValue = 30
        severeSlider.value = 5
        lowSlider.minimumValue = 15
        lowSlider.maximumValue = 60
        lowSlider.value = 15
        severeSlider.addTarget(self, action: #selector(severeChanged), for: .valueChanged)
        lowSlider.addTarget(self, action: #selector(lowChanged), for: .valueChanged)

        rthSwitch.onTintColor = SettingsStyle.switchGreen
        rthSwitch.isOn = Prefs.shared.smartRth
        rthSwitch.addTarget(self, action: #selector(rthChanged), for: .valueChanged)

        refresh(telemetry: Telemetry.empty)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func severeChanged() {
        let v = Int(severeSlider.value.rounded())
        Prefs.shared.severeSoc = v
        severeValue.text = "\(v)%"
    }

    @objc private func lowChanged() {
        let v = Int(lowSlider.value.rounded())
        Prefs.shared.lowSoc = v
        lowValue.text = "\(v)%"
    }

    @objc private func rthChanged() {
        SoundFX.shared.click()
        Prefs.shared.smartRth = rthSwitch.isOn
    }

    func refresh(telemetry t: Telemetry) {
        let hasBattery = (t.vbat != nil || t.soc != nil || (t.cells?.isEmpty == false))
        rthSwitch.isOn = Prefs.shared.smartRth
        if hasBattery {
            severeSlider.value = Float(Prefs.shared.severeSoc)
            lowSlider.value = Float(Prefs.shared.lowSoc)
            severeValue.text = "\(Prefs.shared.severeSoc)%"
            lowValue.text = "\(Prefs.shared.lowSoc)%"
        }
        if let v = t.vbat {
            vValue.text = String(format: "%.2fV", v)
        } else {
            vValue.text = "N/A"
        }
        if let temp = t.tempC {
            tValue.text = String(format: "%.1f℃", temp)
        } else {
            tValue.text = "N/A"
        }
        if let cells = t.cells, !cells.isEmpty {
            for i in 0..<4 {
                if i < cells.count {
                    cellLabels[i].text = String(format: "%.2fV", cells[i])
                } else {
                    cellLabels[i].text = "N/A"
                }
            }
        } else {
            for i in 0..<4 { cellLabels[i].text = "N/A" }
        }
        flightValue.text = "N/A"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let s = max(0.1, bounds.height / 375.0)
        let w = bounds.width
        let padL = 20 * s
        let padR = 22 * s
        let boxXs: [CGFloat] = [34, 96.5, 159.5, 222]
        for i in 0..<4 {
            let box = cellBoxes[i]
            box.layer.cornerRadius = 6 * s
            box.layer.borderWidth = 1
            box.frame = CGRect(x: boxXs[i] * s, y: 58.5 * s, width: 44 * s, height: 53 * s)
            let l = cellLabels[i]
            l.font = Theme.text(13 * s, .regular)
            l.frame = CGRect(x: (boxXs[i] - 10) * s, y: 118 * s, width: 64 * s, height: 18 * s)
        }

        vLine.frame = CGRect(x: 293 * s, y: 53 * s, width: 1, height: 63 * s)

        vCaption.font = Theme.text(14 * s, .regular)
        tCaption.font = Theme.text(14 * s, .regular)
        vCaption.frame = CGRect(x: w - 131 * s - 45 * s, y: 67 * s, width: 90 * s, height: 22 * s)
        tCaption.frame = CGRect(x: w - 59 * s - 45 * s, y: 67 * s, width: 90 * s, height: 22 * s)
        vValue.font = Theme.text(16 * s, .regular)
        tValue.font = Theme.text(16 * s, .regular)
        vValue.frame = CGRect(x: w - 131 * s - 50 * s, y: 96 * s, width: 100 * s, height: 22 * s)
        tValue.frame = CGRect(x: w - 59 * s - 50 * s, y: 96 * s, width: 100 * s, height: 22 * s)
        div1.frame = CGRect(x: padL, y: 142.5 * s, width: w - padL - padR, height: 1)

        let rowTitleFont = Theme.text(16 * s, .regular)
        severeTitle.font = rowTitleFont
        lowTitle.font = rowTitleFont
        rthTitle.font = rowTitleFont
        flightTitle.font = rowTitleFont
        severeValue.font = rowTitleFont
        lowValue.font = rowTitleFont
        flightValue.font = rowTitleFont

        severeTitle.frame = CGRect(x: padL, y: 155 * s, width: 190 * s, height: 30 * s)
        lowTitle.frame = CGRect(x: padL, y: 213 * s, width: 190 * s, height: 30 * s)
        rthTitle.frame = CGRect(x: padL, y: 272 * s, width: 250 * s, height: 30 * s)
        flightTitle.frame = CGRect(x: padL, y: 329 * s, width: 250 * s, height: 30 * s)

        let valueX = w - padR - 55 * s
        severeValue.frame = CGRect(x: valueX, y: 155 * s, width: 55 * s, height: 30 * s)
        lowValue.frame = CGRect(x: valueX, y: 213 * s, width: 55 * s, height: 30 * s)
        flightValue.frame = CGRect(x: valueX, y: 329 * s, width: 55 * s, height: 30 * s)

        let sliderX = padL + 202 * s
        let sliderW = max(40 * s, valueX - 15 * s - sliderX)
        severeSlider.frame = CGRect(x: sliderX, y: 155 * s, width: sliderW, height: 30 * s)
        lowSlider.frame = CGRect(x: sliderX, y: 213 * s, width: sliderW, height: 30 * s)

        rthSwitch.transform = .identity
        rthSwitch.bounds = CGRect(x: 0, y: 0, width: 51, height: 31)
        rthSwitch.center = CGPoint(x: w - 52 * s, y: 287 * s)
        rthSwitch.transform = CGAffineTransform(scaleX: 0.86 * s, y: 0.86 * s)

        div2.frame = CGRect(x: padL, y: 198 * s, width: w - padL - padR, height: 1)
        div3.frame = CGRect(x: padL, y: 256.5 * s, width: w - padL - padR, height: 1)
        div4.frame = CGRect(x: padL, y: 316 * s, width: w - padL - padR, height: 1)
        div5.frame = CGRect(x: padL, y: 375 * s, width: w - padL - padR, height: 1)
    }
}

// MARK: - 设置主面板（左侧图标栏 + 右侧内容）

/// 设置面板：左侧竖排图标 + 右侧内容面板。
/// 图传设置 / 智能电池设置 / 通用设置三页按用户给的三张 DJI Fly 截图 1:1 复刻；
/// 其余图标沿用旧的状态 / 参数 / 遥控 / 图传状态页，保证蓝牙重扫、图传地址、参数读写等真实功能还在。
final class SettingsViewController: UIViewController {

    var host: String = "192.168.1.1"
    /// 应用并连接：只回传图传地址（遥测固定蓝牙，没有端口可配）
    var onApply: ((String) -> Void)?
    var onDisconnect: (() -> Void)?
    /// 关闭当前覆盖层（FlyViewController 嵌进主界面时用；不另开窗口）
    var onClose: (() -> Void)?
    var onCameraSwitch: (() -> Void)?
    var onOpenLivePreview: (() -> Void)?

    private let telemetry = TelemetryReceiver.shared
    private let video = VideoReceiver.shared
    private let fyd = FydControl.shared
    private let prefs = Prefs.shared

    // 背景与侧栏
    private let rootGradient = CAGradientLayer()
    private let dimView = UIView()
    private let dimGradient = CAGradientLayer()
    private let railSeparator = UIView()
    private var sideButtons: [SideTabButton] = []
    // 内容
    private let contentHost = UIView()
    private let titleLabel = makeLabel("通用设置", size: 15.5, weight: .bold, color: .white)
    private let closeButton = UIButton(type: .system)
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private var pageView: UIView?
    private var generalPage: GeneralSettingsPageView?
    private var relayPage: RelaySettingsPageView?
    private var batteryPage: BatterySettingsPageView?

    private var currentTab = 6  // 默认打开「通用设置」（截图 1）
    private let tabTitles = ["状态", "飞控参数", "遥控器", "图传设置", "智能电池设置", "图传状态", "通用设置"]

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
        view.backgroundColor = .clear
        view.isOpaque = false

        // 右侧图标栏 + 内容面板保持近黑不透明；左侧 154pt 让主界面图传画面透出来并压暗
        rootGradient.colors = [UIColor.black.cgColor, UIColor(white: 0.075, alpha: 1).cgColor]
        rootGradient.startPoint = CGPoint(x: 0.5, y: 0)
        rootGradient.endPoint = CGPoint(x: 0.5, y: 1)
        view.layer.addSublayer(rootGradient)

        dimView.isUserInteractionEnabled = false
        dimView.backgroundColor = .clear
        dimGradient.colors = [UIColor.black.withAlphaComponent(0.72).cgColor,
                              UIColor.black.withAlphaComponent(0.45).cgColor]
        dimGradient.startPoint = CGPoint(x: 0.5, y: 0)
        dimGradient.endPoint = CGPoint(x: 0.5, y: 1)
        dimView.layer.addSublayer(dimGradient)
        view.addSubview(dimView)

        railSeparator.backgroundColor = UIColor(white: 0.27, alpha: 1)
        view.addSubview(railSeparator)

        let icons: [String?] = [
            "fpv_topbar_mode_nor",
            "fpv_topbar_visual_nor",
            "fpv_topbar_remote_nor",
            "fpv_topbar_hd_nor",
            "fpv_topbar_battery_nor",
            "fmd_camera_icon",
            nil
        ]
        for i in 0..<7 {
            let b = SideTabButton(iconName: icons[i], dotsMode: (i == 6))
            b.tag = i
            b.addTarget(self, action: #selector(tabTapped(_:)), for: .touchUpInside)
            view.addSubview(b)
            sideButtons.append(b)
        }

        contentHost.backgroundColor = .clear
        contentHost.clipsToBounds = true
        view.addSubview(contentHost)

        titleLabel.textAlignment = .center
        titleLabel.font = Theme.text(15.5, .bold)
        view.addSubview(titleLabel)

        if #available(iOS 13.0, *) {
            let cfg = UIImage.SymbolConfiguration(pointSize: 21, weight: .regular)
            closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: cfg), for: .normal)
        } else {
            closeButton.setTitle("✕", for: .normal)
            closeButton.titleLabel?.font = Theme.text(20, .regular)
        }
        closeButton.tintColor = SettingsStyle.iconDim
        closeButton.setTitleColor(SettingsStyle.iconDim, for: .normal)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(closeButton)

        scroll.alwaysBounceVertical = true
        scroll.showsVerticalScrollIndicator = false
        contentHost.addSubview(scroll)
        stack.axis = .vertical
        stack.spacing = 10
        stack.alignment = .fill
        scroll.addSubview(stack)

        updateSideSelection()
        rebuildPage()

        timer = Timer.scheduledTimer(timeInterval: 1.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)

        video.$bitrateHistory
            .receive(on: DispatchQueue.main)
            .sink { [weak self] h in self?.chart?.history = h }
            .store(in: &bag)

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

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        let w = bounds.width
        let h = bounds.height
        let s = max(0.1, h / 375.0)
        let safeTop = view.safeAreaInsets.top

        let leftW = min(w * 0.45, 154 * s)
        let railW = 50 * s
        let contentX = leftW + railW + 1
        let contentW = w - contentX

        rootGradient.frame = CGRect(x: leftW, y: 0, width: w - leftW, height: h)
        dimView.frame = CGRect(x: 0, y: 0, width: leftW, height: h)
        dimGradient.frame = dimView.bounds
        railSeparator.frame = CGRect(x: contentX - 1, y: 0, width: 1, height: h)

        // 侧栏图标中心（按截图 667×375 测得，按高度缩放）
        let iconCenters: [CGFloat] = [26.75, 80.25, 133.75, 187.5, 241.25, 294.5, 348.75]
        for (i, b) in sideButtons.enumerated() {
            let bh: CGFloat = 36 * s
            b.frame = CGRect(x: leftW, y: iconCenters[i] * s - bh / 2, width: railW, height: bh)
        }

        let titleH = 24 * s
        titleLabel.font = Theme.text(15.5 * s, .bold)
        titleLabel.frame = CGRect(x: contentX, y: safeTop + 10 * s, width: contentW, height: titleH)
        let closeSide: CGFloat = 44 * s
        closeButton.frame = CGRect(x: w - 23 * s - closeSide / 2, y: safeTop + 21 * s - closeSide / 2, width: closeSide, height: closeSide)

        contentHost.frame = CGRect(x: contentX, y: 0, width: contentW, height: h)
        if let pv = pageView {
            pv.frame = contentHost.bounds
        }
        scroll.frame = contentHost.bounds
        if pageView == nil {
            let innerW = max(100, contentW - 40 * s)
            let scrollTop = safeTop + 46 * s
            let fit = stack.systemLayoutSizeFitting(CGSize(width: innerW, height: 0),
                                                    withHorizontalFittingPriority: .required,
                                                    verticalFittingPriority: .fittingSizeLevel)
            stack.frame = CGRect(x: 20 * s, y: scrollTop + 8 * s, width: innerW, height: fit.height)
            scroll.contentSize = CGSize(width: contentW, height: scrollTop + fit.height + 40 * s)
        }
    }

    @objc private func closeTapped() {
        SoundFX.shared.click()
        finishAndClose()
    }

    private func finishAndClose() {
        if let close = onClose {
            close()
        } else {
            dismiss(animated: true, completion: nil)
        }
    }

    @objc private func tabTapped(_ sender: SideTabButton) {
        guard currentTab != sender.tag else { return }
        SoundFX.shared.click()
        currentTab = sender.tag
        updateSideSelection()
        rebuildPage()
    }

    private func updateSideSelection() {
        for b in sideButtons {
            b.isSelected = (b.tag == currentTab)
        }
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
        bleStatusLabel = nil

        pageView?.removeFromSuperview()
        pageView = nil
        generalPage = nil
        relayPage = nil
        batteryPage = nil

        titleLabel.text = tabTitles[currentTab]

        switch currentTab {
        case 3:
            let p = RelaySettingsPageView(frame: .zero)
            p.onModeUnavailable = { [weak self] name in
                self?.showInfoAlert(title: "图传信道", message: "当前 FYD 图传只提供视频流，没有信道切换接口，「\(name)」无法实际生效。下方显示的是按真实收帧耗时实测的图传延迟波形，不再使用模拟信道数据。")
            }
            relayPage = p
            setPageView(p)
        case 4:
            let p = BatterySettingsPageView(frame: .zero)
            batteryPage = p
            setPageView(p)
        case 6:
            let p = GeneralSettingsPageView(frame: .zero)
            p.onLivePlatformTap = { [weak self] in
                self?.showInfoAlert(title: "视频直播", message: "当前 FYD 固件没有直播推流接口，暂不支持选择直播平台。")
            }
            generalPage = p
            setPageView(p)
        case 0:
            buildStatusPage()
        case 1:
            buildParamPage()
        case 2:
            buildRCPage()
        default:
            buildVideoPage()
        }

        scroll.isHidden = (pageView != nil)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        refreshLive()
    }

    private func setPageView(_ v: UIView) {
        pageView = v
        contentHost.addSubview(v)
        v.frame = contentHost.bounds
        contentHost.bringSubviewToFront(v)
    }

    private func showInfoAlert(title: String, message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default, handler: nil))
        present(a, animated: true, completion: nil)
    }

    // MARK: - 旧页行组件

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

    // MARK: - 状态页（含蓝牙重扫 / 图传地址）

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

        stack.addArrangedSubview(sectionTitle("蓝牙遥测"))
        let bleStatus = makeLabel(telemetry.statusText, size: 11, weight: .medium, color: UIColor.white.withAlphaComponent(0.7))
        bleStatusLabel = bleStatus
        let rescan = actionButton("重新扫描蓝牙") {
            SoundFX.shared.click()
            TelemetryReceiver.shared.restartBLE()
        }
        let openPerm = actionButton("打开系统设置（蓝牙 / 扫描周边设备权限）", color: Theme.yellow) {
            SoundFX.shared.click()
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
        }
        stack.addArrangedSubview(card([
            makeLabel("遥测固定走蓝牙 BLE 扫描并连接 ESP32（旧固件 ESP32-FC-TELEM / 新 MSP 开发板 ESP32-FC-BT）。", size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.85)),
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
            self.finishAndClose()
        }
        let off = actionButton("断开连接", color: Theme.red) { [weak self] in
            SoundFX.shared.disconnect()
            self?.onDisconnect?()
            self?.finishAndClose()
        }
        stack.addArrangedSubview(card([apply, off]))
    }

    // MARK: - 参数页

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

    // MARK: - 遥控器页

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

    // MARK: - 图传状态页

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

        let camBtn = actionButton("切换前后镜头（FYD）") { [weak self] in
            SoundFX.shared.click()
            self?.onCameraSwitch?()
        }
        let liveBtn = actionButton("实时预览（全屏）") { [weak self] in
            guard let self = self else { return }
            SoundFX.shared.click()
            self.finishAndClose()
            self.onOpenLivePreview?()
        }
        stack.addArrangedSubview(card([camBtn, liveBtn]))
        stack.addArrangedSubview(hint("图传固定用自研 FYD，不提供任何相机设置/图传指令：手机 WiFi 连图传热点（默认 192.168.1.1）自动收画面，快门把当前画面截图存手机相册。"))
    }

    // MARK: - 实时刷新

    @objc private func tick() {
        refreshLive()
    }

    private func refreshLive() {
        let t = telemetry.telemetry

        generalPage?.refresh()
        relayPage?.refresh(video: video)
        batteryPage?.refresh(telemetry: t)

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
