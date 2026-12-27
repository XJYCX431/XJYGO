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
