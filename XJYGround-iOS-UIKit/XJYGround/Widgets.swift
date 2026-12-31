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

// MARK: - DJI Fly 风格：顶栏斜切渐变状态牌

/// 顶栏左侧状态牌（照 DJI Fly 相机页截图）：
/// 左边斜切（顶边比底边多斜出 slant 像素）的横向渐变：左侧灰白半透明 → 向右渐隐到全透明，
/// 高度撑满整条顶栏；文字白色粗体靠左。
/// 点它看飞机状态详情。渐变铺得比文字宽很多（和截图一致），但只有文字所在区域响应点击。
final class SlantStatusControl: UIControl {

    var font: UIFont = UIFont.systemFont(ofSize: 15, weight: .medium) {
        didSet { titleLbl.font = font; setNeedsLayout() }
    }
    var text: String { return titleLbl.text ?? "" }

    private let grad = CAGradientLayer()
    private let maskShape = CAShapeLayer()
    private let titleLbl = UILabel()
    private let slant: CGFloat = 10          // 以 667 宽基准：顶边比底边向右斜 10pt

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        grad.colors = [UIColor(white: 1, alpha: 0.47).cgColor,
                       UIColor(white: 1, alpha: 0.17).cgColor,
                       UIColor(white: 1, alpha: 0.0).cgColor]
        grad.locations = [0.0, 0.42, 1.0]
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

    /// 设置状态牌文字与底色；background 传 nil 时保持原来的半透明白灰渐变（未连接）
    func set(_ t: String, color: UIColor = .white, background: UIColor? = nil) {
        titleLbl.text = t
        titleLbl.textColor = color
        if let bg = background {
            grad.colors = [bg.withAlphaComponent(0.95).cgColor,
                           bg.withAlphaComponent(0.72).cgColor,
                           bg.withAlphaComponent(0.0).cgColor]
        } else {
            grad.colors = [UIColor(white: 1, alpha: 0.47).cgColor,
                           UIColor(white: 1, alpha: 0.17).cgColor,
                           UIColor(white: 1, alpha: 0.0).cgColor]
        }
        setNeedsLayout()
    }

    /// 按当前文字算这块斜切牌需要的宽度（兼容旧调用）
    var intrinsicWidth: CGFloat {
        let w = ((titleLbl.text ?? "") as NSString).size(withAttributes: [.font: font]).width
        return ceil(w) + 110
    }

    /// 只有文字这一段可点（渐变后半段全透明，不抢右侧图标区的点击）
    private var hitMaxX: CGFloat {
        let w = ((titleLbl.text ?? "") as NSString).size(withAttributes: [.font: font]).width
        return titleLbl.frame.minX + ceil(w) + 16
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard point.x <= hitMaxX else { return nil }
        return super.hitTest(point, with: event)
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
        let lh = min(b.height, ceil(font.lineHeight) + 2)
        titleLbl.frame = CGRect(x: slant + 8.5, y: (b.height - lh) / 2, width: b.width - slant - 16, height: lh)
    }
}

// MARK: - DJI Fly 风格：右侧竖排数码变焦滑杆

