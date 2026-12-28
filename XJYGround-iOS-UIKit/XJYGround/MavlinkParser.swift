import Foundation

/// 小端读取辅助（文件级私有，供 MavlinkParser 使用）
private func leU16(_ b: [UInt8], _ o: Int) -> UInt16 {
    UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
}
private func leI16(_ b: [UInt8], _ o: Int) -> Int16 {
    Int16(bitPattern: leU16(b, o))
}
private func leU32(_ b: [UInt8], _ o: Int) -> UInt32 {
    UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
}
private func leI32(_ b: [UInt8], _ o: Int) -> Int32 {
    Int32(bitPattern: leU32(b, o))
}
private func leF32(_ b: [UInt8], _ o: Int) -> Float {
    Float(bitPattern: leU32(b, o))
}

/// MAVLink 遥测解析器。
/// 从字节流中提取帧（支持 v2 0xFD 与 v1 0xFE），解析标准遥测消息并更新内部 Telemetry。
/// 不做 CRC 校验（信任 UDP 校验和与帧结构），足够地面站显示用。
struct MavlinkParser {
    // MAVLink 消息 ID
    private static let MSG_HEARTBEAT: UInt32 = 0
    private static let MSG_SYS_STATUS: UInt32 = 1
    private static let MSG_GPS_RAW_INT: UInt32 = 24
    private static let MSG_ATTITUDE: UInt32 = 30
    private static let MSG_GLOBAL_POSITION_INT: UInt32 = 33
    private static let MSG_VFR_HUD: UInt32 = 74
    private static let MSG_PARAM_VALUE: UInt32 = 22
    private static let MSG_RC_CHANNELS: UInt32 = 65
    private static let MSG_BATTERY_STATUS: UInt32 = 147
    private static let MSG_STATUSTEXT: UInt32 = 253
    private static let MSG_NAMED_VALUE_FLOAT: UInt32 = 251

    private var buffer: [UInt8] = []
    private var state = Telemetry.empty

    /// 诊断用：已解出的「帧」数量和最后一条消息号（0xFFFF = 还没收到任何帧）
    private(set) var frames = 0
    private(set) var lastMsgId: UInt32 = 0xFFFF

    /// 消息号 → 名字，HUD 上直接显示，省得去翻表
    static func name(for msgId: UInt32) -> String {
        switch msgId {
        case 0: return "HEARTBEAT"
        case 1: return "SYS_STATUS"
        case 22: return "PARAM_VALUE"
        case 24: return "GPS_RAW_INT"
        case 27: return "RAW_IMU"
        case 30: return "ATTITUDE"
        case 33: return "GLOBAL_POSITION_INT"
        case 65: return "RC_CHANNELS"
        case 74: return "VFR_HUD"
        case 147: return "BATTERY_STATUS"
        case 253: return "STATUSTEXT"
        case 0xFFFF: return "-"
        default: return "msg\(msgId)"
        }
    }

    /// 喂入新收到的数据；若解析出遥测变化，返回更新后的完整遥测。
    mutating func push(_ data: Data) -> Telemetry? {
        buffer.append(contentsOf: data)
        if buffer.count > 8192 { buffer.removeFirst(buffer.count - 8192) }
        var changed = false
        while let frame = extractFrame() {
            if apply(frame) { changed = true }
        }
        return changed ? state : nil
    }

    // MARK: - 帧提取

    private mutating func extractFrame() -> [UInt8]? {
        // 跳过非 magic 字节（半包 / 粘包对齐）
        while let first = buffer.first, first != 0xFD && first != 0xFE {
            buffer.removeFirst()
        }
        guard let magic = buffer.first else { return nil }
        guard buffer.count >= 8 else { return nil }  // 最小帧头还没齐

        let payloadLen = Int(buffer[1])
        let headerSize = (magic == 0xFD) ? 10 : 6
        // MAVLink v2 的不兼容标志位 bit0 = 带签名：尾部除了 2 字节 CRC 还有 13 字节签名
        let signed = (magic == 0xFD) && buffer.count >= 3 && (buffer[2] & 0x01) != 0
        let frameSize = headerSize + payloadLen + 2 + (signed ? 13 : 0)
        guard buffer.count >= frameSize else { return nil }

        let frame = Array(buffer.prefix(frameSize))
        buffer.removeFirst(frameSize)
        return frame
    }

