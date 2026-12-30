import Foundation
import Combine

/// 负责 TCP 5252（HN 握手/心跳/指令）和 TCP 2222（杰理 CTP 文本指令）。
final class FydControl: ObservableObject {

    /// iOS 13 没有 @StateObject，用共享单例保证生命周期稳定
    static let shared = FydControl()
    @Published var hnStatus = "未连接"
    @Published var ctpStatus = "未连接"
    @Published var batteryFromCamera: Int?
    @Published var cameraResolution = "--"
    @Published var lastAction = ""
    @Published var recording = false
    @Published var voiceOn = false

    private let queue = DispatchQueue(label: "xjy.fyd.control")
    private var host = "192.168.1.1"
    private var running = false
    private var generation: UInt64 = 0
    private var mode: StreamMode = .idle

    private var hn: TCPClient?
    private var ctp: TCPClient?

    private var hnConnected = false
    private var hnHandshaked = false
    private var hnHandshakeAttempts = 0
    private var hnRand: [UInt8] = []
    private var hnEchoExpect: [UInt8] = []
    private var hnRx: [UInt8] = []
    /// 模仿 APK HNTCP.writeThread：命令进队列，每 50ms 只发一条（不同指令不糊成一个 TCP 段）
    private var hnTx: [Data] = []
    private var hnTxTimer: DispatchSourceTimer?
    /// 每秒心跳（APK HnDevice.runnableTCPHeartbeat）
    private var hnHbTimer: DispatchSourceTimer?
    /// 心跳回包看门狗（APK HnDevice.runnableTcpReConnect：15 秒没回包就整条重连）
    private var hnWatchdogTimer: DispatchSourceTimer?
    private var lastHbEcho = Date()
    private var hnReconnectCount = 0
    private var ctpTimer: DispatchSourceTimer?
    private var ctpRx = Data()
    private var sizeMode = 2

    // MARK: - Lifecycle

    func start(host: String) {
        queue.async { [weak self] in
            self?.startLocked(host: host)
        }
    }

    /// 幂等启动：已经在运行时（例如主界面已经连上图传）不重启操作通道，避免打断图传画面。
    func startIfNeeded(host: String) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.running { return }
            self.startLocked(host: host)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    /// 图传检测到模式后调用：杰理模式需要额外连 2222 并打开流。
    func onVideoModeDetected(_ mode: StreamMode) {
        queue.async { [weak self] in
            guard let self = self, self.running else { return }
            self.mode = mode
            if self.mode == .jl {
                self.connectCTPLocked()
            }
        }
    }

    private func startLocked(host: String) {
        stopLocked()
        self.host = host
        running = true
        mode = .idle
        generation &+= 1
        connectHNLocked()
    }

    private func stopLocked() {
        running = false
        generation &+= 1
        stopHNTimersLocked()
        ctpTimer?.cancel()
        ctpTimer = nil
        if let hn = hn {
            hn.send(FydCommand.hnDisconnect)
            hn.close()
        }
        hn = nil
        ctp?.close()
        ctp = nil
        hnConnected = false
        hnHandshaked = false
        hnRx.removeAll()
        hnRand.removeAll()
        hnEchoExpect.removeAll()
        ctpRx.removeAll()
        emit {
            self.hnStatus = "未连接"
            self.ctpStatus = "未连接"
        }
    }

    // MARK: - HN 5252（逐条照搬 FYD-UAV-V127.apk 的 HNTCP.java + HnDevice.java）

    /// APK 里所有 HN 指令都走 `HNTCP.send()` → 写线程一条一条写，每写一条 `Thread.sleep(50)`。
    /// 这里用 50ms 的定时器当“写线程”：一个 tick 只把队列里一条命令交给 socket。
    /// 之前 iOS 侧把 2/TIME/7/13/16/23 连发成一大串，很容易被相机板粘成一个 TCP 段解析错位。
    private let hnTxInterval: TimeInterval = 0.05