/// 照截图重画：一根竖排刻度梯 —— 顶/底各一个小空心圆，中间是一排水平白短杠，
/// 蓝色圆点手柄（#23A4FA）。拖动连续变焦（1X~4X），松手吸附到 1X / 2X / 4X。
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

    private var padTB: CGFloat { return bounds.height * 0.05 }   // 上下留白：空心圆圆心在 padTB 处（160pt 高时=8）
    private var dragging = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var lo: CGFloat { return stops.first ?? 1 }
    private var hi: CGFloat { return stops.last ?? 4 }

    private func yFor(_ v: CGFloat) -> CGFloat {
        let top = padTB
        let bottom = bounds.height - padTB
        let t = hi > lo ? min(1, max(0, (v - lo) / (hi - lo))) : 0
        return bottom - t * (bottom - top)
    }

    private func valueFor(y: CGFloat) -> CGFloat {
        let top = padTB
        let bottom = bounds.height - padTB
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

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let cx = bounds.midX
        let topC = padTB
        let botC = bounds.height - padTB
        guard botC > topC + 4 else { return }
        let unit = max(0.7, bounds.width / 30)      // 随控件尺寸微调线宽

        // 刻度短横杠：顶圆下方 ~ 底圆上方之间均布 13 根
        let tickW: CGFloat = 5.2 * unit
        let tickH: CGFloat = 1.7 * unit
        let first = topC + (botC - topC) * 0.075
        let last = botC - (botC - topC) * 0.09
        let n = 13
        ctx.setFillColor(UIColor.white.withAlphaComponent(0.92).cgColor)
        for i in 0..<n {
            let y = first + (last - first) * CGFloat(i) / CGFloat(n - 1)
            let r = CGRect(x: cx - tickW / 2, y: y - tickH / 2, width: tickW, height: tickH)
            ctx.addPath(UIBezierPath(roundedRect: r, cornerRadius: tickH / 2).cgPath)
            ctx.fillPath()
        }

        // 顶部 / 底部空心小圆
        let rr: CGFloat = 3.1 * unit
        ctx.setStrokeColor(UIColor.white.cgColor)
        ctx.setLineWidth(1.55 * unit)
        for cy in [topC, botC] {
            ctx.strokeEllipse(in: CGRect(x: cx - rr, y: cy - rr, width: rr * 2, height: rr * 2))
        }

        // 蓝色圆点手柄
        let hy = yFor(value)
        let hr: CGFloat = 5.4 * unit
        let knob = UIColor(red: 35.0 / 255.0, green: 164.0 / 255.0, blue: 250.0 / 255.0, alpha: 1.0)
        ctx.setFillColor(knob.cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - hr, y: hy - hr, width: hr * 2, height: hr * 2))
    }
}

// MARK: - 底部遥测专用「N/A」字体（照截图的几何空心感：N + 细斜杠 + 无横杠 Λ 形 A）

/// 有真实值时画普通无衬线数字/单位；没有值时画截图同款特殊造型的「N/A」。
final class NAValueView: UIView {

    /// nil / 空串 / "N/A" → 画特殊造型 N/A；其余 → 画普通文字
    var value: String? = nil {
        didSet { if value != oldValue { setNeedsDisplay() } }
    }
    var textColor: UIColor = .white

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let w = bounds.width
        let h = bounds.height
        guard w > 2, h > 2 else { return }

        let shown = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !shown.isEmpty && shown.uppercased() != "N/A" {
            let font = UIFont.systemFont(ofSize: h * 0.72, weight: .regular)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor
            ]
            let size = (shown as NSString).size(withAttributes: attrs)
            var fs = font
            if size.width > w {
                let scaled = h * 0.72 * max(0.4, w / size.width)
                fs = UIFont.systemFont(ofSize: scaled, weight: .regular)
            }
            let a2: [NSAttributedString.Key: Any] = [.font: fs, .foregroundColor: textColor]
            let s2 = (shown as NSString).size(withAttributes: a2)
            (shown as NSString).draw(at: CGPoint(x: 0, y: (h - s2.height) / 2), withAttributes: a2)
            return
        }

        // 画截图同款拉宽几何 N/A：主高 H（不含 / 的下伸 0.10H），总宽 3.52H
        // 结构（按截图像素比例）：N 宽 1.33H，斜杠细线，A 是无横杠的 Λ，斜杠略低于基线
        let H = h / 1.10
        let topY: CGFloat = 0
        let baseY = H
        let sw = H * 0.20
        let nW = H * 1.33
        let aApexX = H * 2.78
        let aLeftX = H * 2.12
        let aRightX = H * 3.42

        ctx.saveGState()
        ctx.setStrokeColor(textColor.cgColor)
        ctx.setLineCap(.butt)
        ctx.setLineJoin(.miter)
        ctx.setMiterLimit(8)

        // N：左竖 + 斜线 + 右竖
        ctx.setLineWidth(sw)
        ctx.move(to: CGPoint(x: sw * 0.5, y: baseY))
        ctx.addLine(to: CGPoint(x: sw * 0.5, y: topY))
        ctx.addLine(to: CGPoint(x: nW - sw * 0.5, y: baseY))
        ctx.addLine(to: CGPoint(x: nW - sw * 0.5, y: topY))
        ctx.strokePath()

        // 细斜杠 /
        ctx.setLineWidth(sw * 0.65)
        ctx.move(to: CGPoint(x: H * 1.45, y: baseY + H * 0.10))
        ctx.addLine(to: CGPoint(x: H * 2.02, y: topY))
        ctx.strokePath()

        // A：没有横杠的 Λ
        ctx.setLineWidth(sw)
        ctx.move(to: CGPoint(x: aLeftX, y: baseY))
        ctx.addLine(to: CGPoint(x: aApexX, y: topY + sw * 0.12))
        ctx.addLine(to: CGPoint(x: aRightX, y: baseY))
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// MARK: - 顶栏右上角 •••（三个等距实心圆点，照截图）

