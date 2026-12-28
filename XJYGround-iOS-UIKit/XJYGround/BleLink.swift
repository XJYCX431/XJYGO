import Foundation
import CoreBluetooth

/// ESP32 蓝牙遥测链路（BLE GATT 透传 MAVLink 字节流）。
///
/// 为什么用 BLE：iOS 对任意 USB 串口只认 MFi(iAP2)，第三方 App 拿不到；
/// 而 CoreBluetooth 是系统公开能力，不需要任何认证。
/// 手机可以「WiFi 连相机看图传 + BLE 连板子收遥测」，两套射频互不抢信道。
///
/// 固件侧要求（见《蓝牙遥测对接说明.md》）：
///   - 服务 `6E400001-…`（NUS 兼容），
///   - `6E400003…` 用于板子→手机 **notify**，把 MAVLink 字节直接灌进来（分片随意，解析器按流处理），
///   - `6E400002…` 用于手机→板子 **write**，用来发地面站心跳与指令，
///   - 广播名建议含 `F1` / `XJY` / `ESP`（App 按名字前缀 + 服务 UUID 两条路子筛选）。
final class BleLink: NSObject {

    static let serviceUUID = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    static let rxUUID      = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    static let txUUID      = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    static let nameHints   = ["F1", "XJY", "ESP"]

    /// 板子→手机收到的字节（可能要自己再拼包，这里原样丢给 MAVLink 解析器）
    var onBytes: ((Data) -> Void)?
    /// 给 HUD / 设置页看的文字状态
    var onStatus: ((String) -> Void)?
    /// 蓝牙链路信号强度（dBm，负数越小越差），每 2 秒读一次
    var onRssi: ((Int) -> Void)?

    private var rssiTimer: Timer?

    private var central: CBCentralManager?
    private var target: CBPeripheral?
    private var rxChar: CBCharacteristic?
    private var txChar: CBCharacteristic?
    private var heartbeat: Timer?
    private var rescan: Timer?
    private var scanning = false

    var isConnected: Bool {
        guard let p = target else { return false }
        return p.state == .connected && txChar != nil
    }

    var deviceName: String {
        if let n = target?.name, !n.isEmpty { return n }
        return "-"
    }

    // MARK: - 生命周期（全部在主线程）

    func start() {
        if central == nil {
            say("蓝牙：正在启动…")
            central = CBCentralManager(delegate: self, queue: DispatchQueue.main)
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
        target = nil
        rxChar = nil
        txChar = nil
    }

    /// 手机→板子：地面站心跳、指令都走这里，按 MTU 自动分片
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
            case .unauthorized: say("蓝牙：未授权（设置 → 豆包/本 App → 打开蓝牙）")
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
        // 两条筛选路子：广播里带 NUS 服务 UUID，或名字像我们的板子。
        // 所以这里扫全部设备，在 didDiscover 里过滤；宁可多扫一点也不要扫不到。
        c.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        say("蓝牙：扫描中…（板子广播名建议含 F1 / XJY / ESP）")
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
        if let services = adv[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID],
           services.contains(BleLink.serviceUUID) {
            return true
        }
        let upper = (name ?? adv[CBAdvertisementDataLocalNameKey] as? String ?? "").uppercased()
        if upper.isEmpty { return false }
        for hint in BleLink.nameHints where upper.contains(hint) { return true }
        return false
    }

    /// 蓝牙这一段是「地面板 ↔ 手机」，信号强度由 iOS 直接读，不需要固件配合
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
            // 板子靠这包知道手机在线；顺手也是 App 侧「链路还活着」的探针
            self.write(MavlinkCommands.gcsHeartbeat())
        }
        t.tolerance = 0.2
        heartbeat = t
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
        peripheral.discoverServices([BleLink.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        say("蓝牙：连接失败（\(error?.localizedDescription ?? "未知")），重试中…")
        target = nil
        rxChar = nil
        txChar = nil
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
        txChar = nil
        rxChar = nil
        target = nil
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
        for s in services where s.uuid == BleLink.serviceUUID {
            found = true
            peripheral.discoverCharacteristics([BleLink.txUUID, BleLink.rxUUID], for: s)
        }
        if !found {
            say("蓝牙：这个设备没有 NUS 服务（不是我们的板子）")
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
        for ch in chars {
            if ch.uuid == BleLink.txUUID {
                txChar = ch
                peripheral.setNotifyValue(true, for: ch)
            } else if ch.uuid == BleLink.rxUUID {
                rxChar = ch
            }
        }
        if txChar == nil {
            say("蓝牙：缺少通知特征 \(BleLink.txUUID.uuidString)")
            return
        }
        say("蓝牙：通道就绪 · \(peripheral.name ?? "板子")")
        startHeartbeat()
        startRssiPolling()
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
        if let d = characteristic.value, d.count > 0 {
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
