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

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            "xjy.metric": true,
            "xjy.severeSoc": 10,
            "xjy.lowSoc": 30,
            "xjy.smartRth": false,
            "xjy.videoMode": false,
            "xjy.sound": true,
            "xjy.showTrack": true,
            "xjy.fydHost": "192.168.1.1",
        ])
        metric    = d.bool(forKey: "xjy.metric")
        severeSoc = d.integer(forKey: "xjy.severeSoc")
        lowSoc    = d.integer(forKey: "xjy.lowSoc")
        smartRth  = d.bool(forKey: "xjy.smartRth")
        videoMode = d.bool(forKey: "xjy.videoMode")
        soundOn   = d.bool(forKey: "xjy.sound")
        showTrack = d.bool(forKey: "xjy.showTrack")
        fydHost = d.string(forKey: "xjy.fydHost") ?? "192.168.1.1"
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}
