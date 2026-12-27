import UIKit

/// 仿 QGC / DJI 的姿态球：天地球随 roll 旋转、随 pitch 平移，外圈刻度固定
/// 注意：CGContext 没有 setTransform(_:)，变换一律用 saveGState / restoreGState 成对包住
final class AttitudeBallUIView: UIView {

    var rollDeg: Double? { didSet { setNeedsDisplay() } }
    var pitchDeg: Double? { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let r = min(bounds.width, bounds.height) / 2 - 2
        let hasData = (rollDeg != nil && pitchDeg != nil)

        // ① 底盘 + 天地球（裁剪在圆形内，按 roll/pitch 变换）
        ctx.saveGState()
        let ring = UIBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        UIColor.black.withAlphaComponent(0.55).setFill()
        ring.fill()
        ring.addClip()

        let roll = CGFloat((rollDeg ?? 0) * Double.pi / 180.0)
        let pitchPx = CGFloat(pitchDeg ?? 0) * (r * 2 / 90.0)

        ctx.translateBy(x: c.x, y: c.y)
        ctx.rotate(by: -roll)
        ctx.translateBy(x: 0, y: pitchPx)

        // 天
        Theme.sky.setFill()
        ctx.fill(CGRect(x: -r * 2.6, y: -r * 3.6, width: r * 5.2, height: r * 3.6))
        // 地
        Theme.ground.setFill()
        ctx.fill(CGRect(x: -r * 2.6, y: 0, width: r * 5.2, height: r * 3.6))

        // 地平线
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(1.6)
        ctx.move(to: CGPoint(x: -r, y: 0))
        ctx.addLine(to: CGPoint(x: r, y: 0))
        ctx.strokePath()

        // 俯仰刻度梯
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(1)
        var deg = -60
        while deg <= 60 {
            if deg != 0 {
                let y = CGFloat(deg) * (r * 2 / 90.0)
                let half: CGFloat = (deg % 20 == 0) ? r * 0.45 : r * 0.28
                ctx.move(to: CGPoint(x: -half, y: y))
                ctx.addLine(to: CGPoint(x: half, y: y))
                if deg % 20 == 0 {
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.monospacedDigitSystemFont(ofSize: 7, weight: .semibold),
                        .foregroundColor: UIColor.white.withAlphaComponent(0.8),
                    ]
                    let s = "\(abs(deg))"
                    let sz = (s as NSString).size(withAttributes: attrs)
                    (s as NSString).draw(at: CGPoint(x: half + 3, y: y - sz.height / 2), withAttributes: attrs)
                    (s as NSString).draw(at: CGPoint(x: -half - 3 - sz.width, y: y - sz.height / 2), withAttributes: attrs)
                }
            }
            deg += 10
        }
        ctx.restoreGState()

        // ② 外圈刻度 + 机头符号（原点移到圆心，不动天地球）
        ctx.saveGState()
        ctx.translateBy(x: c.x, y: c.y)

        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1.2)
        ctx.addEllipse(in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
        ctx.strokePath()

        ctx.setLineWidth(1)
        for i in stride(from: -60, through: 60, by: 10) {
            let a = CGFloat(i) * CGFloat.pi / 180.0 - CGFloat.pi / 2
            let outer: CGFloat = r
            let inner: CGFloat = (i % 30 == 0) ? r - 8 : r - 4
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(i == 0 ? 1.0 : 0.6).cgColor)
            ctx.move(to: CGPoint(x: cos(a) * outer, y: sin(a) * outer))
            ctx.addLine(to: CGPoint(x: cos(a) * inner, y: sin(a) * inner))
            ctx.strokePath()
        }

        ctx.setStrokeColor(Theme.yellow.cgColor)
        ctx.setLineWidth(2)
        ctx.move(to: CGPoint(x: -r * 0.42, y: 0))
        ctx.addLine(to: CGPoint(x: -r * 0.16, y: 0))
        ctx.move(to: CGPoint(x: r * 0.16, y: 0))
        ctx.addLine(to: CGPoint(x: r * 0.42, y: 0))
        ctx.strokePath()
        ctx.setFillColor(Theme.yellow.cgColor)
        ctx.fillEllipse(in: CGRect(x: -1.6, y: -1.6, width: 3.2, height: 3.2))

        ctx.restoreGState()

        // ③ 无姿态数据：盖一层遮罩 + 文案
        if !hasData {
            ctx.saveGState()
            UIColor.black.withAlphaComponent(0.55).setFill()
            ring.fill()
            ctx.restoreGState()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 9, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.55),
            ]
            let s1 = "无姿态数据"
            let sz1 = (s1 as NSString).size(withAttributes: attrs)
            (s1 as NSString).draw(at: CGPoint(x: c.x - sz1.width / 2, y: c.y - sz1.height), withAttributes: attrs)

            let monoAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .bold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.4),
            ]
            let s2 = "--"
            let sz2 = (s2 as NSString).size(withAttributes: monoAttrs)
            (s2 as NSString).draw(at: CGPoint(x: c.x - sz2.width / 2, y: c.y + 2), withAttributes: monoAttrs)
        }
    }
}