final class MoreDotsButton: UIButton {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let cy = bounds.midY
        let mid = bounds.midX
        let r: CGFloat = bounds.height * 0.085
        let gap: CGFloat = bounds.height * 0.30
        ctx.setFillColor(UIColor.white.cgColor)
        for i in -1...1 {
            let cx = mid + CGFloat(i) * gap
            ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        }
    }
}

// MARK: - 小地图左上角航向圆标（白圈 + 绿/蓝双色箭头）

final class MapCompassBadge: UIView {
    var heading: Double = 0 { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isUserInteractionEnabled = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let b = bounds
        let r = min(b.width, b.height) / 2 - 0.8
        let c = CGPoint(x: b.midX, y: b.midY)
        // 底：深色半透明圆 + 白描边
        ctx.setFillColor(UIColor(white: 0.06, alpha: 0.78).cgColor)
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.92).cgColor)
        ctx.setLineWidth(max(1, r * 0.11))
        ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))

        // 箭头：上半绿色、下半蓝色（随 heading 旋转）
        ctx.saveGState()
        ctx.translateBy(x: c.x, y: c.y)
        ctx.rotate(by: CGFloat(heading * .pi / 180.0))
        let ah = r * 0.82
        let aw = r * 0.44
        // 上半（绿）
        let top = CGMutablePath()
        top.move(to: CGPoint(x: 0, y: -ah))
        top.addLine(to: CGPoint(x: aw, y: -ah * 0.05))
        top.addLine(to: CGPoint(x: -aw, y: -ah * 0.05))
        top.closeSubpath()
        ctx.addPath(top)
        ctx.setFillColor(UIColor(red: 0.22, green: 0.85, blue: 0.45, alpha: 1).cgColor)
        ctx.fillPath()
        // 下半（蓝）
        let bot = CGMutablePath()
        bot.move(to: CGPoint(x: 0, y: ah))
        bot.addLine(to: CGPoint(x: aw, y: -ah * 0.05))
        bot.addLine(to: CGPoint(x: -aw, y: -ah * 0.05))
        bot.closeSubpath()
        ctx.addPath(bot)
        ctx.setFillColor(UIColor(red: 0.19, green: 0.62, blue: 0.98, alpha: 1).cgColor)
        ctx.fillPath()
        // 中心白点
        let dr = r * 0.16
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fillEllipse(in: CGRect(x: -dr, y: -dr, width: dr * 2, height: dr * 2))
        ctx.restoreGState()
    }
}

// MARK: - 小地图左下角放大镜 + 按钮（自绘，照截图白线图标 + 深色圆角底）

final class MapZoomButton: UIButton {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let b = bounds
        let r = min(b.width, b.height) * 0.16
        ctx.setFillColor(UIColor(white: 0.05, alpha: 0.62).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), cornerRadius: b.width * 0.14).cgPath)
        ctx.fillPath()

        let s = min(b.width, b.height)
        let lensR = s * 0.24
        let lc = CGPoint(x: b.midX - s * 0.04, y: b.midY - s * 0.04)
        ctx.setStrokeColor(UIColor.white.cgColor)
        ctx.setLineWidth(max(1.2, s * 0.075))
        ctx.setLineCap(.round)
        ctx.strokeEllipse(in: CGRect(x: lc.x - lensR, y: lc.y - lensR, width: lensR * 2, height: lensR * 2))
        // 手柄
        let hStart = CGPoint(x: lc.x + lensR * 0.72, y: lc.y + lensR * 0.72)
        let hEnd = CGPoint(x: lc.x + lensR * 1.65, y: lc.y + lensR * 1.65)
        ctx.move(to: hStart)
        ctx.addLine(to: hEnd)
        ctx.strokePath()
        // 加号
        let p = lensR * 0.52
        ctx.setLineWidth(max(1.1, s * 0.065))
        ctx.move(to: CGPoint(x: lc.x - p, y: lc.y))
        ctx.addLine(to: CGPoint(x: lc.x + p, y: lc.y))
        ctx.move(to: CGPoint(x: lc.x, y: lc.y - p))
        ctx.addLine(to: CGPoint(x: lc.x, y: lc.y + p))
        ctx.strokePath()
    }
}

