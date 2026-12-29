import Foundation
import CoreBluetooth

/// ESP32 蓝牙遥测链路 —— 对接同学写的 ESP32 蓝牙透传固件：
///   旧 `固件/ESP32_MAVLink_BLE/ESP32_MAVLink_BLE.ino`（MAVLink + JSON，广播名 ESP32-FC-TELEM）
///   新 ESP32 开发板（从 INAV 收 MSP 原样转发，广播名 ESP32-FC-BT；只走 NUS 一个服务即可）
///
/// 为什么用 BLE：iOS 对任意 USB 串口只认 MFi(iAP2)，第三方 App 拿不到；
/// 而 CoreBluetooth 是系统公开能力，不需要任何认证。
/// 手机可以「WiFi 连相机看图传 + BLE 连 ESP32 收遥测」，两套射频互不抢信道。
///
/// 固件广播名：`ESP32-FC-TELEM`；固件同时开两个服务（都连同一条 BLE 连接）：
///   1) NUS 透传：服务 `6E400001-…`
///        - `6E400003…` notify：飞控 UART2 来的 MAVLink **原始字节流**（原样转发，v1/v2 混着来）
///        - `6E400002…` write ：手机 → ESP32 → 飞控（App 每秒写一包地面站心跳）
///   2) 结构化遥测 JSON：服务 `7A1E0001-9C3B-4A6D-9F0C-1B2D3E4F5A6B`
///        - `7A1E0002-…` notify：固件解好的 att / hri / raw / hud / gps / hb / link JSON（10Hz，
///          一个 JSON 会被按 MTU-3 切片成好几个通知包，拼包交给 `EspTelemetryParser`）
///
/// 两个服务都订阅：JSON 当主数据（姿态/IMU/链路计数），NUS 原始流交 `MavlinkParser`
/// 补 JSON 里没有的（电池 SYS_STATUS、RC_CHANNELS、STATUSTEXT 等）。
final class BleLink: NSObject {

    // Nordic UART（原始 MAVLink 透传）
    static let serviceUUID     = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    static let rxUUID          = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    static let txUUID          = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    // 结构化遥测 JSON
    static let jsonServiceUUID = CBUUID(string: "7A1E0001-9C3B-4A6D-9F0C-1B2D3E4F5A6B")
    static let jsonCharUUID    = CBUUID(string: "7A1E0002-9C3B-4A6D-9F0C-1B2D3E4F5A6B")
    /// 名字筛选：旧固件 `ESP32-FC-TELEM`、新 MSP 开发板 `ESP32-FC-BT`；名字里带 ESP32 / XJY / F1 的都认
    static let nameHints       = ["ESP32-FC-TELEM", "ESP32-FC-BT", "ESP32", "XJY", "F1"]

    /// NUS 原始 MAVLink 字节流（板子 → 手机）
    var onBytes: ((Data) -> Void)?
    /// 结构化遥测 JSON 分片（板子 → 手机，可能半包）
    var onJSON: ((Data) -> Void)?
    /// 给 HUD / 设置页看的文字状态
    var onStatus: ((String) -> Void)?
    /// 蓝牙链路信号强度（dBm，负数越小越差），每 2 秒读一次
    var onRssi: ((Int) -> Void)?

    private var rssiTimer: Timer?

    private var central: CBCentralManager?
    private var target: CBPeripheral?
    private var rxChar: CBCharacteristic?      // NUS RX：手机写
    private var txChar: CBCharacteristic?      // NUS TX：原始 MAVLink notify
    private var jsonChar: CBCharacteristic?    // JSON notify
    private var readyAnnounced = false
    private var heartbeat: Timer?
    /// 是否每秒写一包 MAVLink 地面站心跳。检测到对端是 MSP 转发固件后（TelemetryReceiver）置 false，
    /// 免得把 MAVLink 帧写进 MSP 串口
    var heartbeatEnabled = true
    private var rescan: Timer?
    private var scanning = false

    /// 至少订上一个 notify 特征就算通道可用（正常两个都订上）
    var isConnected: Bool {
        guard let p = target else { return false }
        return p.state == .connected && (txChar != nil || jsonChar != nil)
    }

    var deviceName: String {
        if let n = target?.name, !n.isEmpty { return n }
        return "-"
    }

    // MARK: - 生命周期（全部在主线程）

