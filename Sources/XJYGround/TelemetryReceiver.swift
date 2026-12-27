import Foundation
import Combine
import Darwin

/// 接收 ESP32 中继转发来的 MAVLink 遥测：UDP 14550（QGC 标准端口）。
/// 支持 MAVLink v1(0xFE) / v2(0xFD)，解析 HEARTBEAT / SYS_STATUS / GPS / 姿态 / 速度等标准消息。
final class TelemetryReceiver: ObservableObject {
    @Published var telemetry = Telemetry.empty
    @Published var statusText = "遥测未启动"
    @Published var running = false
    @Published var lastUpdate: Date?

    private let queue = DispatchQueue(label: "xjy.telemetry", qos: .utility)
    private var source: DispatchSourceRead?
    private var fd: Int32 = -1
    private var port: UInt16 = 14550
    private var targetHost: String = "192.168.4.1"
    private var parser = MavlinkParser()

    func start(host: String = "192.168.4.1", port: UInt16 = 14550) {
        queue.async { [weak self] in
            self?.targetHost = host
            self?.startLocked(port: port)
        }
    }

    /// 通过临时 UDP socket 把 MAVLink 指令发到 飞行器/ESP32 的遥测端口（与遥测同端口，双向通信）
    func send(_ frame: Data) {
        queue.async { [weak self] in
            guard let self = self else { return }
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
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    private func startLocked(port: UInt16) {
        stopLocked()
        self.port = port
        self.parser = MavlinkParser()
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

    private func stopLocked() {
        if let s = source {
            source = nil
            s.cancel()
        }
        fd = -1
    }

    private func readAvailableLocked(fd: Int32) {
        var buf = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = buf.withUnsafeMutableBytes { ptr in
                recvfrom(fd, ptr.baseAddress, ptr.count, 0, nil, nil)
            }
            if n <= 0 { break }
            parse(Data(buf[0..<n]))
        }
    }

    private func parse(_ data: Data) {
        // 字节流喂给 MAVLink 解析器，解析器内部处理粘包 / 半包与字段合并
        guard let t = parser.push(data) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.telemetry = t
            self.lastUpdate = Date()
            self.statusText = "MAVLink 遥测正常"
        }
    }
}
