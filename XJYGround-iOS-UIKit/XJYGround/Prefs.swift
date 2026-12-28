import Foundation
import Combine

/// 取代 @AppStorage（iOS 14 起才有）。用法：`prefs.metric` / `$prefs.metric`。
final class Prefs: ObservableObject {

    static let shared = Prefs()

    @Published var metric: Bool    { didSet { save(metric,    "xjy.metric") } }
    @Published var severeSoc: Int  { didSet { save(severeSoc, "xjy.severeSoc") } }
    @Published var lowSoc: Int     { didSet { save(lowSoc,    "xjy.lowSoc") } }
    @Published var smartRth: Bool  { didSet { save(smartRth,  "xjy.smartRth") } }
    @Published var videoMode: Bool { didSet { save(videoMode, "xjy.videoMode") } }
    @Published var soundOn: Bool   { didSet { save(soundOn,   "xjy.sound") } }
    @Published var showTrack: Bool { didSet { save(showTrack, "xjy.showTrack") } }
    /// FYD 图传相机地址（手机连相机热点后的网关，默认 192.168.1.1）
    @Published var fydHost: String { didSet { save(fydHost, "xjy.fydHost") } }
    /// MAVLink 遥测链路：0 = UDP 监听（默认 14550），1 = TCP 主动连（SITL/路由器常用 5760），
    /// 2 = 蓝牙 BLE（ESP32 把 MAVLink 字节流经 GATT notify 发过来，手机 WiFi 腾出来直连相机）
    @Published var telemetryMode: Int { didSet { save(telemetryMode, "xjy.telemetryMode") } }

    private init() {
        let d = UserDefaults.standard
        // 老版本只有「UDP/TCP 布尔」，迁移成三选一（放在 register 之前，否则读到的是默认值）
        if d.object(forKey: "xjy.telemetryMode") == nil && d.bool(forKey: "xjy.telemetryTcp") {
            d.set(1, forKey: "xjy.telemetryMode")
        }
        d.register(defaults: [
            "xjy.metric": true,
            "xjy.severeSoc": 10,
            "xjy.lowSoc": 30,
            "xjy.smartRth": false,
            "xjy.videoMode": false,
            "xjy.sound": true,
            "xjy.showTrack": true,
            "xjy.fydHost": "192.168.1.1",
            "xjy.telemetryMode": 2,     // 默认蓝牙 BLE（手机 WiFi 留给图传相机）
        ])
        metric    = d.bool(forKey: "xjy.metric")
        severeSoc = d.integer(forKey: "xjy.severeSoc")
        lowSoc    = d.integer(forKey: "xjy.lowSoc")
        smartRth  = d.bool(forKey: "xjy.smartRth")
        videoMode = d.bool(forKey: "xjy.videoMode")
        soundOn   = d.bool(forKey: "xjy.sound")
        showTrack = d.bool(forKey: "xjy.showTrack")
        telemetryMode = d.integer(forKey: "xjy.telemetryMode")
        fydHost = d.string(forKey: "xjy.fydHost") ?? "192.168.1.1"
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}
