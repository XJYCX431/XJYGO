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
    /// 图传来源：0 = 自研 FYD（UDP 5555/2224），1 = GoPro HERO3 HLS（8080 的 m3u8），
    /// 2 = ESP32 中继（F1Link 固件，MPEG-TS over UDP 5600）
    @Published var videoSource: Int { didSet { save(videoSource, "xjy.videoSource") } }
    /// 中继图传端口：对应 F1Link.ino 里的 VIDEO_UDP_PORT
    @Published var relayPort: Int { didSet { save(relayPort, "xjy.relayPort") } }
    @Published var goproURL: String { didSet { save(goproURL, "xjy.goproURL") } }
    /// FYD 图传相机地址（手机连相机热点后的网关，默认 192.168.1.1）
    @Published var fydHost: String { didSet { save(fydHost, "xjy.fydHost") } }
    /// GoPro 播放内核：0 = 自解 H.264（原生图层，HUD 可叠），1 = 网页内核（WKWebView，等同 Safari）
    @Published var goproEngine: Int { didSet { save(goproEngine, "xjy.goproEngine") } }
    /// GoPro 画面填充：false = 等比适应（留黑边），true = 铺满（裁掉两侧）
    @Published var goproFill: Bool { didSet { save(goproFill, "xjy.goproFill") } }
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
            "xjy.videoSource": 0,
            "xjy.goproURL": "http://10.5.5.9:8080/live/amba.m3u8",
            "xjy.fydHost": "192.168.1.1",
            "xjy.goproEngine": 0,      // 默认自解 H.264（20:29 那一版的行为）；要看画面可切网页内核
            "xjy.goproFill": false,    // false = 等比适应留黑边，true = 铺满裁两侧
            "xjy.telemetryMode": 2,     // 默认蓝牙 BLE（手机 WiFi 留给图传相机）
            "xjy.relayPort": 5600,
        ])
        metric    = d.bool(forKey: "xjy.metric")
        severeSoc = d.integer(forKey: "xjy.severeSoc")
        lowSoc    = d.integer(forKey: "xjy.lowSoc")
        smartRth  = d.bool(forKey: "xjy.smartRth")
        videoMode = d.bool(forKey: "xjy.videoMode")
        soundOn   = d.bool(forKey: "xjy.sound")
        showTrack = d.bool(forKey: "xjy.showTrack")
        videoSource = d.integer(forKey: "xjy.videoSource")
        telemetryMode = d.integer(forKey: "xjy.telemetryMode")
        goproEngine = d.integer(forKey: "xjy.goproEngine")
        goproFill = d.bool(forKey: "xjy.goproFill")
        relayPort = d.integer(forKey: "xjy.relayPort")
        fydHost = d.string(forKey: "xjy.fydHost") ?? "192.168.1.1"
        if let u = d.string(forKey: "xjy.goproURL") {
            goproURL = u
        } else {
            goproURL = "http://10.5.5.9:8080/live/amba.m3u8"
        }
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}
