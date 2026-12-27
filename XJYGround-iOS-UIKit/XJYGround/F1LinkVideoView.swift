import UIKit
import AVFoundation
import Darwin

/// F1Link 中继图传（ESP32 → 手机，MPEG-TS over UDP）
/// ------------------------------------------------------------
/// 对应同学写的 `F1Link.ino`：
///   · ESP32 用 STA 连相机热点（10.5.5.9），自己拉 /live/amba.m3u8；
///   · 把 ts 切片拼成连续 MPEG-TS，每 7 个 TS 包（1316 字节）发一个 UDP 包，
///     发到手机的 VIDEO_UDP_PORT，默认 5600；
///   · 顺手修正 continuity counter、丢掉 0x1FFF 空包。
/// 所以手机上不用再拉 m3u8，直接监听 5600，把数据报按 188 字节切成 TS 包解封装即可。
/// 解封装复用 TSDemuxer，画面走 AVSampleBufferDisplayLayer 硬解。
final class F1LinkVideoView: UIView {

    private let diagScroll = UIScrollView()
    private let diagLabel = UILabel()
    private let displayLayer = AVSampleBufferDisplayLayer()
    private let demuxer = TSDemuxer()
    private let queue = DispatchQueue(label: "xjy.f1link.video")

    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var port: UInt16 = 5600
    private var running = false
    private var hideDiagWork: DispatchWorkItem?

    // 统计
    private var datagrams: UInt64 = 0
    private var bytes: UInt64 = 0
    private var pps: Int = 0
    private var fps: Int = 0
    private var statTimer: Timer?
    private var lastFrameCount = 0
    private var firstFrameFired = false

