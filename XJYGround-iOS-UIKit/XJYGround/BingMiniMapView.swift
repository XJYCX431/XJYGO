import SwiftUI
import UIKit

// MARK: - UIKit 绘制层：Bing 瓦片 + 机头箭头 + 返航点 + 航迹

/// 瓦片来源：https://ecn.t*.tiles.virtualearth.net/tiles/{style}{quadkey}.jpeg?g=1
/// style：h = 混合（卫星+路名）、r = 道路、a = 纯卫星
final class BingMapUIView: UIView {

    var centerLat: Double = 27.515
    var centerLon: Double = 120.425
    var zoom: Int = 16
    /// 用户手动缩放后，遥测回调不再把级别改回去
    private var userZoomLocked = false
    private var pinchStartZoom: Int = 16
    var onZoomChanged: ((Int) -> Void)?
    var style: String = "h"
    var follow: Bool = true

    /// 覆盖层数据
    var showTrack: Bool = true                       // 通用设置 → 显示航线
    var heading: Double? = nil                       // 机头朝向（度，0=北）；nil 时中心画蓝点
    var home: (Double, Double)? = nil                 // 返航点 (lat, lon)
    var track: [(Double, Double)] = []               // 航迹（lat, lon）

    /// 用户手动拖动地图时回调（外部据此把「跟随目标点」关掉）
    var onPan: (() -> Void)?
    /// 单击地图（不拖动）时回调：小地图用它打开全屏地图
    var onSingleTap: (() -> Void)?