    // MARK: - 帧分发

    private mutating func apply(_ frame: [UInt8]) -> Bool {
        let magic = frame[0]
        let msgId: UInt32
        let off: Int  // payload 起始偏移
        if magic == 0xFD {
            msgId = UInt32(frame[7]) | (UInt32(frame[8]) << 8) | (UInt32(frame[9]) << 16)
            off = 10
        } else {
            msgId = UInt32(frame[5])
            off = 6
        }
        guard off + 2 <= frame.count else { return false }
        frames += 1
        lastMsgId = msgId
        // 只取 payload_len 个字节：带签名的 v2 帧尾部还有 13 字节签名，不能当负载
        let payEnd = min(frame.count - 2, off + Int(frame[1]))
        guard payEnd >= off else { return false }
        var payload = Array(frame[off..<payEnd])

        // MAVLink v2 会把「尾部连续 0」截掉（F1Link 固件的 MavLinkOut 默认 trim=true），
        // 所以 ATTITUDE 的 yawspeed=0、GLOBAL_POSITION_INT 的 hdg=0 这类消息收上来只有半截。
        // 按各消息的标准长度补 0 回去，语义与 v2 的 trim 完全一致（补的就是 0），
        // 否则 guard 长度检查不过，姿态/坐标直接整条丢。
        let expected = MavlinkParser.expectedPayload(msgId)
        if payload.count < expected {
            payload.append(contentsOf: [UInt8](repeating: 0, count: expected - payload.count))
        }

        switch msgId {
        case MavlinkParser.MSG_HEARTBEAT: return applyHeartbeat(payload)
        case MavlinkParser.MSG_SYS_STATUS: return applySysStatus(payload)
        case MavlinkParser.MSG_GPS_RAW_INT: return applyGpsRaw(payload)
        case MavlinkParser.MSG_ATTITUDE: return applyAttitude(payload)
        case MavlinkParser.MSG_GLOBAL_POSITION_INT: return applyGlobalPosition(payload)
        case MavlinkParser.MSG_VFR_HUD: return applyVfrHud(payload)
        case MavlinkParser.MSG_PARAM_VALUE: return applyParamValue(payload)
        case MavlinkParser.MSG_RC_CHANNELS: return applyRcChannels(payload)
        case MavlinkParser.MSG_BATTERY_STATUS: return applyBatteryStatus(payload)
        case MavlinkParser.MSG_STATUSTEXT: return applyStatusText(payload)
        case MavlinkParser.MSG_NAMED_VALUE_FLOAT: return applyNamedValue(payload)
        default: return false
        }
    }

    // MARK: - 各消息解析

    /// HEARTBEAT：解锁状态 + 模式
    /// custom_mode（偏移 0，u32）由本固件定义：0 自稳 / 2 ALTHOLD / 16 POSHOLD / 3 WP / 6 RTH
    private mutating func applyHeartbeat(_ p: [UInt8]) -> Bool {
        guard p.count >= 9 else { return false }
        let baseMode = p[6]
        state.armed = (baseMode & 0x80) != 0
        let cm = leU32(p, 0)
        state.customMode = cm
        state.mode = MavlinkParser.modeName(cm, armed: state.armed == true)
        return true
    }

    /// custom_mode → 类似 DJI 的显示名（地面站顶栏用）
    static func modeName(_ cm: UInt32, armed: Bool) -> String {
        switch cm {
        case 16: return "P-GPS"
        case 2: return "P-ATTI"
        case 3: return "WP"
        case 6: return "RTH"
        default: return armed ? "ANGLE" : "ANGLE"
        }
    }

    /// SYS_STATUS：电池电压（mV）与剩余电量（%）
    private mutating func applySysStatus(_ p: [UInt8]) -> Bool {
        guard p.count >= 31 else { return false }
        let voltageMv = Int(leU16(p, 14))
        let remaining = Int8(bitPattern: p[30])
        let cur = leI16(p, 16)   // cA，-1 未知
        if cur >= 0 { state.currentA = Double(cur) / 100.0 }
        if voltageMv > 0 {
            state.vbat = Double(voltageMv) / 1000.0
        }
        if remaining >= 0 && remaining <= 100 {
            state.soc = Int(remaining)
        }
        return true
    }

