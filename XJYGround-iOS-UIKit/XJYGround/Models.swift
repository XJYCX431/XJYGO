import Foundation

enum StreamMode: String {
    case idle = "等待图传"
    case hn = "HN 5555"
    case jl = "杰理 2224"

    var shortName: String {
        switch self {
        case .idle: return "等待图传"
        case .hn: return "HN"
        case .jl: return "杰理"
        }
    }
}

struct Telemetry: Equatable {
    var lat: Double?
    var lon: Double?
    var alt: Double?
    var speed: Double?
    var heading: Double?
    var pitch: Double?
    var roll: Double?
    var sats: Int?
    var fix: Int?
    var hdop: Double?
    var vbat: Double?
    var soc: Int?
    var mode: String?
    var armed: Bool?
    var currentA: Double?
    var cells: [Double]?
    var tempC: Double?
    var rcRaw: [Int]?
    var rcRssi: Int?
    var params: [String: Float] = [:]
    /// 垂直速度（m/s，VFR_HUD climb；正=爬升）
    var climb: Double?
    /// HEARTBEAT 的 custom_mode（本固件：0 自稳 / 2 ALTHOLD / 16 POSHOLD / 3 WP / 6 RTH）
    var customMode: UInt32?
    /// 固件发来的 STATUSTEXT（F1Link 用 "CAM: 直播中" 这类文本报状态）
    var firmwareText: String?
    /// 空中链路：机上 ESP32 ↔ 地面 ESP32 的 WiFi 信号（NAMED_VALUE_FLOAT "wl_rssi"，单位 dBm，负数）
    /// 这一跳手机测不到，只能由地面板自己量了再报上来
    var linkRssi: Int?
    /// 空中链路丢包率（NAMED_VALUE_FLOAT "wl_loss"，0~100）
    var linkLoss: Double?

    static let empty = Telemetry()
}
