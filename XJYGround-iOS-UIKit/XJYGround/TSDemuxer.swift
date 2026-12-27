import Foundation
import CoreMedia
import VideoToolbox

/// MPEG-TS → H.264 解封装（两种输入共用）
///   - GoPro 直连：从 HLS 的 .ts 分片喂进来
///   - ESP32 中继：从 UDP 5600 收到的 MPEG-TS 数据报喂进来（F1Link 固件的 VIDEO_UDP_PORT）
///
/// 只保留 H.264 视频（stream_type 0x1B），音频 PID 整段丢弃。
/// 产出 CMSampleBuffer（AVCC 封装），交给调用方的 AVSampleBufferDisplayLayer 硬解。
final class TSDemuxer {

    /// 每解出一帧就回调一次；调用方负责 enqueue 到图层
    var onSample: ((CMSampleBuffer) -> Void)?
    var onLog: ((String) -> Void)?
    var onFirstFrame: (() -> Void)?

    private(set) var videoPid: Int = -1
    private(set) var audioPid: Int = -1
    private(set) var pmtPid: Int = -1
    private(set) var frameCount = 0
    var resolution: String = "-"

    private var pesBuffers: [Int: [UInt8]] = [:]
    private var sps: [UInt8] = []
    private var pps: [UInt8] = []
    private var formatDesc: CMVideoFormatDescription?
    private var frameIndex: Int64 = 0
    private var lastAppend = Date.distantPast
    private var loggedFormat = false

    func reset() {
        pesBuffers.removeAll()
        sps.removeAll()
        pps.removeAll()
        formatDesc = nil
        videoPid = -1
        audioPid = -1
        pmtPid = -1
        frameCount = 0
        frameIndex = 0
        loggedFormat = false
        resolution = "-"
    }

    /// 喂入一段任意长度的字节（HLS 分片或 UDP 数据报都行）
    /// - flushAtEnd：HLS 分片是「整片=若干整帧」，片尾那一帧没有下一个 PUSI 收尾，
    ///   必须主动 flush；UDP 中继是连续流，PES 可能跨数据报，**不能**在每个数据报后 flush，
    ///   否则一帧被切两半，后面那半没有 PES 头，直接丢帧。
    func feed(_ bytes: [UInt8], flushAtEnd: Bool = false) {
        var i = 0
        while i < bytes.count && bytes[i] != 0x47 { i += 1 }   // 对齐到同步字节
        while i + 188 <= bytes.count {
            if bytes[i] == 0x47 {
                parsePacket(bytes, offset: i)
                i += 188
            } else {
                i += 1
            }
        }
        if flushAtEnd { flushTail() }
    }

    /// 把还挂着的最后一帧 PES 发出去（HLS 分片末尾用）
    func flushTail() {
        guard videoPid >= 0, let tail = pesBuffers[videoPid], !tail.isEmpty else { return }
        handlePES(pid: videoPid, buf: tail)
        pesBuffers[videoPid] = []
    }

    // MARK: - TS 包

    private func parsePacket(_ b: [UInt8], offset: Int) {
        let b1 = b[offset + 1]
        let b2 = b[offset + 2]
        let b3 = b[offset + 3]
        let pusi = (b1 & 0x40) != 0
        let pid = (Int(b1 & 0x1F) << 8) | Int(b2)
        let afc = (b3 >> 4) & 0x03

        if pid == 0x1FFF { return }                 // 空包，固件默认也会丢，这里兜底
        var payloadStart = offset + 4
        if afc == 2 || afc == 3 {
            let afLen = Int(b[offset + 4])
            payloadStart = offset + 5 + afLen
        }
        if afc == 0 || afc == 2 { return }
        guard payloadStart < offset + 188 else { return }

        if pid == 0 {
            parsePAT(Array(b[payloadStart..<(offset + 188)]), pusi: pusi)
            return
        }
        if pid == pmtPid {
            parsePMT(Array(b[payloadStart..<(offset + 188)]), pusi: pusi)
            return
        }
        if pid == videoPid {
            var buf = pesBuffers[pid] ?? []
            if pusi {
                if !buf.isEmpty { handlePES(pid: pid, buf: buf) }
                buf = []
            }
            buf.append(contentsOf: b[payloadStart..<(offset + 188)])
            lastAppend = Date()
            if buf.count > 900_000 { buf.removeAll() }
            pesBuffers[pid] = buf
        }
    }

