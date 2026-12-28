import Foundation
import Combine
import Darwin

/// 遥测接收 —— **只走蓝牙 BLE**（手机 WiFi 专心留给图传）。
///
/// 对接固件 `ESP32_MAVLink_BLE.ino`（广播名 `ESP32-FC-TELEM`），同一条 BLE 连接上同时收：
///   ① NUS notify 的 MAVLink 原始字节流（交 `MavlinkParser`）
///   ② JSON 服务 notify 的结构化遥测（交 `EspTelemetryParser`）
/// 两路合并：JSON 有的字段（姿态 / IMU / HUD / GPS / 心跳 / 链路计数）以 JSON 为准，
/// 电池 SYS_STATUS、RC_CHANNELS、STATUSTEXT 这类只有原始流里才有（JSON 不带）。
final class TelemetryReceiver: ObservableObject {

    /// iOS 13 没有 @StateObject，用共享单例保证生命周期稳定
    static let shared = TelemetryReceiver()
    @Published var telemetry = Telemetry.empty
    @Published var statusText = "遥测未启动"
    @Published var running = false
    @Published var lastUpdate: Date?
    /// 诊断计数：BLE 通知包数 / 有效帧数（原始 MAVLink 帧 + JSON 条数）/ 最后一条是什么
    @Published var rxDatagrams = 0
    @Published var rxFrames = 0
    @Published var lastMsgName = "-"
    /// 蓝牙这一跳的信号强度（dBm），iOS 自己 readRSSI 读的，不依赖固件
    @Published var bleRssi: Int?

    private let queue = DispatchQueue(label: "xjy.telemetry", qos: .utility)
    private var ble: BleLink?
    private var parser = MavlinkParser()
    /// NUS 原始 MAVLink 流解析出来的状态快照
    private var rawTel = Telemetry.empty
    /// JSON 结构化遥测解析器 + 它给出的状态快照
    private var jsonParser = EspTelemetryParser()
    private var jsonTel = Telemetry.empty
    private var datagramCount = 0

    // MARK: - 生命周期

    /// 启动蓝牙遥测（固定 BLE，没有 UDP / TCP 选项）
    func start() {
        DispatchQueue.main.async { [weak self] in self?.startBLELocked() }
    }

    func stop() {
        DispatchQueue.main.async { [weak self] in
            self?.ble?.stop()
            self?.statusText = "遥测已停止"
            self?.running = false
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

    /// 往 ESP32 写一帧 MAVLink（地面站心跳 / 参数读写指令），固件 `ENABLE_FC_WRITE=1` 时转给飞控
    func send(_ frame: Data) {
        DispatchQueue.main.async { [weak self] in
            self?.ble?.write(frame)
        }
    }

    // MARK: - BLE

    /// CoreBluetooth 的 delegate 需要有 runloop 的线程，所以对象在主线程持有，
    /// 收到的每个通知包丢回 queue 解析（MAVLink 解析器按字节流处理，JSON 解析器自己拼包）。
    private func startBLELocked() {
        let link = ble ?? BleLink()
        ble = link
        parser = MavlinkParser()
        rawTel = .empty
        jsonParser.reset()
        jsonTel = .empty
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

    // MARK: - 解析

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
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.telemetry = merged
            self.lastUpdate = Date()
            self.statusText = fromJSON ? "蓝牙遥测正常 · ESP32 JSON + MAVLink" : "蓝牙遥测正常 · NUS MAVLink"
        }
    }

    /// 把「收包数 / 帧数 / 末条消息」搬到主线程，HUD 用它们区分故障：
    ///   0 包      → 蓝牙没连上 / 刚连上还没数据
    ///   有包无帧   → 收到的不是 MAVLink（或 JSON 还没凑齐一个完整对象）
    ///   有帧无数据 → 消息对上了但字段解析不出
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