    private func connectHNLocked() {
        let gen = generation
        let client = TCPClient(host: host, port: 5252, label: "HN", queue: queue)
        hn = client

        client.onConnected = { [weak self] in
            guard let self = self, self.running, self.generation == gen else { return }
            self.hnConnected = true
            self.hnHandshaked = false
            self.hnHandshakeAttempts = 0
            self.hnRx.removeAll()
            self.hnTx.removeAll()
            self.lastHbEcho = Date()
            self.emit { self.hnStatus = "已连接，握手中…" }

            self.startTxPumpLocked(gen: gen)

            // ① APK 连上就回调 createHNTCPSusscced(0) → send(8)、send(10)
            self.hnEnqueue(FydCommand.hnCmd8)
            self.hnEnqueue(FydCommand.hnCmd10)

            // ② APK HnDevice.sendFirstConnet()：+500ms 排进 2 / TIME / 7 / 13 / 16 / 23（由写线程按 50ms 一条慢慢发）
            self.queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self = self, self.running, self.generation == gen, self.hnConnected else { return }
                self.hnEnqueue(FydCommand.hnCmd2)
                self.hnEnqueue(FydCommand.hnTimeNow())
                self.hnEnqueue(FydCommand.hnCmd7)
                self.hnEnqueue(FydCommand.hnCmd13)
                self.hnEnqueue(FydCommand.hnCmd16)
                self.hnEnqueue(FydCommand.hnCmd23)
            }

            // ③ 握手：APK 一共只给 3 次机会 —— MainActivity 起 2s 后 1 次；HNTCP 自己 connect 后 5s、10s 各 1 次
            self.scheduleHandshakeLocked(gen: gen, after: 2.0, attempt: 1)
            self.scheduleHandshakeLocked(gen: gen, after: 5.0, attempt: 2)
            self.scheduleHandshakeLocked(gen: gen, after: 10.0, attempt: 3)

            // ④ 15 秒还没握上：APK 直接 System.exit(0)（进程死掉 socket 跟着断，重开 App 从连 TCP 重来）
            //    iOS 不能自杀，等价做法：关掉旧 socket，0.8s 后新建一条全新 TCP 连接，整套流程从头再来
            self.queue.asyncAfter(deadline: .now() + 15.0) { [weak self] in
                guard let self = self, self.running, self.generation == gen, self.hnConnected else { return }
                if !self.hnHandshaked {
                    self.forceReconnectLocked("握手超时 15s")
                }
            }

            // ⑤ 心跳：从连上开始每秒一次 14
            self.startHeartbeatLocked(gen: gen)
        }

        client.onData = { [weak self] data in
            guard let self = self, self.running, self.generation == gen else { return }
            self.handleHNDataLocked(data)
        }

