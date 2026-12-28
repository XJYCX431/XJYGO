import UIKit
import AVFoundation
import WebKit

/// GoPro HERO3 / HERO3+ 的 WiFi 直播是 HLS（Ambarella 方案）：
///     http://10.5.5.9:8080/live/amba.m3u8
///
/// 两种播放内核，设置里可切：
///   0 = 自解 H.264（默认）：自己拉 m3u8 + 拆 ts + 只取 H.264 视频轨，音频整段丢弃，
///       走 VideoToolbox 硬解 → AVSampleBufferDisplayLayer。画面层是原生图层，HUD 能正常叠。
///   1 = 网页内核：WKWebView 里用 <video> 直接播 m3u8，等同于 Safari 播放（自带容错）。
///       当成兜底：只要 Safari 能放，这个就一定能看到画面。
final class GoProVideoView: UIView {

    private let diagScroll = UIScrollView()
    private let diagLabel = UILabel()
    private var hls: GoproHLSPlayer?
    private var webView: WKWebView?
    private var titleTimer: Timer?
    private var streamURL: URL?
    private var hideDiagWork: DispatchWorkItem?

    /// 状态回调：给 HUD 弹 toast 用
    var onStatus: ((String) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black

        // 诊断面板：贴在视频区域里，高度自适应（不超出屏幕），文字多了可滚动，点一下收起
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

        let tap = UITapGestureRecognizer(target: self, action: #selector(hideDiagTapped))
        diagScroll.addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hls?.displayLayer.frame = bounds
        CATransaction.commit()
        webView?.frame = bounds

        // 面板：内缩 8，宽度撑满，高度取「刚好包住文字」并夹到不超出本视图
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

    @objc private func hideDiagTapped() {
        hideDiagWork?.cancel()
        diagScroll.isHidden = true
    }

    var isStreaming: Bool {
        return hls != nil || webView != nil
    }

    // MARK: - 控制

    func start(urlString: String) {
        stop()
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), !trimmed.isEmpty else {
            showDiag("地址为空\n设置 → 通用 → GoPro 直播地址，填完整的 m3u8 地址")
            emit("GoPro 地址为空")
            return
        }
        streamURL = url
        let engine = Prefs.shared.goproEngine
        showDiag((engine == 1 ? "网页内核连接中…\n" : "自解 H.264 连接中…\n") + trimmed)

        probe(url: url) { [weak self] summary in
            guard let self = self else { return }
            self.showDiag(summary)
            if engine == 1 {
                self.startWebEngine(url)
            } else {
                self.startSelfDecode(url)
            }
        }
    }

    func stop() {
        hideDiagWork?.cancel()
        hideDiagWork = nil
        diagScroll.alpha = 1
        diagScroll.isHidden = true
        diagLabel.text = nil
        hls?.stop()
        hls?.displayLayer.removeFromSuperlayer()
        hls = nil
        titleTimer?.invalidate()
        titleTimer = nil
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
    }

    // MARK: - HTTP 自检

    private func probe(url: URL, completion: @escaping (String) -> Void) {
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        req.cachePolicy = .reloadIgnoringLocalCacheData

        URLSession.shared.dataTask(with: req) { data, resp, err in
            var lines: [String] = []
            if let e = err {
                lines.append("HTTP 失败：\(e.localizedDescription)")
                lines.append("确认手机连的是相机 WiFi")
            } else if let http = resp as? HTTPURLResponse {
                lines.append("HTTP \(http.statusCode)  \(http.mimeType ?? "")")
                if http.statusCode == 200, let d = data, let text = String(data: d, encoding: .utf8) {
                    let segs = text.components(separatedBy: .newlines)
                        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("#") }.count
                    lines.append("清单里 \(segs) 个分片")
                } else if http.statusCode != 200 {
                    lines.append("路径不对，抄浏览器能播的那个地址")
                }
            }
            DispatchQueue.main.async { completion(lines.joined(separator: "\n")) }
        }.resume()
    }

    // MARK: - 内核 0：自解 H.264

