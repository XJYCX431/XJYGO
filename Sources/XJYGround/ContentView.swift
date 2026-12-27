import Combine
import SwiftUI
import UIKit

// MARK: - 配色（照 DJI GO 截图取样）

enum Theme {
    static let yellow = Color(red: 1.0, green: 0.757, blue: 0.008)        // #FFC102
    static let blue = Color(red: 32.0 / 255.0, green: 164.0 / 255.0, blue: 247.0 / 255.0)
    static let green = Color(red: 0.22, green: 0.83, blue: 0.42)          // #38D36B
    static let label = Color(white: 0.62)
    static let value = Color(white: 0.89)
    static let dim = Color(white: 0.55)
    static let dialogBG = Color(white: 0.035)
}

// MARK: - 主界面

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

    @State private var mapMode = true              // true = 小地图，false = 姿态球
    @State private var aeLocked = false
    @State private var showTakeoffConfirm = false
    @State private var showRTHConfirm = false
    @State private var zoomLevel: CGFloat = 0.10

    // Bing 小地图
    @State private var mapZoom = 16
    @State private var mapStyleIdx = 0
    @State private var mapFollow = true
    @State private var lowBatteryWarned = false
    private let mapStyles = ["h", "r", "a"]
    private let mapStyleNames = ["混合", "道路", "卫星"]

    // 实时遥测派生：返航点 / 航迹 / 飞行计时 / 垂直速度 / 全屏地图
    @State private var homeCoord: (Double, Double)?
    @State private var track: [(Double, Double)] = []
    @State private var flightSeconds = 0
    @State private var showFullMap = false
    @State private var showTrack = true
    @State private var fullMapZoom = 15
    @State private var verticalSpeed: Double = 0
    @State private var lastAltSample: (Double, Date)?
    private let flightTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    // MARK: 数据派生

    private var statusTitle: String {
        if !isStarted { return "设备未连接" }
        return telemetry.telemetry.mode ?? "已连接"
    }

    private var batteryPercent: Int? {
        telemetry.telemetry.soc ?? control.batteryFromCamera
    }

    private var signalLevel: Int {
        guard isStarted else { return 0 }
        if video.fps >= 15 { return 5 }
        if video.fps >= 10 { return 4 }
        if video.fps >= 5 { return 3 }
        if video.fps >= 1 { return 2 }
        if video.frameCount > 0 { return 1 }
        return 0
    }

    private var topModeText: String {
        guard isStarted else { return "N/A" }
        return telemetry.telemetry.mode ?? "GPS"
    }

    private var topBatteryText: String {
        if let pct = batteryPercent { return "\(pct)%" }
        return "N/A"
    }

    /// 大圆距离（米）
    private func distanceMeters(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let R = 6371000.0
        let dLat = (b.0 - a.0) * .pi / 180
        let dLon = (b.1 - a.1) * .pi / 180
        let la1 = a.0 * .pi / 180, la2 = b.0 * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(la1) * cos(la2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * R * asin(min(1, sqrt(h)))
    }

    /// a → b 的方位角（度，0=北，顺时针）
    private func bearingDeg(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let la1 = a.0 * .pi / 180, la2 = b.0 * .pi / 180
        let dLon = (b.1 - a.1) * .pi / 180
        let y = sin(dLon) * cos(la2)
        let x = cos(la1) * sin(la2) - sin(la1) * cos(la2) * cos(dLon)
        var deg = atan2(y, x) * 180 / .pi
        if deg < 0 { deg += 360 }
        return deg
    }

    /// 飞机到返航点的距离（米）
    private var distMeters: Double? {
        guard isStarted, let h = homeCoord, let c = telemetryCoord else { return nil }
        return distanceMeters(h, c)
    }

    /// 飞机看返航点的方位（姿态球 H 标记用）
    private var homeBearing: Double? {
        guard let h = homeCoord, let c = telemetryCoord, let d = distMeters, d > 2 else { return nil }
        return bearingDeg(c, h)
    }

    private var distText: String {
        guard let d = distMeters else { return "N/A" }
        return d >= 1000 ? String(format: "%.2fkm", d / 1000) : String(format: "%.0fm", d)
    }

    private var mapHeading: Double? {
        isStarted ? telemetry.telemetry.heading : nil
    }

    private var altText: String {
        guard isStarted, let a = telemetry.telemetry.alt else { return "N/A" }
        return String(format: "%.1fm", a)
    }

    private var hsText: String {
        guard isStarted, let s = telemetry.telemetry.speed else { return "N/A" }
        return String(format: "%.1fm/s", s)
    }

    private var vsText: String {
        guard isStarted else { return "N/A" }
        return String(format: "%.1fm/s", verticalSpeed)
    }

    private var timeText: String {
        guard isStarted else { return "N/A" }
        return String(format: "%02d:%02d", flightSeconds / 60, flightSeconds % 60)
    }

    /// 真实遥测坐标（没收到或仍是 0,0 时返回 nil）
    private var telemetryCoord: (Double, Double)? {
        guard let la = telemetry.telemetry.lat, let lo = telemetry.telemetry.lon,
              abs(la) > 0.01 || abs(lo) > 0.01 else { return nil }
        return (la, lo)
    }

    private var mapLat: Double { telemetryCoord?.0 ?? 27.515 }
    private var mapLon: Double { telemetryCoord?.1 ?? 120.425 }

    // MARK: Body

    var body: some View {
        ZStack {
            videoLayer

            if showHUD {
                hudLayer
            }

            if showFullMap {
                fullMapOverlay
            }

            if showSettings {
                SettingsPanelView(
                    isConnected: isStarted,
                    flightMode: topModeText,
                    host: $host,
                    telemetryPort: $telemetryPort,
                    onConnect: { newHost, newPort in
                        host = newHost
                        telemetryPort = String(newPort)
                        restart()
                        showSettings = false
                    },
                    onDisconnect: {
                        stopAll()
                        showSettings = false
                    },
                    onShowTrack: { on in
                        showTrack = on
                    },
                    onClose: { showSettings = false }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            }

            if showTakeoffConfirm {
                ConfirmDialog(
                    kind: .takeoff,
                    onCancel: {
                        SoundFX.shared.click()
                        showTakeoffConfirm = false
                    },
                    onConfirm: {
                        showTakeoffConfirm = false
                        SoundFX.shared.confirm()
                        guard isStarted else {
                            flashToast("未连接：指令未发送")
                            return
                        }
                        for frame in MavlinkCommands.takeoffSequence(altMeters: 3.0) {
                            telemetry.send(frame)
                        }
                        SoundFX.shared.voice("自动起飞")
                        flashToast("已发送起飞指令（MAVLink ARM+TAKEOFF 3m）")
                    }
                )
            }

            if showRTHConfirm {
                ConfirmDialog(
                    kind: .rth,
                    onCancel: {
                        SoundFX.shared.click()
                        showRTHConfirm = false
                    },
                    onConfirm: {
                        showRTHConfirm = false
                        SoundFX.shared.confirm()
                        guard isStarted else {
                            flashToast("未连接：指令未发送")
                            return
                        }
                        telemetry.send(MavlinkCommands.rtl())
                        SoundFX.shared.voice("开始返航")
                        flashToast("已发送返航指令（MAVLink RTL）")
                    }
                )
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
                        .padding(.bottom, 120)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onChange(of: batteryPercent) { newValue in
            guard let pct = newValue else { return }
            if pct <= 15 && !lowBatteryWarned {
                lowBatteryWarned = true
                SoundFX.shared.warn()
                SoundFX.shared.voice("电量低")
            } else if pct > 15 {
                lowBatteryWarned = false
            }
        }
        .onReceive(flightTimer) { _ in
            if isStarted && (telemetry.telemetry.armed ?? true) {
                flightSeconds += 1
            }
        }
        .onChange(of: telemetry.telemetry.lat) { _ in
            updateTrackAndHome()
        }
        .onChange(of: telemetry.telemetry.alt) { newAlt in
            updateVerticalSpeed(newAlt)
        }
    }

    // MARK: - 画面层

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
            ZStack {
                // 仿 DJI GO 设备未连接时的上黑下灰渐变
                LinearGradient(
                    colors: [Color.black, Color(white: 0.37)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                if isStarted {
                    Text("等待图传画面…")
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.3))
                }
            }
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
            }
        }
    }

    // MARK: - HUD 整体

    private var hudLayer: some View {
        ZStack {
            topBar
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            cameraRow

            leftButtons

            // 右上：相机切换
            Button(action: {
                SoundFX.shared.click()
                control.switchCamera()
                flashToast("切换相机")
            }) {
                BundledImage(name: "ic_cam_switch")
                    .frame(width: 36, height: 36)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .padding(.top, 104)
            .padding(.trailing, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            // 右侧：变焦刻度条
            ZoomBarView(level: $zoomLevel)
                .frame(width: 36, height: 130)
                .padding(.top, 132)
                .padding(.trailing, 46)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            // 右侧：大快门（拍照）
            Button(action: {
                SoundFX.shared.shutter()
                control.takePhoto()
                flashToast("已发送拍照指令")
            }) {
                ShutterButtonView()
            }
            .buttonStyle(PlainButtonStyle())
            .padding(.top, 172)
            .padding(.trailing, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            // 右侧：设置（滑杆图标）
            Button(action: {
                SoundFX.shared.click()
                showSettings = true
            }) {
                BundledImage(name: "ic_adj")
                    .frame(width: 32, height: 32)
                    .padding(5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .padding(.top, 238)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            // 右下：回放
            Button(action: {
                SoundFX.shared.click()
                flashToast("回放（未接入）")
            }) {
                BundledImage(name: "ic_fullscreen_bottombar_playback")
                    .frame(width: 34, height: 34)
                    .padding(3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .padding(.trailing, 6)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)

            // 左下：小地图 / 姿态球
            bottomLeftCorner

            // 底部：D / H / H.S / V.S / 飞行时间
            bottomTelemetry
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 0) {
            Text("XJY")
                .font(.system(size: 16, weight: .heavy))
                .italic()
                .foregroundColor(.white)
                .frame(width: 44, height: 28)
                .padding(.leading, 10)

            ZStack(alignment: .leading) {
                BundledImage(name: "tab_bg")
                    .frame(width: 140, height: 28)
                Text(statusTitle)
                    .font(.system(size: 12))
                    .foregroundColor(Color(white: 0.89))
                    .lineLimit(1)
                    .padding(.leading, 22)
            }
            .frame(width: 140, height: 28)
            .contentShape(Rectangle())
            .onTapGesture {
                SoundFX.shared.click()
                showSettings = true
            }

            Spacer(minLength: 4)

            HStack(spacing: 7) {
                // 飞行模式
                HStack(spacing: 3) {
                    BundledImage(name: "fpv_topbar_mode_nor")
                        .frame(width: 20, height: 20)
                    Text(topModeText)
                        .font(.system(size: 11))
                        .foregroundColor(Color(white: 0.91))
                }

                // GPS
                BundledImage(name: "fpv_topbar_gps_nor")
                    .frame(width: 20, height: 20)
                    .opacity(isStarted ? 1 : 0.75)

                // 图传信号
                BundledImage(name: "fpv_topbar_signal_level_\(signalLevel)")
                    .frame(width: 20, height: 20)

                // 遥控器
                BundledImage(name: "fpv_topbar_remote_nor")
                    .frame(width: 20, height: 20)

                // HD
                BundledImage(name: "fpv_topbar_hd_nor")
                    .frame(width: 22, height: 20)

                // 电池
                HStack(spacing: 2) {
                    BundledImage(name: "fpv_topbar_battery_nor")
                        .frame(width: 20, height: 20)
                        .opacity(batteryPercent == nil ? 0.45 : 1)
                    Text(topBatteryText)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.green)
                }

                // 更多
                Button(action: {
                    SoundFX.shared.click()
                    showSettings = true
                }) {
                    Text("•••")
                        .font(.system(size: 12))
                        .foregroundColor(.white)
                        .frame(width: 30, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.trailing, 6)
        }
        .frame(height: 28)
        .background(Color.black.ignoresSafeArea(edges: [.top, .horizontal]))
    }

    // MARK: - 相机参数条（ISO / SHUTTER / EV / WB / SD / CAPACITY + AE）

    private var cameraRow: some View {
        HStack(alignment: .center, spacing: 0) {
            paramCell("ISO", "N/A", 36)
            paramCell("SHUTTER", "N/A", 52)
            paramCell("EV", "N/A", 30)
            paramCell("WB", "N/A", 30)
            paramCell("SD", "N/A", 32).padding(.leading, 4)
            paramCell("CAPACITY", "N/A", 54)

            Button(action: {
                SoundFX.shared.click()
                aeLocked.toggle()
                flashToast(aeLocked ? "AE 已锁定" : "AE 已解锁")
            }) {
                BundledImage(name: "ae_box")
                    .frame(width: 34, height: 34)
                    .opacity(aeLocked ? 1 : 0.72)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .padding(.leading, 6)
        }
        .padding(.top, 44)
        .padding(.trailing, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    private func paramCell(_ label: String, _ value: String, _ width: CGFloat) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 8))
                .foregroundColor(Color(white: 0.55))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: width - 2)
            Text(value)
                .font(.system(size: 13))
                .foregroundColor(Color(white: 0.72))
        }
        .frame(width: width, alignment: .center)
    }

    // MARK: - 左侧：自动起飞 / 自动返航

    private var leftButtons: some View {
        VStack(spacing: 44) {
            Button(action: {
                showTakeoffConfirm = true
                SoundFX.shared.popup()
            }) {
                BundledImage(name: "ic_takeoff")
                    .frame(width: 36, height: 36)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())

            Button(action: {
                showRTHConfirm = true
                SoundFX.shared.popup()
            }) {
                BundledImage(name: "ic_rth")
                    .frame(width: 36, height: 36)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.leading, 12)
        .padding(.top, 104)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - 左下：Bing 小地图 / 姿态球

    private var bottomLeftCorner: some View {
        Group {
            if mapMode {
                ZStack {
                    BingMiniMapView(
                        lat: mapLat,
                        lon: mapLon,
                        zoom: mapZoom,
                        style: mapStyles[mapStyleIdx],
                        follow: $mapFollow,
                        showTrack: showTrack,
                        heading: mapHeading,
                        home: homeCoord,
                        track: track,
                        onSingleTap: {
                            SoundFX.shared.click()
                            showFullMap = true
                        }
                    )
                    .frame(width: 160, height: 90)
                    .clipped()

                    mapOverlayControls
                        .frame(width: 160, height: 90)
                }
                .padding(.leading, 15)
                .padding(.bottom, 15)
            } else {
                Button(action: {
                    SoundFX.shared.click()
                    mapMode = true
                    flashToast("小地图（Bing·" + mapStyleNames[mapStyleIdx] + "）")
                }) {
                    AttitudeBallView(
                        heading: telemetry.telemetry.heading ?? 0,
                        pitch: telemetry.telemetry.pitch ?? 0,
                        roll: telemetry.telemetry.roll ?? 0,
                        homeBearing: homeBearing,
                        homeDistance: distMeters
                    )
                    .frame(width: 110, height: 115)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
                .padding(.leading, 14)
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    /// 小地图上叠的按钮：左上罗盘（切姿态球）、右上定位回正、左下缩放、右下图层
    private var mapOverlayControls: some View {
        ZStack {
            // 左上：罗盘 → 姿态球
            Button(action: {
                SoundFX.shared.click()
                mapMode = false
                flashToast("姿态球")
            }) {
                BundledImage(name: "mapbox_compass_icon")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            // 右上：定位回正（重新跟随目标点）
            Button(action: {
                SoundFX.shared.click()
                mapFollow = true
            }) {
                BundledImage(name: "ic_locate")
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            // 右下：图层切换（混合 → 道路 → 卫星）
            Button(action: {
                SoundFX.shared.click()
                mapStyleIdx = (mapStyleIdx + 1) % mapStyles.count
                mapFollow = true
                flashToast("地图图层：" + mapStyleNames[mapStyleIdx])
            }) {
                BundledImage(name: "ic_layers")
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)

            // 左下：+ / -
            VStack(spacing: 2) {
                Button(action: {
                    SoundFX.shared.click()
                    mapZoom = min(19, mapZoom + 1)
                }) {
                    Text("+")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 18, height: 18)
                        .background(Color.black.opacity(0.6))
                        .cornerRadius(3)
                }
                .buttonStyle(PlainButtonStyle())

                Button(action: {
                    SoundFX.shared.click()
                    mapZoom = max(3, mapZoom - 1)
                }) {
                    Text("−")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 18, height: 18)
                        .background(Color.black.opacity(0.6))
                        .cornerRadius(3)
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
    }

    // MARK: - 全屏 Bing 地图（点小地图打开）

    private var fullMapInfoText: String {
        var parts: [String] = []
        parts.append(String(format: "%.5f, %.5f", mapLat, mapLon))
        if isStarted, let h = telemetry.telemetry.heading {
            parts.append(String(format: "航向 %.0f°", h))
        }
        parts.append("D " + distText)
        parts.append("H " + altText)
        return parts.joined(separator: " · ")
    }

    private var fullMapOverlay: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            BingMiniMapView(
                lat: mapLat,
                lon: mapLon,
                zoom: fullMapZoom,
                style: mapStyles[mapStyleIdx],
                follow: $mapFollow,
                showTrack: showTrack,
                heading: mapHeading,
                home: homeCoord,
                track: track
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button(action: {
                        SoundFX.shared.click()
                        showFullMap = false
                    }) {
                        Text("关闭")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.black.opacity(0.62))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(PlainButtonStyle())

                    Text("地图 · Bing " + mapStyleNames[mapStyleIdx])
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.62))
                        .clipShape(Capsule())

                    Spacer()

                    Button(action: {
                        SoundFX.shared.click()
                        fullMapZoom = max(3, fullMapZoom - 1)
                    }) {
                        Text("−")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 32, height: 30)
                            .background(Color.black.opacity(0.62))
                            .cornerRadius(6)
                    }
                    .buttonStyle(PlainButtonStyle())

                    Button(action: {
                        SoundFX.shared.click()
                        fullMapZoom = min(19, fullMapZoom + 1)
                    }) {
                        Text("+")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 32, height: 30)
                            .background(Color.black.opacity(0.62))
                            .cornerRadius(6)
                    }
                    .buttonStyle(PlainButtonStyle())

                    Button(action: {
                        SoundFX.shared.click()
                        mapStyleIdx = (mapStyleIdx + 1) % mapStyles.count
                        flashToast("地图图层：" + mapStyleNames[mapStyleIdx])
                    }) {
                        Text(mapStyleNames[mapStyleIdx])
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Theme.yellow)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(PlainButtonStyle())

                    Button(action: {
                        SoundFX.shared.click()
                        mapFollow = true
                    }) {
                        BundledImage(name: "ic_locate")
                            .frame(width: 20, height: 20)
                            .padding(5)
                            .background(Color.black.opacity(0.62))
                            .cornerRadius(6)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                Spacer()

                HStack {
                    Text(fullMapInfoText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.white.opacity(0.92))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.55))
                        .cornerRadius(6)
                    Spacer()
                    if !mapFollow {
                        Text("已暂停跟随 · 点准星回正")
                            .font(.system(size: 11))
                            .foregroundColor(Theme.yellow)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.55))
                            .cornerRadius(6)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
    }

    // MARK: - 底部遥测（D / H / H.S / V.S / 飞行时间）

    private var bottomTelemetry: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .lastTextBaseline, spacing: 0) {
                teleCell("D", distText, 104)
                teleCell("H", altText, nil)
            }
            HStack(alignment: .lastTextBaseline, spacing: 0) {
                teleCell("H.S", hsText, 99)
                teleCell("V.S", vsText, 133)
                HStack(alignment: .center, spacing: 4) {
                    BundledImage(name: "ic_time")
                        .frame(width: 17, height: 20)
                    Text(timeText)
                        .font(.system(size: 19))
                        .foregroundColor(Theme.value)
                }
            }
        }
        .padding(.leading, 196)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    private func teleCell(_ label: String, _ value: String, _ width: CGFloat?) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(Theme.label)
            Text(value)
                .font(.system(size: 19))
                .foregroundColor(Theme.value)
                .lineLimit(1)
        }
        .frame(width: width, alignment: .leading)
    }

    // MARK: - 连接控制

    private func startAll() {
        let port = UInt16(telemetryPort) ?? 14550
        video.onModeDetected = { mode in
            control.onVideoModeDetected(mode)
        }
        video.start()
        control.start(host: host)
        telemetry.start(host: host, port: port)
        isStarted = true
        flightSeconds = 0
        track.removeAll()
        homeCoord = nil
        verticalSpeed = 0
        lastAltSample = nil
        SoundFX.shared.connect()
        flashToast("开始连接 \(host)")
    }

    private func stopAll(sound: Bool = true) {
        video.stop()
        control.stop()
        telemetry.stop()
        isStarted = false
        if sound { SoundFX.shared.disconnect() }
        flashToast("已断开")
    }

    private func restart() {
        // 重连时只响一次「连接」音，不播「断开」音
        stopAll(sound: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            startAll()
        }
    }

    /// 收到新坐标：首个有效点记为返航点，移动超过 1.5m 就追加航迹（最多 400 点）
    private func updateTrackAndHome() {
        guard isStarted, let c = telemetryCoord else { return }
        if homeCoord == nil { homeCoord = c }
        if let last = track.last {
            if distanceMeters(last, c) >= 1.5 {
                track.append(c)
                if track.count > 400 { track.removeFirst(track.count - 400) }
            }
        } else {
            track.append(c)
        }
    }

    /// 垂直速度：高度差 / 时间差，做 0.5 平滑
    private func updateVerticalSpeed(_ newAlt: Double?) {
        guard let a = newAlt else { return }
        let now = Date()
        if let last = lastAltSample {
            let dt = now.timeIntervalSince(last.1)
            if dt >= 0.2 {
                let raw = (a - last.0) / dt
                verticalSpeed = verticalSpeed * 0.5 + raw * 0.5
                lastAltSample = (a, now)
            }
        } else {
            lastAltSample = (a, now)
        }
    }

    private func flashToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if toast == text { toast = "" }
        }
    }
}

// MARK: - 起飞/返航 确认弹窗

enum ConfirmKind: Equatable {
    case takeoff
    case rth

    var icon: String {
        self == .takeoff ? "ic_takeoff" : "ic_rth"
    }

    var title: String {
        self == .takeoff ? "请确认是否自动起飞?" : "请确认是否自动返航"
    }

    var message: String {
        switch self {
        case .takeoff:
            return "飞行器将自动起飞到1.2米高度，请确保飞行器处于地面，请勿在狭窄空间，人群中或建筑物旁起飞，手切勿触碰螺旋桨。"
        case .rth:
            return "飞行器将朝向返航点并根据当前设置返航。你仍然可以使用遥控器调整飞行器高度和前后。短按遥控器上的返航按钮可停止返航。"
        }
    }

    var slideLabel: String {
        self == .takeoff ? "向右滑动起飞  »" : "向右滑动返航  »"
    }
}

struct ConfirmDialog: View {
    let kind: ConfirmKind
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.42)
                .ignoresSafeArea()
                .onTapGesture { onCancel() }

            VStack(spacing: 0) {
                TemplateImage(name: kind.icon)
                    .foregroundColor(Theme.yellow)
                    .frame(width: 30, height: 30)

                Text(kind.title)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(Theme.yellow)
                    .padding(.top, 10)

                Text(kind.message)
                    .font(.system(size: 13))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)

                SlideToConfirmView(label: kind.slideLabel, onConfirm: onConfirm)
                    .padding(.top, 16)

                Button(action: onCancel) {
                    Text("取消")
                        .font(.system(size: 15))
                        .foregroundColor(.white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
                .padding(.top, 2)
            }
            .padding(.top, 16)
            .padding(.bottom, 4)
            .padding(.horizontal, 16)
            .frame(width: 284)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Theme.dialogBG.opacity(0.98))
            )
            .contentShape(Rectangle())
            .onTapGesture { }
        }
    }
}

