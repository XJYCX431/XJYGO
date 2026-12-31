p = 'FlyViewController.swift'
s = open(p, encoding='utf-8').read()

def rep(old, new, cnt=1):
    global s
    assert s.count(old) == cnt, (s.count(old), old[:70])
    s = s.replace(old, new)

# 属性
rep('''    private var fullMapOverlay: UIView?''',
'''    private var fullMapOverlay: UIView?
    private var fullMapClose: GlassButton?
    private var fullMapControls: UIView?''')

# 打开全屏地图：加缩放按钮组
rep('''        let close = GlassButton(iconName: "ic_close", title: "关闭", size: 44)
        close.addTarget(self, action: #selector(closeFullMap), for: .touchUpInside)
        close.frame = CGRect(x: view.bounds.width - 60,
                             y: view.safeAreaInsets.top + 8,
                             width: 52, height: 52)
        overlay.addSubview(close)''',
'''        let close = GlassButton(iconName: "ic_close", title: "关闭", size: 44)
        close.addTarget(self, action: #selector(closeFullMap), for: .touchUpInside)
        overlay.addSubview(close)
        fullMapClose = close

        // 缩放组：+ / - / 回到跟随
        let controls = UIView(frame: .zero)
        let plus = GlassButton(iconName: nil, title: "+", size: 44)
        plus.addTarget(self, action: #selector(mapZoomIn), for: .touchUpInside)
        let minus = GlassButton(iconName: nil, title: "−", size: 44)
        minus.addTarget(self, action: #selector(mapZoomOut), for: .touchUpInside)
        let reset = GlassButton(iconName: nil, title: "复位", size: 44)
        reset.addTarget(self, action: #selector(mapZoomReset), for: .touchUpInside)
        plus.frame = CGRect(x: 0, y: 0, width: 52, height: 52)
        minus.frame = CGRect(x: 0, y: 58, width: 52, height: 52)
        reset.frame = CGRect(x: 0, y: 116, width: 52, height: 52)
        controls.addSubview(plus)
        controls.addSubview(minus)
        controls.addSubview(reset)
        overlay.addSubview(controls)
        fullMapControls = controls

        map.onZoomChanged = { [weak self] z in
            self?.flashToast("地图缩放 \(z) 级")
        }
        layoutFullMapChrome(frame: view.bounds, safeTop: view.safeAreaInsets.top)''')

# 关闭时清理
rep('''        fullMapOverlay = nil
        fullMap = nil
    }''',
'''        fullMapOverlay = nil
        fullMap = nil
        fullMapClose = nil
        fullMapControls = nil
    }

    @objc private func mapZoomIn() {
        SoundFX.shared.click()
        guard let m = fullMap else { return }
        m.setZoom(m.zoom + 1)
    }

    @objc private func mapZoomOut() {
        SoundFX.shared.click()
        guard let m = fullMap else { return }
        m.setZoom(m.zoom - 1)
    }

    @objc private func mapZoomReset() {
        SoundFX.shared.click()
        fullMap?.resetZoom(16)
        flashToast("已回到跟随模式 · 16 级")
    }

    /// 全屏地图上的「关闭 / 缩放」按钮位置（横竖屏都算一遍）
    private func layoutFullMapChrome(frame: CGRect, safeTop: CGFloat) {
        let rightEdge = frame.width - 60
        fullMapClose?.frame = CGRect(x: rightEdge, y: safeTop + 8, width: 52, height: 52)
        fullMapControls?.frame = CGRect(x: rightEdge, y: safeTop + 68, width: 52, height: 174)
    }''')

# 布局里同步
rep('''        fullMapOverlay?.frame = view.bounds
        fullMap?.frame = view.bounds''',
'''        fullMapOverlay?.frame = view.bounds
        fullMap?.frame = view.bounds
        if fullMapOverlay != nil {
            layoutFullMapChrome(frame: view.bounds, safeTop: safeTop)
        }''')

open(p, 'w', encoding='utf-8').write(s)
print('map chrome ok')
