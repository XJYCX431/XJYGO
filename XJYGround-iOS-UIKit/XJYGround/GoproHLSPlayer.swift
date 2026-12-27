import UIKit
import AVFoundation

/// GoPro HLS 播放器（自解内核）
/// ------------------------------------------------------------
/// AVPlayer 走系统媒体栈，音轨不合规就整条拒收；OBS / Chrome 能放，
/// 是因为它们自带解封装 + 解码。这里用原生 API 复刻最小链路：
///
///   m3u8 清单 ──HTTP──> ts 分片 ──TSDemuxer──> H.264 ──> AVSampleBufferDisplayLayer（系统硬解）
///
/// TS 解封装已抽到 TSDemuxer.swift，与 ESP32 中继（UDP MPEG-TS）共用同一套解析。
/// 音频仍不接（Accepted 限制：AAC 需另接 AudioConverter）。
final class GoproHLSPlayer: NSObject {

    let displayLayer = AVSampleBufferDisplayLayer()

    private let queue = DispatchQueue(label: "xjy.hls")
    private let demuxer = TSDemuxer()
    private var running = false
    private var baseURL: URL?
    private var lastPlaylistTime = Date.distantPast
    private var playedSegments = Set<String>()
    private var pendingSegments: [URL] = []
    private var firstFrameFired = false
    private var failedSegments = 0

    var onLog: ((String) -> Void)?
    var onFirstFrame: (() -> Void)?

    override init() {
        super.init()
        demuxer.onLog = { [weak self] s in self?.onLog?(s) }
        demuxer.onSample = { [weak self] sb in self?.enqueue(sb) }
        demuxer.onFirstFrame = { [weak self] in
            guard let self = self, !self.firstFrameFired else { return }
            self.firstFrameFired = true
            self.onLog?("首帧已解码入队")
            DispatchQueue.main.async { self.onFirstFrame?() }
        }
    }

    // MARK: - 生命周期

    func start(urlString: String) {
        stop()
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            onLog?("地址不合法")
            return
        }
        baseURL = url
        running = true
        firstFrameFired = false
        displayLayer.videoGravity = .resizeAspect
        queue.async { [weak self] in
            self?.demuxer.reset()
            self?.fetchPlaylist(first: true)
        }
    }

    func stop() {
        running = false
        queue.async { [weak self] in
            guard let self = self else { return }
            self.pendingSegments.removeAll()
            self.playedSegments.removeAll()
            self.demuxer.reset()
        }
        DispatchQueue.main.async { [weak self] in
            self?.displayLayer.flushAndRemoveImage()
        }
    }

    // MARK: - 清单拉取

    private func fetchPlaylist(first: Bool) {
        guard running, let url = baseURL else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        req.cachePolicy = .reloadIgnoringLocalCacheData

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self = self else { return }
            self.queue.async {
                guard self.running else { return }
                if let e = err {
                    self.onLog?("m3u8 拉取失败：\(e.localizedDescription)")
                    self.retryLater()
                    return
                }
                guard let d = data, let text = String(data: d, encoding: .utf8) else {
                    self.onLog?("m3u8 内容为空")
                    self.retryLater()
                    return
                }
                if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                    self.onLog?("m3u8 HTTP \(http.statusCode)，地址大概率不对")
                    self.retryLater()
                    return
                }
                self.parsePlaylist(text, playlistURL: url, first: first)
            }
        }.resume()
    }

    private func parsePlaylist(_ text: String, playlistURL: URL, first: Bool) {
        lastPlaylistTime = Date()
        var urls: [URL] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if let abs = URL(string: line) {
                urls.append(abs)
            } else if let rel = URL(string: line, relativeTo: playlistURL) {
                urls.append(rel.absoluteURL)
            }
        }
        guard !urls.isEmpty else {
            onLog?("m3u8 里没有分片地址")
            retryLater()
            return
        }

        if first {
            onLog?("清单解析成功：\(urls.count) 个分片")
            let start = max(0, urls.count - 1)     // 直播只从最新分片起播，别追旧片
            for u in urls[start...] where !playedSegments.contains(u.absoluteString) {
                pendingSegments.append(u)
            }
        } else {
            for u in urls where !playedSegments.contains(u.absoluteString) {
                pendingSegments.append(u)
            }
            if pendingSegments.count > 3 {         // 落后就丢旧的，延迟优先
                pendingSegments.removeFirst(pendingSegments.count - 3)
            }
        }
        drainSegments()
    }

    private func retryLater() {
        guard running else { return }
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.fetchPlaylist(first: false)
        }
    }

    // MARK: - 分片下载（串行，保证 ts 连续）

    private func drainSegments() {
        guard running else { return }
        guard let next = pendingSegments.first else {
            queue.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self = self, self.running else { return }
                if Date().timeIntervalSince(self.lastPlaylistTime) > 0.5 {
                    self.fetchPlaylist(first: false)
                } else {
                    self.drainSegments()
                }
            }
            return
        }
        pendingSegments.removeFirst()
        playedSegments.insert(next.absoluteString)
        if playedSegments.count > 60 { playedSegments.removeAll() }

        var req = URLRequest(url: next)
        req.timeoutInterval = 8
        URLSession.shared.dataTask(with: req) { [weak self] data, _, err in
            guard let self = self else { return }
            self.queue.async {
                guard self.running else { return }
                if let e = err {
                    self.failedSegments += 1
                    if self.failedSegments % 5 == 1 {
                        self.onLog?("分片下载失败：\(e.localizedDescription)")
                    }
                } else if let d = data, !d.isEmpty {
                    self.demuxer.feed([UInt8](d), flushAtEnd: true)
                }
                self.drainSegments()
            }
        }.resume()
    }

    // MARK: - 上屏

    private var queuedFrames = 0

    private func enqueue(_ sb: CMSampleBuffer) {
        queuedFrames += 1
        if queuedFrames == 1 || queuedFrames == 100 {
            onLog?("已入队 \(queuedFrames) 帧")
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.displayLayer.status == .failed {
                self.displayLayer.flush()
            }
            self.displayLayer.enqueue(sb)
        }
    }
}
