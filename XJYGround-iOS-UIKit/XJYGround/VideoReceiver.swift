import Foundation
import Combine
import UIKit
import Darwin

/// 直接接收 FYD 图传 UDP 分片（HN 5555 / 杰理 2224），重组成 JPEG 后发布给界面。
final class VideoReceiver: ObservableObject {

    /// iOS 13 没有 @StateObject，用共享单例保证生命周期稳定
    static let shared = VideoReceiver()
    @Published var frame: UIImage?
    @Published var statusText = "未启动"
    @Published var mode: StreamMode = .idle
    @Published var fps = 0
    @Published var frameCount = 0
    @Published var frameSizeText = "--"
    @Published var running = false
    @Published var bitrateKbps = 0
    @Published var bitrateHistory: [Int] = []
    @Published var frameWidth = 0
    @Published var frameHeight = 0
    /// 实测图传延迟（ms）：从一帧的首个 UDP 分片到齐到整帧拼完的耗时，不是模拟值
    @Published var latencyMs: Double?
    /// 最近 24 帧的实测延迟样本（波形图用）
    @Published var latencyHistory: [Double] = []

    var onModeDetected: ((StreamMode) -> Void)?

    private let queue = DispatchQueue(label: "xjy.video.receiver", qos: .userInteractive)
    private var hnSource: DispatchSourceRead?
    private var jlSource: DispatchSourceRead?
    private var hnFd: Int32 = -1
    private var jlFd: Int32 = -1

    // HN 拼帧状态
    private var hnFrameId: UInt8?
    private var hnBuffer = [UInt8]()
    private var hnExpect = -1
    private var hnFrameStart: TimeInterval = 0

    // 杰理拼帧状态
    private var jlFid: UInt32?
    private var jlTotal = 0
    private var jlAcc = 0
    private var jlBuffer = [UInt8]()
    private var jlFrameStart: TimeInterval = 0
    /// 最后一次收到完整帧的时间（用于判断图传是否还在出画面）
    private var lastFrameAt: TimeInterval = 0

    // FPS 统计
    private var fpsWindowStart = Date().timeIntervalSince1970
    private var fpsWindowCount = 0
    private var byteWindowStart = Date().timeIntervalSince1970
    private var byteWindowCount = 0
    private var lastFPS = 0
    private var currentMode: StreamMode = .idle

    func start() {
        queue.async { [weak self] in
            self?.startLocked()
        }
    }

    /// 图传是否正在出画面（最近 2 秒内收到过完整帧）
    var isReceiving: Bool {
        return lastFrameAt > 0 && Date().timeIntervalSince1970 - lastFrameAt < 2.0
    }

    /// 幂等启动：已经在监听（例如主界面已经开过图传）时不再重复重建 UDP 端口，
    /// 供独立实时预览页/外部实例直接调用。
    func startIfNeeded() {
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.running && (self.hnFd >= 0 || self.jlFd >= 0) { return }
            self.startLocked()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    private func startLocked() {
        stopLocked()
        resetParsersLocked()

        do {
            hnFd = try SocketSupport.makeUDPListener(port: 5555)
            hnSource = makeSource(fd: hnFd, handler: { [weak self] data in
                self?.handleHN(data)
            })
        } catch {
            hnFd = -1
            publishStatus("UDP 5555 监听失败：\(error)")
        }

        do {
            jlFd = try SocketSupport.makeUDPListener(port: 2224)
            jlSource = makeSource(fd: jlFd, handler: { [weak self] data in
                self?.handleJL(data)
            })
        } catch {
            jlFd = -1
            publishStatus("UDP 2224 监听失败：\(error)")
        }

        if hnFd < 0 && jlFd < 0 {
            running = false
            return
        }

        running = true
        fpsWindowStart = Date().timeIntervalSince1970
        fpsWindowCount = 0
        lastFPS = 0
        currentMode = .idle
        publishStatus("监听中：等待图传（UDP 5555 / 2224）")
        DispatchQueue.main.async { [weak self] in
            self?.mode = .idle
            self?.fps = 0
            self?.frameCount = 0
            self?.frameSizeText = "--"
            self?.frame = nil
            self?.latencyMs = nil
            self?.latencyHistory = []
        }
    }

    private func stopLocked() {
        if let s = hnSource {
            hnSource = nil
            s.cancel()
        }
        if let s = jlSource {
            jlSource = nil
            s.cancel()
        }
        hnFd = -1
        jlFd = -1
        resetParsersLocked()
        running = false
    }

    private func resetParsersLocked() {
        hnFrameId = nil
        hnBuffer.removeAll(keepingCapacity: true)
        hnExpect = -1
        hnFrameStart = 0
        lastFrameAt = 0
        jlFid = nil
        jlTotal = 0
        jlAcc = 0
        jlBuffer.removeAll(keepingCapacity: true)
        jlFrameStart = 0
    }

    private func makeSource(fd: Int32, handler: @escaping ([UInt8]) -> Void) -> DispatchSourceRead {
        let watchedFd = fd
        let src = DispatchSource.makeReadSource(fileDescriptor: watchedFd, queue: queue)
        src.setEventHandler { [weak self] in
            guard self != nil else { return }
            var buf = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = buf.withUnsafeMutableBytes { ptr in
                    recvfrom(watchedFd, ptr.baseAddress, ptr.count, 0, nil, nil)
                }
                if n > 0 {
                    handler(Array(buf[0..<n]))
                } else {
                    break
                }
            }
        }
        src.setCancelHandler {
            Darwin.close(watchedFd)
        }
        src.resume()
        return src
    }

    // MARK: - HN 模式：UDP 5555

