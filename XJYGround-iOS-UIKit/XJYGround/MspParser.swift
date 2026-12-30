import Foundation

/// MSP（MultiWii Serial Protocol）应答流解析器 —— 对接同学新改的 ESP32 固件：
/// 开发板从飞控 UART 收 **MSP**（INAV 1.7.3 / NAZE），经 BLE NUS notify 原样转发给手机；
/// App 不再只认 MAVLink，收到的 `$M>` 帧在这里切帧、校验并按命令 ID 更新遥测。
///
/// 帧格式（见《MSP开发表格》「接入说明」页）：
///   请求  `$M<` len cmd payload crc（App 一般不用发，ESP32 后台每 20ms 轮询 24 条一轮）
///   应答  `$M>` len cmd payload crc
///   错误  `$M!` len cmd ...（飞控拒绝该命令）
///   crc = len ^ cmd ^ payload 每个字节（取低 8 位；请求无负载时 crc 就等于 cmd）
/// 字段布局见表格「字段布局」页（全部小端）：
///   102 MSP_RAW_IMU   18B  accX/Y/Z int16(÷2048=1g)  gyroX/Y/Z int16(度/秒)  magX/Y/Z int16
///   108 MSP_ATTITUDE   6B  roll/pitch int16(×0.1°)   yaw int16(直接是度 0~359)
///   109 MSP_ALTITUDE  10B  altitude int32(cm)  vario int16(cm/s)  baroAltitude uint32(cm)
///   101 MSP_STATUS    11B  cycleTime i2c sensors flightModeFlags(u32) profile
///   150 MSP_STATUS_EX 16B  同上 + cpuLoad profile armingFlags(u16, bit2=已解锁) accCal
///   110 MSP_ANALOG     7B  vbat(u8 ×0.1V) mAhDrawn(u16) rssi(u16) amperage(u16 ×0.01A)
///   105 MSP_RC            channel[i] uint16 × N（N = 长度 ÷ 2）
///   106 MSP_RAW_GPS   18B  fix(u8 0/1/2) numSat(u8) lat/lon(i32 ×1e-7) alt(u16 m)
///                          groundSpeed(u16 cm/s) groundCourse(u16 ×0.1°) hdop(u16 ×0.01)
///   107 MSP_COMP_GPS   5B  distanceToHome(u16 m) directionToHome(u16°) update(u8)
///     1 MSP_API_VERSION 3B  protocolVersion apiMajor apiMinor
struct MspParser {

    private var buffer: [UInt8] = []
    private var state = Telemetry.empty

    /// 已成功解析的 MSP 应答帧数
    private(set) var frames = 0
    /// 校验失败的帧数（诊断用）
    private(set) var crcErrors = 0
    /// 最近一帧的命令号 / 名字（状态面板显示「末条消息」用）
    private(set) var lastCmd = 0
    private(set) var lastFrameName = "-"

    mutating func reset() {
        buffer.removeAll()
        state = Telemetry.empty
        frames = 0
        crcErrors = 0
        lastCmd = 0
        lastFrameName = "-"
    }

    /// 喂入 BLE notify 的一块字节（可能半帧 / 多帧粘连）；有字段更新就返回遥测快照
    mutating func push(_ data: Data) -> Telemetry? {
        buffer.append(contentsOf: data)
        if buffer.count > 16 * 1024 { buffer.removeFirst(buffer.count - 8 * 1024) }
        var changed = false
        while let r = nextFrame() {
            if r.ok {
                frames += 1
                if apply(cmd: r.cmd, payload: r.payload) { changed = true }
            }
        }
        return changed ? state : nil
    }

    // MARK: - 切帧

    private struct RawFrame { let cmd: Int; let payload: [UInt8]; let ok: Bool }

