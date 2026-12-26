import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var video = VideoReceiver()
    @StateObject private var control = FydControl()
    @StateObject private var telemetry = TelemetryReceiver()

    @State private var host = "192.168.4.1"
    @State private var telemetryPort = "14550"
    @State private var showSettings = false
    @State private var isStarted = false
    @State private var showHUD = true
    @State private var toast = ""

    private var batteryPercent: Int? {
        telemetry.telemetry.soc ?? control.batteryFromCamera
    }

    private var signalLevel: Int {
        guard video.running else { return 0 }
        if video.fps >= 15 { return 5 }
        if video.fps >= 10 { return 4 }
        if video.fps >= 5 { return 3 }
        if video.fps >= 1 { return 2 }
        if video.frameCount > 0 { return 1 }
        return 0
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            videoLayer

            if showHUD {
                VStack(spacing: 0) {
                    topBar
                    telemetryStrip
                    Spacer(minLength: 0)
                    bottomBar
                }
            }

            if !toast.isEmpty {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.72))
                        .clipShape(Capsule())
                        .padding(.bottom, 118)
                    Spacer()
                }
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSettings) {
            SettingsView(
                host: $host,
                telemetryPort: $telemetryPort,
                isStarted: isStarted,
                videoStatus: video.statusText,
                hnStatus: control.hnStatus,
                ctpStatus: control.ctpStatus,
                onApply: { newHost, newPort in
                    host = newHost
                    telemetryPort = newPort
                    restart()
                    showSettings = false
                },
                onStop: {
                    stopAll()
                    showSettings = false
                }
            )
        }
    }

    // MARK: - 画面

    @ViewBuilder
    private var videoLayer: some View {
        if let image = video.frame {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
                }
        } else {
            VStack(spacing: 14) {
                BundledImage(name: "fmd_camera_icon")
                    .frame(width: 88, height: 88)
                    .opacity(0.55)
                Text(isStarted ? "等待图传画面" : "未连接")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white.opacity(0.82))
                Text(isStarted ? "请确认手机已连接 ESP32 热点" : "点下方按钮开始接收 ESP32 中继图传")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.5))
                if isStarted {
                    HStack(spacing: 6) {
                        Circle().fill(Color.orange).frame(width: 7, height: 7)
                        Text(video.statusText)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.white.opacity(0.55))
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(modeColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(video.mode.shortName)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                    Text(video.statusText)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.48))
            .clipShape(Capsule())

            Spacer(minLength: 4)

            // 图传链路
            HStack(spacing: 4) {
                BundledImage(name: "fpv_topbar_wifi_level_5")
                    .frame(width: 20, height: 16)
                    .opacity(video.frameCount > 0 ? 1 : 0.35)
                Text("\(video.fps)fps")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.85))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.48))
            .clipShape(Capsule())

            // GPS 星数
            HStack(spacing: 4) {
                BundledImage(name: "fmd_osd_gps")
                    .frame(width: 18, height: 18)
                    .opacity((telemetry.telemetry.sats ?? 0) > 0 ? 1 : 0.45)
                Text("\(telemetry.telemetry.sats ?? 0)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(gpsColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.48))
            .clipShape(Capsule())

            // 电量
            HStack(spacing: 4) {
                BundledImage(name: batteryAsset)
                    .frame(width: 20, height: 20)
                Text(batteryText)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(batteryColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.48))
            .clipShape(Capsule())

            Button(action: { showSettings = true }) {
                BundledImage(name: "ic_fullscreen_bottombar_setting")
                    .frame(width: 26, height: 26)
                    .padding(7)
                    .background(Color.black.opacity(0.48))
                    .clipShape(Circle())
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.62), Color.black.opacity(0.0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        )
    }

    private var modeColor: Color {
        switch video.mode {
        case .idle: return .orange
        case .hn: return .green
        case .jl: return .cyan
        }
    }

    private var gpsColor: Color {
        guard let sats = telemetry.telemetry.sats else { return .white.opacity(0.6) }
        if sats >= 8 { return .green }
        if sats >= 4 { return .yellow }
        return .red
    }

    private var batteryAsset: String {
        guard let pct = batteryPercent else { return "fmd_osd_battery_nor" }
        if pct <= 15 { return "fmd_osd_battery_dangerous" }
        if pct <= 30 { return "fmd_osd_battery1_low" }
        return "fmd_osd_battery_nor"
    }

    private var batteryText: String {
        if let pct = batteryPercent { return "\(pct)%" }
        if let v = telemetry.telemetry.vbat { return String(format: "%.1fV", v) }
        return "--"
    }

    private var batteryColor: Color {
        guard let pct = batteryPercent else { return .white.opacity(0.7) }
        if pct <= 15 { return .red }
        if pct <= 30 { return .yellow }
        return .white
    }

    // MARK: - 遥测条

    private var telemetryStrip: some View {
        HStack(spacing: 6) {
            telemetryCell(title: "ALT", value: altText, unit: "m")
            telemetryCell(title: "SPD", value: speedText, unit: "m/s")
            telemetryCell(title: "BAT", value: vbatText, unit: "V")
            telemetryCell(title: "SAT", value: "\(telemetry.telemetry.sats ?? 0)", unit: "颗")
            telemetryCell(title: "HDOP", value: hdopText, unit: "")
            telemetryCell(title: "MODE", value: telemetry.telemetry.mode ?? "--", unit: "")
        }
        .padding(.horizontal, 10)
    }

    private func telemetryCell(title: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 8, weight: .semibold))
                .foregroundColor(.white.opacity(0.45))
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundColor(.white.opacity(0.45))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.42))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
        )
        .cornerRadius(7)
    }

    private var altText: String {
        guard let a = telemetry.telemetry.alt else { return "--" }
        return String(format: "%.1f", a)
    }

    private var speedText: String {
        guard let s = telemetry.telemetry.speed else { return "--" }
        return String(format: "%.1f", s)
    }

    private var vbatText: String {
        guard let v = telemetry.telemetry.vbat else { return "--" }
        return String(format: "%.1f", v)
    }

    private var hdopText: String {
        guard let h = telemetry.telemetry.hdop else { return "--" }
        return String(format: "%.1f", h)
    }

    // MARK: - 底栏

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if !control.lastAction.isEmpty {
                Text(control.lastAction)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.82))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.55))
                    .clipShape(Capsule())
            }

            HStack(spacing: 10) {
                // 连接/断开
                Button(action: toggleConnection) {
                    VStack(spacing: 3) {
                        BundledImage(name: isStarted ? "ic_turn_back_off" : "ic_turn_back_on")
                            .frame(width: 43, height: 43)
                        Text(isStarted ? "断开" : "连接")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(isStarted ? .orange : .green)
                    }
                    .frame(width: 64, height: 72)
                    .background(Color.black.opacity(0.5))
                    .cornerRadius(14)
                }
                .buttonStyle(PlainButtonStyle())

                controlButton(title: "拍照", icon: "camera.fill", color: .white) {
                    control.takePhoto()
                    flashToast("已发送拍照指令")
                }

                controlButton(
                    title: control.recording ? "停录" : "录像",
                    icon: control.recording ? "stop.circle.fill" : "record.circle",
                    color: control.recording ? .red : .white
                ) {
                    let willRecord = !control.recording
                    control.toggleRecording()
                    flashToast(willRecord ? "设备开始录像" : "设备停止录像")
                }

                controlButton(title: "清晰度", textIcon: resolutionButtonText, color: .white) {
                    control.toggleResolution()
                    flashToast("切换分辨率")
                }

                controlButton(title: "切镜头", icon: "arrow.triangle.2.circlepath.camera", color: .white) {
                    control.switchCamera()
                    flashToast("切换前后镜头")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 20)
                    .fill(Color.black.opacity(0.56))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20)
                            .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
                    )
            )
            .padding(.horizontal, 8)
        }
        .padding(.bottom, 8)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.0), Color.black.opacity(0.55)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private var resolutionButtonText: String {
        if control.cameraResolution.contains("640") { return "SD" }
        if control.cameraResolution.contains("x") { return control.cameraResolution }
        return "HD"
    }

    private func controlButton(title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(color)
                    .frame(height: 26)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background(Color.white.opacity(0.06))
            .cornerRadius(12)
        }
        .buttonStyle(PlainButtonStyle())
    }

    private func controlButton(title: String, textIcon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Text(textIcon)
                    .font(.system(size: 18, weight: .heavy, design: .rounded))
                    .foregroundColor(color)
                    .frame(height: 26)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background(Color.white.opacity(0.06))
            .cornerRadius(12)
        }
        .buttonStyle(PlainButtonStyle())
    }

    // MARK: - 连接控制

    private func toggleConnection() {
        if isStarted {
            stopAll()
        } else {
            startAll()
        }
    }

    private func startAll() {
        let port = UInt16(telemetryPort) ?? 14550
        video.onModeDetected = { mode in
            control.onVideoModeDetected(mode)
        }
        video.start()
        control.start(host: host)
        telemetry.start(port: port)
        isStarted = true
        flashToast("开始连接 \(host)")
    }

    private func stopAll() {
        video.stop()
        control.stop()
        telemetry.stop()
        isStarted = false
        flashToast("已断开")
    }

    private func restart() {
        let wasStarted = isStarted
        stopAll()
        if wasStarted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                startAll()
            }
        }
    }

    private func flashToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if toast == text { toast = "" }
        }
    }
}

