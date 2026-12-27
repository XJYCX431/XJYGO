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
    /// 固件发来的 STATUSTEXT（F1Link 用 "CAM: 直播中" 这类文本报状态）
    var firmwareText: String?

    static let empty = Telemetry()
}