    private func startSelfDecode(_ url: URL) {
        guard hls == nil else { return }
        let p = GoproHLSPlayer()
        p.displayLayer.videoGravity = Prefs.shared.goproFill ? .resizeAspectFill : .resizeAspect
        p.displayLayer.backgroundColor = UIColor.black.cgColor
        p.displayLayer.frame = bounds
        layer.addSublayer(p.displayLayer)

        p.onLog = { [weak self] text in
            // onLog 可能从解封装/下载线程回调，UI 一律回主线程
            DispatchQueue.main.async {
                self?.showDiag("自解 H.264：\(text)")
            }
        }
        p.onFirstFrame = { [weak self] in
            guard let self = self else { return }
            self.emit("GoPro 图传已出画面")
            self.fadeOutDiag(after: 1.2)
        }

        hls = p
        emit("自解 H.264 起播")
        p.start(urlString: url.absoluteString)
    }

    // MARK: - 内核 1：网页内核（等同 Safari）

    private func startWebEngine(_ url: URL) {
        guard webView == nil else { return }
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []

        let wv = WKWebView(frame: bounds, configuration: cfg)
        wv.backgroundColor = .black
        wv.isOpaque = false
        wv.scrollView.isScrollEnabled = false
        wv.scrollView.backgroundColor = .black
        insertSubview(wv, belowSubview: diagScroll)
        webView = wv

        let src = url.absoluteString
        let html = """
        <html><head><meta name="viewport" content="width=device-width,initial-scale=1,user-scalable=no">
        <style>html,body{margin:0;padding:0;background:#000;height:100%;overflow:hidden}
        #wrap{position:absolute;top:0;left:0;right:0;bottom:0;background:#000;
              -webkit-transform:translateZ(0);transform:translateZ(0)}
        video{position:absolute;top:0;left:0;width:100%;height:100%;
              object-fit:\(Prefs.shared.goproFill ? "cover" : "contain");background:#000;
              -webkit-transform:translateZ(0);transform:translateZ(0)}</style></head>
        <body>
        <div id="wrap">
        <video id="v" src="\(src)" autoplay muted playsinline webkit-playsinline
               preload="auto" x-webkit-airplay="allow"></video>
        </div>
        <script>
        var v = document.getElementById('v');
        function report(s){ document.title = s; }
        v.addEventListener('playing', function(){
          // 关键：一秒钟后看 videoWidth。0 = 视频轨根本没解出来（只剩音频）
          setTimeout(function(){
            if (v.videoWidth > 0) { report('PLAYING:' + v.videoWidth + 'x' + v.videoHeight); }
            else { report('NOVIDEO'); }
            v.style.transform = 'translateZ(0)';
          }, 1000);
        });
        v.addEventListener('error', function(){
          report('ERROR' + (v.error ? (':' + v.error.code) : ''));
        });
        v.addEventListener('stalled', function(){ report('STALLED'); });
        v.play().catch(function(e){ report('PLAYFAILED:' + e); });
        </script>
        </body></html>
        """
        wv.loadHTMLString(html, baseURL: url)
        emit("网页内核起播")

        // 网页内核没有原生首帧回调，轮询 <video> 写进 document.title 的状态，
        // PLAYING 才算真的出画面；ERROR 就把错误码画出来。
        titleTimer?.invalidate()
        titleTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            guard let self = self, let web = self.webView else { return }
            web.evaluateJavaScript("document.title") { value, _ in
                guard let t = value as? String, !t.isEmpty else { return }
                if t.hasPrefix("PLAYING") {
                    let size = t.replacingOccurrences(of: "PLAYING:", with: "")
                    self.emit("网页内核已出画面 \(size)")
                    web.evaluateJavaScript("var o=document.getElementById('v'); if(o&&o.muted){o.muted=false;}",
                                           completionHandler: nil)
                    self.fadeOutDiag(after: 0.8)
                } else if t == "NOVIDEO" {
                    self.showDiag("只有声音、没有画面\n视频轨没解出来（videoWidth=0）\n→ 回设置切「自解 H.264」，它会打印实际分辨率")
                } else if t.hasPrefix("ERROR") {
                    self.showDiag("网页内核播放失败：\(t)\n→ 设置里切「自解 H.264」再试")
                } else if t.hasPrefix("PLAYFAILED") {
                    self.showDiag("网页内核起播被拒（autoplay）\n点一下画面，或切「自解 H.264」")
                } else if t == "STALLED" {
                    self.emit("网页内核卡顿，等分片…")
                }
            }
        }
        // 兜底：10 秒还没 PLAYING 就把诊断字留着，别一直挡画面
        fadeOutDiag(after: 10.0)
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

    private var lastText = ""

    private func emit(_ text: String) {
        guard text != lastText else { return }
        lastText = text
        onStatus?(text)
    }
}
