p = 'BingMiniMapView.swift'
s = open(p, encoding='utf-8').read()

def rep(old, new, cnt=1):
    global s
    assert s.count(old) == cnt, (s.count(old), old[:70])
    s = s.replace(old, new)

# 1) 属性：缩放锁 + 回调
rep('''    var zoom: Int = 16''',
'''    var zoom: Int = 16
    /// 用户手动缩放后，遥测回调不再把级别改回去
    private var userZoomLocked = false
    private var pinchStartZoom: Int = 16
    var onZoomChanged: ((Int) -> Void)?''')

# 2) 手势注册：双指缩放 + 双击放大
rep('''        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.numberOfTapsRequired = 1
        tap.require(toFail: pan)
        addGestureRecognizer(tap)''',
'''        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.numberOfTapsRequired = 1

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch))
        addGestureRecognizer(pinch)

        let dbl = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        dbl.numberOfTapsRequired = 2
        addGestureRecognizer(dbl)
        tap.require(toFail: dbl)
        tap.require(toFail: pan)
        addGestureRecognizer(tap)''')

# 3) apply 里尊重用户缩放
rep('''        if newZoom != zoom {
            zoom = newZoom
            changed = true
        }''',
'''        if newZoom != zoom && !userZoomLocked {
            zoom = newZoom
            changed = true
        }''')

# 4) 对外缩放接口
rep('''    func setShowTrack(_ on: Bool) {''',
'''    /// 外部按钮改缩放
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

    func setShowTrack(_ on: Bool) {''')

# 5) 手势实现
rep('''    @objc private func handleTap() {
        onSingleTap?()
    }''',
'''    @objc private func handleTap() {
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
    }''')

open(p, 'w', encoding='utf-8').write(s)
print('map ok')