        client.onDisconnected = { [weak self, weak client] reason in
            guard let self = self, self.running, self.generation == gen else { return }
            // 忽略已经被替换掉的旧连接
            guard let client = client, self.hn === client else { return }
            self.hnConnected = false
            self.hnHandshaked = false
            self.stopHNTimersLocked()
            self.emit { self.hnStatus = "断开：\(reason)" }
            self.queue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self = self, self.running, self.generation == gen, !self.hnConnected else { return }
                self.connectHNLocked()
            }
        }

        client.connect()
    }

    // MARK: 写队列（50ms 一条）

    private func startTxPumpLocked(gen: UInt64) {
        hnTxTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + hnTxInterval, repeating: hnTxInterval)
        t.setEventHandler { [weak self] in
            guard let self = self, self.running, self.generation == gen, self.hnConnected else { return }
            guard !self.hnTx.isEmpty else { return }
            let d = self.hnTx.removeFirst()
            self.hn?.send(d)
        }
        hnTxTimer = t
        t.resume()
    }

    private func hnEnqueue(_ d: Data) {
        hnTx.append(d)
    }

    // MARK: 心跳 + 看门狗

    private func startHeartbeatLocked(gen: UInt64) {
        // APK HnDevice.runnableTCPHeartbeat：socket 在就每秒 hnTcpSend(14)
        hnHbTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.2, repeating: 1.0)
        t.setEventHandler { [weak self] in
            guard let self = self, self.running, self.generation == gen, self.hnConnected else { return }
            self.hnEnqueue(FydCommand.hnCmd14)
        }
        hnHbTimer = t
        t.resume()

        // APK HnDevice.runnableTcpReConnect：tcpReConnectFlag 每 1s +1，收到心跳回包清 0，≥15 → 关掉重连
        hnWatchdogTimer?.cancel()
        let w = DispatchSource.makeTimerSource(queue: queue)
        w.schedule(deadline: .now() + 1.0, repeating: 1.0)
        w.setEventHandler { [weak self] in
            guard let self = self, self.running, self.generation == gen, self.hnConnected else { return }
            if Date().timeIntervalSince(self.lastHbEcho) >= 15.0 {
                self.forceReconnectLocked("15s 没收到心跳回包")
            }
        }
        hnWatchdogTimer = w
        w.resume()
    }

    private func stopHNTimersLocked() {
        hnTxTimer?.cancel()
        hnTxTimer = nil
        hnHbTimer?.cancel()
        hnHbTimer = nil
        hnWatchdogTimer?.cancel()
        hnWatchdogTimer = nil
        hnTx.removeAll()
    }

    /// 等价 APK 的「关进程重开」：废掉当前 socket，稍等再建一条全新的 TCP 连接，8/10 → 0.5s 六条 → 2s/5s/10s 握手 全部从头来
    private func forceReconnectLocked(_ reason: String) {
        stopHNTimersLocked()
        let old = hn
        hn = nil
        old?.close()
        hnConnected = false
        hnHandshaked = false
        hnRx.removeAll()
        generation &+= 1
        hnReconnectCount += 1
        let n = hnReconnectCount
        emit { self.hnStatus = "\(reason) → 重连第 \(n) 次" }
        queue.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self = self, self.running, self.hn == nil else { return }
            self.connectHNLocked()
        }
    }

    // MARK: 握手（cmd18）

    private func scheduleHandshakeLocked(gen: UInt64, after: TimeInterval, attempt: Int) {
        queue.asyncAfter(deadline: .now() + after) { [weak self] in
            guard let self = self, self.running, self.generation == gen,
                  self.hnConnected, !self.hnHandshaked else { return }
            self.sendHandshakeLocked(attempt: attempt)
        }
    }

    private func sendHandshakeLocked(attempt: Int) {
        guard hn != nil, hnConnected, !hnHandshaked else { return }
        hnHandshakeAttempts = attempt

        // APK: random.nextInt(255) → 0...254；Cipher.Encrypt 返回新数组，明文留在 rand_num_jiaoyan 等设备原样回显
        var rand = [UInt8](repeating: 0, count: 10)
        for i in 0..<10 { rand[i] = UInt8.random(in: 0...254) }
        hnRand = rand
        hnEchoExpect = [20, 1, 192, 65] + rand

        var packet: [UInt8] = [20, 1, 192, 65]
        packet.append(contentsOf: HnCipher.encrypt(rand))
        hnEnqueue(Data(packet))

        let n = attempt
        emit { self.hnStatus = "握手第 \(n)/3 次…" }
    }

    private func handleHNDataLocked(_ data: Data) {
        hnRx.append(contentsOf: data)
        var loops = 0
        while loops < 256 {
            loops += 1
            let count = hnRx.count
            if count < 4 { break }

            if hnRx[0] == 20 {
                if count < 14 { break }
                let head = Array(hnRx[0..<14])
                if !hnHandshaked && head == hnEchoExpect {
                    hnHandshaked = true
                    hnRx.removeFirst(14)
                    // APK 握手校验通过后回调 createHNTCPSusscced(0) → 会再发一次 8、10（同样进队列按 50ms 走）
                    hnEnqueue(FydCommand.hnCmd8)
                    hnEnqueue(FydCommand.hnCmd10)
                    emit { self.hnStatus = "已握手" }
                } else if hnRx[2] == 192 && hnRx[3] != 65 {
                    let ev = Array(hnRx[0..<4])
                    hnRx.removeFirst(4)
                    handleHNEvent(ev)
                } else {
                    hnRx.removeFirst(14)
                }
            } else if hnRx[0] == 10 {
                var j = 1
                while j < count && j <= 24 && hnRx[j] >= 32 && hnRx[j] < 127 { j += 1 }
                if j == 1 { j = 2 }
                hnRx.removeFirst(min(j, hnRx.count))
            } else {
                let ev = Array(hnRx[0..<4])
                hnRx.removeFirst(4)
                handleHNEvent(ev)
            }
        }
    }

    private func handleHNEvent(_ ev: [UInt8]) {
        guard ev.count >= 4 else { return }
        switch ev[0] {
        case 14:
            // [14,1,0xAF,0xE0] 心跳回包：APK 收到它会把 tcpReConnectFlag 清零
            if ev[1] == 1 && ev[2] == 175 && ev[3] == 224 {
                lastHbEcho = Date()
            }
        case 28:
            let pct = Int(ev[1])
            emit { self.batteryFromCamera = pct }
        case 13:
            if ev[2] == 208 && ev[3] == 208 {
                let m = Int(ev[1])
                emit { self.cameraResolution = (m == 1) ? "标清 640" : "高清" }
            }
        default:
            break
        }
    }

    // MARK: - 杰理 CTP 2222

    private func connectCTPLocked() {
        // 已有连接就复用
        if let existing = ctp, existing.host == host { return }
        let gen = generation
        let client = TCPClient(host: host, port: 2222, label: "CTP", queue: queue)
        ctp = client

        client.onConnected = { [weak self] in
            guard let self = self, self.running, self.generation == gen else { return }
            self.ctpRx.removeAll()
            self.emit { self.ctpStatus = "已连接" }

            self.ctpSendLocked("0029", "0 null")
            self.ctpSendLocked("0005", " ")
            self.ctpSendLocked("0011", "")
            self.ctpSendLocked("0026", "")
            self.ctpSendLocked("0050", "5 1")

            self.ctpTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 5.0, repeating: 5.0)
            timer.setEventHandler { [weak self] in
                guard let self = self, self.running, self.generation == gen else { return }
                self.ctpSendRawLocked("CTP:9999 9993 0000 ")
            }
            self.ctpTimer = timer
            timer.resume()
        }

        client.onData = { [weak self] data in
            guard let self = self, self.running, self.generation == gen else { return }
            self.handleCTPDataLocked(data)
        }

        client.onDisconnected = { [weak self, weak client] reason in
            guard let self = self, self.running, self.generation == gen else { return }
            guard let client = client, self.ctp === client else { return }
            self.ctpTimer?.cancel()
            self.ctpTimer = nil
            self.emit { self.ctpStatus = "断开：\(reason)" }
            if self.mode == .jl {
                self.queue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    guard let self = self, self.running, self.generation == gen, self.mode == .jl else { return }
                    self.ctp = nil
                    self.connectCTPLocked()
                }
            }
        }

        client.connect()
    }

    private func ctpSendRawLocked(_ text: String) {
        ctp?.send(Data(text.utf8))
    }

    private func ctpSendLocked(_ cmd: String, _ data: String) {
        let body = "CTP:0001 \(cmd) \(String(format: "%04d", data.count)) \(data)"
        ctpSendRawLocked(body)
    }

    private func handleCTPDataLocked(_ data: Data) {
        ctpRx.append(data)
        while true {
            guard let range = ctpRx.range(of: Data("CTP:".utf8)) else {
                if ctpRx.count > 4096 { ctpRx.removeFirst(ctpRx.count - 3) }
                break
            }
            if range.lowerBound > ctpRx.startIndex {
                ctpRx.removeSubrange(ctpRx.startIndex..<range.lowerBound)
            }
            guard ctpRx.count >= 19 else { break }

            let bytes = [UInt8](ctpRx)
            guard let cmd = String(bytes: bytes[9..<13], encoding: .ascii),
                  let lenString = String(bytes: bytes[14..<18], encoding: .ascii),
                  let len = Int(lenString), len >= 0, len <= 4096 else {
                ctpRx.removeFirst(1)
                continue
            }
            guard ctpRx.count >= 19 + len else { break }

            let payload = String(bytes: bytes[19..<(19 + len)], encoding: .ascii) ?? ""
            ctpRx.removeFirst(19 + len)
            handleCTPPacketLocked(cmd: cmd, data: payload)
        }
    }

    private func handleCTPPacketLocked(cmd: String, data: String) {
        let fields = data.split(separator: " ").map(String.init)
        switch cmd {
        case "0050":
            if fields.count >= 5 {
                let w = Int(fields[3]) ?? 0
                let h = Int(fields[4]) ?? 0
                if w > 0 && h > 0 {
                    emit { self.cameraResolution = "\(w)x\(h)" }
                }
            }
        case "0010", "0012":
            if let first = fields.first, let pct = Int(first) {
                emit { self.batteryFromCamera = pct }
            }
        default:
            break
        }
    }

    // MARK: - 控制指令

    func takePhoto() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.hnEnqueue(FydCommand.hnPhoto)
            if self.ctp != nil {
                self.ctpSendLocked("0001", "1")
                self.ctpSendLocked("0013", "1")
            }
            self.emit { self.lastAction = "已发送拍照" }
        }
    }

    func toggleRecording() {
        // 注意：不能用 start 当变量名，会与 func start(host:) 撞名
        let starting = !recording
        recording = starting
        queue.async { [weak self] in
            guard let self = self else { return }
            if starting {
                self.hnEnqueue(FydCommand.hnRecordStart)
                if self.ctp != nil {
                    self.ctpSendLocked("0001", "0")
                    self.ctpSendLocked("0014", "1")
                }
            } else {
                self.hnEnqueue(FydCommand.hnRecordStop)
                if self.ctp != nil {
                    self.ctpSendLocked("0015", "1")
                }
            }
            self.emit {
                self.lastAction = starting ? "开始设备录像" : "停止设备录像"
            }
        }
    }

    func toggleResolution() {
        setResolution(hd: sizeMode != 2)
    }

    /// 当前是否高清（2）
    var sizeModeIsHd: Bool { sizeMode == 2 }

    /// 切分辨率：hd=true 高清(2)，false 标清(1) —— 真实下发 HN/CTP 指令
    func setResolution(hd: Bool) {
        let target = hd ? 2 : 1
        sizeMode = target
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.ctp != nil {
                self.ctpSendLocked("0050", "5 \(target)")
            }
            // HN 查看器逻辑：高清(2) → Send(1)，标清(1) → Send(2)
            self.hnEnqueue(target == 2 ? FydCommand.hnCmd1 : FydCommand.hnCmd2)
            self.hnEnqueue(FydCommand.hnCmd16)
            if self.ctp == nil {
                var cmd17: [UInt8] = [19, 0, 20, 49]
                cmd17[1] = UInt8(target)
                self.hnEnqueue(Data(cmd17))
            }
            self.emit {
                self.lastAction = target == 1 ? "分辨率切换：标清(1)" : "分辨率切换：高清(2)"
                self.cameraResolution = target == 1 ? "标清 640" : "高清"
            }
        }
    }

    func switchCamera() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.hnEnqueue(FydCommand.hnSwitchCamera)
            self.emit { self.lastAction = "切换前后镜头" }
        }
    }

    func toggleVoice() {
        setVoice(!voiceOn)
    }

    /// 相机语音对讲开关（HN 指令 21）
    func setVoice(_ on: Bool) {
        voiceOn = on
        queue.async { [weak self] in
            guard let self = self else { return }
            self.hnEnqueue(on ? FydCommand.hnVoiceOn : FydCommand.hnVoiceOff)
            self.emit {
                self.lastAction = on ? "语音开" : "语音关"
            }
        }
    }

    private func emit(_ block: @escaping () -> Void) {
        DispatchQueue.main.async(execute: block)
    }
}