    /// 从 buffer 头部切一帧：没凑齐返回 nil（等后面数据）；垃圾字节 / 坏校验丢 1 字节继续找
    private mutating func nextFrame() -> RawFrame? {
        while true {
            // 找 "$M" 头
            var start = -1
            var i = 0
            while i + 1 < buffer.count {
                if buffer[i] == 0x24 && buffer[i + 1] == 0x4D { start = i; break }
                i += 1
            }
            if start < 0 {
                // 最后 1 字节可能是半个 "$M" 头，留着
                if let last = buffer.last, last == 0x24 {
                    buffer = [last]
                } else {
                    buffer.removeAll()
                }
                return nil
            }
            if start > 0 { buffer.removeFirst(start) }
            if buffer.count < 6 { return nil }
            let dir = buffer[2]
            // 只认 $M<（请求回显）/ $M>（应答）/ $M!（错误）
            guard dir == 0x3E || dir == 0x3C || dir == 0x21 else {
                buffer.removeFirst(1)
                continue
            }
            let len = Int(buffer[3])
            let cmd = Int(buffer[4])
            let total = 5 + len + 1
            if buffer.count < total { return nil }
            var crc: UInt8 = UInt8(len) ^ UInt8(cmd)
            for k in 0..<len { crc ^= buffer[5 + k] }
            let got = buffer[5 + len]
            if crc != got {
                crcErrors += 1
                buffer.removeFirst(1)
                continue
            }
            let payload = Array(buffer[5..<(5 + len)])
            buffer.removeFirst(total)
            lastCmd = cmd
            lastFrameName = MspParser.name(cmd)
            if dir == 0x21 { return RawFrame(cmd: cmd, payload: [], ok: false) }
            return RawFrame(cmd: cmd, payload: payload, ok: true)
        }
    }

    // MARK: - MSP 字段 → Telemetry（单位换算全照《MSP开发表格》）

    private mutating func apply(cmd: Int, payload p: [UInt8]) -> Bool {
        switch cmd {
        case 102: // MSP_RAW_IMU：acc 原始计数（acc_1G≈2048 → m/s²），gyro 度/秒 → rad/s
            guard p.count >= 18,
                  let ax = MspParser.i16(p, 0), let ay = MspParser.i16(p, 2), let az = MspParser.i16(p, 4),
                  let gx = MspParser.i16(p, 6), let gy = MspParser.i16(p, 8), let gz = MspParser.i16(p, 10),
                  let mx = MspParser.i16(p, 12), let my = MspParser.i16(p, 14), let mz = MspParser.i16(p, 16)
            else { return false }
            var s = ImuSample()
            let g = 9.80665 / 2048.0
            s.ax = Double(ax) * g
            s.ay = Double(ay) * g
            s.az = Double(az) * g
            let d2r = Double.pi / 180.0
            s.gx = Double(gx) * d2r
            s.gy = Double(gy) * d2r
            s.gz = Double(gz) * d2r
            s.mx = Double(mx)
            s.my = Double(my)
            s.mz = Double(mz)
            s.source = "MSP_RAW_IMU"
            state.imu = s
            return true

        case 108: // MSP_ATTITUDE：roll/pitch ×0.1°，yaw 直接是度
            guard p.count >= 6,
                  let r = MspParser.i16(p, 0), let pit = MspParser.i16(p, 2), let yaw = MspParser.i16(p, 4)
            else { return false }
            state.roll = Double(r) / 10.0
            state.pitch = Double(pit) / 10.0
            var h = Double(yaw).truncatingRemainder(dividingBy: 360.0)
            if h < 0 { h += 360 }
            state.heading = h
            return true

        case 109: // MSP_ALTITUDE：高度 / 气压高度 cm→m，垂直速度 cm/s→m/s
            guard p.count >= 10,
                  let alt = MspParser.i32(p, 0),
                  let vario = MspParser.i16(p, 4),
                  let baro = MspParser.u32(p, 6)
            else { return false }
            state.alt = Double(alt) / 100.0
            state.climb = Double(vario) / 100.0
            state.baroAlt = Double(baro) / 100.0
            return true

        case 101: // MSP_STATUS：flightModeFlags（bit0 ARM / bit1 ANGLE / bit2 HORIZON / bit3 BARO）
            guard p.count >= 11, let flags = MspParser.u32(p, 6) else { return false }
            state.armed = (flags & 0x0001) != 0
            state.mode = MspParser.modeName(flags: flags)
            return true

        case 150: // MSP_STATUS_EX：armingFlags bit2 = 已解锁（表格：看这一项）
            guard p.count >= 15, let flags = MspParser.u32(p, 6) else { return false }
            if let arm = MspParser.u16(p, 13) {
                state.armed = (arm & 0x0004) != 0
            }
            state.mode = MspParser.modeName(flags: flags)
            return true

        case 110: // MSP_ANALOG：vbat ×0.1V，amperage ×0.01A
            guard p.count >= 7 else { return false }
            state.vbat = Double(p[0]) / 10.0
            if let cur = MspParser.u16(p, 5) {
                state.currentA = Double(cur) / 100.0
            }
            return true

        case 105: // MSP_RC：每通道 uint16，N = 长度 ÷ 2
            let n = p.count / 2
            guard n > 0 else { return false }
            var ch: [Int] = []
            ch.reserveCapacity(n)
            for k in 0..<n {
                if let v = MspParser.u16(p, k * 2) { ch.append(v) }
            }
            guard !ch.isEmpty else { return false }
            state.rcRaw = ch
            return true

        case 106: // MSP_RAW_GPS：fix 0/1/2 对齐成 MAVLink 的 0/2/3（≥3 才算 3D 定位）
            guard p.count >= 18,
                  let fixRaw = MspParser.u8(p, 0),
                  let sat = MspParser.u8(p, 1),
                  let lat = MspParser.i32(p, 2),
                  let lon = MspParser.i32(p, 6),
                  let gs = MspParser.u16(p, 12),
                  let course = MspParser.u16(p, 14),
                  let hd = MspParser.u16(p, 16)
            else { return false }
            state.fix = fixRaw == 2 ? 3 : (fixRaw == 1 ? 2 : 0)
            state.sats = sat
            if fixRaw >= 1 && (abs(lat) > 1 || abs(lon) > 1) {
                state.lat = Double(lat) * 1e-7
                state.lon = Double(lon) * 1e-7
            }
            state.speed = Double(gs) / 100.0
            state.heading = Double(course) / 10.0
            state.hdop = Double(hd) / 100.0
            return true

        case 1: // MSP_API_VERSION：握手用（固件不轮询，收到就显示）
            guard p.count >= 3 else { return false }
            state.firmwareText = "INAV MSP API \(p[1]).\(p[2])（协议 v\(p[0])）"
            return true

        case 107: // MSP_COMP_GPS：distanceToHome(u16 m) directionToHome(u16°) update(u8)
            guard p.count >= 4,
                  let dist = MspParser.u16(p, 0)
            else { return false }
            state.distanceToHome = Double(dist)
            return true

        default:
            return false
        }
    }

