import SwiftUI

/// 仿 DJI GO 4 全屏设置面板（照 6 张截图重做）：
/// 左栏图标标签：飞控参数 / 飞行器状态列表 / 遥控器 / 图传(HD) / 智能电池 / 相机 / 通用(•••)
struct SettingsPanelView: View {
    let isConnected: Bool
    let flightMode: String
    @Binding var host: String
    @Binding var telemetryPort: String
    let onConnect: (String, Int) -> Void
    let onDisconnect: () -> Void
    let onShowTrack: (Bool) -> Void
    let onClose: () -> Void

    @AppStorage("xjy.sound") private var soundOn = true
    @State private var tab = 6
    @State private var metricUnit = true
    @State private var showTrack = true
    @State private var coordFix = true
    @State private var rthIdx = 0
    @State private var limitIdx = 0
    @State private var novice = false
    @State private var channelAuto = true
    @State private var rcUs = true
    @State private var camVideo = false
    @State private var smartRth = false
    @State private var hostDraft = ""
    @State private var portDraft = ""

    private let tabIcons = ["fpv_topbar_mode_nor", "fpv_topbar_signal_level_5", "fpv_topbar_remote_nor",
                            "fpv_topbar_hd_nor", "fpv_topbar_battery_nor", "ic_cam_switch", ""]
    private let tabTitles = ["飞控参数设置", "飞行器状态列表", "遥控器设置", "图传设置",
                             "智能电池设置", "相机设置", "通用设置"]
    private let rthOpts = [0, 20, 25, 30, 35, 40, 45, 50]
    private let limitOpts = [0, 30, 60, 90, 120, 150, 200, 300, 500]
    private let djiGreen = Color(red: 0.094, green: 0.788, blue: 0.392)