// MARK: - 向右滑动确认条

struct SlideToConfirmView: View {
    let label: String
    let onConfirm: () -> Void

    @State private var progress: CGFloat = 0
    @State private var finished = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let r = h / 2

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Theme.yellow)

                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color(red: 0.54, green: 0.42, blue: 0.0))
                    .frame(width: w, height: h, alignment: .center)
                    .opacity(progress > 0.96 ? 0 : 1)

                Circle()
                    .fill(Color.white)
                    .frame(width: h, height: h)
                    .offset(x: progress * (w - h))
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !finished else { return }
                        let p = (value.location.x - r) / max(1, w - h)
                        progress = min(max(p, 0), 1)
                    }
                    .onEnded { _ in
                        guard !finished else { return }
                        if progress >= 0.8 {
                            finished = true
                            withAnimation(.easeOut(duration: 0.12)) { progress = 1 }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                                onConfirm()
                            }
                        } else {
                            withAnimation(.easeOut(duration: 0.15)) { progress = 0 }
                        }
                    }
            )
        }
        .frame(width: 194, height: 40)
    }
}

// MARK: - 右侧变焦刻度条

struct ZoomBarView: View {
    @Binding var level: CGFloat

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let top: CGFloat = 16
            let bot: CGFloat = h - 16

            ZStack {
                Circle()
                    .stroke(Color.white, lineWidth: 1.4)
                    .frame(width: 5.5, height: 5.5)
                    .position(x: w / 2, y: 9)

                Circle()
                    .stroke(Color.white, lineWidth: 1.4)
                    .frame(width: 5.5, height: 5.5)
                    .position(x: w / 2, y: h - 9)

                ForEach(0..<13, id: \.self) { i in
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 5, height: 1.6)
                        .position(x: w / 2, y: top + (bot - top) * CGFloat(i) / 12)
                }