    /// GPS_RAW_INT：经纬度、定位类型、卫星数、水平精度
    private mutating func applyGpsRaw(_ p: [UInt8]) -> Bool {
        guard p.count >= 30 else { return false }
        // MAVLink v1 线序：time_usec(8) lat@8 lon@12 alt@16 eph@20 epv@22 vel@24 cog@26 fix@28 sats@29
        let fixType = Int(p[28])
        let latRaw = leI32(p, 8)
        let lonRaw = leI32(p, 12)
        let ephCm = Int(leU16(p, 20))
        let sats = Int(p[29])

        if fixType >= 2 {
            state.lat = Double(latRaw) / 1e7
            state.lon = Double(lonRaw) / 1e7
        }
        state.fix = fixType
        if sats > 0 { state.sats = sats }
        if ephCm > 0 { state.hdop = Double(ephCm) / 100.0 }  // cm -> m（近似精度）
        return true
    }

    /// ATTITUDE：横滚 / 俯仰 / 机头朝向（roll@4, pitch@8, yaw@12，弧度转度）
    private mutating func applyAttitude(_ p: [UInt8]) -> Bool {
        guard p.count >= 16 else { return false }
        state.roll = Double(leF32(p, 4)) * 180.0 / .pi
        state.pitch = Double(leF32(p, 8)) * 180.0 / .pi
        let yawRad = leF32(p, 12)
        var deg = Double(yawRad) * 180.0 / .pi
        deg = deg.truncatingRemainder(dividingBy: 360.0)
        if deg < 0 { deg += 360 }
        state.heading = deg
        return true
    }

    /// GLOBAL_POSITION_INT：经纬度、相对高度、航向
    private mutating func applyGlobalPosition(_ p: [UInt8]) -> Bool {
        guard p.count >= 28 else { return false }
        let latRaw = leI32(p, 4)
        let lonRaw = leI32(p, 8)
        let relAltMm = leI32(p, 16)
        let hdgCdeg = Int(leU16(p, 26))

        state.lat = Double(latRaw) / 1e7
        state.lon = Double(lonRaw) / 1e7
        state.alt = Double(relAltMm) / 1000.0  // mm -> m
        if hdgCdeg <= 36000 {
            state.heading = Double(hdgCdeg) / 100.0  // cdeg -> 度
        }
        return true
    }

    /// VFR_HUD：地速（m/s）、高度（m）、垂直速度、航向（度）
    /// 注意：本固件的 VFR_HUD 是非标准布局（alt@8, climb@12, heading@16），
    /// 和 v4 固件 xjy_mavlink.c 的 sendVfrHud 一一对应。
    private mutating func applyVfrHud(_ p: [UInt8]) -> Bool {
        guard p.count >= 20 else { return false }
        let groundspeed = leF32(p, 4)
        let alt = leF32(p, 8)
        let climb = leF32(p, 12)
        let heading = Int(leI16(p, 16))

        state.speed = Double(groundspeed)
        state.alt = Double(alt)
        state.climb = Double(climb)
        if heading >= 0 && heading < 360 {
            state.heading = Double(heading)
        }
        return true
    }

