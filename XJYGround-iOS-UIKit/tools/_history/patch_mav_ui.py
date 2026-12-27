import io

# ---- SocketSupport: 加 isConnected ----
p = 'SocketSupport.swift'
s = open(p, encoding='utf-8').read()
assert 'var isConnected' not in s
s = s.replace('''    var onDisconnected: ((String) -> Void)?

    private var fd: Int32 = -1''',
'''    var onDisconnected: ((String) -> Void)?

    /// 当前 socket 是否已连上（上层用它判断该走 TCP 还是退回 UDP）
    var isConnected: Bool { return fd >= 0 }

    private var fd: Int32 = -1''')
open(p, 'w', encoding='utf-8').write(s)

# ---- Prefs: telemetryTcp ----
p = 'Prefs.swift'
s = open(p, encoding='utf-8').read()
s = s.replace('''    @Published var goproURL: String { didSet { save(goproURL, "xjy.goproURL") } }''',
'''    @Published var goproURL: String { didSet { save(goproURL, "xjy.goproURL") } }
    /// MAVLink 遥测方式：false = UDP 监听（默认 14550），true = TCP 主动连（SITL/路由器常用 5760）
    @Published var telemetryTcp: Bool { didSet { save(telemetryTcp, "xjy.telemetryTcp") } }''')
s = s.replace('''            "xjy.goproURL": "http://10.5.5.9:8080/live/amba.m3u8",
        ])''',
'''            "xjy.goproURL": "http://10.5.5.9:8080/live/amba.m3u8",
            "xjy.telemetryTcp": false,
        ])''')
s = s.replace('''        videoSource = d.integer(forKey: "xjy.videoSource")''',
'''        videoSource = d.integer(forKey: "xjy.videoSource")
        telemetryTcp = d.bool(forKey: "xjy.telemetryTcp")''')
open(p, 'w', encoding='utf-8').write(s)

# ---- FlyViewController: 传 transport ----
p = 'FlyViewController.swift'
s = open(p, encoding='utf-8').read()
s = s.replace('''        telemetry.start(host: host, port: telemetryPort)
        applyVideoSource()''',
'''        telemetry.start(host: host, port: telemetryPort,
                        transport: Prefs.shared.telemetryTcp ? .tcp : .udp)
        applyVideoSource()''')
s = s.replace('''        telemetry.start(host: host, port: telemetryPort)
        video.start()''',
'''        telemetry.start(host: host, port: telemetryPort,
                        transport: Prefs.shared.telemetryTcp ? .tcp : .udp)
        video.start()''')
open(p, 'w', encoding='utf-8').write(s)

# ---- Settings: 遥测传输选择 ----
p = 'SettingsViewController.swift'
s = open(p, encoding='utf-8').read()
old = '''        stack.addArrangedSubview(sectionTitle("连接设置"))'''
new = '''        stack.addArrangedSubview(sectionTitle("遥测链路"))
        let trSeg = UISegmentedControl(items: ["UDP 监听", "TCP 连接"])
        trSeg.selectedSegmentIndex = Prefs.shared.telemetryTcp ? 1 : 0
        trSeg.selectedSegmentTintColor = Theme.green
        trSeg.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let trTarget = ClosureTarget { sender in
            if let s = sender as? UISegmentedControl {
                SoundFX.shared.click()
                Prefs.shared.telemetryTcp = (s.selectedSegmentIndex == 1)
            }
        }
        targets.append(trTarget)
        trSeg.addTarget(trTarget, action: #selector(ClosureTarget.fire(_:)), for: .valueChanged)
        stack.addArrangedSubview(card([
            makeLabel("MAVLink 遥测方式", size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.85)),
            trSeg,
            makeLabel("UDP 监听：飞控/中继往手机发（QGC 默认 14550）。TCP 连接：App 主动连对端（SITL / mavlink-router 常 5760）。",
                      size: 11, weight: .regular, color: UIColor.white.withAlphaComponent(0.5)),
        ]))

        stack.addArrangedSubview(sectionTitle("连接设置"))'''
assert s.count(old) == 1
s = s.replace(old, new)
open(p, 'w', encoding='utf-8').write(s)
print('mav transport ui ok')