    func start() {
        heartbeatEnabled = true
        if central == nil {
            say("蓝牙：正在启动…")
            // 初始化就会弹系统「蓝牙」权限框（文案 = Info.plist 的 NSBluetoothAlwaysUsageDescription）；
            // ShowPowerAlertKey：蓝牙没开时系统直接弹「打开蓝牙」提示
            central = CBCentralManager(delegate: self, queue: DispatchQueue.main,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: true])
            return   // 等 centralManagerDidUpdateState 回调再扫
        }
        scanIfReady()
    }

    func stop() {
        rssiTimer?.invalidate()
        rssiTimer = nil
        heartbeat?.invalidate()
        heartbeat = nil
        rescan?.invalidate()
        rescan = nil
        central?.stopScan()
        scanning = false
        if let p = target { central?.cancelPeripheralConnection(p) }
        resetLinkState()
    }

    /// 手机→板子：地面站心跳（固件会把它转给飞控 UART），按 MTU 自动分片
    func write(_ data: Data) {
        guard let p = target, let ch = rxChar, p.state == .connected, data.count > 0 else { return }
        let type: CBCharacteristicWriteType =
            ch.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        let maxLen = max(20, p.maximumWriteValueLength(for: type))
        var offset = 0
        while offset < data.count {
            let n = min(maxLen, data.count - offset)
            let chunk = data.subdata(in: offset..<(offset + n))
            p.writeValue(chunk, for: ch, type: type)
            offset += n
        }
    }

    // MARK: - 内部

    private func resetLinkState() {
        target = nil
        rxChar = nil
        txChar = nil
        jsonChar = nil
        readyAnnounced = false
    }

    private func say(_ text: String) {
        if Thread.isMainThread {
            onStatus?(text)
        } else {
            DispatchQueue.main.async { [weak self] in self?.onStatus?(text) }
        }
    }

    private func scanIfReady() {
        guard let c = central else { return }
        guard c.state == .poweredOn else {
            switch c.state {
            case .unauthorized: say("蓝牙：未授权扫描周边 BLE 设备（系统设置 → 本 App → 打开蓝牙）")
            case .poweredOff:   say("蓝牙：系统蓝牙已关闭")
            case .unsupported:  say("蓝牙：这台设备不支持 BLE")
            default:            say("蓝牙：等待系统就绪…")
            }
            scheduleRescan(after: 3)
            return
        }
        guard target == nil else { return }
        if scanning { return }
        scanning = true
        // 筛两条路子：广播里带 NUS 服务 UUID（固件 addServiceUUID 了），或名字像 ESP32-FC-TELEM。
        // 扫全部设备在 didDiscover 里过滤，宁可多扫一点也不漏。
        c.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        say("蓝牙：扫描中…（找 ESP32-FC-TELEM）")
        scheduleRescan(after: 8)
    }

    private func scheduleRescan(after sec: TimeInterval) {
        rescan?.invalidate()
        rescan = Timer.scheduledTimer(withTimeInterval: sec, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            guard let c = self.central else { return }
            if self.target == nil && c.state == .poweredOn {
                c.stopScan()
                self.scanning = false
                self.scanIfReady()
            }
        }
        rescan?.tolerance = 0.5
    }

    private func matches(name: String?, adv: [String: Any]) -> Bool {
        if let services = adv[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            if services.contains(BleLink.serviceUUID) || services.contains(BleLink.jsonServiceUUID) { return true }
        }
        let upper = (name ?? adv[CBAdvertisementDataLocalNameKey] as? String ?? "").uppercased()
        if upper.isEmpty { return false }
        for hint in BleLink.nameHints where upper.contains(hint) { return true }
        return false
    }

    /// 蓝牙这一段是「ESP32 ↔ 手机」，信号强度由 iOS 直接读，不依赖固件
    private func startRssiPolling() {
        rssiTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if let p = self.target, p.state == .connected { p.readRSSI() }
        }
        t.tolerance = 0.5
        rssiTimer = t
    }

    private func startHeartbeat() {
        heartbeat?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            guard self.heartbeatEnabled else { return }
            // 固件 ENABLE_FC_WRITE=1 时会把写来的字节转给飞控 UART2；也是 App 侧「链路还活着」的探针
            self.write(MavlinkCommands.gcsHeartbeat())
        }
        t.tolerance = 0.2
        heartbeat = t
    }

    /// 每订完一个服务的特征都会走到这里；两个服务都探完（或至少有一个可用）才宣布就绪
    private func evaluateReady(_ peripheral: CBPeripheral) {
        guard !readyAnnounced else { return }
        guard txChar != nil || jsonChar != nil else { return }
        readyAnnounced = true
        var parts: [String] = []
        if jsonChar != nil { parts.append("JSON 结构化遥测") }
        if txChar != nil { parts.append("NUS 原始 MAVLink") }
        say("蓝牙：通道就绪 · \(peripheral.name ?? "ESP32")（\(parts.joined(separator: " + "))）")
        startHeartbeat()
        startRssiPolling()
    }
}