enum FydCommand {
    static let hnCmd1 = Data([11, 180, 192, 176])       // 高清
    static let hnCmd2 = Data([9, 1, 192, 144])          // 标清 / 500ms 初始命令
    static let hnCmd7 = Data([5, 1, 192, 80])
    static let hnCmd8 = Data([1, 1, 2, 16])
    static let hnPhoto = Data([7, 1, 192, 112])
    static let hnRecordStart = Data([8, 1, 192, 128])
    static let hnRecordStop = Data([8, 0, 192, 128])
    static let hnCmd10 = Data([2, 1, 3, 32])
    static let hnCmd13 = Data([15, 1, 175, 240])
    static let hnCmd14 = Data([14, 1, 175, 224])
    static let hnCmd16 = Data([13, 1, 208, 208])
    static let hnCmd23 = Data([27, 1, 192, 177])
    static let hnVoiceOn = Data([21, 1, 192, 81])
    static let hnVoiceOff = Data([21, 0, 192, 81])
    static let hnSwitchCamera = Data([35, 0, 192, 50])
    static let hnDisconnect = Data([27, 0, 192, 177])
    /// "TIME yyyy-MM-dd HH:mm:ss"：APK 在 send(3) 的那一刻现拼字符串，这里也一样（每次调用重新取时间）
    static func hnTimeNow() -> Data {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return Data("TIME \(f.string(from: Date()))".utf8)
    }
}

enum HnCipher {
    static func encrypt(_ input: [UInt8]) -> [UInt8] {
        guard input.count >= 2 else { return input }
        var out = [UInt8](repeating: 0, count: input.count)
        out[out.count - 1] = input[input.count - 1]
        for i in stride(from: input.count - 2, through: 0, by: -1) {
            let t = (((input[i] ^ out[i + 1]) &+ out[i + 1]) & 0xFF) ^ 0x8A
            out[i] = (t &+ 60) & 0xFF
        }
        return out
    }

    static func decrypt(_ input: [UInt8]) -> [UInt8] {
        guard input.count >= 2 else { return input }
        var out = [UInt8](repeating: 0, count: input.count)
        out[out.count - 1] = input[input.count - 1]
        for i in stride(from: input.count - 2, through: 0, by: -1) {
            var t = ((input[i] &- 60) & 0xFF) ^ 0x8A
            t = (t &- input[i + 1]) & 0xFF
            out[i] = t ^ input[i + 1]
        }
        return out
    }
}