    /// 状态回调：给 HUD 弹 toast 用
    var onStatus: ((String) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black

        displayLayer.videoGravity = Prefs.shared.goproFill ? .resizeAspectFill : .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(displayLayer)

        diagScroll.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        diagScroll.layer.cornerRadius = 8
        diagScroll.clipsToBounds = true
        diagScroll.showsVerticalScrollIndicator = true
        diagScroll.alwaysBounceVertical = false
        diagScroll.isHidden = true
        addSubview(diagScroll)

        diagLabel.numberOfLines = 0
        diagLabel.textAlignment = .left
        diagLabel.font = UIFont.systemFont(ofSize: 11)
        diagLabel.textColor = UIColor.white.withAlphaComponent(0.94)
        diagLabel.backgroundColor = .clear
        diagScroll.addSubview(diagLabel)

        diagScroll.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(hideDiagTapped)))

        demuxer.onLog = { [weak self] s in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.showDiag("中继图传：\(s)")
            }
        }
        demuxer.onSample = { [weak self] sb in
            guard let self = self else { return }
            DispatchQueue.main.async {
                if self.displayLayer.status == .failed {
                    self.displayLayer.flush()
                }
                self.displayLayer.enqueue(sb)
            }
        }
        demuxer.onFirstFrame = { [weak self] in
            guard let self = self, !self.firstFrameFired else { return }
            self.firstFrameFired = true
            DispatchQueue.main.async {
                self.emit("中继图传已出画面")
                self.fadeOutDiag(after: 1.2)
            }
        }
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()

        let inset: CGFloat = 8
        let panelW = max(60, bounds.width - inset * 2)
        let innerW = max(40, panelW - 16)
        let textH = diagLabel.sizeThatFits(CGSize(width: innerW, height: .greatestFiniteMagnitude)).height
        let maxH = max(48, bounds.height - inset * 2)
        let panelH = min(maxH, textH + 16)
        diagScroll.frame = CGRect(x: inset, y: inset, width: panelW, height: panelH)
        diagLabel.frame = CGRect(x: 8, y: 8, width: innerW, height: textH)
        diagScroll.contentSize = CGSize(width: panelW, height: textH + 16)
    }

    var isStreaming: Bool { return running }

    // MARK: - 起停

    func start(port: UInt16) {
        stop()
        self.port = port
        demuxer.reset()
        firstFrameFired = false
        datagrams = 0
        bytes = 0
        pps = 0
        fps = 0
        lastFrameCount = 0
        showDiag("中继图传：监听 UDP \(port)…\n手机要连 F1-GS 热点（不是相机热点）")

        queue.async { [weak self] in
            guard let self = self else { return }
            do {
                let s = try SocketSupport.makeUDPListener(port: port)
                self.fd = s
                self.running = true
                let watchedFd = s
                let src = DispatchSource.makeReadSource(fileDescriptor: watchedFd, queue: self.queue)
                src.setEventHandler { [weak self] in
                    self?.readAvailableLocked(fd: watchedFd)
                }
                src.setCancelHandler {
                    Darwin.close(watchedFd)
                }
                self.source = src
                src.resume()
            } catch {
                DispatchQueue.main.async {
                    self.showDiag("UDP \(port) 监听失败：\(error)\n换一个端口再试")
                    self.emit("中继图传端口 \(port) 被占用")
                }
            }
        }

        // 每秒刷一次统计
        statTimer?.invalidate()
        statTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.tickStats()
        }

        // 3 秒没包就提示怎么查
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self = self, self.running, self.datagrams == 0 else { return }
            self.showDiag("""
            3 秒没收到视频包（UDP \(self.port)）
            1) 手机连的是 F1-GS 热点吗？
            2) ESP32 串口日志里「相机已连上」了吗？
            3) 固件里 VIDEO_UDP_PORT 是 \(self.port) 吗？
            """)
            self.emit("中继图传：没收到视频包")
        }
    }

    func stop() {
        running = false
        statTimer?.invalidate()
        statTimer = nil
        hideDiagWork?.cancel()
        hideDiagWork = nil
        queue.async { [weak self] in
            guard let self = self else { return }
            if let src = self.source {
                self.source = nil
                src.cancel()
            }
            self.fd = -1
        }
        DispatchQueue.main.async { [weak self] in
            self?.displayLayer.flushAndRemoveImage()
            self?.diagScroll.isHidden = true
            self?.diagLabel.text = nil
        }
    }

    // MARK: - 收包

    private func readAvailableLocked(fd: Int32) {
        guard running, fd >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            var from = sockaddr_in()
            var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n: Int = buf.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return withUnsafeMutablePointer(to: &from) { fp in
                    fp.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        recvfrom(fd, base, raw.count, 0, sa, &fromLen)
                    }
                }
            }
            if n <= 0 { return }
            datagrams &+= 1
            bytes &+= UInt64(n)
            pps += 1
            demuxer.feed(Array(buf[0..<n]))
        }
    }

    private func tickStats() {
        let frames = demuxer.frameCount
        fps = max(0, frames - lastFrameCount)
        lastFrameCount = frames
        let pid = demuxer.videoPid
        let pidText = pid >= 0 ? "0x" + String(pid, radix: 16) : "-"
        if datagrams > 0 && !diagScroll.isHidden {
            let kbps = Int(Double(bytes) * 8 / 1000)
            let text = "中继图传 UDP \(port)\n包 \(datagrams) · \(pps) pkt/s · \(kbps) kbit 累计\n视频 \(demuxer.resolution) · \(fps) fps · PID \(pidText)"
            // 只刷新已有文字，不主动弹出/复位，免得把已经自动收起的诊断面板又拽回来
            diagLabel.text = text
            setNeedsLayout()
            layoutIfNeeded()
        }
        pps = 0
    }

    // MARK: - 诊断文字

    private func fadeOutDiag(after seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            UIView.animate(withDuration: 0.25, animations: {
                self.diagScroll.alpha = 0
            }, completion: { _ in
                self.diagScroll.isHidden = true
                self.diagScroll.alpha = 1
            })
        }
        hideDiagWork?.cancel()
        hideDiagWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func showDiag(_ text: String) {
        hideDiagWork?.cancel()
        diagScroll.alpha = 1
        diagScroll.isHidden = false
        diagLabel.text = text
        setNeedsLayout()
        layoutIfNeeded()
        diagScroll.setContentOffset(.zero, animated: false)
    }

    @objc private func hideDiagTapped() {
        hideDiagWork?.cancel()
        diagScroll.isHidden = true
    }

    private var lastText = ""

    private func emit(_ text: String) {
        guard text != lastText else { return }
        lastText = text
        onStatus?(text)
    }
}