    var body: some View {
        HStack(spacing: 0) {
            // ---- 左栏 ----
            VStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    Button(action: {
                        SoundFX.shared.click()
                        tab = i
                    }) {
                        Group {
                            if tabIcons[i].isEmpty {
                                Text("•••")
                                    .font(.system(size: 14))
                                    .foregroundColor(tab == i ? Theme.blue : Color(white: 0.89))
                            } else {
                                BundledImage(name: tabIcons[i])
                                    .frame(width: 26, height: 26)
                                    .colorMultiply(tab == i ? Theme.blue : Color(white: 0.9))
                            }
                        }
                        .frame(width: 60, height: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                }
                Spacer()
            }
            .padding(.top, 10)
            .frame(width: 60)
            .background(Color(white: 0.043).ignoresSafeArea())

            Rectangle()
                .fill(Color(red: 0.2, green: 0.325, blue: 0.42))
                .frame(width: 1)

            // ---- 右栏 ----
            VStack(spacing: 0) {
                ZStack {
                    Text(tabTitles[tab])
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                    HStack {
                        Spacer()
                        Button(action: {
                            SoundFX.shared.click()
                            onClose()
                        }) {
                            Text("✕")
                                .font(.system(size: 20))
                                .foregroundColor(Color(white: 0.81))
                                .frame(width: 46, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
                .frame(height: 48)

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        page
                    }
                    .padding(.bottom, 26)
                }
            }
        }
        .background(Color(red: 0.02, green: 0.02, blue: 0.02).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {
            hostDraft = host
            portDraft = telemetryPort
        }
    }

    // MARK: - 分页

    @ViewBuilder
    private var page: some View {
        switch tab {
        case 0: fcPage
        case 1: statusPage
        case 2: rcPage
        case 3: hdPage
        case 4: batPage
        case 5: camPage
        default: generalPage
        }
    }

    // MARK: 通用设置

    @ViewBuilder
    private var generalPage: some View {
        sectionLabel("单位")
        djiRow("参数单位") {
            Button(action: {
                SoundFX.shared.click()
                metricUnit.toggle()
            }) {
                pill(metricUnit ? "公制 (km/h)" : "英制 (mph)", selected: true)
            }
            .buttonStyle(PlainButtonStyle())
        }
        dividerRow()

        sectionLabel("视频直播")
        Button(action: { SoundFX.shared.click() }) {
            HStack {
                rowLabel("选择直播平台")
                Spacer()
                Text("›").font(.system(size: 20)).foregroundColor(Color(white: 0.54))
            }
            .frame(minHeight: 52)
            .padding(.horizontal, 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        dividerRow()

        sectionLabel("地图")
        djiRow("显示航线") {
            Toggle("", isOn: Binding(get: { showTrack }, set: { on in
                showTrack = on
                onShowTrack(on)
            }))
            .labelsHidden()
            .toggleStyle(SwitchToggleStyle(tint: djiGreen))
        }
        dividerRow()
        djiRow("坐标纠正（中国大陆地区使用）") {
            Toggle("", isOn: $coordFix)
                .labelsHidden()
                .toggleStyle(SwitchToggleStyle(tint: djiGreen))
        }
        dividerRow()

        sectionLabel("音效")
        djiRow("界面音效（按键音 + 语音播报）") {
            Toggle("", isOn: Binding(get: { soundOn }, set: { on in
                soundOn = on
                if on { SoundFX.shared.click() }
            }))
            .labelsHidden()
            .toggleStyle(SwitchToggleStyle(tint: djiGreen))
        }
        dividerRow()

        sectionLabel("连接设置")
        VStack(alignment: .leading, spacing: 8) {
            TextField("192.168.4.1", text: $hostDraft)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .keyboardType(.numbersAndPunctuation)
                .padding(10)
                .background(Color.white.opacity(0.08))
                .cornerRadius(8)
                .foregroundColor(.white)
            TextField("14550", text: $portDraft)
                .keyboardType(.numberPad)
                .padding(10)
                .background(Color.white.opacity(0.08))
                .cornerRadius(8)
                .foregroundColor(.white)
            HStack(spacing: 10) {
                Button(action: {
                    SoundFX.shared.click()
                    let h = hostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    let p = Int(portDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 14550
                    onConnect(h.isEmpty ? "192.168.4.1" : h, p)
                }) {
                    Text(isConnected ? "应用并重连" : "应用并连接")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Theme.yellow)
                        .cornerRadius(6)
                }
                .buttonStyle(PlainButtonStyle())

                if isConnected {
                    Button(action: {
                        SoundFX.shared.click()
                        onDisconnect()
                    }) {
                        Text("断开连接")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(6)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
            .padding(.top, 2)
            Text("图传 UDP 5555 / 2224 · 控制 TCP 5252 / 2222 · 遥测 UDP 14550（MAVLink）")
                .font(.system(size: 11))
                .foregroundColor(Color(white: 0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 28)
    }

    // MARK: 飞控参数设置

    @ViewBuilder
    private var fcPage: some View {
        djiRow("返航高度") {
            HStack(spacing: 8) {
                Text("(20-50m)").font(.system(size: 12)).foregroundColor(Color(white: 0.62))
                Button(action: {
                    SoundFX.shared.click()
                    rthIdx = (rthIdx + 1) % rthOpts.count
                }) {
                    stepperBox("\(rthOpts[rthIdx])")
                }
                .buttonStyle(PlainButtonStyle())
                Text("m").font(.system(size: 15)).foregroundColor(Color(white: 0.89))
            }
        }
        dividerRow()
        descText("返航时，飞行器将上升到设置的最低安全高度返航。如果前/后视障碍物感知系统正常工作，飞行器遇障会上升躲避。")

        sectionLabel("飞行限制")
        djiRow("新手模式") {
            Toggle("", isOn: $novice)
                .labelsHidden()
                .toggleStyle(SwitchToggleStyle(tint: djiGreen))
        }
        descText("新手模式下，飞行器只能在返航点的30米半径范围内飞行，飞行器飞行速度将显著变慢。")
        dividerRow()
        djiRow("限高") {
            HStack(spacing: 8) {
                Text("(20~500m)").font(.system(size: 12)).foregroundColor(Color(white: 0.62))
                Button(action: {
                    SoundFX.shared.click()
                    limitIdx = (limitIdx + 1) % limitOpts.count
                }) {
                    stepperBox("\(limitOpts[limitIdx])")
                }
                .buttonStyle(PlainButtonStyle())
                Text("m").font(.system(size: 15)).foregroundColor(Color(white: 0.89))
            }
        }
        dividerRow()
        descText("限高为飞行器相对返航点的最大飞行高度。点数值框循环切换（预览壳）。")
    }

    // MARK: 飞行器状态列表

    @ViewBuilder
    private var statusPage: some View {
        let rows: [(icon: String, name: String, value: String)] = [
            ("ic_layers", "模块自检", "正常"),
            ("fpv_topbar_mode_nor", "飞行模式", flightMode == "N/A" ? "N/A" : flightMode),
            ("mapbox_compass_icon", "指南针", "正常"),
            ("fpv_topbar_gps_nor", "IMU", "正常"),
            ("ic_adj", "电调状态", "正常"),
            ("fpv_topbar_signal_level_5", "视觉传感器", "正常"),
            ("fpv_topbar_remote_nor", "遥控器模式", "美国手"),
        ]
        VStack(spacing: 0) {
            ForEach(0..<rows.count, id: \.self) { i in
                HStack(spacing: 18) {
                    BundledImage(name: rows[i].icon)
                        .frame(width: 24, height: 24)
                        .colorMultiply(Color(white: 0.89))
                    Text(rows[i].name)
                        .font(.system(size: 15))
                        .foregroundColor(.white)
                    Spacer()
                    Text(rows[i].value)
                        .font(.system(size: 15))
                        .foregroundColor(Color(white: 0.89))
                }
                .padding(.horizontal, 24)
                .frame(height: 64)
                if i < rows.count - 1 { dividerRow() }
            }
        }
        .padding(.top, 4)
    }

    // MARK: 遥控器设置

    @ViewBuilder
    private var rcPage: some View {
        sectionLabel("摇杆模式")
        djiRow("遥控器模式") {
            HStack(spacing: 8) {
                Button(action: {
                    SoundFX.shared.click()
                    rcUs = true
                }) { pill("美国手", selected: rcUs) }
                .buttonStyle(PlainButtonStyle())
                Button(action: {
                    SoundFX.shared.click()
                    rcUs = false
                }) { pill("日本手", selected: !rcUs) }
                .buttonStyle(PlainButtonStyle())
            }
        }
        dividerRow()
        descText("美国手：左杆油门/偏航，右杆俯仰/横滚；日本手：左杆油门/俯仰，右杆偏航/横滚。")
        sectionLabel("信号")
        djiRow("遥控器信号强度") {
            Text(isConnected ? "100%" : "N/A").font(.system(size: 14)).foregroundColor(Color(white: 0.89))
        }
        dividerRow()
        djiRow("遥控器固件") {
            Text("N/A").font(.system(size: 14)).foregroundColor(Color(white: 0.89))
        }
        dividerRow()
    }

    // MARK: 相机设置

    @ViewBuilder
    private var camPage: some View {
        sectionLabel("拍摄模式")
        djiRow("拍摄模式") {
            HStack(spacing: 8) {
                Button(action: {
                    SoundFX.shared.click()
                    camVideo = false
                }) { pill("拍照", selected: !camVideo) }
                .buttonStyle(PlainButtonStyle())
                Button(action: {
                    SoundFX.shared.click()
                    camVideo = true
                }) { pill("录像", selected: camVideo) }
                .buttonStyle(PlainButtonStyle())
            }
        }
        dividerRow()
        sectionLabel("相机参数")
        ForEach(["分辨率", "帧率", "ISO", "快门"], id: \.self) { name in
            djiRow(name) {
                Text("N/A").font(.system(size: 14)).foregroundColor(Color(white: 0.89))
            }
            dividerRow()
        }
        descText("设备已连接时，主界面右下大快门＝拍照，走 FydControl 下发指令。")
    }

    // MARK: 图传设置

    @ViewBuilder
    private var hdPage: some View {
        djiRow("信道模式") {
            HStack(spacing: 10) {
                Button(action: {
                    SoundFX.shared.click()
                    channelAuto = true
                }) { pill("自动选择", selected: channelAuto) }
                .buttonStyle(PlainButtonStyle())
                Button(action: {
                    SoundFX.shared.click()
                    channelAuto = false
                }) { pill("自定义", selected: !channelAuto) }
                .buttonStyle(PlainButtonStyle())
            }
        }
        dividerRow()
        NoiseChartView(hasData: isConnected)
            .frame(height: 168)
            .padding(.top, 8)
        HStack(spacing: 16) {
            Text("▍当前信道").foregroundColor(Theme.blue)
            Text("▍信道干扰较少").foregroundColor(Color(red: 0.30, green: 0.85, blue: 0.39))
            Text("▍信道干扰较多").foregroundColor(Color(red: 0.90, green: 0.28, blue: 0.30))
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
        dividerRow()
        descText("自动选择：飞行器自动挑选干扰最小的信道；自定义：在 13–20 信道里手动指定。")
    }

    // MARK: 智能电池设置

    @ViewBuilder
    private var batPage: some View {
        let cells = isConnected ? ["3.85V", "3.86V", "3.84V", "3.85V"] : ["N/A", "N/A", "N/A", "N/A"]
        HStack(alignment: .center, spacing: 0) {
            ForEach(0..<4, id: \.self) { i in
                VStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color(white: 0.54), lineWidth: 1)
                        .frame(width: 44, height: 56)
                    Text(cells[i])
                        .font(.system(size: 12))
                        .foregroundColor(Color(white: 0.89))
                }
                .frame(maxWidth: .infinity)
            }
            VStack(spacing: 6) {
                Text("电压").font(.system(size: 12)).foregroundColor(Color(white: 0.62))
                Text(isConnected ? "15.4V" : "N/A").font(.system(size: 14)).foregroundColor(Color(white: 0.89))
            }
            .frame(width: 56)
            VStack(spacing: 6) {
                Text("温度").font(.system(size: 12)).foregroundColor(Color(white: 0.62))
                Text(isConnected ? "32℃" : "N/A").font(.system(size: 14)).foregroundColor(Color(white: 0.89))
            }
            .frame(width: 56)
        }
        .padding(.horizontal, 28)
        .padding(.top, 18)
        .padding(.bottom, 10)
        dividerRow()

        djiRow("严重低电量警报") {
            HStack(spacing: 8) {
                Slider(value: .constant(isConnected ? 0.10 : 0), in: 0...1)
                    .disabled(true)
                    .opacity(isConnected ? 1 : 0.45)
                    .frame(maxWidth: 150)
                    .tint(Theme.blue)
                Text(isConnected ? "10%" : "N/A").font(.system(size: 14)).foregroundColor(Color(white: 0.89))
            }
        }
        dividerRow()
        djiRow("低电量警报") {
            HStack(spacing: 8) {
                Slider(value: .constant(isConnected ? 0.30 : 0), in: 0...1)
                    .disabled(true)
                    .opacity(isConnected ? 1 : 0.45)
                    .frame(maxWidth: 150)
                    .tint(Theme.blue)
                Text(isConnected ? "30%" : "N/A").font(.system(size: 14)).foregroundColor(Color(white: 0.89))
            }
        }
        dividerRow()
        djiRow("低电量智能返航") {
            Toggle("", isOn: $smartRth)
                .labelsHidden()
                .toggleStyle(SwitchToggleStyle(tint: djiGreen))
        }
        dividerRow()
        djiRow("飞行时间") {
            Text("N/A").font(.system(size: 14)).foregroundColor(Color(white: 0.89))
        }
        dividerRow()
    }

    // MARK: - 小组件

    private func sectionLabel(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 13))
            .foregroundColor(Color(white: 0.54))
            .padding(.leading, 28)
            .padding(.trailing, 28)
            .padding(.top, 18)
            .padding(.bottom, 6)
    }

    private func rowLabel(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 15))
            .foregroundColor(.white)
    }

    private func djiRow<V: View>(_ title: String, @ViewBuilder trailing: () -> V) -> some View {
        HStack(spacing: 8) {
            rowLabel(title)
            Spacer(minLength: 8)
            trailing()
        }
        .frame(minHeight: 52)
        .padding(.horizontal, 28)
    }

    private func dividerRow() -> some View {
        Rectangle()
            .fill(Color.white.opacity(0.12))
            .frame(height: 1)
            .padding(.horizontal, 28)
    }

    private func descText(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 12))
            .foregroundColor(Color(white: 0.62))
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 28)
            .padding(.trailing, 28)
            .padding(.top, 2)
            .padding(.bottom, 10)
    }

    private func pill(_ t: String, selected: Bool) -> some View {
        Text(t)
            .font(.system(size: 13))
            .foregroundColor(selected ? Theme.blue : .white)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(selected ? Theme.blue : Color(white: 0.75), lineWidth: 1)
            )
    }

    private func stepperBox(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 15))
            .foregroundColor(Theme.blue)
            .frame(width: 66, height: 34)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.white, lineWidth: 1)
            )
    }
}

