import Foundation
import AVFoundation
import UIKit
import Photos

/// 手机本地录像：把 FYD 图传收到的 JPEG 帧按时间戳编码成 H.264 MP4，停止时存进手机相册。
/// 之所以本地也录一份：FYD 图传模块没有 TF 卡槽，单靠相机端「开始录像」指令保存不下来。
final class LocalVideoRecorder {

    private let queue = DispatchQueue(label: "xjy.local.video.recorder", qos: .userInitiated)
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var outputURL: URL?
    private var startDate: Date?
    private var lastPTS: Double = 0
    private var pixelSize: CGSize = .zero
    private var active = false
    private var sampledFrames = 0

    /// 只在主线程读写
    private(set) var isRecording = false

    /// 用第一帧初始化编码器（宽高必须是偶数，H.264 要求）
    func start(firstFrame: UIImage) -> Bool {
        guard !isRecording else { return true }
        let pxW = Int(firstFrame.size.width * firstFrame.scale)
        let pxH = Int(firstFrame.size.height * firstFrame.scale)
        guard pxW > 0, pxH > 0 else { return false }
        let w = pxW - (pxW % 2)
        let h = pxH - (pxH % 2)
        guard w > 0, h > 0 else { return false }

        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("xjy_record_\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: url)

        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return false }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                           sourcePixelBufferAttributes: attrs)
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)

        queue.sync {
            self.writer = writer
            self.input = input
            self.adaptor = adaptor
            self.outputURL = url
            self.pixelSize = CGSize(width: w, height: h)
            self.startDate = Date()
            self.lastPTS = 0
            self.sampledFrames = 0
            self.active = true
        }
        isRecording = true
        return true
    }

    /// 每来一帧图传画面调用一次（主线程），内部丢到串行队列编码，来不及就丢帧不阻塞 UI。
    func append(frame: UIImage) {
        queue.async { [weak self] in
            guard let self = self, self.active,
                  let input = self.input, let adaptor = self.adaptor,
                  let writer = self.writer, let start = self.startDate else { return }
            guard writer.status == .writing else { return }
            guard input.isReadyForMoreMediaData else { return }

            var pts = Date().timeIntervalSince(start)
            if pts <= self.lastPTS { pts = self.lastPTS + 0.001 }
            self.lastPTS = pts

            guard let pb = self.makePixelBuffer(from: frame, pool: adaptor.pixelBufferPool) else { return }
            if adaptor.append(pb, withPresentationTime: CMTime(seconds: pts, preferredTimescale: 600)) {
                self.sampledFrames += 1
            }
        }
    }

    /// 停止并保存到手机相册；completion 在主线程回调（是否成功，提示文字）
    func stop(completion: @escaping (Bool, String) -> Void) {
        guard isRecording else {
            completion(false, "当前没有在录像")
            return
        }
        isRecording = false
        queue.async { [weak self] in
            guard let self = self, self.active else {
                DispatchQueue.main.async { completion(false, "没有录到画面") }
                return
            }
            self.active = false
            let frames = self.sampledFrames
            guard let writer = self.writer, let input = self.input, let url = self.outputURL else {
                DispatchQueue.main.async { completion(false, "录像保存失败") }
                return
            }
            self.writer = nil
            self.input = nil
            self.adaptor = nil

            if writer.status != .writing {
                DispatchQueue.main.async { completion(false, "录像保存失败") }
                return
            }
            input.markAsFinished()
            writer.finishWriting { [weak self] in
                let ok = writer.status == .completed && frames > 0
                    && FileManager.default.fileExists(atPath: url.path)
                if !ok {
                    try? FileManager.default.removeItem(at: url)
                    DispatchQueue.main.async { completion(false, "录像保存失败") }
                    return
                }
                self?.saveToAlbum(url: url, completion: completion)
            }
        }
    }

    private func makePixelBuffer(from image: UIImage, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        guard let pool = pool, let cg = image.cgImage else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out) == kCVReturnSuccess,
              let pb = out else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = Int(pixelSize.width)
        let h = Int(pixelSize.height)
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: bitmapInfo.rawValue) else { return nil }
        // 像素缓冲是左上角原点，CoreGraphics 默认左下角，翻转一下避免视频上下颠倒
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
        return pb
    }

    private func saveToAlbum(url: URL, completion: @escaping (Bool, String) -> Void) {
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }, completionHandler: { success, error in
            try? FileManager.default.removeItem(at: url)
            let ok = success
            let msg = success ? "录像已保存到手机相册"
                : "录像保存相册失败：\(error?.localizedDescription ?? "无相册写入权限")"
            DispatchQueue.main.async {
                completion(ok, msg)
            }
        })
    }
}
