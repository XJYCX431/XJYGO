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

    private var buffer: [UInt8] = []
    private var state = Telemetry.empty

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
        let frameSize = headerSize + payloadLen + 2  // 尾部 2 字节 CRC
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
        let payload = Array(frame[off..<(frame.count - 2)])

        switch msgId {
        case MavlinkParser.MSG_HEARTBEAT: return applyHeartbeat(payload)
        case MavlinkParser.MSG_SYS_STATUS: return applySysStatus(payload)
        case MavlinkParser.MSG_GPS_RAW_INT: return applyGpsRaw(payload)
        case MavlinkParser.MSG_ATTITUDE: return applyAttitude(payload)
        case MavlinkParser.MSG_GLOBAL_POSITION_INT: return applyGlobalPosition(payload)
        case MavlinkParser.MSG_VFR_HUD: return applyVfrHud(payload)
        default: return false
        }
    }

    // MARK: - 各消息解析

    /// HEARTBEAT：解锁状态 + 模式
    private mutating func applyHeartbeat(_ p: [UInt8]) -> Bool {
        guard p.count >= 9 else { return false }
        let baseMode = p[6]
        state.armed = (baseMode & 0x80) != 0
        state.mode = (state.armed == true) ? "已解锁" : "已锁定"
        return true
    }

    /// SYS_STATUS：电池电压（mV）与剩余电量（%）
    private mutating func applySysStatus(_ p: [UInt8]) -> Bool {
        guard p.count >= 19 else { return false }
        let voltageMv = Int(leU16(p, 14))
        let remaining = Int8(bitPattern: p[18])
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
        let fixType = Int(p[8])
        let latRaw = leI32(p, 9)
        let lonRaw = leI32(p, 13)
        let ephCm = Int(leU16(p, 21))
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

    /// VFR_HUD：地速（m/s）、高度（m）、航向（度）
    private mutating func applyVfrHud(_ p: [UInt8]) -> Bool {
        guard p.count >= 20 else { return false }
        let groundspeed = leF32(p, 4)
        let alt = leF32(p, 8)
        let heading = Int(leI16(p, 16))

        state.speed = Double(groundspeed)
        state.alt = Double(alt)
        if heading >= 0 && heading < 360 {
            state.heading = Double(heading)
        }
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
}
