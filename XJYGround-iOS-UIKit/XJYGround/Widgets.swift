import UIKit

// MARK: - 小工具

func makeLabel(_ text: String = "",
               size: CGFloat = 12,
               weight: UIFont.Weight = .regular,
               color: UIColor = .white,
               mono: Bool = false) -> UILabel {
    let l = UILabel()
    l.text = text
    l.textColor = color
    l.font = mono ? Theme.mono(size, weight) : Theme.text(size, weight)
    return l
}

/// 半透明胶囊按钮（DJI GO 风格）
final class GlassButton: UIButton {

    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
    private let iconView = UIImageView()
    private let titleLbl = UILabel()

    init(iconName: String?, title: String?, size: CGFloat = 36, tint: UIColor = .white) {
        super.init(frame: .zero)
        backgroundColor = UIColor.white.withAlphaComponent(0.10)
        layer.cornerRadius = size / 2
        clipsToBounds = true

        blur.isUserInteractionEnabled = false
        blur.frame = bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(blur)

        if let n = iconName, let img = AssetLoader.templateImage(n) {
            iconView.image = img
            iconView.tintColor = tint
            iconView.contentMode = .scaleAspectFit
            addSubview(iconView)
        }

        if let t = title {
            titleLbl.text = t
            titleLbl.textColor = tint
            titleLbl.font = Theme.text(11, .semibold)
            titleLbl.textAlignment = .center
            addSubview(titleLbl)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setTint(_ color: UIColor) {
        iconView.tintColor = color
        titleLbl.textColor = color
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let s = bounds.width
        if iconView.image != nil {
            let side = s * 0.52
            iconView.frame = CGRect(x: (s - side) / 2, y: (bounds.height - side) / 2 - (hasTitle ? 4 : 0), width: side, height: side)
            titleLbl.frame = CGRect(x: 0, y: bounds.height - 14, width: s, height: 12)
        } else {
            titleLbl.frame = bounds
        }
    }

    private var hasTitle: Bool { return titleLbl.text != nil }
}

// MARK: - 垂直刻度带（高度 / 速度）

/// 中间固定指针，刻度随数值滚动。没有数据时显示「--」
final class TapeView: UIView {

    var caption: String = "" { didSet { setNeedsDisplay() } }
    var unit: String = "m" { didSet { setNeedsDisplay() } }
    var stepSpan: Double = 20       // 整个刻度带覆盖的数值跨度
    var value: Double? { didSet { setNeedsDisplay() } }
    var valueColor: UIColor = .white

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let w = bounds.width
        let h = bounds.height

        // 底
        let path = UIBezierPath(roundedRect: bounds, cornerRadius: 8)
        UIColor.black.withAlphaComponent(0.35).setFill()
        path.fill()

        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(1)

        let midY = h / 2
        let pixelsPerUnit = Double(h) / stepSpan
        let tickStep = stepSpan / 6

        let maxTick = 4
        for i in (-maxTick)...maxTick where i != 0 {
            let y = CGFloat(midY + CGFloat(Double(i) * tickStep * pixelsPerUnit))
            if y < 6 || y > h - 6 { continue }
            let long = (i % 2 == 0)
            let len: CGFloat = long ? 12 : 7
            ctx.move(to: CGPoint(x: w - 4, y: y))
            ctx.addLine(to: CGPoint(x: w - 4 - len, y: y))
            ctx.strokePath()

            if long, let v = value {
                let tickValue = v + Double(i) * tickStep
                let s = String(format: "%.0f", tickValue)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: Theme.mono(9, .regular),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.55),
                ]
                let size = (s as NSString).size(withAttributes: attrs)
                (s as NSString).draw(at: CGPoint(x: w - 6 - len - size.width, y: y - size.height / 2), withAttributes: attrs)
            }
        }

        // 中心指针
        ctx.setFillColor(Theme.green.cgColor)
        let tri = UIBezierPath()
        tri.move(to: CGPoint(x: w - 1, y: midY))
        tri.addLine(to: CGPoint(x: w - 9, y: midY - 5))
        tri.addLine(to: CGPoint(x: w - 9, y: midY + 5))
        tri.close()
        tri.fill()

