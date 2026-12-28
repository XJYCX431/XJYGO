import Foundation
import Darwin

enum SocketError: Error, CustomStringConvertible {
    case system(String, Int32)

    var description: String {
        switch self {
        case let .system(op, code):
            return "\(op) 失败: \(String(cString: strerror(code))) (\(code))"
        }
    }
}

enum SocketSupport {
    static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    static func setIntOption(_ fd: Int32, level: Int32, name: Int32, value: Int32) {
        var v = value
        _ = setsockopt(fd, level, name, &v, socklen_t(MemoryLayout<Int32>.size))
    }

    static func makeUDPListener(port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw SocketError.system("socket(UDP)", errno) }

        setIntOption(fd, level: SOL_SOCKET, name: SO_REUSEADDR, value: 1)
        setIntOption(fd, level: SOL_SOCKET, name: SO_RCVBUF, value: 4 * 1024 * 1024)
        setNonBlocking(fd)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            let e = errno
            close(fd)
            throw SocketError.system("bind(\(port))", e)
        }
        return fd
    }

    /// errno → 人话（iOS/Darwin 编号）
    static func describe(_ code: Int32) -> String {
        switch code {
        case 50: return "网络不可达：当前 WiFi 已断开"
        case 51: return "网络不可达：当前 WiFi 到目标 IP 没有路由（连错热点，或目标不在同一网段）"
        case 60, 61: return "连接被拒绝：对端端口没开 / 服务没起来"
        case 65: return "主机不可达"
        case 54: return "连接被对端重置"
        case 57: return "套接字未连接"
        default: return String(cString: strerror(code))
        }
    }

    /// 当前 WiFi（en0）的 IPv4，用来判断"目标 IP 跟我在不在一个网段"
    static func localWiFiIPv4() -> String? {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return nil }
        var result: String?
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let ifa = cur.pointee
            if let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: ifa.ifa_name)
                if name == "en0" {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let rc = getnameinfo(sa, socklen_t(sa.pointee.sa_len),
                                         &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                    if rc == 0 { result = String(cString: host) }
                }
            }
            p = ifa.ifa_next
        }
        freeifaddrs(addrs)
        return result
    }

    /// 目标与本机是否同一 /24（同一热点下才可能连上）
    static func inSameSubnet(host: String, local: String?) -> Bool {
        guard let l = local else { return true }   // 拿不到本机 IP 就不拦，交给真实 connect 报错
        let a = host.split(separator: "."), b = l.split(separator: ".")
        guard a.count == 4, b.count == 4 else { return true }
        return a[0] == b[0] && a[1] == b[1] && a[2] == b[2]
    }

    /// 目标与本机是否同一 /24（只能当提示，不能当判据）
    static func sameSubnetHint(host: String, local: String?) -> String {
        guard let l = local else { return "" }
        let a = host.split(separator: "."), b = l.split(separator: ".")
        guard a.count == 4, b.count == 4 else { return "" }
        if a[0] != b[0] || a[1] != b[1] || a[2] != b[2] {
            return "　本机 \(l)，目标 \(host) 不在同一网段"
        }
        return "　本机 \(l)"
    }

    static func makeTCPAddress(host: String, port: UInt16) -> sockaddr_in? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let ok = host.withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }
        return ok == 1 ? addr : nil
    }
}

/// 极简 TCP 客户端：在后台队列连接，连上后通过 DispatchSourceRead 收数据；所有回调都在 queue 上执行。
final class TCPClient {
    let host: String
    let port: UInt16
    let label: String
    let queue: DispatchQueue

    var onConnected: (() -> Void)?
    var onData: ((Data) -> Void)?
    var onDisconnected: ((String) -> Void)?

    /// 当前 socket 是否已连上（上层用它判断该走 TCP 还是退回 UDP）
    var isConnected: Bool { return fd >= 0 }

    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var stopped = false
    private var generation: UInt64 = 0