    private let tilePx: CGFloat = 128
    private let cache = NSCache<NSString, UIImage>()
    private var loading = Set<String>()
    private var failed = Set<String>()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.15, alpha: 1)
        contentMode = .redraw
        isOpaque = true
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.numberOfTapsRequired = 1

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch))
        addGestureRecognizer(pinch)

        let dbl = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        dbl.numberOfTapsRequired = 2
        addGestureRecognizer(dbl)
        tap.require(toFail: dbl)
        tap.require(toFail: pan)
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: 外部驱动

    func apply(lat: Double, lon: Double, zoom newZoom: Int, style newStyle: String, follow newFollow: Bool) {
        var changed = false
        if newFollow, centerLat != lat || centerLon != lon {
            centerLat = lat
            centerLon = lon
            changed = true
        }
        follow = newFollow
        if newZoom != zoom && !userZoomLocked {
            zoom = newZoom
            changed = true
        }
        if newStyle != style {
            style = newStyle
            changed = true
        }
        if changed { setNeedsDisplay() }
    }

    /// 外部按钮改缩放
    func setZoom(_ z: Int) {
        let clamped = min(19, max(3, z))
        if clamped != zoom {
            zoom = clamped
            userZoomLocked = true
            setNeedsDisplay()
            onZoomChanged?(zoom)
        }
    }

    /// 回到跟随遥测的默认级别
    func resetZoom(_ z: Int = 16) {
        userZoomLocked = false
        if zoom != z {
            zoom = z
            setNeedsDisplay()
        }
        onZoomChanged?(zoom)
    }

    func setShowTrack(_ on: Bool) {
        if on != showTrack {
            showTrack = on
            setNeedsDisplay()
        }
    }

    func setOverlay(heading newHeading: Double?, home newHome: (Double, Double)?,
                    track newTrack: [(Double, Double)]) {
        var changed = false
        if newHeading != heading {
            heading = newHeading
            changed = true
        }
        if let h = newHome, let oh = home {
            if h.0 != oh.0 || h.1 != oh.1 {
                home = h
                changed = true
            }
        } else if (newHome == nil) != (home == nil) {
            home = newHome
            changed = true
        }
        if newTrack.count != track.count {
            track = newTrack
            changed = true
        } else if let a = newTrack.last, let b = track.last, a.0 != b.0 || a.1 != b.1 {
            track = newTrack
            changed = true
        }
        if changed { setNeedsDisplay() }
    }

    // MARK: 坐标换算（Web Mercator）

    private func worldSize() -> Double {
        Double(tilePx) * pow(2.0, Double(zoom))
    }

    private func xFor(lon: Double) -> Double {
        (lon + 180.0) / 360.0 * worldSize()
    }

    private func yFor(lat: Double) -> Double {
        let r = lat * .pi / 180.0
        return (1.0 - log(tan(r) + 1.0 / cos(r)) / .pi) / 2.0 * worldSize()
    }

    private func xToLon(_ x: Double) -> Double {
        x / worldSize() * 360.0 - 180.0
    }

    private func quadkey(_ tx: Int, _ ty: Int, _ z: Int) -> String {
        var q = ""
        q.reserveCapacity(z)
        for i in stride(from: z, through: 1, by: -1) {
            var digit = 0
            let mask = 1 << (i - 1)
            if (tx & mask) != 0 { digit += 1 }
            if (ty & mask) != 0 { digit += 2 }
            q += String(digit)
        }
        return q
    }

    // MARK: 手势

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        guard abs(t.x) > 0.3 || abs(t.y) > 0.3 else { return }
        let ws = worldSize()
        centerLon = xToLon(xFor(lon: centerLon) - Double(t.x))
        let cosLat = cos(centerLat * .pi / 180.0)
        let dLat = Double(t.y) * 360.0 * cosLat / ws
        centerLat = min(85.0, max(-85.0, centerLat + dLat))
        g.setTranslation(.zero, in: self)
        follow = false
        onPan?()
        setNeedsDisplay()
    }

    @objc private func handleTap() {
        onSingleTap?()
    }

    @objc private func handleDoubleTap() {
        setZoom(zoom + 1)
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            pinchStartZoom = zoom
        case .changed:
            // scale 0.5 → -1 级，2.0 → +1 级
            let delta = log2(Double(max(0.05, g.scale)))
            let target = Int((Double(pinchStartZoom) + delta).rounded())
            let clamped = min(19, max(3, target))
            if clamped != zoom {
                zoom = clamped
                userZoomLocked = true
                setNeedsDisplay()
                onZoomChanged?(zoom)
            }
        default:
            break
        }
    }

    // MARK: 绘制

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        UIColor(white: 0.15, alpha: 1).setFill()
        ctx.fill(bounds)

        let w = bounds.width
        let h = bounds.height
        let cx = xFor(lon: centerLon)
        let cy = yFor(lat: centerLat)
        let left = cx - Double(w) / 2.0
        let top = cy - Double(h) / 2.0
        let tp = Double(tilePx)
        let n = 1 << zoom
        let minTx = Int(floor(left / tp))
        let maxTx = Int(floor((left + Double(w)) / tp))
        let minTy = Int(floor(top / tp))
        let maxTy = Int(floor((top + Double(h)) / tp))

        var anyTile = false
        if minTx <= maxTx && minTy <= maxTy {
            for tx in minTx...maxTx {
                for ty in minTy...maxTy {
                    guard tx >= 0, ty >= 0, tx < n, ty < n else { continue }
                    let key = style + quadkey(tx, ty, zoom)
                    if failed.contains(key) { continue }
                    if let img = cache.object(forKey: key as NSString) {
                        let rx = CGFloat(Double(tx) * tp - left)
                        let ry = CGFloat(Double(ty) * tp - top)
                        img.draw(in: CGRect(x: rx, y: ry, width: tilePx, height: tilePx))
                        anyTile = true
                    } else {
                        requestTile(key: key, tx: tx, ty: ty, z: zoom, style: style)
                    }
                }
            }
        }

        // 航迹
        if showTrack && track.count >= 2 {
            let path = CGMutablePath()
            var started = false
            for p in track {
                let sx = CGFloat(xFor(lon: p.1) - left)
                let sy = CGFloat(yFor(lat: p.0) - top)
                if started { path.addLine(to: CGPoint(x: sx, y: sy)) }
                else { path.move(to: CGPoint(x: sx, y: sy)); started = true }
            }
            ctx.addPath(path)
            ctx.setStrokeColor(UIColor(red: 42.0 / 255.0, green: 140.0 / 255.0, blue: 240.0 / 255.0, alpha: 0.85).cgColor)
            ctx.setLineWidth(1.8)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }

        // 返航点 H
        if let hp = home {
            let hx = CGFloat(xFor(lon: hp.1) - left)
            let hy = CGFloat(yFor(lat: hp.0) - top)
            let r: CGFloat = 5.5
            ctx.setFillColor(UIColor(red: 1.0, green: 0.757, blue: 0.008, alpha: 1).cgColor)
            ctx.fillEllipse(in: CGRect(x: hx - r, y: hy - r, width: r * 2, height: r * 2))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 8, weight: .heavy),
                .foregroundColor: UIColor.black,
            ]
            let t = NSString(string: "H")
            let sz = t.size(withAttributes: attrs)
            t.draw(at: CGPoint(x: hx - sz.width / 2, y: hy - sz.height / 2), withAttributes: attrs)
        }

        // 中心：机头箭头（有航向）或蓝点
        let c = CGPoint(x: w / 2, y: h / 2)
        if let hdg = heading {
            ctx.saveGState()
            ctx.translateBy(x: c.x, y: c.y)
            ctx.rotate(by: CGFloat(hdg * .pi / 180.0))
            let arrow = CGMutablePath()
            arrow.move(to: CGPoint(x: 0, y: -7.5))
            arrow.addLine(to: CGPoint(x: 5.2, y: 6.4))
            arrow.addLine(to: CGPoint(x: 0, y: 3.4))
            arrow.addLine(to: CGPoint(x: -5.2, y: 6.4))
            arrow.closeSubpath()
            ctx.addPath(arrow)
            ctx.setFillColor(UIColor(red: 42.0 / 255.0, green: 140.0 / 255.0, blue: 240.0 / 255.0, alpha: 1).cgColor)
            ctx.fillPath()
            ctx.addPath(arrow)
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(1.3)
            ctx.strokePath()
            ctx.restoreGState()
        } else {
            let r: CGFloat = 4.0
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - r - 1.4, y: c.y - r - 1.4,
                                       width: (r + 1.4) * 2, height: (r + 1.4) * 2))
            ctx.setFillColor(UIColor(red: 42.0 / 255.0, green: 140.0 / 255.0, blue: 240.0 / 255.0, alpha: 1).cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        }

        if !anyTile {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 10),
                .foregroundColor: UIColor.white.withAlphaComponent(0.5),
            ]
            let text = NSString(string: "Bing 地图加载中…")
            let size = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: (w - size.width) / 2, y: h / 2 + 12), withAttributes: attrs)
        }
    }

    // MARK: 瓦片下载

    private func requestTile(key: String, tx: Int, ty: Int, z: Int, style st: String) {
        if loading.contains(key) { return }
        loading.insert(key)
        let qk = quadkey(tx, ty, z)
        let sub = key.utf8.reduce(0) { ($0 &+ Int($1)) } % 4
        guard let url = URL(string: "https://ecn.t\(sub).tiles.virtualearth.net/tiles/\(st)\(qk).jpeg?g=1") else {
            loading.remove(key)
            failed.insert(key)
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.loading.remove(key)
                if let data = data, let img = UIImage(data: data) {
                    self.cache.setObject(img, forKey: key as NSString)
                } else {
                    self.failed.insert(key)
                }
                self.setNeedsDisplay()
            }
        }.resume()
    }
}