    private func handleHN(_ data: [UInt8]) {
        guard data.count > 9, data[0] == 3 else { return }
        let fid = data[2]
        let seq = Int(data[3])
        let total = Int(data[4])
        let payload = data[9...]
        guard total > 0, seq < total, payload.count > 0 else { return }

        if seq == 0 {
            hnFrameId = fid
            hnExpect = 0
            hnFrameStart = Date().timeIntervalSince1970
            hnBuffer.removeAll(keepingCapacity: true)
            hnBuffer.reserveCapacity(600_000)
        } else {
            guard let currentId = hnFrameId,
                  fid == currentId,
                  seq == hnExpect + 1 else {
                hnFrameId = nil
                hnExpect = -1
                hnBuffer.removeAll(keepingCapacity: true)
                return
            }
            hnExpect = seq
        }

        if hnBuffer.count + payload.count > 600_000 {
            hnFrameId = nil
            hnExpect = -1
            hnBuffer.removeAll(keepingCapacity: true)
            return
        }
        hnBuffer.append(contentsOf: payload)

        if hnExpect + 1 == total {
            let jpeg = hnBuffer
            let start = hnFrameStart
            hnFrameId = nil
            hnExpect = -1
            hnFrameStart = 0
            hnBuffer.removeAll(keepingCapacity: true)
            let ms = start > 0 ? max(0, (Date().timeIntervalSince1970 - start) * 1000.0) : nil
            emit(jpeg, mode: .hn, measuredLatencyMs: ms)
        }
    }

    // MARK: - 杰理模式：UDP 2224

    private func handleJL(_ data: [UInt8]) {
        var pos = 0
        while pos + 15 <= data.count {
            let payloadLen = Int(readLE16(data, pos))
            let recEnd = pos + 15 + payloadLen
            guard recEnd <= data.count else { break }

            let fid = readLE32(data, pos + 2)
            let total = Int(readLE32(data, pos + 6))
            let off = Int(readLE32(data, pos + 10))
            let rawType = data[pos + 14]
            let type = rawType & 0x7F

            if (2...7).contains(type),
               total > 0, total <= 600_000,
               payloadLen > 0,
               off >= 0, off + payloadLen <= total {
                if jlFid != fid || jlTotal != total {
                    jlFid = fid
                    jlTotal = total
                    jlAcc = 0
                    jlFrameStart = Date().timeIntervalSince1970
                    jlBuffer = [UInt8](repeating: 0, count: total)
                }
                let start = pos + 15
                jlBuffer.replaceSubrange(off..<(off + payloadLen), with: data[start..<recEnd])
                jlAcc += payloadLen
                if jlAcc >= total {
                    let jpeg = jlBuffer
                    let start = jlFrameStart
                    jlFid = nil
                    jlTotal = 0
                    jlAcc = 0
                    jlFrameStart = 0
                    jlBuffer.removeAll(keepingCapacity: true)
                    let ms = start > 0 ? max(0, (Date().timeIntervalSince1970 - start) * 1000.0) : nil
                    emit(jpeg, mode: .jl, measuredLatencyMs: ms)
                }
            }
            pos = recEnd
        }
    }

    private func readLE16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    private func readLE32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }

    // MARK: - 输出

    private func emit(_ jpeg: [UInt8], mode newMode: StreamMode, measuredLatencyMs: Double? = nil) {
        // 只接受 JPEG 头，避免把杂包当图像
        guard jpeg.count > 4, jpeg[0] == 0xFF, jpeg[1] == 0xD8 else { return }

        let modeChanged = (currentMode != newMode)
        currentMode = newMode
        let image = UIImage(data: Data(jpeg))

        fpsWindowCount += 1
        let now = Date().timeIntervalSince1970
        lastFrameAt = now
        let clampedLatency = measuredLatencyMs.map { max(0, min(2000, $0)) }
        if now - fpsWindowStart >= 1.0 {
            lastFPS = Int(Double(fpsWindowCount) / max(0.2, now - fpsWindowStart))
            fpsWindowStart = now
            fpsWindowCount = 0
        }
        let newFPS = lastFPS

        let sizeText = "\(jpeg.count / 1024) KB"

        byteWindowCount += jpeg.count
        var newKbps = 0
        var kbpsUpdated = false
        if now - byteWindowStart >= 1.0 {
            newKbps = Int(Double(byteWindowCount) * 8.0 / 1000.0 / max(0.2, now - byteWindowStart))
            byteWindowStart = now
            byteWindowCount = 0
            kbpsUpdated = true
        }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let image = image {
                self.frame = image
                let w = Int(image.size.width * image.scale)
                let h = Int(image.size.height * image.scale)
                if w > 0 && h > 0 {
                    self.frameWidth = w
                    self.frameHeight = h
                }
            }
            if kbpsUpdated {
                self.bitrateKbps = newKbps
                self.bitrateHistory.append(newKbps)
                if self.bitrateHistory.count > 30 {
                    self.bitrateHistory.removeFirst(self.bitrateHistory.count - 30)
                }
            }
            self.frameCount += 1
            self.frameSizeText = sizeText
            if newMode != self.mode {
                self.mode = newMode
            }
            self.fps = newFPS
            if let ms = clampedLatency {
                self.latencyMs = ms
                self.latencyHistory.append(ms)
                if self.latencyHistory.count > 24 {
                    self.latencyHistory.removeFirst(self.latencyHistory.count - 24)
                }
            }
            self.statusText = "图传正常 · \(newMode.shortName) · \(newFPS) fps"
            if modeChanged {
                self.onModeDetected?(newMode)
            }
        }
    }

    private func publishStatus(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            self?.statusText = text
        }
    }
}