        // 数值
        let big = value == nil ? "--" : String(format: "%.1f", value!)
        let valueAttrs: [NSAttributedString.Key: Any] = [
            .font: Theme.mono(20, .bold),
            .foregroundColor: value == nil ? UIColor.white.withAlphaComponent(0.35) : valueColor,
        ]
        let vsize = (big as NSString).size(withAttributes: valueAttrs)
        (big as NSString).draw(at: CGPoint(x: 8, y: midY - vsize.height / 2), withAttributes: valueAttrs)

        // 单位 + 标题
        let unitAttrs: [NSAttributedString.Key: Any] = [
            .font: Theme.text(9, .semibold),
            .foregroundColor: UIColor.white.withAlphaComponent(0.55),
        ]
        (unit as NSString).draw(at: CGPoint(x: 8, y: midY + vsize.height / 2 - 2), withAttributes: unitAttrs)
        (caption as NSString).draw(at: CGPoint(x: 8, y: 6), withAttributes: unitAttrs)
    }
}

// MARK: - 滑动确认（起飞 / 返航）

final class SlideConfirmControl: UIControl {

    var title: String = "滑动起飞" { didSet { titleLbl.text = title } }
    var tint: UIColor = Theme.green { didSet { knob.backgroundColor = tint } }
    var knobIconName: String? {
        didSet {
            knobIcon.image = knobIconName == nil ? nil : AssetLoader.templateImage(knobIconName!)
        }
    }

    private let track = UIView()
    private let knob = UIView()
    private let titleLbl = UILabel()
    private let knobIcon = UIImageView()
    private var dragging = false
    private let inset: CGFloat = 4

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        track.backgroundColor = UIColor.black.withAlphaComponent(0.42)
        track.layer.cornerRadius = 26
        track.layer.borderWidth = 1
        track.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        addSubview(track)

        titleLbl.text = title
        titleLbl.textColor = UIColor.white.withAlphaComponent(0.85)
        titleLbl.font = Theme.text(14, .semibold)
        titleLbl.textAlignment = .center
        addSubview(titleLbl)

        knob.backgroundColor = tint
        knob.layer.cornerRadius = 22
        addSubview(knob)

        knobIcon.tintColor = .black
        knobIcon.contentMode = .scaleAspectFit
        knob.addSubview(knobIcon)

        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        track.frame = bounds
        track.layer.cornerRadius = bounds.height / 2
        let d = bounds.height - inset * 2
        knob.layer.cornerRadius = d / 2
        if !dragging { knob.frame = CGRect(x: inset, y: inset, width: d, height: d) }
        knobIcon.frame = knob.bounds.insetBy(dx: d * 0.28, dy: d * 0.28)
        titleLbl.frame = CGRect(x: d, y: 0, width: bounds.width - d * 1.6, height: bounds.height)
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard isEnabled else { return }
        let d = bounds.height - inset * 2
        let maxX = bounds.width - inset - d
        switch g.state {
        case .began:
            dragging = true
            alpha = 0.95
        case .changed:
            var x = knob.frame.minX + g.translation(in: self).x
            g.setTranslation(.zero, in: self)
            x = min(max(x, inset), maxX)
            knob.frame.origin.x = x
            titleLbl.alpha = 1 - (x - inset) / max(1, maxX - inset)
        case .ended, .cancelled:
            dragging = false
            let ratio = (knob.frame.minX - inset) / max(1, maxX - inset)
            alpha = 1
            UIView.animate(withDuration: 0.18) {
                self.knob.frame.origin.x = self.inset
                self.titleLbl.alpha = 1
            }
            if ratio > 0.72 {
                sendActions(for: .primaryActionTriggered)
            }
        default:
            break
        }
    }

    override var isEnabled: Bool {
        didSet {
            alpha = isEnabled ? 1 : 0.4
        }
    }
}

// MARK: - 码率历史柱状图

final class BitrateChartView: UIView {

