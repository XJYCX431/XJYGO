import Foundation

/// 解析新 ESP32 固件（`ESP32_MAVLink_BLE.ino`）的「结构化遥测」JSON 流。
///
/// 固件把 MAVLink 的每类消息解好以后拼成一行 JSON（10Hz），按 MTU-3 字节切片经
/// `7A1E0002-9C3B-4A6D-9F0C-1B2D3E4F5A6B` notify 发过来——**一个 JSON 会被拆成好几个通知包**，
/// 所以这里按字节流拼包：找 `{` → 数括号配对 → 凑齐一个对象就 `JSONSerialization` 解析。
///
/// 字段（与固件注释一一对应）：
///   t       固件开机毫秒
///   hb      {t,ap,bm,st,cm,age}              HEARTBEAT
///   att     {r,p,y,rs,ps,ys,age}             弧度 / rad·s⁻¹
///   quat    {q1..q4,rs,ps,ys,age}
///   hri     {ax..az,gx..gz,mx..mz,ap,dp,pa,tp,fu,id,age}   HIGHRES_IMU
///   raw     {ax..mz,tp,id,age}               RAW_IMU 原始整数
///   sc1 / imu2 / imu3 {ax..mz,tp,age}        SCALED_IMU / 2 / 3
///   hud     {as,gs,alt,cl,hdg,thr,age}       VFR_HUD
///   gps     {fix,sat,lat,lon,alt,eph,epv,age}  lat/lon 1e-7°, alt mm
///   link    {rx,frames,crc,drop,mtu}         固件自己数的链路质量
struct EspTelemetryParser {

    private var buffer: [UInt8] = []
    private var state = Telemetry.empty
    private var esp = EspLinkStats()

    /// 已解析成功的 JSON 条数
    private(set) var jsonCount = 0
    /// 拼包/解析失败次数（诊断用）
    private(set) var parseErrors = 0

    mutating func reset() {
        buffer.removeAll()
        state = Telemetry.empty
        esp = EspLinkStats()
        jsonCount = 0
        parseErrors = 0
    }

    /// 喂入一个（或半截 / 多个）JSON 字节块；有变化就返回合并后的遥测快照
    mutating func push(_ data: Data) -> Telemetry? {
        buffer.append(contentsOf: data)
        if buffer.count > 32 * 1024 { buffer.removeFirst(buffer.count - 16 * 1024) }
        var changed = false
        while let obj = nextObject() {
            jsonCount += 1
            if apply(obj) { changed = true }
        }
        return changed ? state : nil
    }

    // MARK: - 拼包：凑齐一个 { … } 就解析

    private mutating func nextObject() -> [String: Any]? {
        // 丢掉第一个 '{' 之前的杂字节
        guard let start = buffer.firstIndex(of: 0x7B) else {
            buffer.removeAll()          // 没有起点 → 全是噪声
            return nil
        }
        if start > 0 { buffer.removeFirst(start) }

        var depth = 0
        var inString = false
        var escaped = false
        var i = 0
        while i < buffer.count {
            let c = buffer[i]
            if inString {
                if escaped { escaped = false }
                else if c == 0x5C { escaped = true }     // '\\'
                else if c == 0x22 { inString = false }   // '"'
            } else {
                if c == 0x22 { inString = true }
                else if c == 0x7B { depth += 1 }          // '{'
                else if c == 0x7D {                        // '}'
                    depth -= 1
                    if depth == 0 {
                        let slice = Array(buffer[0...i])
                        buffer.removeFirst(i + 1)
                        if let obj = (try? JSONSerialization.jsonObject(with: Data(slice))) as? [String: Any] {
                            return obj
                        }
                        // 坏包：丢掉这个对象，继续找下一个
                        parseErrors += 1
                        return nextObject()
                    }
                }
            }
            i += 1
        }
        // 半包：等下一个通知包。攒太久还是拼不成（比如丢了开头）就丢掉重来
        if buffer.count > 6000 {
            buffer.removeAll()
            parseErrors += 1
        }
        return nil
    }

