import Foundation
import Combine
import Darwin

/// 遥测接收。三条链路任选：
///   - UDP 14550 / TCP：MAVLink 原始字节流（QGC 标准端口）
///   - BLE：ESP32 固件 `ESP32_MAVLink_BLE.ino`，同一条连接上同时收
///     ① NUS notify 的 MAVLink 原始流（交 `MavlinkParser`）
///     ② JSON 服务 notify 的结构化遥测（交 `EspTelemetryParser`）
///     两路合并：JSON 有的字段（姿态/IMU/HUD/GPS/心跳/链路计数）以 JSON 为准，
///     电池 SYS_STATUS、RC_CHANNELS、STATUSTEXT 这类只有原始流里才有（JSON 不带）。
final class TelemetryReceiver: ObservableObject {

    /// iOS 13 没有 @StateObject，用共享单例保证生命周期稳定
    static let shared = TelemetryReceiver()
    @Published var telemetry = Telemetry.empty
    @Published var statusText = "遥测未启动"
    @Published var running = false
    @Published var lastUpdate: Date?
    /// 诊断计数：14550 上收了多少个 UDP 包 / 其中多少条是合法 MAVLink 帧 / 最后一条是什么
    @Published var rxDatagrams = 0
    @Published var rxFrames = 0
    @Published var lastMsgName = "-"
    /// 蓝牙这一跳的信号强度（dBm），iOS 自己 readRSSI 读的，不依赖固件
    @Published var bleRssi: Int?

    private let queue = DispatchQueue(label: "xjy.telemetry", qos: .utility)
    private var source: DispatchSourceRead?
    private var fd: Int32 = -1
    private var port: UInt16 = 14550
    private var targetHost: String = "192.168.4.1"
    private var tcp: TCPClient?
    /// UDP：本机监听（默认 14550）；TCP：主动连（SITL/路由器）；BLE：CoreBluetooth 收 ESP32 转发
    enum Transport: Int { case udp = 0, tcp = 1, ble = 2 }
    private var ble: BleLink?
    private var parser = MavlinkParser()
    /// NUS 原始 MAVLink 流解析出来的状态快照
    private var rawTel = Telemetry.empty
    /// JSON 结构化遥测解析器 + 它给出的状态快照
    private var jsonParser = EspTelemetryParser()
    private var jsonTel = Telemetry.empty
    /// 当前是不是 BLE 链路（只影响状态文字）
    private var usingBLE = false
    private var datagramCount = 0
    private var hello: DispatchSourceTimer?

    /// UDP：本机监听，飞控/中继往手机发（QGC 默认 14550）
    /// TCP：本机作为客户端去连（SITL / mavlink-router 常用 5760）
    func start(host: String = "192.168.4.1", port: UInt16 = 14550, transport: Transport = .udp) {
        if transport == .ble {
            // BLE 不需要 socket：关掉 UDP/TCP，改由 CoreBluetooth 收字节
            queue.async { [weak self] in self?.stopLocked() }
            DispatchQueue.main.async { [weak self] in self?.startBLELocked() }
            return
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            self.targetHost = host
            if transport == .tcp {
                let local = SocketSupport.localWiFiIPv4()
                if !SocketSupport.inSameSubnet(host: host, local: local) {
                    // 目标跟当前 WiFi 不在同一网段，connect 必然瞬间 ENETUNREACH(51)。
                    // 不报错，直接退回 UDP 监听（相机热点下就应该只收不连）。
                    self.startLocked(port: 14550)
                    let msg = "目标 \(host) 与当前 WiFi(\(local ?? "?")) 不同网段，已退回 UDP 监听 14550"
                    DispatchQueue.main.async { self.statusText = msg }
                    return
                }
                self.startTCPLocked(port: port)
            } else {
                self.startLocked(port: port)
            }
        }
    }

    private func startTCPLocked(port: UInt16) {
        stopLocked()
        self.port = port
        self.parser = MavlinkParser()
        self.rawTel = .empty
        self.jsonParser.reset()
        self.jsonTel = .empty
        self.usingBLE = false
        let c = TCPClient(host: targetHost, port: port, label: "MAV-TCP", queue: queue)
        c.onConnected = { [weak self] in
            DispatchQueue.main.async {
                self?.running = true
                self?.statusText = "MAVLink 遥测 · TCP \(port) 已连接"
            }
        }
        c.onData = { [weak self] d in
            self?.parse(d)
        }
        c.onDisconnected = { [weak self] reason in
            guard let self = self else { return }
            // 一次都没连上就失败：F1Link 这类中继只有 UDP，没人开 TCP。
            // 与其卡在"连不上"，不如直接退回 UDP 监听，至少能收到广播/unicast 遥测。
            if self.lastUpdate == nil {
                self.queue.asyncAfter(deadline: .now() + 0.1) {
                    self.startLocked(port: 14550)
                    DispatchQueue.main.async {
                        self.statusText = "TCP 不可用（\(reason)）→ 已退回 UDP 监听 14550"
                    }
                }
                return
            }
            DispatchQueue.main.async {
                self.running = false
                self.statusText = "遥测 TCP 断开：\(reason)"
            }
        }
        tcp = c
        c.connect()
    }

