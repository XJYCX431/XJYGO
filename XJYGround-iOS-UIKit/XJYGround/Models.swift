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

/// 新 ESP32 固件（ESP32_MAVLink_BLE.ino）JSON 里的 IMU 数据：HIGHRES_IMU / RAW_IMU / SCALED_IMU
struct ImuSample: Equatable {
    var ax: Double = 0, ay: Double = 0, az: Double = 0
    var gx: Double = 0, gy: Double = 0, gz: Double = 0
    var mx: Double = 0, my: Double = 0, mz: Double = 0
    var tempC: Double?
    /// "HIGHRES_IMU"（m/s²、rad/s、高斯）或 "RAW_IMU" / "SCALED_IMU"（飞控原始整数）
    var source: String = ""
}

/// 新 ESP32 固件 JSON 的 "link" 块：固件自己数出来的串口/BLE 链路质量（真实计数，不是估算）
struct EspLinkStats: Equatable {
    var rxBytes: UInt32 = 0      // 飞控串口收到字节
    var frames: UInt32 = 0       // 有效 MAVLink 帧
    var crcErrors: UInt32 = 0    // CRC 错
    var bleDrop: UInt32 = 0      // BLE 发不出去丢的字节
    var mtu: UInt16 = 23         // 协商出来的 MTU
    var boardMs: UInt32 = 0      // 固件开机毫秒（JSON 的 t）
    var lastJsonAt: Date?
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
    /// 到返航点距离（米）：MSP_COMP_GPS 直接回报；没有时 App 用首帧经纬度当返航点估算
    var distanceToHome: Double?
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
    /// 油门百分比（VFR_HUD throttle / JSON hud.thr）
    var throttle: Double?
    /// 气压高度（JSON hri.pa，米）
    var baroAlt: Double?
    /// IMU 原始数据（新 ESP32 固件 JSON 的 hri / raw / sc1）
    var imu: ImuSample?
    /// 新 ESP32 固件自己统计的链路计数（JSON 的 link 块）
    var esp: EspLinkStats?

    static let empty = Telemetry()
}
