import SwiftUI

/// 仿 DJI GO 4 的动态姿态球（北朝上雷达）：
///  - 上半深色 / 下半蓝色：按 roll 倾斜、按 pitch 升降的地平线
///  - 绿色扇形：相机/云台朝向（机头左侧约 28°）
///  - 红色箭头：机头朝向（heading，0°=北，顺时针）
///  - 外圈刻度 + 顶部白三角 + 左上角 N 标
///  - H：返航点相对方位（有 homeBearing 且距离 > 2m 时画在环上）
struct AttitudeBallView: View {
    let heading: Double
    let pitch: Double
    let roll: Double
    var homeBearing: Double? = nil
    var homeDistance: Double? = nil

    private let skyColor = Color(red: 0.075, green: 0.10, blue: 0.125)
    private let groundColor = Color(red: 0.11, green: 0.36, blue: 0.62)
    private let arrowColor = Color(red: 1.0, green: 0.23, blue: 0.19)
    private let greenColor = Color(red: 0.22, green: 0.83, blue: 0.42)
    private let yellowColor = Color(red: 1.0, green: 0.757, blue: 0.008)

    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = min(size.width, size.height) / 2 - 2
            let ball = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))

            // ---- 球体内部（裁剪到圆） ----
            ctx.drawLayer { l in
                l.clip(to: ball)
                l.fill(ball, with: .color(skyColor))

                // 地平线：pitch 上仰 → 线往下走；roll 右倾 → 线顺时针歪
                let rr = roll * .pi / 180.0
                let hc = CGPoint(x: c.x, y: c.y + CGFloat(pitch) * 1.9)
                let dx = CGFloat(cos(rr)), dy = CGFloat(sin(rr))       // 沿线方向
                let nx = -dy, ny = dx                                  // 线的法向（朝下）
                let L = r * 2.4, D = r * 2.6
                var ground = Path()
                ground.move(to: CGPoint(x: hc.x - dx * L, y: hc.y - dy * L))
                ground.addLine(to: CGPoint(x: hc.x + dx * L, y: hc.y + dy * L))
                ground.addLine(to: CGPoint(x: hc.x + dx * L + nx * D, y: hc.y + dy * L + ny * D))
                ground.addLine(to: CGPoint(x: hc.x - dx * L + nx * D, y: hc.y - dy * L + ny * D))
                ground.closeSubpath()
                l.fill(ground, with: .color(groundColor))

                // 网格圈
                for k in [0.68, 0.36] {
                    let rr2 = r * k
                    let ring = Path(ellipseIn: CGRect(x: c.x - rr2, y: c.y - rr2, width: rr2 * 2, height: rr2 * 2))
                    l.stroke(ring, with: .color(.white.opacity(0.10)), lineWidth: 0.8)
                }

                // 绿色扇形：云台/相机朝向（机头左侧 28°，张角 26°）
                let gDir = heading - 28.0
                let wedge = sectorPath(c, r * 0.88, gDir - 26, gDir + 26)
                l.fill(wedge, with: .color(greenColor.opacity(0.28)))
                l.stroke(wedge, with: .color(greenColor.opacity(0.6)), lineWidth: 0.8)

                // 红色机头箭头
                let arrowPts = [CGPoint(x: 0, y: -9), CGPoint(x: 5.8, y: 7), CGPoint(x: 0, y: 3.4), CGPoint(x: -5.8, y: 7)]
                var arrow = Path()
                for (i, p) in arrowPts.enumerated() {
                    let q = rotate(p, heading)
                    let pt = CGPoint(x: c.x + q.x, y: c.y + q.y)
                    if i == 0 { arrow.move(to: pt) } else { arrow.addLine(to: pt) }
                }
                arrow.closeSubpath()
                l.fill(arrow, with: .color(arrowColor))
                l.stroke(arrow, with: .color(.white), lineWidth: 1.2)
            }

            // ---- 外圈 ----
            ctx.stroke(ball, with: .color(.white.opacity(0.30)), lineWidth: 1.2)
            for i in 0..<12 {
                let a = Double(i) * 30.0
                let p1 = pointOn(c, r - (i % 3 == 0 ? 5 : 3), a)
                let p2 = pointOn(c, r, a)
                var tick = Path()
                tick.move(to: p1)
                tick.addLine(to: p2)
                ctx.stroke(tick, with: .color(.white.opacity(i % 3 == 0 ? 0.55 : 0.3)), lineWidth: 1)
            }

            // 顶部白色小三角（正前方）
            var topMark = Path()
            topMark.move(to: CGPoint(x: c.x, y: c.y - r + 1))
            topMark.addLine(to: CGPoint(x: c.x - 4, y: c.y - r - 5))
            topMark.addLine(to: CGPoint(x: c.x + 4, y: c.y - r - 5))
            topMark.closeSubpath()
            ctx.fill(topMark, with: .color(.white.opacity(0.9)))

            // 左上角 N 徽标
            let nPos = CGPoint(x: c.x - r * 0.76, y: c.y - r * 0.64)
            ctx.fill(Path(ellipseIn: CGRect(x: nPos.x - 6.5, y: nPos.y - 6.5, width: 13, height: 13)),
                     with: .color(Color.black.opacity(0.75)))
            ctx.draw(Text("N").font(.system(size: 8, weight: .heavy)).foregroundColor(.white),
                     at: nPos)

            // 返航点 H（按方位画在环上）
            if let hb = homeBearing, let hd = homeDistance, hd > 2 {
                let hp = pointOn(c, r - 8.5, hb)
                ctx.fill(Path(ellipseIn: CGRect(x: hp.x - 5.8, y: hp.y - 5.8, width: 11.6, height: 11.6)),
                         with: .color(yellowColor))
                ctx.draw(Text("H").font(.system(size: 7.5, weight: .heavy)).foregroundColor(.black),
                         at: hp)
            }
        }
    }

    /// 方位角（度，0=上/北，顺时针）→ 圆上一点
    private func pointOn(_ c: CGPoint, _ radius: CGFloat, _ deg: Double) -> CGPoint {
        let a = deg * .pi / 180.0
        return CGPoint(x: c.x + CGFloat(sin(a)) * radius, y: c.y - CGFloat(cos(a)) * radius)
    }

    private func rotate(_ p: CGPoint, _ deg: Double) -> CGPoint {
        let a = deg * .pi / 180.0
        return CGPoint(x: p.x * CGFloat(cos(a)) - p.y * CGFloat(sin(a)),
                       y: p.x * CGFloat(sin(a)) + p.y * CGFloat(cos(a)))
    }

    private func sectorPath(_ c: CGPoint, _ radius: CGFloat, _ startDeg: Double, _ endDeg: Double) -> Path {
        var p = Path()
        p.move(to: c)
        let steps = 14
        for i in 0...steps {
            let a = startDeg + (endDeg - startDeg) * Double(i) / Double(steps)
            p.addLine(to: pointOn(c, radius, a))
        }
        p.closeSubpath()
        return p
    }
}