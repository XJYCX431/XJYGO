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

    /// ATTITUDE：机头朝向（偏航角，弧度转度）
    private mutating func applyAttitude(_ p: [UInt8]) -> Bool {
        guard p.count >= 16 else { return false }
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