    var history: [Int] = [] { didSet { setNeedsDisplay() } }
    var maxKbps: Int = 2000

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let w = bounds.width
        let h = bounds.height
        UIColor.black.withAlphaComponent(0.25).setFill()
        UIBezierPath(roundedRect: bounds, cornerRadius: 8).fill()

        let left: CGFloat = 6
        let right = w - 6
        let top: CGFloat = 14
        let bottom = h - 14

        // 网格
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.10).cgColor)
        ctx.setLineWidth(1)
        for i in 0...4 {
            let y = top + (bottom - top) * CGFloat(i) / 4
            ctx.move(to: CGPoint(x: left, y: y))
            ctx.addLine(to: CGPoint(x: right, y: y))
        }
        ctx.strokePath()

        var peak = 200
        for v in history { peak = max(peak, v) }
        let maxV = Double(max(peak, maxKbps / 8))

        let n = 30
        let slot = (right - left) / CGFloat(n)
        let shown = Array(history.suffix(n))
        let offset = n - shown.count
        ctx.setFillColor(Theme.green.withAlphaComponent(0.85).cgColor)
        for (i, v) in shown.enumerated() {
            let barH = CGFloat(Double(v) / maxV) * (bottom - top)
            let x = left + CGFloat(offset + i) * slot
            ctx.fill(CGRect(x: x + 1, y: bottom - barH, width: max(1, slot - 2), height: barH))
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: Theme.mono(9, .regular),
            .foregroundColor: UIColor.white.withAlphaComponent(0.55),
        ]
        ("\(Int(maxV))k" as NSString).draw(at: CGPoint(x: left, y: 2), withAttributes: attrs)
        ("0" as NSString).draw(at: CGPoint(x: left, y: bottom - 2), withAttributes: attrs)
    }
}

// MARK: - DJI Fly 风格：顶栏斜切状态牌

/// 顶栏左侧的斜切状态牌（左边斜切、右边竖直的平行四边形，灰白渐变底 + 白色粗体字）
/// 只显示真实遥测状态：设备未连接 / 未定位 / 可以起飞 / 飞行中
final class SlantStatusControl: UIControl {

    var font: UIFont = Theme.text(15, .bold) {
        didSet { titleLbl.font = font }
    }
    var text: String { return titleLbl.text ?? "" }

    private let grad = CAGradientLayer()
    private let maskShape = CAShapeLayer()
    private let titleLbl = UILabel()
    private let slant: CGFloat = 15

    override init(frame: CGRect) {
        super.init(frame: frame)
        grad.colors = [UIColor(white: 0.60, alpha: 0.97).cgColor,
                       UIColor(white: 0.32, alpha: 0.97).cgColor]
        grad.startPoint = CGPoint(x: 0, y: 0.5)
        grad.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(grad)
        maskShape.fillColor = UIColor.black.cgColor
        grad.mask = maskShape

        titleLbl.text = "设备未连接"
        titleLbl.textColor = .white
        titleLbl.font = font
        titleLbl.textAlignment = .left
        titleLbl.lineBreakMode = .byClipping
        addSubview(titleLbl)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(_ t: String, color: UIColor = .white) {
        titleLbl.text = t
        titleLbl.textColor = color
    }

    /// 按当前文字算这块斜切牌需要的宽度
    var intrinsicWidth: CGFloat {
        let w = ((titleLbl.text ?? "") as NSString).size(withAttributes: [.font: font]).width
        return ceil(w) + slant + 24
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        grad.frame = b
        let p = UIBezierPath()
        p.move(to: CGPoint(x: slant, y: 0))
        p.addLine(to: CGPoint(x: b.width, y: 0))
        p.addLine(to: CGPoint(x: b.width, y: b.height))
        p.addLine(to: CGPoint(x: 0, y: b.height))
        p.close()
        maskShape.frame = CGRect(origin: .zero, size: b.size)
        maskShape.path = p.cgPath
        titleLbl.frame = CGRect(x: slant + 7, y: 0, width: b.width - slant - 14, height: b.height)
    }
}

// MARK: - DJI Fly 风格：右侧竖排数码变焦滑杆

/// 白色小点刻度 + 蓝色圆点手柄；拖动时连续变焦（1X~4X），松手吸附到 1X / 2X / 4X。
/// 只做「软件中心裁切」，不改相机（FYD 没有变焦指令，见 FYD图传协议分析.md 第 149 行）。
final class ZoomRailControl: UIControl {

