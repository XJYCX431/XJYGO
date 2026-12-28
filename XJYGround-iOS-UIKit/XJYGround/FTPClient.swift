import Foundation
import Darwin

/// 极简 FTP 客户端（阻塞式，必须放在后台队列里用）。
///
/// 参数来自逆向 FYD-UAV-V127.apk 的 `com.hsn.hn_photovideo_ftp.ftp.FTP`：
///   主机 192.168.1.1（相机热点网关）、端口 21、用户 FTPX、密码 12345678，
///   根目录 list 出来的就是 SD 卡里的照片/录像，取文件用 RETR <文件名>。
///
/// 只实现图库里用得到的四件事：登录、NLST 列名字、PASV、RETR 下载。
final class FTPClient {

    struct Failure: Error, CustomStringConvertible {
        let message: String
        var description: String { return message }
    }

    let host: String
    let port: UInt16
    let user: String
    let pass: String

    private var ctrl: Int32 = -1
    private var lineBuf = [UInt8]()

    init(host: String = "192.168.1.1", port: UInt16 = 21,
         user: String = "FTPX", pass: String = "12345678") {
        self.host = host
        self.port = port
        self.user = user
        self.pass = pass
    }

    deinit { close() }

    // MARK: - 对外接口

    func connect() throws {
        ctrl = try FTPClient.openSocket(host: host, port: port, timeout: 6)
        let hello = try readReply()
        guard hello.code == 220 else { throw Failure(message: "FTP 欢迎语异常：\(hello.text)") }

        let u = try command("USER \(user)")
        guard u.code == 331 || u.code == 230 else { throw Failure(message: "FTP 用户名被拒：\(u.text)") }
        if u.code == 331 {
            let p = try command("PASS \(pass)")
            guard p.code == 230 else { throw Failure(message: "FTP 密码被拒（\(p.code)）") }
        }
        let t = try command("TYPE I")
        guard t.code == 200 else { throw Failure(message: "FTP TYPE I 失败（\(t.code)）") }
    }

    /// 列根目录文件名（NLST：一行一个名字，名字里带空格也不怕）
    func listNames() throws -> [String] {
        let data = try transfer(command: "NLST")
        let text = String(decoding: data, as: UTF8.self)
        var out: [String] = []
        for raw in text.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
            var name = String(raw)
            if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
            name = name.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty && name != "." && name != ".." { out.append(name) }
        }
        return out
    }

    /// 下载一个文件到内存
    func download(_ name: String) throws -> Data {
        return try transfer(command: "RETR \(name)")
    }

    func close() {
        if ctrl >= 0 {
            _ = try? command("QUIT")
            Darwin.close(ctrl)
            ctrl = -1
        }
        lineBuf.removeAll()
    }

    // MARK: - 传输

    private func transfer(command cmd: String) throws -> Data {
        let dataSock = try enterPassive()
        defer { Darwin.close(dataSock) }
        try send(cmd)
        let first = try readReply()
        guard first.code == 150 || first.code == 125 else {
            throw Failure(message: "\(cmd) 被拒（\(first.code)）")
        }
        let data = FTPClient.readAll(fd: dataSock)
        let done = try readReply()
        guard done.code == 226 || done.code == 250 else {
            throw Failure(message: "\(cmd) 传输中断（\(done.code)）")
        }
        return data
    }

    private func enterPassive() throws -> Int32 {
        let r = try command("PASV")
        guard r.code == 227 else { throw Failure(message: "FTP PASV 失败（\(r.code)）") }
        // 227 Entering Passive Mode (192,168,1,1,138,40)
        guard let l = r.text.firstIndex(of: "("), let rr = r.text.firstIndex(of: ")"), l < rr else {
            throw Failure(message: "FTP PASV 回复无法解析")
        }
        let nums = r.text[r.text.index(after: l)..<rr]
            .split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard nums.count >= 6 else { throw Failure(message: "FTP PASV 地址不完整") }
        let ip = "\(nums[0]).\(nums[1]).\(nums[2]).\(nums[3])"
        let p = UInt16(nums[4] * 256 + nums[5])
        return try FTPClient.openSocket(host: ip, port: p, timeout: 6)
    }

    // MARK: - 控制通道收发

    private func command(_ text: String) throws -> (code: Int, text: String) {
        try send(text)
        return try readReply()
    }

    private func send(_ text: String) throws {
        guard ctrl >= 0 else { throw Failure(message: "FTP 未连接") }
        let bytes = Array((text + "\r\n").utf8)
        let total = bytes.count
        var off = 0
        while off < total {
            let sent = off
            let n = bytes.withUnsafeBytes { p -> Int in
                guard let base = p.baseAddress else { return -1 }
                return Darwin.send(ctrl, base.advanced(by: sent), total - sent, 0)
            }
            if n <= 0 { throw Failure(message: "FTP 发送失败 errno=\(errno)") }
            off += n
        }
    }

    /// 读一条完整回复（支持 220- 这种多行格式，遇到 "220 " 才算完）
    private func readReply() throws -> (code: Int, text: String) {
        var lines: [String] = []
        var code = 0
        while true {
            let line = try readLine()
            guard line.count >= 3, let c = Int(line.prefix(3)) else {
                throw Failure(message: "FTP 回复格式异常：\(line)")
            }
            code = c
            lines.append(line)
            // 第 4 个字符是 '-' 表示后面还有行
            if line.count >= 4 {
                let ch = line[line.index(line.startIndex, offsetBy: 3)]
                if ch == "-" { continue }
            }
            break
        }
        return (code, lines.joined(separator: " | "))
    }

    private func readLine() throws -> String {
        while true {
            if let idx = lineBuf.firstIndex(of: 0x0A) {
                let slice = Array(lineBuf[0..<idx])
                lineBuf.removeFirst(idx + 1)
                let data = Data(slice)
                return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
            }
            var tmp = [UInt8](repeating: 0, count: 1024)
            let n = tmp.withUnsafeMutableBytes { p in
                Darwin.recv(ctrl, p.baseAddress, p.count, 0)
            }
            if n <= 0 { throw Failure(message: "FTP 连接断开（errno=\(errno)）") }
            lineBuf.append(contentsOf: tmp[0..<n])
        }
    }

    // MARK: - POSIX socket

    private static func openSocket(host: String, port: UInt16, timeout: Int) throws -> Int32 {
        guard let addr = SocketSupport.makeTCPAddress(host: host, port: port) else {
            throw Failure(message: "FTP 地址无效：\(host):\(port)")
        }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { throw Failure(message: "FTP socket 创建失败") }
        SocketSupport.setIntOption(fd, level: SOL_SOCKET, name: SO_NOSIGPIPE, value: Int32(1))

        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var a = addr
        let rc = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 {
            let e = errno
            Darwin.close(fd)
            throw Failure(message: "FTP 连接 \(host):\(port) 失败（\(SocketSupport.describe(e))）")
        }
        return fd
    }

    private static func readAll(fd: Int32) -> Data {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = buf.withUnsafeMutableBytes { p in
                Darwin.recv(fd, p.baseAddress, p.count, 0)
            }
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
        }
        return out
    }
}