    init(host: String, port: UInt16, label: String, queue: DispatchQueue) {
        self.host = host
        self.port = port
        self.label = label
        self.queue = queue
    }

    func connect() {
        queue.async { [weak self] in
            self?.connectLocked()
        }
    }

    private func connectLocked() {
        closeLocked(notify: false)
        stopped = false
        generation &+= 1

        guard var addr = SocketSupport.makeTCPAddress(host: host, port: port) else {
            onDisconnected?("IP 地址无效")
            return
        }

        let s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard s >= 0 else {
            onDisconnected?("socket 失败")
            return
        }
        SocketSupport.setNonBlocking(s)
        SocketSupport.setIntOption(s, level: SOL_SOCKET, name: SO_NOSIGPIPE, value: 1)
        // 关掉 Nagle：小包立刻发出去，别被攒成一个段（握手/心跳都是一条条短指令）
        SocketSupport.setIntOption(s, level: IPPROTO_TCP, name: TCP_NODELAY, value: 1)

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(s, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if rc != 0 && errno != EINPROGRESS {
            let e = errno
            Darwin.close(s)
            let local = SocketSupport.localWiFiIPv4()
            onDisconnected?("\(label) 连接失败 \(e)：\(SocketSupport.describe(e))"
                            + SocketSupport.sameSubnetHint(host: host, local: local)
                            + "　→ \(host):\(port)")
            return
        }

        if rc != 0 {
            var pfd = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
            let pr = poll(&pfd, 1, 2500)
            guard pr > 0 else {
                Darwin.close(s)
                let local = SocketSupport.localWiFiIPv4()
                onDisconnected?("\(label) 连接超时（2.5 秒没回应）"
                                + SocketSupport.sameSubnetHint(host: host, local: local)
                                + "　→ \(host):\(port)")
                return
            }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            _ = getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &len)
            if err != 0 {
                Darwin.close(s)
                let local = SocketSupport.localWiFiIPv4()
                onDisconnected?("\(label) 连接失败 \(err)：\(SocketSupport.describe(err))"
                                + SocketSupport.sameSubnetHint(host: host, local: local)
                                + "　→ \(host):\(port)")
                return
            }
        }

        if stopped {
            Darwin.close(s)
            return
        }

        fd = s
        startReadSourceLocked()
        onConnected?()
    }

    private func startReadSourceLocked() {
        let watchedFd = fd
        let src = DispatchSource.makeReadSource(fileDescriptor: watchedFd, queue: queue)
        src.setEventHandler { [weak self] in
            self?.readAvailableLocked()
        }
        src.setCancelHandler {
            Darwin.close(watchedFd)
        }
        source = src
        src.resume()
    }

    private func readAvailableLocked() {
        guard fd >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = buf.withUnsafeMutableBytes { ptr in
                recv(self.fd, ptr.baseAddress, ptr.count, 0)
            }
            if n > 0 {
                onData?(Data(buf[0..<n]))
                continue
            }
            if n == 0 {
                closeLocked(notify: true)
                return
            }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                return
            }
            closeLocked(notify: true)
            return
        }
    }

    func send(_ data: Data) {
        queue.async { [weak self] in
            guard let self = self, self.fd >= 0 else { return }
            var offset = 0
            let total = data.count
            data.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                var spins = 0
                while offset < total && spins < 20 {
                    let n = Darwin.send(self.fd, base + offset, total - offset, 0)
                    if n > 0 {
                        offset += n
                    } else if errno == EAGAIN || errno == EWOULDBLOCK {
                        usleep(2_000)
                        spins += 1
                    } else {
                        self.closeLocked(notify: true)
                        return
                    }
                }
            }
        }
    }

    func close() {
        queue.async { [weak self] in
            self?.stopped = true
            self?.closeLocked(notify: false)
        }
    }

    private func closeLocked(notify: Bool) {
        stopped = true
        if let src = source {
            source = nil
            src.cancel()
        }
        fd = -1
        if notify {
            onDisconnected?("连接已断开")
        }
    }
}
