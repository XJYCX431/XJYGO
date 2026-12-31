import io, sys

p = 'FlyViewController.swift'
s = open(p, encoding='utf-8').read()

start = s.index('    override func viewDidLayoutSubviews() {')
end_marker = '        fullMapOverlay?.frame = view.bounds\n        fullMap?.frame = view.bounds\n    }\n'
end = s.index(end_marker) + len(end_marker)

new = '''    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        let h = view.bounds.height
        let safeTop: CGFloat = view.safeAreaInsets.top
        let safeBottom: CGFloat = view.safeAreaInsets.bottom
        let landscape = w > h

        videoView.frame = view.bounds

        // ------- 顶栏（横竖屏共用） -------
        let barH: CGFloat = landscape ? 30 : 34
        topBar.frame = CGRect(x: 8, y: safeTop + 2, width: w - 16, height: barH)
        modeLabel.frame = CGRect(x: 8, y: 0, width: landscape ? 84 : 92, height: barH)
        let iconW: CGFloat = 15
        var x = topBar.bounds.width - 8
        for (icon, label) in [(rcIcon, rcLabel), (gpsIcon, gpsLabel), (battIcon, battLabel)] {
            label.sizeToFit()
            label.frame = CGRect(x: x - label.bounds.width, y: 0, width: label.bounds.width, height: barH)
            x = label.frame.minX - 3
            icon.frame = CGRect(x: x - iconW, y: (barH - iconW) / 2, width: iconW, height: iconW)
            x = icon.frame.minX - 10
        }
        let statusRight = x
        statusLabel.frame = CGRect(x: modeLabel.frame.maxX + 6, y: 0,
                                   width: max(0, statusRight - modeLabel.frame.maxX - 10), height: barH)

        if landscape {
            layoutLandscape(w: w, h: h, safeBottom: safeBottom)
        } else {
            layoutPortrait(w: w, h: h, safeBottom: safeBottom)
        }

        // ------- Toast（共用） -------
        toastLabel.frame = CGRect(x: 40, y: h * 0.36, width: w - 80, height: 40)
        toastLabel.sizeToFit()
        toastLabel.frame = CGRect(x: (w - toastLabel.bounds.width) / 2,
                                  y: h * 0.36,
                                  width: toastLabel.bounds.width,
                                  height: toastLabel.bounds.height)
        toastBG.frame = toastLabel.frame.insetBy(dx: -14, dy: -8)

        fullMapOverlay?.frame = view.bounds
        fullMap?.frame = view.bounds
    }

    /// 竖屏：左列姿态球 + 上下两条刻度带，右列竖排按钮
    private func layoutPortrait(w: CGFloat, h: CGFloat, safeBottom: CGFloat) {
        let ballSide: CGFloat = 100
        ball.frame = CGRect(x: 8, y: topBar.frame.maxY + 10, width: ballSide, height: ballSide)
        vsLabel.frame = CGRect(x: 8, y: ball.frame.maxY + 6, width: 110, height: 16)
        timeLabel.frame = CGRect(x: 8, y: vsLabel.frame.maxY + 2, width: 110, height: 16)

        let btnX = w - 56
        gearButton.frame = CGRect(x: btnX, y: topBar.frame.maxY + 10, width: 40, height: 40)
        mapButton.frame = CGRect(x: btnX, y: gearButton.frame.maxY + 8, width: 40, height: 40)
        photoButton.frame = CGRect(x: btnX - 5, y: mapButton.frame.maxY + 14, width: 50, height: 50)
        recordButton.frame = CGRect(x: btnX - 5, y: photoButton.frame.maxY + 10, width: 50, height: 50)
        camButton.frame = CGRect(x: btnX, y: recordButton.frame.maxY + 8, width: 40, height: 40)
        rthButton.frame = CGRect(x: btnX, y: camButton.frame.maxY + 8, width: 40, height: 40)

        let tapeW: CGFloat = 104
        let tapeH: CGFloat = 112
        let tapeY = timeLabel.frame.maxY + 12
        altTape.frame = CGRect(x: 8, y: tapeY, width: tapeW, height: tapeH)
        spdTape.frame = CGRect(x: 8, y: tapeY + tapeH + 8, width: tapeW, height: tapeH)

        let bottomY = h - safeBottom - 96
        miniMap.frame = CGRect(x: 8, y: bottomY - 34, width: 118, height: 86)
        slide.frame = CGRect(x: w / 2 - 105, y: bottomY + 6, width: 210, height: 52)
    }

    /// 横屏：竖向空间只有 300 出头，必须压缩。
    /// 左列姿态球缩到 76，两条刻度带改成并排横放（各 96×86）；
    /// 右列按钮整体缩小并收紧间距；底部滑动条与地图贴近安全区。
    private func layoutLandscape(w: CGFloat, h: CGFloat, safeBottom: CGFloat) {
        let ballSide: CGFloat = 76
        ball.frame = CGRect(x: 8, y: topBar.frame.maxY + 6, width: ballSide, height: ballSide)
        vsLabel.frame = CGRect(x: 8, y: ball.frame.maxY + 4, width: 104, height: 15)
        timeLabel.frame = CGRect(x: 8, y: vsLabel.frame.maxY + 1, width: 104, height: 15)

        let tapeW: CGFloat = 96
        let tapeH: CGFloat = 84
        let tapeY = timeLabel.frame.maxY + 6
        altTape.frame = CGRect(x: 8, y: tapeY, width: tapeW, height: tapeH)
        spdTape.frame = CGRect(x: 8 + tapeW + 6, y: tapeY, width: tapeW, height: tapeH)

        // 右列：小按钮 34，快门 44，总高约 34*4 + 44*2 + 间距 ≈ 250
        let s1: CGFloat = 34
        let s2: CGFloat = 44
        let btnX = w - 56
        var y = topBar.frame.maxY + 6
        gearButton.frame = CGRect(x: btnX, y: y, width: s1, height: s1)
        y = gearButton.frame.maxY + 5
        mapButton.frame = CGRect(x: btnX, y: y, width: s1, height: s1)
        y = mapButton.frame.maxY + 8
        photoButton.frame = CGRect(x: btnX - 5, y: y, width: s2, height: s2)
        y = photoButton.frame.maxY + 6
        recordButton.frame = CGRect(x: btnX - 5, y: y, width: s2, height: s2)
        y = recordButton.frame.maxY + 5
        camButton.frame = CGRect(x: btnX, y: y, width: s1, height: s1)
        y = camButton.frame.maxY + 5
        rthButton.frame = CGRect(x: btnX, y: y, width: s1, height: s1)

        // 底部：地图靠左下，滑动条居中偏下，都给安全区留 6pt
        let mapW: CGFloat = 104
        let mapH: CGFloat = 76
        miniMap.frame = CGRect(x: 8, y: h - safeBottom - mapH - 6, width: mapW, height: mapH)
        slide.frame = CGRect(x: w / 2 - 95, y: h - safeBottom - 50, width: 190, height: 44)
    }
'''

s = s[:start] + new + s[end:]
open(p, 'w', encoding='utf-8').write(s)
print('layout ok')