    // MARK: - 工具

    /// INAV 飞行模式位（表格：ARM / ANGLE / HORIZON / BARO）→ 顶栏模式文字
    static func modeName(flags: UInt32) -> String {
        if flags & (1 << 3) != 0 { return "ALTHOLD" }
        if flags & (1 << 2) != 0 { return "HORIZON" }
        if flags & (1 << 1) != 0 { return "ANGLE" }
        return "ACRO"
    }

    static func name(_ cmd: Int) -> String {
        switch cmd {
        case 1: return "MSP_API_VERSION"
        case 101: return "MSP_STATUS"
        case 102: return "MSP_RAW_IMU"
        case 105: return "MSP_RC"
        case 106: return "MSP_RAW_GPS"
        case 107: return "MSP_COMP_GPS"
        case 108: return "MSP_ATTITUDE"
        case 109: return "MSP_ALTITUDE"
        case 110: return "MSP_ANALOG"
        case 150: return "MSP_STATUS_EX"
        default: return "MSP_\(cmd)"
        }
    }

    private static func u8(_ p: [UInt8], _ o: Int) -> Int? {
        guard o >= 0, o < p.count else { return nil }
        return Int(p[o])
    }

    private static func u16(_ p: [UInt8], _ o: Int) -> Int? {
        guard o >= 0, o + 1 < p.count else { return nil }
        return Int(UInt16(p[o]) | (UInt16(p[o + 1]) << 8))
    }

    private static func i16(_ p: [UInt8], _ o: Int) -> Int? {
        guard let v = u16(p, o) else { return nil }
        return Int(Int16(bitPattern: UInt16(v)))
    }

    private static func u32(_ p: [UInt8], _ o: Int) -> UInt32? {
        guard o >= 0, o + 3 < p.count else { return nil }
        return UInt32(p[o]) | (UInt32(p[o + 1]) << 8) | (UInt32(p[o + 2]) << 16) | (UInt32(p[o + 3]) << 24)
    }

    private static func i32(_ p: [UInt8], _ o: Int) -> Int? {
        guard let v = u32(p, o) else { return nil }
        return Int(Int32(bitPattern: v))
    }
}