    /// 通过临时 UDP socket 把 MAVLink 指令发到 飞行器/ESP32 的遥测端口（与遥测同端口，双向通信）
    /// BLE 模式下改走蓝牙写特征，不再发包。
    func send(_ frame: Data) {
        if let link = ble, link.isConnected {
            DispatchQueue.main.async { link.write(frame) }
            return
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            if let t = self.tcp, t.isConnected {
                t.send(frame)
                return
            }
            let s = socket(AF_INET, SOCK_DGRAM, 0)
            if s < 0 { return }
            defer { Darwin.close(s) }
            guard var addr = SocketSupport.makeTCPAddress(host: self.targetHost, port: self.port) else { return }
            let len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = frame.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) -> Int in
                withUnsafePointer(to: &addr) { ap in
                    ap.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(s, ptr.baseAddress, frame.count, 0, sa, len)
                    }
                }
            }
        }
    }

    func stop() {
        DispatchQueue.main.async { [weak self] in
            self?.ble?.stop()
        }
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    /// 设置页「重新扫描蓝牙」用：清掉旧连接重新来一遍
    func restartBLE() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.ble?.stop()
            self.startBLELocked()
        }
    }

    /// BLE 链路：CoreBluetooth 的 delegate 需要有 runloop 的线程，所以对象在主线程持有，
    /// 收到的每个通知包丢回 queue 解析（解析器按字节流处理，分片不影响）。
    private func startBLELocked() {
        let link = ble ?? BleLink()
        ble = link
        parser = MavlinkParser()
        rawTel = .empty
        jsonParser.reset()
        jsonTel = .empty
        usingBLE = true
        datagramCount = 0
        rxDatagrams = 0
        rxFrames = 0
        lastMsgName = "-"
        link.onStatus = { [weak self, weak link] text in
            guard let self = self else { return }
            self.statusText = text
            self.running = (link?.isConnected ?? false)
        }
        link.onRssi = { [weak self] dbm in
            guard let self = self else { return }
            if self.bleRssi != dbm { self.bleRssi = dbm }
        }
        link.onBytes = { [weak self] data in
            guard let self = self else { return }
            self.queue.async {
                self.datagramCount += 1
                self.parse(data)
            }
        }
        // 结构化 JSON 遥测（服务 7A1E0001，notify 特征 7A1E0002，会分片）
        link.onJSON = { [weak self] data in
            guard let self = self else { return }
            self.queue.async {
                self.datagramCount += 1
                self.parseJSON(data)
            }
        }
        statusText = "蓝牙：启动中…"
        running = false
        link.start()
    }

    private func startLocked(port: UInt16) {
        stopLocked()
        self.port = port
        self.parser = MavlinkParser()
        self.rawTel = .empty
        self.jsonParser.reset()
        self.jsonTel = .empty
        self.usingBLE = false
        datagramCount = 0
        do {
            let s = try SocketSupport.makeUDPListener(port: port)
            fd = s
            let watchedFd = s
            let src = DispatchSource.makeReadSource(fileDescriptor: watchedFd, queue: queue)
            src.setEventHandler { [weak self] in
                self?.readAvailableLocked(fd: watchedFd)
            }
            src.setCancelHandler {
                Darwin.close(watchedFd)
            }
            source = src
            src.resume()
            startHelloLocked()
            DispatchQueue.main.async { [weak self] in
                self?.running = true
                self?.statusText = "MAVLink 遥测监听中 · UDP \(port)"
            }
        } catch {
            DispatchQueue.main.async { [weak self] in
                self?.running = false
                self?.statusText = "遥测端口 \(port) 监听失败"
            }
        }
    }

    /// 每秒朝中继/飞控发一次地面站心跳（HEARTBEAT / 255/190）
    /// F1Link 固件在 UDP 14550 上收到任何来自手机 AP 网段的包就会「学到手机 IP」，
    /// 学到之后遥测和视频才会真的往这台手机发。不发就只能靠 192.168.4.255 广播兜底。
    private func startHelloLocked() {
        hello?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.3, repeating: 1.0)
        t.setEventHandler { [weak self] in
            self?.sendHeartbeatLocked()
        }
        hello = t
        t.resume()
    }

    private func sendHeartbeatLocked() {
        let frame = MavlinkCommands.gcsHeartbeat(sysId: 255, compId: 190)
        var targets: [String] = [targetHost]
        if !targets.contains("192.168.4.1") { targets.append("192.168.4.1") }   // F1Link 的 AP 默认地址
        if let local = SocketSupport.localWiFiIPv4() {
            let parts = local.split(separator: ".")
            if parts.count == 4 {
                let bcast = "\(parts[0]).\(parts[1]).\(parts[2]).255"
                if !targets.contains(bcast) { targets.append(bcast) }
            }
        }
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        if s < 0 { return }
        defer { Darwin.close(s) }
        SocketSupport.setIntOption(s, level: SOL_SOCKET, name: SO_BROADCAST, value: 1)
        let len = socklen_t(MemoryLayout<sockaddr_in>.size)
        for host in targets {
            guard var addr = SocketSupport.makeTCPAddress(host: host, port: port) else { continue }
            _ = frame.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) -> Int in
                withUnsafePointer(to: &addr) { ap in
                    ap.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(s, ptr.baseAddress, frame.count, 0, sa, len)
                    }
                }
            }
        }
    }

    private func stopLocked() {
        hello?.cancel()
        hello = nil
        if let s = source {
            source = nil
            s.cancel()
        }
        fd = -1
        tcp?.close()
        tcp = nil
    }

    private func readAvailableLocked(fd: Int32) {
        var buf = [UInt8](repeating: 0, count: 8192)
        var got = 0
        while true {
            let n = buf.withUnsafeMutableBytes { ptr in
                recvfrom(fd, ptr.baseAddress, ptr.count, 0, nil, nil)
            }
            if n <= 0 { break }
            got += 1
            parse(Data(buf[0..<n]))
        }
        if got > 0 { datagramCount += got; publishStats() }
    }

    private func parse(_ data: Data) {
        // 字节流喂给 MAVLink 解析器，解析器内部处理粘包 / 半包与字段合并
        let updated = parser.push(data)
        if let fresh = updated {
            rawTel = fresh
            publishMerged(fromJSON: false)
        }
        publishStats()
    }

    /// BLE 的 JSON 服务：固件解好的结构化遥测（att / hri / raw / hud / gps / hb / link）
    private func parseJSON(_ data: Data) {
        if let fresh = jsonParser.push(data) {
            jsonTel = fresh
            publishMerged(fromJSON: true)
        }
        publishStats()
    }

    /// 两路遥测合并：JSON 有的字段覆盖原始流；电池/RC/事件文字保留原始流的
    private func mergeTelemetry() -> Telemetry {
        var t = rawTel
        let j = jsonTel
        if let v = j.roll      { t.roll = v }
        if let v = j.pitch     { t.pitch = v }
        if let v = j.heading   { t.heading = v }
        if let v = j.alt       { t.alt = v }
        if let v = j.speed     { t.speed = v }
        if let v = j.climb     { t.climb = v }
        if let v = j.throttle  { t.throttle = v }
        if let v = j.baroAlt   { t.baroAlt = v }
        if let v = j.sats      { t.sats = v }
        if let v = j.fix       { t.fix = v }
        if let v = j.hdop      { t.hdop = v }
        if let v = j.lat       { t.lat = v }
        if let v = j.lon       { t.lon = v }
        if let v = j.imu       { t.imu = v }
        if let v = j.esp       { t.esp = v }
        if let v = j.customMode { t.customMode = v }
        if let v = j.armed     { t.armed = v }
        if let cm = t.customMode {
            t.mode = MavlinkParser.modeName(cm, armed: t.armed == true)
        }
        return t
    }

    private func publishMerged(fromJSON: Bool) {
        let merged = mergeTelemetry()
        let bleOn = usingBLE
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.telemetry = merged
            self.lastUpdate = Date()
            if bleOn {
                self.statusText = fromJSON ? "蓝牙遥测正常 · ESP32 JSON + MAVLink" : "蓝牙遥测正常 · NUS MAVLink"
            } else {
                self.statusText = "MAVLink 遥测正常"
            }
        }
    }

    /// 把「收包数 / 帧数 / 末条消息」搬到主线程，HUD 用它们区分三种故障：
    ///   0 包      → 网络没通（网段 / DHCP / 手机没连对热点）
    ///   有包无帧   → 端口或帧格式不对（不是 MAVLink）
    ///   有帧无数据 → 消息对上了但字段解析不出（消息号能直接看出来）
    private func publishStats() {
        let d = datagramCount
        let jc = jsonParser.jsonCount
        let f = parser.frames + jc
        let name = jc > 0 ? "JSON" : MavlinkParser.name(for: parser.lastMsgId)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.rxDatagrams != d { self.rxDatagrams = d }
            if self.rxFrames != f { self.rxFrames = f }
            if self.lastMsgName != name { self.lastMsgName = name }
        }
    }
}