    let stops: [CGFloat] = [1, 2, 4]
    var value: CGFloat = 1 {
        didSet { setNeedsDisplay() }
    }
    /// 拖动中每次变化都回调
    var onChange: ((CGFloat) -> Void)?
    /// 松手吸附后回调
    var onCommit: ((CGFloat) -> Void)?

    private let padTop: CGFloat = 14
    private let padBottom: CGFloat = 14
    private var dragging = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentMode = .redraw
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var lo: CGFloat { return stops.first ?? 1 }
    private var hi: CGFloat { return stops.last ?? 4 }

    private func yFor(_ v: CGFloat) -> CGFloat {
        let top = padTop
        let bottom = bounds.height - padBottom
        let t = hi > lo ? min(1, max(0, (v - lo) / (hi - lo))) : 0
        return bottom - t * (bottom - top)
    }

    private func valueFor(y: CGFloat) -> CGFloat {
        let top = padTop
        let bottom = bounds.height - padBottom
        guard bottom > top else { return lo }
        let t = min(1, max(0, (bottom - y) / (bottom - top)))
        return lo + t * (hi - lo)
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began, .changed:
            dragging = true
            let v = valueFor(y: p.y)
            value = v
            onChange?(v)
        case .ended, .cancelled:
            dragging = false
            var best = stops.first ?? 1
            var bestD = CGFloat.greatestFiniteMagnitude
            for s in stops {
                let d = abs(s - value)
                if d < bestD { bestD = d; best = s }
            }
            value = best
            onCommit?(best)
        default:
            break
        }
    }

    private func isStop(_ y: CGFloat) -> Bool {
        for s in stops {
            if abs(yFor(s) - y) < 1.6 { return true }
        }
        return false
    }

    private func zoomText(_ v: CGFloat) -> String {
        if abs(v - round(v)) < 0.06 { return "\(Int(round(v)))X" }
        return String(format: "%.1fX", v)
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let cx = bounds.midX
        let top = padTop
        let bottom = bounds.height - padBottom
        guard bottom > top else { return }

        // 刻度：沿竖线排的小白点（1X / 2X / 4X 三处更大更亮）
        let n = 23
        for i in 0..<n {
            let y = bottom - (bottom - top) * CGFloat(i) / CGFloat(n - 1)
            let big = isStop(y)
            let r: CGFloat = big ? 2.5 : 1.5
            let a: CGFloat = big ? 0.95 : 0.5
            ctx.setFillColor(UIColor.white.withAlphaComponent(a).cgColor)
            ctx.fillEllipse(in: CGRect(x: cx - r, y: y - r, width: r * 2, height: r * 2))
        }

        // 蓝色圆点手柄
        let hy = yFor(value)
        let hr: CGFloat = dragging ? 8.5 : 7
        ctx.setFillColor(UIColor(red: 0.16, green: 0.66, blue: 1.0, alpha: 0.26).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - hr - 4, y: hy - hr - 4, width: (hr + 4) * 2, height: (hr + 4) * 2))
        ctx.setFillColor(UIColor(red: 0.16, green: 0.66, blue: 1.0, alpha: 1.0).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - hr, y: hy - hr, width: hr * 2, height: hr * 2))

        // 当前倍数：画在手柄左边
        let txt = zoomText(value)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Theme.mono(9, .semibold),
            .foregroundColor: UIColor.white.withAlphaComponent(0.92),
        ]
        let ts = (txt as NSString).size(withAttributes: attrs)
        (txt as NSString).draw(at: CGPoint(x: cx - hr - 6 - ts.width, y: hy - ts.height / 2), withAttributes: attrs)
    }
}