// MARK: - 设置弹窗

struct SettingsView: View {
    @Binding var host: String
    @Binding var telemetryPort: String
    let isStarted: Bool
    let videoStatus: String
    let hnStatus: String
    let ctpStatus: String
    let onApply: (String, String) -> Void
    let onStop: () -> Void

    @State private var hostDraft = ""
    @State private var portDraft = ""

    var body: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("ESP32 中继地址")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.7))
                    TextField("192.168.4.1", text: $hostDraft)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .keyboardType(.numbersAndPunctuation)
                        .padding(10)
                        .background(Color.white.opacity(0.08))
                        .cornerRadius(8)
                        .foregroundColor(.white)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("遥测 UDP 端口")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.7))
                    TextField("14550", text: $portDraft)
                        .keyboardType(.numberPad)
                        .padding(10)
                        .background(Color.white.opacity(0.08))
                        .cornerRadius(8)
                        .foregroundColor(.white)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("状态")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.7))
                    statusRow("图传", videoStatus)
                    statusRow("HN 5252", hnStatus)
                    statusRow("CTP 2222", ctpStatus)
                }
                .padding(10)
                .background(Color.white.opacity(0.05))
                .cornerRadius(10)

                Text("手机先连 ESP32 热点。图传监听 UDP 5555 / 2224，控制走 TCP 5252 / 2222，遥测走 UDP 14550（MAVLink v1/v2）。")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)

                Spacer()

                Button(action: {
                    let h = hostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    let p = portDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    onApply(h.isEmpty ? "192.168.4.1" : h, p.isEmpty ? "14550" : p)
                }) {
                    Text(isStarted ? "应用并重连" : "应用并连接")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.green)
                        .cornerRadius(10)
                }

                if isStarted {
                    Button(action: onStop) {
                        Text("断开连接")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.orange)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(10)
                    }
                }
            }
            .padding(18)
            .background(Color(red: 0.07, green: 0.08, blue: 0.1).ignoresSafeArea())
            .navigationTitle("连接设置")
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
        .onAppear {
            hostDraft = host
            portDraft = telemetryPort
        }
    }

    private func statusRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.55))
            Spacer()
            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(1)
        }
    }
}

// MARK: - 素材加载

enum AssetLoader {
    static func image(_ name: String) -> UIImage? {
        if let url = Bundle.module.url(forResource: name, withExtension: "png"),
           let img = UIImage(contentsOfFile: url.path) {
            return img
        }
        return UIImage(named: name)
    }
}

struct BundledImage: View {
    let name: String
    var body: some View {
        if let img = AssetLoader.image(name) {
            Image(uiImage: img)
                .resizable()
                .interpolation(.medium)
                .aspectRatio(contentMode: .fit)
        } else {
            Color.clear
        }
    }
}