extension BleLink: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        scanIfReady()
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        guard target == nil else { return }
        guard matches(name: peripheral.name, adv: advertisementData) else { return }
        central.stopScan()
        scanning = false
        rescan?.invalidate()
        rescan = nil
        target = peripheral
        target?.delegate = self
        say("蓝牙：发现 \(peripheral.name ?? "未知设备")（\(RSSI) dBm），连接中…")
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        say("蓝牙：已连接 \(peripheral.name ?? "设备")，读取服务…")
        // 两个服务的 UUID 都列上：固件两个都开；哪个在就订哪个
        peripheral.discoverServices([BleLink.serviceUUID, BleLink.jsonServiceUUID])
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        say("蓝牙：连接失败（\(error?.localizedDescription ?? "未知")），重试中…")
        resetLinkState()
        scheduleRescan(after: 2)
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        let why = error?.localizedDescription ?? "板子或系统断开"
        heartbeat?.invalidate()
        heartbeat = nil
        rssiTimer?.invalidate()
        rssiTimer = nil
        resetLinkState()
        say("蓝牙：断开（\(why)），2 秒后重连…")
        scheduleRescan(after: 2)
    }
}

extension BleLink: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let e = error {
            say("蓝牙：读服务失败（\(e.localizedDescription)）")
            return
        }
        guard let services = peripheral.services else { return }
        var found = false
        for s in services {
            if s.uuid == BleLink.serviceUUID {
                found = true
                peripheral.discoverCharacteristics([BleLink.txUUID, BleLink.rxUUID], for: s)
            } else if s.uuid == BleLink.jsonServiceUUID {
                found = true
                peripheral.discoverCharacteristics([BleLink.jsonCharUUID], for: s)
            }
        }
        if !found {
            say("蓝牙：这个设备没有 NUS / JSON 服务（不是 ESP32-FC-TELEM 固件）")
            central?.cancelPeripheralConnection(peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        if let e = error {
            say("蓝牙：读特征失败（\(e.localizedDescription)）")
            return
        }
        guard let chars = service.characteristics else { return }
        if service.uuid == BleLink.serviceUUID {
            for ch in chars {
                if ch.uuid == BleLink.txUUID {
                    txChar = ch
                    peripheral.setNotifyValue(true, for: ch)   // 原始 MAVLink 流
                } else if ch.uuid == BleLink.rxUUID {
                    rxChar = ch                                 // 手机写（心跳）
                }
            }
            if txChar == nil {
                say("蓝牙：NUS 缺少通知特征 \(BleLink.txUUID.uuidString)")
            }
        } else if service.uuid == BleLink.jsonServiceUUID {
            for ch in chars where ch.uuid == BleLink.jsonCharUUID {
                jsonChar = ch
                peripheral.setNotifyValue(true, for: ch)       // 结构化 JSON 遥测
            }
            if jsonChar == nil {
                say("蓝牙：JSON 服务缺少通知特征 \(BleLink.jsonCharUUID.uuidString)")
            }
        }
        evaluateReady(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        if error != nil { return }
        onRssi?(RSSI.intValue)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        if let e = error {
            say("蓝牙：收数据出错（\(e.localizedDescription)）")
            return
        }
        guard let d = characteristic.value, d.count > 0 else { return }
        if characteristic.uuid == BleLink.jsonCharUUID {
            onJSON?(d)
        } else {
            onBytes?(d)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        if let e = error {
            say("蓝牙：订阅通知失败（\(e.localizedDescription)）——检查固件里该特征是否支持 notify")
        }
    }
}