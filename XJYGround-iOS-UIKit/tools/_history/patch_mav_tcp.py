p = 'TelemetryReceiver.swift'
s = open(p, encoding='utf-8').read()

def rep(old, new, cnt=1):
    global s
    assert s.count(old) == cnt, (s.count(old), old[:70])
    s = s.replace(old, new)

# 1) 传输方式 + tcp 成员
rep('''    private var targetHost: String = "192.168.4.1"''',
'''    private var targetHost: String = "192.168.4.1"
    private var tcp: TCPClient?
    enum Transport: Int { case udp = 0, tcp = 1 }''')

# 2) start 增加 transport
rep('''    func start(host: String = "192.168.4.1", port: UInt16 = 14550) {
        queue.async { [weak self] in
            self?.targetHost = host
            self?.startLocked(port: port)
        }
    }''',
'''    /// UDP：本机监听，飞控/中继往手机发（QGC 默认 14550）
    /// TCP：本机作为客户端去连（SITL / mavlink-router 常用 5760）
    func start(host: String = "192.168.4.1", port: UInt16 = 14550, transport: Transport = .udp) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.targetHost = host
            if transport == .tcp {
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
        let c = TCPClient(host: targetHost, port: port, label: "MAV-TCP", queue: queue)
        c.onConnected = { [weak self] in
            DispatchQueue.main.async {
                self?.running = true
                self?.statusText = "MAVLink 遥测 · TCP \\(port) 已连接"
            }
        }
        c.onData = { [weak self] d in
            self?.parse(d)
        }
        c.onDisconnected = { [weak self] reason in
            DispatchQueue.main.async {
                self?.running = false
                self?.statusText = "遥测 TCP 断开：\\(reason)"
            }
        }
        tcp = c
        c.connect()
    }''')

# 3) send：TCP 模式下走 socket，别发 UDP
rep('''    func send(_ frame: Data) {
        queue.async { [weak self] in
            guard let self = self else { return }''',
'''    func send(_ frame: Data) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if let t = self.tcp, t.isConnected {
                t.send(frame)
                return
            }''')

# 4) stopLocked 关掉 tcp
rep('''    private func stopLocked() {
        if let s = source {
            source = nil
            s.cancel()
        }
        fd = -1
    }''',
'''    private func stopLocked() {
        if let s = source {
            source = nil
            s.cancel()
        }
        fd = -1
        tcp?.close()
        tcp = nil
    }''')

open(p, 'w', encoding='utf-8').write(s)
print('telemetry ok')