    /// PARAM_VALUE (22)：飞控参数回传
    private mutating func applyParamValue(_ p: [UInt8]) -> Bool {
        guard p.count >= 25 else { return false }
        let val = leF32(p, 0)
        var end = 8
        while end < 24 && p[end] != 0 { end += 1 }
        let id = String(bytes: p[8..<end], encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
        if id.isEmpty { return false }
        state.params[id] = val
        return true
    }

    /// RC_CHANNELS (65)：1-8 通道原始值 + RSSI
    private mutating func applyRcChannels(_ p: [UInt8]) -> Bool {
        guard p.count >= 33 else { return false }
        var ch: [Int] = []
        for i in 0..<8 { ch.append(Int(leU16(p, 4 + i * 2))) }
        state.rcRaw = ch
        // 标准 42 字节帧：time(4)+18 通道(36)+chancount(40)+rssi(41)；兼容旧的 33 字节截断帧
        state.rcRssi = p.count >= 42 ? Int(p[41]) : Int(p[32])
        return true
    }

    /// 各消息的标准 payload 长度（MAVLink 官方定义，按线序算完的总字节数）
    private static func expectedPayload(_ msgId: UInt32) -> Int {
        switch msgId {
        case MSG_HEARTBEAT: return 9
        case MSG_SYS_STATUS: return 31
        case MSG_GPS_RAW_INT: return 30
        case MSG_ATTITUDE: return 28
        case MSG_GLOBAL_POSITION_INT: return 28
        case MSG_VFR_HUD: return 20
        case MSG_PARAM_VALUE: return 25
        case MSG_RC_CHANNELS: return 42
        case MSG_BATTERY_STATUS: return 36
        case MSG_STATUSTEXT: return 51
        case MSG_NAMED_VALUE_FLOAT: return 14
        default: return 0
        }
    }

    /// STATUSTEXT (253)：固件事件消息（F1Link 会推 "CAM: xxx"、"F1-Link ready"）
    private mutating func applyStatusText(_ p: [UInt8]) -> Bool {
        guard p.count >= 51 else { return false }
        var end = 1
        while end < 51 && p[end] != 0 { end += 1 }
        let text = String(bytes: p[1..<end], encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { return false }
        state.firmwareText = text
        return true
    }

    /// NAMED_VALUE_FLOAT (251)：自定义浮点量。本项目用它上报「空中那一跳」的链路质量：
    ///   name="wl_rssi" value=-62.0  → 地面板连机上热点时的 RSSI（dBm）
    ///   name="wl_loss" value=3.5    → 该跳丢包率（%）
    /// 手机侧自己那段蓝牙不用固件报，iOS 能直接 readRSSI()。
    private mutating func applyNamedValue(_ p: [UInt8]) -> Bool {
        guard p.count >= 14 else { return false }
        let value = leF32(p, 0)
        var end = 4
        while end < 14 && p[end] != 0 { end += 1 }
        let name = String(bytes: p[4..<end], encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        guard !name.isEmpty else { return false }
        if name.contains("rssi") {
            state.linkRssi = Int(value.rounded())
        } else if name.contains("loss") {
            state.linkLoss = Double(value)
        } else {
            return false
        }
        return true
    }

    /// BATTERY_STATUS (147)：电芯电压 / 温度 / 电流
    private mutating func applyBatteryStatus(_ p: [UInt8]) -> Bool {
        guard p.count >= 36 else { return false }
        let temp = leI16(p, 8)
        if temp != 32767 { state.tempC = Double(temp) / 100.0 }
        var cells: [Double] = []
        for i in 0..<10 {
            let mv = leU16(p, 10 + i * 2)
            if mv == 0 || mv == 65535 { break }
            cells.append(Double(mv) / 1000.0)
        }
        if !cells.isEmpty { state.cells = cells }
        let cur = leI16(p, 30)
        if cur >= 0 { state.currentA = Double(cur) / 100.0 }
        return true
    }
}


/// MAVLink v1 指令构造（COMMAND_LONG, msgid 76，与安卓版 MavlinkParser.java 完全一致）。
enum MavlinkCommands {
    private static var seq: UInt8 = 0
    private static let crcExtraCommandLong: UInt8 = 152

    private static func x25crc(_ bytes: [UInt8], _ crcIn: UInt16) -> UInt16 {
        var crc = crcIn
        for b in bytes {
            var tmp: UInt8 = b ^ UInt8(crc & 0xFF)
            tmp ^= (tmp << 4) & 0xFF
            crc = (crc >> 8) ^ (UInt16(tmp) << 8) ^ (UInt16(tmp) << 3) ^ (UInt16(tmp) >> 4)
        }
        return crc
    }

    /// 构造 COMMAND_LONG（7 个 float 参数，按 MAVLink 线序：param1..param7 在前）
    static func commandLong(command: UInt16, params: [Float]) -> Data {
        var payload = [UInt8]()
        payload.reserveCapacity(33)
        for i in 0..<7 {
            let v = i < params.count ? params[i] : 0
            var f = v.bitPattern.littleEndian
            withUnsafeBytes(of: &f) { payload.append(contentsOf: $0) }
        }
        var cmd = command.littleEndian
        withUnsafeBytes(of: &cmd) { payload.append(contentsOf: $0) }
        payload.append(1)            // target_system
        payload.append(1)            // target_component
        payload.append(0)            // confirmation

        let header: [UInt8] = [0xFE, 33, seq, 255, 190, 76]
        seq = seq &+ 1
        var crc = x25crc(header, 0xFFFF)
        crc = x25crc(payload, crc)
        crc = x25crc([crcExtraCommandLong], crc)
        var frame = header
        frame.append(contentsOf: payload)
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        return Data(frame)
    }

    /// 自动起飞：先 ARM (MAV_CMD_COMPONENT_ARM_DISARM=400, param1=1) 再 TAKEOFF (22, param7=高度米)
    static func takeoffSequence(altMeters: Float) -> [Data] {
        let arm = commandLong(command: 400, params: [1, 0, 0, 0, 0, 0, 0])
        let takeoff = commandLong(command: 22, params: [0, 0, 0, 0, 0, 0, altMeters])
        return [arm, takeoff]
    }

    /// 返航：MAV_CMD_NAV_RETURN_TO_LAUNCH = 20
    static func rtl() -> Data {
        return commandLong(command: 20, params: [0, 0, 0, 0, 0, 0, 0])
    }

    /// 地面站心跳（HEARTBEAT, msgid 0, CRC_EXTRA=50）
    /// 用途有两个：
    ///   1) 标准 MAVLink 玩法，对端（飞控/中继）能看见地面站在线；
    ///   2) F1Link 固件靠「手机往 14550 发过包」来学手机 IP（Net::learnPhone），
    ///      不发就只能退到 192.168.4.255 广播，容易因为系统限制收不到。
    /// 线序：custom_mode(u32) type autopilot base_mode system_status mavlink_version
    static func gcsHeartbeat(sysId: UInt8 = 255, compId: UInt8 = 190) -> Data {
        var payload = [UInt8]()
        var mode = UInt32(0).littleEndian
        withUnsafeBytes(of: &mode) { payload.append(contentsOf: $0) }
        payload.append(6)        // MAV_TYPE_GCS
        payload.append(8)        // MAV_AUTOPILOT_INVALID
        payload.append(0)        // base_mode
        payload.append(4)        // MAV_STATE_ACTIVE
        payload.append(3)        // mavlink_version
        return frameV1(payload: payload, msgId: 0, crcExtra: 50, sysId: sysId, compId: compId)
    }

    private static func frameV1(payload: [UInt8], msgId: UInt8,
                                crcExtra: UInt8, sysId: UInt8, compId: UInt8) -> Data {
        let header: [UInt8] = [0xFE, UInt8(payload.count), seq, sysId, compId, msgId]
        seq = seq &+ 1
        var crc = x25crc(header, 0xFFFF)
        crc = x25crc(payload, crc)
        crc = x25crc([crcExtra], crc)
        var frame = header
        frame.append(contentsOf: payload)
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        return Data(frame)
    }

    private static func frame(msgId: UInt8, payload: [UInt8], crcExtra: UInt8) -> Data {
        let header: [UInt8] = [0xFE, UInt8(payload.count), seq, 255, 190, msgId]
        seq = seq &+ 1
        var crc = x25crc(header, 0xFFFF)
        crc = x25crc(payload, crc)
        crc = x25crc([crcExtra], crc)
        var frame = header
        frame.append(contentsOf: payload)
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        return Data(frame)
    }

    private static func putName(_ payload: inout [UInt8], _ offset: Int, _ name: String) {
        let bytes = Array(name.utf8.prefix(16))
        for i in 0..<bytes.count { payload[offset + i] = bytes[i] }
    }

    /// PARAM_REQUEST_READ (20, CRC_EXTRA=214)：按名字读取飞控参数，param_index=-1
    static func paramRequestRead(name: String) -> Data {
        var payload = [UInt8](repeating: 0, count: 20)
        payload[0] = 0xFF
        payload[1] = 0xFF
        payload[2] = 1
        payload[3] = 1
        putName(&payload, 4, name)
        return frame(msgId: 20, payload: payload, crcExtra: 214)
    }

    /// PARAM_SET (23, CRC_EXTRA=168)：写飞控参数（REAL32）
    static func paramSet(name: String, value: Float) -> Data {
        var payload = [UInt8](repeating: 0, count: 23)
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { buf in
            for i in 0..<4 { payload[i] = buf[i] }
        }
        payload[4] = 1
        payload[5] = 1
        putName(&payload, 6, name)
        payload[22] = 9   // MAV_PARAM_TYPE_REAL32
        return frame(msgId: 23, payload: payload, crcExtra: 168)
    }
}
