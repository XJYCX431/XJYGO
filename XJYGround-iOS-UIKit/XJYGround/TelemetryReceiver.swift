import Foundation
import Combine
import Darwin

/// 遥测接收 —— **只走蓝牙 BLE**（手机 WiFi 专心留给图传）。
///
/// 对接固件两代：
///   旧：`ESP32_MAVLink_BLE.ino`（广播名 `ESP32-FC-TELEM`）—— NUS notify 的 MAVLink 原始流（`MavlinkParser`）
///       + JSON 服务（`EspTelemetryParser`）结构化遥测；
///   新：ESP32 开发板从 INAV 飞控收 **MSP** 并在 BLE NUS notify 上原样转发（`MspParser`，
///       帧格式见《MSP开发表格》），广播名 `ESP32-FC-BT`（名字里带 ESP32 就能扫到）。
/// 三路用字段合并：MAVLink 打底，JSON 覆盖，MSP 最后覆盖（收到过 MSP 帧后以 MSP 为准）。
final class TelemetryReceiver: ObservableObject {

    /// iOS 13 没有 @StateObject，用共享单例保证生命周期稳定
    static let shared = TelemetryReceiver()
    @Published var telemetry = Telemetry.empty
    @Published var statusText = "遥测未启动"
    @Published var running = false
    @Published var lastUpdate: Date?
    /// 诊断计数：BLE 通知包数 / 有效帧数（原始 MAVLink 帧 + JSON 条数 + MSP 帧数）/ 最后一条是什么
    @Published var rxDatagrams = 0
    @Published var rxFrames = 0
    @Published var lastMsgName = "-"
    /// 蓝牙这一跳的信号强度（dBm），iOS 自己 readRSSI 读的，不依赖固件
    @Published var bleRssi: Int?
    /// 当前这路遥测是不是 MSP 转发固件（收到过 MSP 应答帧就为 true；起飞/返航等 MAVLink 指令此时不发）
    @Published var mspActive = false

    private let queue = DispatchQueue(label: "xjy.telemetry", qos: .utility)
    private var ble: BleLink?
    private var parser = MavlinkParser()
    /// NUS 原始 MAVLink 流解析出来的状态快照
    private var rawTel = Telemetry.empty
    /// JSON 结构化遥测解析器 + 它给出的状态快照
    private var jsonParser = EspTelemetryParser()
    private var jsonTel = Telemetry.empty
    /// MSP 传输转发解析器 + 它给出的状态快照（新开发板固件：INAV 1.7.3 MSP）
    private var mspParser = MspParser()
    private var mspTel = Telemetry.empty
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

    /// 设置页「重新扫描蓝牙」用：清掉旧连接重新来一遍（断开 → 重新扫描 → 连上后自动订阅）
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
        mspParser.reset()
        mspTel = .empty
        mspActive = false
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
        // 新固件（MSP 原样转发）：先喂 MSP 解析器；收到过 MSP 帧就不再喂 MAVLink，
        // 免得 MSP 负载里碰巧出现的 0xFE/0xFD 被 MAVLink 解析器当成帧头
        if mspParser.frames > 0 {
            if let mspFresh = mspParser.push(data) {
                mspTel = mspFresh
                publishMerged(source: "msp")
            }
            publishStats()
            return
        }
        let mspFresh = mspParser.push(data)
        if let m = mspFresh {
            mspTel = m
            publishMerged(source: "msp")
        }
        if mspParser.frames > 0 {
            // 这一包里已经认出 MSP 帧：不再喂 MAVLink（避免同一包 MSP 负载被当 MAVLink 解析出垃圾）
            publishStats()
            return
        }
        // 字节流喂给 MAVLink 解析器，解析器内部处理粘包 / 半包与字段合并
        let updated = parser.push(data)
        if let fresh = updated {
            rawTel = fresh
            publishMerged(source: "mavlink")
        }
        publishStats()
    }

    /// BLE 的 JSON 服务：固件解好的结构化遥测（att / hri / raw / hud / gps / hb / link）
    private func parseJSON(_ data: Data) {
        if let fresh = jsonParser.push(data) {
            jsonTel = fresh
            publishMerged(source: "json")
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
        // MSP 转发（INAV 1.7.3）最后覆盖：收到过 MSP 帧才合并
        if mspParser.frames > 0 {
            let m = mspTel
            t.customMode = nil          // MSP 不提供 MAVLink custom_mode，模式文字用 m.mode
            if let v = m.roll      { t.roll = v }
            if let v = m.pitch     { t.pitch = v }
            if let v = m.heading   { t.heading = v }
            if let v = m.alt       { t.alt = v }
            if let v = m.speed     { t.speed = v }
            if let v = m.climb     { t.climb = v }
            if let v = m.baroAlt   { t.baroAlt = v }
            if let v = m.sats      { t.sats = v }
            if let v = m.fix       { t.fix = v }
            if let v = m.hdop      { t.hdop = v }
            if let v = m.lat       { t.lat = v }
            if let v = m.lon       { t.lon = v }
            if let v = m.distanceToHome { t.distanceToHome = v }
            if let v = m.imu       { t.imu = v }
            if let v = m.armed     { t.armed = v }
            if let v = m.mode      { t.mode = v }
            if let v = m.vbat      { t.vbat = v }
            if let v = m.currentA  { t.currentA = v }
            if let v = m.rcRaw     { t.rcRaw = v }
            if let v = m.firmwareText, !v.isEmpty { t.firmwareText = v }
        }
        return t
    }

    private func publishMerged(source: String) {
        let merged = mergeTelemetry()
        let mspOn = mspParser.frames > 0
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.telemetry = merged
            self.lastUpdate = Date()
            if self.mspActive != mspOn { self.mspActive = mspOn }
            if mspOn {
                self.statusText = "蓝牙遥测正常 · ESP32 MSP（INAV）"
                // MSP 飞控不认 MAVLink：停掉每秒一包的 MAVLink 地面站心跳，免得往 MSP 串口里灌垃圾
                self.ble?.heartbeatEnabled = false
            } else {
                self.statusText = source == "json" ? "蓝牙遥测正常 · ESP32 JSON + MAVLink" : "蓝牙遥测正常 · NUS MAVLink"
            }
        }
    }

    /// 把「收包数 / 帧数 / 末条消息」搬到主线程，HUD 用它们区分故障：
    ///   0 包      → 蓝牙没连上 / 刚连上还没数据
    ///   有包无帧   → 收到的不是 MAVLink（或 JSON 还没凑齐一个完整对象）
    ///   有帧无数据 → 消息对上了但字段解析不出
    private func publishStats() {
        let d = datagramCount
        let jc = jsonParser.jsonCount
        let mc = mspParser.frames
        let f = parser.frames + jc + mc
        let name: String
        if mc > 0 {
            name = mspParser.lastFrameName
        } else if jc > 0 {
            name = "JSON"
        } else {
            name = MavlinkParser.name(for: parser.lastMsgId)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.rxDatagrams != d { self.rxDatagrams = d }
            if self.rxFrames != f { self.rxFrames = f }
            if self.lastMsgName != name { self.lastMsgName = name }
        }
    }
}