    private func parsePAT(_ p: [UInt8], pusi: Bool) {
        guard pusi, p.count > 8 else { return }
        var i = 1 + Int(p[0])
        guard i + 8 < p.count else { return }
        let sectionLen = (Int(p[i + 1] & 0x0F) << 8) | Int(p[i + 2])
        let end = min(p.count, i + 3 + sectionLen)
        i += 8
        while i + 4 <= end {
            let prog = (Int(p[i]) << 8) | Int(p[i + 1])
            let pid = (Int(p[i + 2] & 0x1F) << 8) | Int(p[i + 3])
            if prog != 0 {
                if pmtPid != pid {
                    pmtPid = pid
                    onLog?("PMT PID 0x" + String(pid, radix: 16))
                }
                return
            }
            i += 4
        }
    }

    private func parsePMT(_ p: [UInt8], pusi: Bool) {
        guard pusi, p.count > 12 else { return }
        var i = 1 + Int(p[0])
        guard i + 12 < p.count else { return }
        let sectionLen = (Int(p[i + 1] & 0x0F) << 8) | Int(p[i + 2])
        let end = min(p.count, i + 3 + sectionLen)
        let programInfoLen = (Int(p[i + 10] & 0x0F) << 8) | Int(p[i + 11])
        i += 12 + programInfoLen
        while i + 5 <= end {
            let streamType = p[i]
            let pid = (Int(p[i + 1] & 0x1F) << 8) | Int(p[i + 2])
            let esInfoLen = (Int(p[i + 3] & 0x0F) << 8) | Int(p[i + 4])
            if streamType == 0x1B {
                if videoPid != pid {
                    videoPid = pid
                    onLog?("视频 PID 0x" + String(pid, radix: 16))
                }
            } else if streamType == 0x0F || streamType == 0x03 || streamType == 0x04 {
                audioPid = pid                       // 音频不解，忽略
            }
            i += 5 + esInfoLen
        }
    }

    private func handlePES(pid: Int, buf: [UInt8]) {
        guard pid == videoPid, buf.count > 9 else { return }
        guard buf[0] == 0x00, buf[1] == 0x00, buf[2] == 0x01 else { return }
        let streamId = buf[3]
        guard streamId >= 0xE0 && streamId <= 0xEF else { return }
        let pesLen = (Int(buf[4]) << 8) | Int(buf[5])
        let headerLen = Int(buf[8])
        var es = Array(buf[(9 + headerLen)...])
        if pesLen > 0 {
            let cut = 6 + pesLen
            if cut <= buf.count { es = Array(buf[(9 + headerLen)..<cut]) }
        }
        emitAccessUnit(es)
    }

    // MARK: - H.264：Annex-B → AVCC → CMSampleBuffer

    private func emitAccessUnit(_ annexB: [UInt8]) {
        let nals = splitNals(annexB)
        guard !nals.isEmpty else { return }

        var newSps: [UInt8]? = nil
        var newPps: [UInt8]? = nil
        for nal in nals {
            guard let first = nal.first else { continue }
            switch first & 0x1F {
            case 7: newSps = nal
            case 8: newPps = nal
            default: break
            }
        }
        if let s = newSps, s != sps { sps = s; formatDesc = nil }
        if let q = newPps, q != pps { pps = q; formatDesc = nil }
        guard !sps.isEmpty, !pps.isEmpty else { return }
        rebuildFormatIfNeeded()

        var avcc = [UInt8]()
        avcc.reserveCapacity(annexB.count + nals.count * 4)
        for nal in nals {
            guard !nal.isEmpty else { continue }
            let len = nal.count
            avcc.append(UInt8((len >> 24) & 0xFF))
            avcc.append(UInt8((len >> 16) & 0xFF))
            avcc.append(UInt8((len >> 8) & 0xFF))
            avcc.append(UInt8(len & 0xFF))
            avcc.append(contentsOf: nal)
        }
        enqueueSample(avcc)
    }