// MARK: - SwiftUI 包装

struct BingMiniMapView: UIViewRepresentable {
    let lat: Double
    let lon: Double
    let zoom: Int
    let style: String
    @Binding var follow: Bool
    var showTrack: Bool = true
    var heading: Double? = nil
    var home: (Double, Double)? = nil
    var track: [(Double, Double)] = []
    var onSingleTap: (() -> Void)? = nil

    final class Coordinator {
        var followBinding: Binding<Bool>?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> BingMapUIView {
        let v = BingMapUIView(frame: .zero)
        context.coordinator.followBinding = self.$follow
        v.onPan = { [weak coordinator = context.coordinator] in
            coordinator?.followBinding?.wrappedValue = false
        }
        v.onSingleTap = onSingleTap
        v.showTrack = showTrack
        v.apply(lat: lat, lon: lon, zoom: zoom, style: style, follow: follow)
        v.setOverlay(heading: heading, home: home, track: track)
        return v
    }

    func updateUIView(_ uiView: BingMapUIView, context: Context) {
        context.coordinator.followBinding = self.$follow
        uiView.onSingleTap = onSingleTap
        uiView.setShowTrack(showTrack)
        uiView.apply(lat: lat, lon: lon, zoom: zoom, style: style, follow: follow)
        uiView.setOverlay(heading: heading, home: home, track: track)
    }
}