                Circle()
                    .fill(Theme.blue)
                    .frame(width: 11, height: 11)
                    .position(x: w / 2, y: top + (bot - top) * level)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let p = (value.location.y - top) / (bot - top)
                        level = min(max(p, 0), 1)
                    }
            )
        }
    }
}

// MARK: - 大快门按钮

struct ShutterButtonView: View {
    var body: some View {
        ZStack {
            Circle()
                .stroke(Color(white: 0.86), lineWidth: 1.5)
                .frame(width: 46, height: 46)
            Circle()
                .fill(Color(white: 0.675))
                .frame(width: 38, height: 38)
        }
        .frame(width: 48, height: 48)
        .contentShape(Circle())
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
    @AppStorage("xjy.sound") private var soundOn = true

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

                Toggle(isOn: $soundOn) {
                    Text("界面音效（按键音 + 语音播报）")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                }
                .toggleStyle(SwitchToggleStyle(tint: Color.green))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.05))
                .cornerRadius(10)

                Text("手机先连 ESP32 热点。图传监听 UDP 5555 / 2224，控制走 TCP 5252 / 2222，遥测走 UDP 14550（MAVLink v1/v2）。小地图瓦片来自 Bing，首次加载需联网。")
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

/// 用模板模式（单色）渲染的图标，可整体染色（例如弹窗里的黄色图标）
struct TemplateImage: View {
    let name: String
    var body: some View {
        if let img = AssetLoader.image(name) {
            Image(uiImage: img.withRenderingMode(.alwaysTemplate))
                .resizable()
                .interpolation(.medium)
                .aspectRatio(contentMode: .fit)
        } else {
            Color.clear
        }
    }
}