    // MARK: - JSON → Telemetry

    private static func num(_ d: [String: Any], _ k: String) -> Double? {
        if let n = d[k] as? NSNumber { return n.doubleValue }
        return nil
    }

    private mutating func apply(_ o: [String: Any]) -> Bool {
        var changed = false
        let now = Date()
        esp.lastJsonAt = now
        if let t = EspTelemetryParser.num(o, "t") { esp.boardMs = UInt32(max(0, min(Double(UInt32.max), t))) }
        state.esp = esp

        // hb：HEARTBEAT（cm = custom_mode，bm = base_mode）
        if let hb = o["hb"] as? [String: Any] {
            if let cm = EspTelemetryParser.num(hb, "cm") {
                let v = UInt32(max(0, min(Double(UInt32.max), cm)))
                state.customMode = v
                changed = true
            }
            if let bm = EspTelemetryParser.num(hb, "bm") {
                state.armed = (Int(bm) & 0x80) != 0
                changed = true
            }
            if let cm = state.customMode {
                state.mode = MavlinkParser.modeName(cm, armed: state.armed == true)
            }
        }

        // att：ATTITUDE（弧度 → 度；yaw 归一到 0~360）
        if let att = o["att"] as? [String: Any] {
            if let r = EspTelemetryParser.num(att, "r") {
                state.roll = r * 180.0 / Double.pi
                changed = true
            }
            if let p = EspTelemetryParser.num(att, "p") {
                state.pitch = p * 180.0 / Double.pi
                changed = true
            }
            if let y = EspTelemetryParser.num(att, "y") {
                var deg = y * 180.0 / Double.pi
                deg = deg.truncatingRemainder(dividingBy: 360.0)
                if deg < 0 { deg += 360 }
                state.heading = deg
                changed = true
            }
        }

        // hud：VFR_HUD
        if let hud = o["hud"] as? [String: Any] {
            if let gs = EspTelemetryParser.num(hud, "gs") { state.speed = gs; changed = true }
            if let alt = EspTelemetryParser.num(hud, "alt") { state.alt = alt; changed = true }
            if let cl = EspTelemetryParser.num(hud, "cl") { state.climb = cl; changed = true }
            if let thr = EspTelemetryParser.num(hud, "thr") { state.throttle = thr; changed = true }
            if let hdg = EspTelemetryParser.num(hud, "hdg"), hdg >= 0, hdg < 360 {
                state.heading = hdg
                changed = true
            }
        }

        // gps：GPS_RAW_INT
        if let gps = o["gps"] as? [String: Any] {
            if let fix = EspTelemetryParser.num(gps, "fix") { state.fix = Int(fix); changed = true }
            if let sat = EspTelemetryParser.num(gps, "sat") {
                if sat > 0 { state.sats = Int(sat) }
                changed = true
            }
            if let eph = EspTelemetryParser.num(gps, "eph"), eph > 0 {
                state.hdop = eph / 100.0
                changed = true
            }
            let fixType = state.fix ?? 0
            if let lat = EspTelemetryParser.num(gps, "lat"), let lon = EspTelemetryParser.num(gps, "lon") {
                if fixType >= 2 && (abs(lat) > 1 || abs(lon) > 1) {
                    state.lat = lat / 1e7
                    state.lon = lon / 1e7
                    changed = true
                }
            }
        }

        // hri：HIGHRES_IMU（首选，单位 m/s²、rad/s、高斯）
        if let h = o["hri"] as? [String: Any] {
            let ax = EspTelemetryParser.num(h, "ax") ?? 0
            let ay = EspTelemetryParser.num(h, "ay") ?? 0
            let az = EspTelemetryParser.num(h, "az") ?? 0
            let fu = EspTelemetryParser.num(h, "fu") ?? 0
            let gx = EspTelemetryParser.num(h, "gx") ?? 0
            let gy = EspTelemetryParser.num(h, "gy") ?? 0
            let gz = EspTelemetryParser.num(h, "gz") ?? 0
            let mx = EspTelemetryParser.num(h, "mx") ?? 0
            let my = EspTelemetryParser.num(h, "my") ?? 0
            let mz = EspTelemetryParser.num(h, "mz") ?? 0
            // 真收到过 IMU 数据才显示：fields_updated 非 0 或加速度不全为 0
            if fu != 0 || ax != 0 || ay != 0 || az != 0 {
                var s = ImuSample()
                s.ax = ax; s.ay = ay; s.az = az
                s.gx = gx; s.gy = gy; s.gz = gz
                s.mx = mx; s.my = my; s.mz = mz
                s.tempC = EspTelemetryParser.num(h, "tp")
                s.source = "HIGHRES_IMU"
                state.imu = s
                changed = true
            }
            if let pa = EspTelemetryParser.num(h, "pa"), pa != 0 {
                state.baroAlt = pa
                changed = true
            }
        }

        // 没有 HIGHRES_IMU 时退回 RAW_IMU / SCALED_IMU（飞控原始整数）
        if state.imu == nil, let r = o["raw"] as? [String: Any] {
            var s = ImuSample()
            s.ax = EspTelemetryParser.num(r, "ax") ?? 0
            s.ay = EspTelemetryParser.num(r, "ay") ?? 0
            s.az = EspTelemetryParser.num(r, "az") ?? 0
            s.gx = EspTelemetryParser.num(r, "gx") ?? 0
            s.gy = EspTelemetryParser.num(r, "gy") ?? 0
            s.gz = EspTelemetryParser.num(r, "gz") ?? 0
            s.mx = EspTelemetryParser.num(r, "mx") ?? 0
            s.my = EspTelemetryParser.num(r, "my") ?? 0
            s.mz = EspTelemetryParser.num(r, "mz") ?? 0
            s.tempC = EspTelemetryParser.num(r, "tp")
            s.source = "RAW_IMU"
            state.imu = s
            changed = true
        } else if state.imu == nil, let c = o["sc1"] as? [String: Any] {
            var s = ImuSample()
            s.ax = EspTelemetryParser.num(c, "ax") ?? 0
            s.ay = EspTelemetryParser.num(c, "ay") ?? 0
            s.az = EspTelemetryParser.num(c, "az") ?? 0
            s.gx = EspTelemetryParser.num(c, "gx") ?? 0
            s.gy = EspTelemetryParser.num(c, "gy") ?? 0
            s.gz = EspTelemetryParser.num(c, "gz") ?? 0
            s.mx = EspTelemetryParser.num(c, "mx") ?? 0
            s.my = EspTelemetryParser.num(c, "my") ?? 0
            s.mz = EspTelemetryParser.num(c, "mz") ?? 0
            s.tempC = EspTelemetryParser.num(c, "tp")
            s.source = "SCALED_IMU"
            state.imu = s
            changed = true
        }

        // link：固件的计数
        if let l = o["link"] as? [String: Any] {
            if let v = EspTelemetryParser.num(l, "rx") { esp.rxBytes = UInt32(max(0, min(Double(UInt32.max), v))) }
            if let v = EspTelemetryParser.num(l, "frames") { esp.frames = UInt32(max(0, min(Double(UInt32.max), v))) }
            if let v = EspTelemetryParser.num(l, "crc") { esp.crcErrors = UInt32(max(0, min(Double(UInt32.max), v))) }
            if let v = EspTelemetryParser.num(l, "drop") { esp.bleDrop = UInt32(max(0, min(Double(UInt32.max), v))) }
            if let v = EspTelemetryParser.num(l, "mtu") { esp.mtu = UInt16(max(0, min(Double(UInt16.max), v))) }
            state.esp = esp
            changed = true
        }
        return changed
    }
}