// MARK: - 图传噪声柱状图（y: -60 ~ -100 dBm，x: 13 ~ 20 信道）

struct NoiseChartView: View {
    let hasData: Bool

    private let channels = [13, 14, 15, 16, 17, 18, 19, 20]
    private let noise: [Double] = [-82, -88, -76, -84, -90, -74, -86, -92]

    var body: some View {
        Canvas { ctx, size in
            let left: CGFloat = 46, right: CGFloat = 14, top: CGFloat = 10
            let bottom = size.height - 26
            let chartLeft = left + 4
            let chartRight = size.width - right

            // y 轴刻度
            for v in stride(from: -60, through: -100, by: -10) {
                let y = top + CGFloat(v + 60) / -40.0 * (bottom - top)
                ctx.draw(Text("\(v)").font(.system(size: 11)).foregroundColor(Color(white: 0.89)),
                         at: CGPoint(x: left - 6, y: y), anchor: .trailing)
            }

            // 竖排“噪声(dBm)”
            var lctx = ctx
            lctx.translateBy(x: 14, y: (top + bottom) / 2)
            lctx.rotate(by: .degrees(-90))
            lctx.draw(Text("噪声(dBm)").font(.system(size: 10)).foregroundColor(Color(white: 0.74)),
                      at: .zero)

            // 水平网格线
            for v in stride(from: -60, through: -100, by: -10) {
                let y = top + CGFloat(v + 60) / -40.0 * (bottom - top)
                var line = Path()
                line.move(to: CGPoint(x: chartLeft, y: y))
                line.addLine(to: CGPoint(x: chartRight, y: y))
                ctx.stroke(line, with: .color(.white.opacity(0.13)), lineWidth: 1)
            }

            // 柱 + x 标签
            let n = channels.count
            let slot = (chartRight - chartLeft) / CGFloat(n)
            for i in 0..<n {
                let cx = chartLeft + slot * (CGFloat(i) + 0.5)
                ctx.draw(Text("\(channels[i])").font(.system(size: 13)).foregroundColor(Color(white: 0.89)),
                         at: CGPoint(x: cx, y: bottom + 16))
                guard hasData else { continue }
                var dbm = max(-100, min(-60, noise[i]))
                dbm = -dbm
                let y = top + CGFloat(dbm - 60) / 40.0 * (bottom - top)
                let color: Color
                if i == 2 { color = Theme.blue }                                  // 当前信道
                else if noise[i] > -80 { color = Color(red: 0.90, green: 0.28, blue: 0.30) } // 干扰较多
                else { color = Color(red: 0.30, green: 0.85, blue: 0.39) }        // 干扰较少
                let bar = Path(CGRect(x: cx - 1.5, y: y, width: 3, height: bottom - y))
                ctx.fill(bar, with: .color(color))
            }
        }
    }
}