// MARK: - 小地图底部比例尺（黑括号 + 白色「xxx m / km」）

final class MapScaleView: UIView {
    private var text: String = ""
    private var bracketW: CGFloat = 30

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// BingMapUIView：zoom 级下每点对应米数 = 40075017 * cos(lat) / (128 * 2^zoom)
    func update(zoom: Int, lat: Double, maxWidth: CGFloat) {
        let latR = lat * Double.pi / 180.0
        let mPerPt = 40075017.0 * cos(latR) / (128.0 * pow(2.0, Double(zoom)))
        let target = Double(maxWidth) * 0.55 * mPerPt       // 目标括号代表约 55% 宽度
        // 取 1 / 2 / 5 × 10^n 里最接近的“好看数”
        let exp = floor(log10(max(1, target)))
        let base = pow(10.0, exp)
        let candidates = [1.0 * base, 2.0 * base, 5.0 * base]
        var best = candidates[0]
        for c in candidates where abs(c - target) < abs(best - target) { best = c }
        let widthPt = CGFloat(best / mPerPt)
        bracketW = max(18, min(maxWidth - 4, widthPt))
        if best >= 1000 {
            let km = best / 1000.0
            text = (km == floor(km)) ? "\(Int(km))km" : String(format: "%.1fkm", km)
        } else {
            text = "\(Int(best))m"
        }
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let b = bounds
        let bw = bracketW
        let bx = (b.width - bw) / 2
        let by = b.height - 5
        // 括号
        ctx.setStrokeColor(UIColor.black.cgColor)
        ctx.setLineWidth(2.2)
        ctx.move(to: CGPoint(x: bx, y: by - 5))
        ctx.addLine(to: CGPoint(x: bx, y: by))
        ctx.addLine(to: CGPoint(x: bx + bw, y: by))
        ctx.addLine(to: CGPoint(x: bx + bw, y: by - 5))
        ctx.strokePath()
        // 文字（黑描边 + 白字，压在卫星图上也能看清）
        let font = UIFont.systemFont(ofSize: max(9, b.height * 0.56), weight: .semibold)
        let attrsShadow: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.black.withAlphaComponent(0.75)
        ]
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.white
        ]
        let ts = (text as NSString).size(withAttributes: attrs)
        let tp = CGPoint(x: b.midX - ts.width / 2, y: by - 6 - ts.height)
        (text as NSString).draw(at: CGPoint(x: tp.x + 1, y: tp.y + 1), withAttributes: attrsShadow)
        (text as NSString).draw(at: tp, withAttributes: attrs)
    }
}

// MARK: - 相机条里的 SD 卡小图标（白底黑字线条，照截图）

final class SDCardGlyphView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let b = bounds
        let card = CGRect(x: 0.5, y: b.height * 0.10, width: b.width - 1, height: b.height * 0.80)
        ctx.setFillColor(UIColor(white: 0.82, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: card, cornerRadius: 1).cgPath)
        ctx.fillPath()
        // 右上切角
        ctx.setFillColor(UIColor.black.cgColor)
        let notch = CGMutablePath()
        notch.move(to: CGPoint(x: card.maxX - 2.0, y: card.minY))
        notch.addLine(to: CGPoint(x: card.maxX, y: card.minY))
        notch.addLine(to: CGPoint(x: card.maxX, y: card.minY + 2.0))
        notch.closeSubpath()
        ctx.addPath(notch)
        ctx.fillPath()
        // 左侧黑字「SD」
        let font = UIFont.systemFont(ofSize: max(4, b.height * 0.52), weight: .heavy)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
        let ts = ("SD" as NSString).size(withAttributes: attrs)
        ("SD" as NSString).draw(at: CGPoint(x: card.minX + 1.2, y: card.midY - ts.height / 2), withAttributes: attrs)
        // 右侧三条小横线（照截图 SD 卡图标的触点）
        ctx.setStrokeColor(UIColor.black.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1)
        let lx0 = card.maxX - 4.2
        let lx1 = card.maxX - 1.4
        for i in 0..<3 {
            let y = card.minY + 2.0 + CGFloat(i) * (card.height - 3.5) / 2.0
            ctx.move(to: CGPoint(x: lx0, y: y))
            ctx.addLine(to: CGPoint(x: lx1, y: y))
        }
        ctx.strokePath()
    }
}
