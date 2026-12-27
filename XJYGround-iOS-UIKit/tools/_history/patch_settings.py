p = 'SettingsViewController.swift'
s = open(p, encoding='utf-8').read()

def rep(old, new, cnt=1):
    global s
    assert s.count(old) == cnt, (s.count(old), old[:70])
    s = s.replace(old, new)

# 在「连接设置」之前插入图传来源选择 + GoPro 地址
rep('''        stack.addArrangedSubview(sectionTitle("连接设置"))''',
'''        stack.addArrangedSubview(sectionTitle("图传来源"))
        let srcSeg = UISegmentedControl(items: ["自研图传 FYD", "GoPro HERO3"])
        srcSeg.selectedSegmentIndex = Prefs.shared.videoSource == 1 ? 1 : 0
        srcSeg.selectedSegmentTintColor = Theme.green
        srcSeg.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let srcTarget = ClosureTarget { sender in
            if let s = sender as? UISegmentedControl {
                SoundFX.shared.click()
                Prefs.shared.videoSource = s.selectedSegmentIndex
            }
        }
        targets.append(srcTarget)
        srcSeg.addTarget(srcTarget, action: #selector(ClosureTarget.fire(_:)), for: .valueChanged)
        stack.addArrangedSubview(card([
            makeLabel("图传来源", size: 12, weight: .semibold, color: UIColor.white.withAlphaComponent(0.85)),
            srcSeg,
            makeLabel("GoPro 走 HLS 直播（8080 的 m3u8），自研图传走 UDP 5555/2224。切换后点「应用并连接」生效。",
                      size: 11, weight: .regular, color: UIColor.white.withAlphaComponent(0.5)),
        ]))

        let (grow, gf) = fieldRow("GoPro 直播地址", value: Prefs.shared.goproURL, keyboard: .URL)
        goproField = gf
        stack.addArrangedSubview(card([grow]))

        stack.addArrangedSubview(sectionTitle("连接设置"))''')

# 「应用并连接」里保存 GoPro 地址
rep('''            self.onApply?(newHost, newPort)''',
'''            if let g = self.goproField?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !g.isEmpty {
                Prefs.shared.goproURL = g
            }
            self.onApply?(newHost, newPort)''')

# 属性声明
rep('''    var host: String = "192.168.4.1"''',
'''    private var goproField: UITextField?
    var host: String = "192.168.4.1"''')

open(p, 'w', encoding='utf-8').write(s)
print('settings ok')