    /// 按起始码切 NAL；下一个 NAL 的起始码前缀不属于当前 NAL（扣掉的长度必须准确）
    private func splitNals(_ data: [UInt8]) -> [[UInt8]] {
        var marks: [(pos: Int, scLen: Int)] = []
        var i = 0
        while i + 3 <= data.count {
            if i + 4 <= data.count,
               data[i] == 0, data[i + 1] == 0, data[i + 2] == 0, data[i + 3] == 1 {
                marks.append((i + 4, 4))
                i += 4
            } else if data[i] == 0, data[i + 1] == 0, data[i + 2] == 1 {
                marks.append((i + 3, 3))
                i += 3
            } else {
                i += 1
            }
        }
        guard !marks.isEmpty else { return [] }
        var out: [[UInt8]] = []
        for (idx, m) in marks.enumerated() {
            let end = idx + 1 < marks.count ? marks[idx + 1].pos - marks[idx + 1].scLen : data.count
            if end <= m.pos { continue }
            out.append(Array(data[m.pos..<end]))
        }
        return out
    }

    private func rebuildFormatIfNeeded() {
        guard formatDesc == nil else { return }
        var fmt: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBufferPointer { sbuf in
            pps.withUnsafeBufferPointer { pbuf in
                var ptrs: [UnsafePointer<UInt8>] = [sbuf.baseAddress!, pbuf.baseAddress!]
                var sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: &ptrs,
                    parameterSetSizes: &sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &fmt)
            }
        }
        if status == 0, let f = fmt {
            formatDesc = f
            let dim = CMVideoFormatDescriptionGetDimensions(f)
            resolution = "\(dim.width)x\(dim.height)"
            if !loggedFormat {
                loggedFormat = true
                onLog?("解出 H.264 \(resolution)")
            }
        } else {
            onLog?("建 H.264 格式失败 status=\(status)")
        }
    }

    private func enqueueSample(_ avcc: [UInt8]) {
        guard let fmt = formatDesc else { return }
        var blockBuffer: CMBlockBuffer?
        let length = avcc.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault,
                                                 memoryBlock: nil,
                                                 blockLength: length,
                                                 blockAllocator: kCFAllocatorDefault,
                                                 customBlockSource: nil,
                                                 offsetToData: 0,
                                                 dataLength: length,
                                                 flags: 0,
                                                 blockBufferOut: &blockBuffer) == 0,
              let bb = blockBuffer else { return }

        let copied: OSStatus = avcc.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: bb,
                                                 offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == 0 else { return }

        // 单调递增的时间戳，全部早于当前时钟 → 解码完立即上屏
        let pts = CMTime(value: CMTimeValue(frameIndex), timescale: 30)
        frameIndex += 1
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                       presentationTimeStamp: pts,
                                       decodeTimeStamp: pts)
        var sampleSize = length
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault,
                                        dataBuffer: bb,
                                        formatDescription: fmt,
                                        sampleCount: 1,
                                        sampleTimingEntryCount: 1,
                                        sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1,
                                        sampleSizeArray: &sampleSize,
                                        sampleBufferOut: &sampleBuffer) == 0,
              let sb = sampleBuffer else { return }

        frameCount += 1
        if frameCount == 1 { onFirstFrame?() }
        onSample?(sb)
    }
}
