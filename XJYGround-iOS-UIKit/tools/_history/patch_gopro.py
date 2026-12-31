import io

# ---------- Prefs ----------
p = 'Prefs.swift'
s = open(p, encoding='utf-8').read()
s = s.replace('''    @Published var showTrack: Bool { didSet { save(showTrack, "xjy.showTrack") } }''',
'''    @Published var showTrack: Bool { didSet { save(showTrack, "xjy.showTrack") } }
    /// 图传来源：0 = 自研 FYD（UDP 5555/2224），1 = GoPro HERO3 HLS（8080 的 m3u8）
    @Published var videoSource: Int { didSet { save(videoSource, "xjy.videoSource") } }
    @Published var goproURL: String { didSet { save(goproURL, "xjy.goproURL") } }''')
s = s.replace('''            "xjy.showTrack": true,
        ])''',
'''            "xjy.showTrack": true,
            "xjy.videoSource": 0,
            "xjy.goproURL": "http://10.5.5.9:8080/live/amba.m3u8",
        ])''')
s = s.replace('''        showTrack = d.bool(forKey: "xjy.showTrack")''',
'''        showTrack = d.bool(forKey: "xjy.showTrack")
        videoSource = d.integer(forKey: "xjy.videoSource")
        if let u = d.string(forKey: "xjy.goproURL") {
            goproURL = u
        } else {
            goproURL = "http://10.5.5.9:8080/live/amba.m3u8"
        }''')
open(p, 'w', encoding='utf-8').write(s)

# ---------- FlyViewController ----------
p = 'FlyViewController.swift'
s = open(p, encoding='utf-8').read()

s = s.replace('''    private let placeholderLabel = makeLabel("等待图传画面…", size: 13, color: UIColor.white.withAlphaComponent(0.4))''',
'''    private let placeholderLabel = makeLabel("等待图传画面…", size: 13, color: UIColor.white.withAlphaComponent(0.4))
    private let goproView = GoProVideoView(frame: .zero)''')

s = s.replace('''        videoView.addSubview''', '''        videoView.addSubview''')

s = s.replace('''        view.addSubview(videoView)
        view.addSubview(placeholderLabel)''',
'''        view.addSubview(videoView)
        goproView.isHidden = true
        view.addSubview(goproView)
        view.addSubview(placeholderLabel)''')

s = s.replace('''        videoView.frame = view.bounds
        placeholderLabel.sizeToFit()''',
'''        videoView.frame = view.bounds
        goproView.frame = view.bounds
        placeholderLabel.sizeToFit()''')

# startConnections 里按来源分流
s = s.replace('''    private func startConnections() {
        telemetry.start(host: host, port: telemetryPort)
        video.start()
        fyd.start(host: host)
        SoundFX.shared.connect()
    }''',
'''    private func startConnections() {
        telemetry.start(host: host, port: telemetryPort)
        applyVideoSource()
        SoundFX.shared.connect()
    }

    /// 图传来源二选一：自研 FYD（自己拆 JPEG）或 GoPro HERO3 的 HLS 直播流
    private func applyVideoSource() {
        let gopro = Prefs.shared.videoSource == 1
        // 光流/自研链路
        if gopro {
            video.stop()
            fyd.stop()
        } else {
            video.start()
            fyd.start(host: host)
        }
        // 画面层
        goproView.isHidden = !gopro
        videoView.isHidden = gopro
        placeholderLabel.isHidden = gopro
        // FYD 专有按钮：GoPro 没有这些私有指令，直接藏掉，不做假控件
        photoButton.isHidden = gopro
        recordButton.isHidden = gopro
        camButton.isHidden = gopro

        if gopro {
            goproView.onStatus = { [weak self] text in
                self?.flashToast(text)
            }
            goproView.start(urlString: Prefs.shared.goproURL)
        } else {
            goproView.stop()
        }
    }''')
open(p, 'w', encoding='utf-8').write(s)
print('swift patch ok')
