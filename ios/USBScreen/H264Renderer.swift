import UIKit
import AVFoundation
import CoreMedia

/// View hiển thị video, giải mã H.264 bằng phần cứng của iPhone.
final class VideoView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

/// Nhận từng khung H.264 (Annex B, mỗi gói = 1 khung) và đưa vào AVSampleBufferDisplayLayer.
final class H264Renderer {
    let layer: AVSampleBufferDisplayLayer
    var onNeedKeyframe: (() -> Void)?
    private(set) var videoSize: CGSize = .zero

    private var sps: Data?
    private var pps: Data?
    private var format: CMVideoFormatDescription?
    private var waitingKeyframe = true
    private var lastKeyRequest: CFTimeInterval = 0

    init(layer: AVSampleBufferDisplayLayer) {
        self.layer = layer
    }

    /// Gọi khi bắt đầu kết nối mới / quay lại từ nền: chờ khung gốc kế tiếp.
    func reset() {
        layer.flush()
        waitingKeyframe = true
    }

    /// Tách các NAL unit trong một khối Annex B.
    static func nalUnits(_ d: Data) -> [Data] {
        let b = [UInt8](d)
        let n = b.count
        var units: [Data] = []
        var start = -1
        var i = 0
        func flush(_ end: Int) {
            var e = end
            while e > start && b[e - 1] == 0 { e -= 1 }   // bỏ số 0 của mã bắt đầu 4 byte / đệm cuối
            if e > start { units.append(Data(b[start..<e])) }
        }
        while i + 2 < n {
            if b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1 {
                if start >= 0 { flush(i) }
                i += 3
                start = i
                continue
            }
            i += 1
        }
        if start >= 0 && start < n { flush(n) }
        return units
    }

    /// Phải gọi trên main thread.
    func enqueue(_ au: Data) {
        var vcl = Data()
        var isIDR = false
        var newSPS: Data?
        var newPPS: Data?
        for nal in H264Renderer.nalUnits(au) {
            guard let first = nal.first else { continue }
            let type = first & 0x1F
            switch type {
            case 7: newSPS = nal
            case 8: newPPS = nal
            case 1, 5:
                if type == 5 { isIDR = true }
                let len = UInt32(nal.count)
                vcl.append(contentsOf: [UInt8(truncatingIfNeeded: len >> 24), UInt8(truncatingIfNeeded: len >> 16),
                                        UInt8(truncatingIfNeeded: len >> 8), UInt8(truncatingIfNeeded: len)])
                vcl.append(nal)
            default:
                break
            }
        }
        if let s = newSPS, let p = newPPS, (s != sps || p != pps || format == nil) {
            sps = s
            pps = p
            format = makeFormat(sps: s, pps: p)
        }
        guard let fmt = format, !vcl.isEmpty else { return }

        if layer.status == .failed {
            layer.flush()
            waitingKeyframe = true
        }
        if waitingKeyframe {
            if !isIDR {
                askKeyframe()
                return
            }
            waitingKeyframe = false
        }
        guard let sample = makeSample(vcl, fmt) else { return }
        layer.enqueue(sample)
    }

    private func askKeyframe() {
        let now = CACurrentMediaTime()
        if now - lastKeyRequest > 1.0 {
            lastKeyRequest = now
            onNeedKeyframe?()
        }
    }

    private func makeFormat(sps: Data, pps: Data) -> CMVideoFormatDescription? {
        var fmt: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { (s: UnsafeRawBufferPointer) -> OSStatus in
            pps.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> OSStatus in
                guard let sp = s.bindMemory(to: UInt8.self).baseAddress,
                      let pp = p.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                let pointers: [UnsafePointer<UInt8>] = [sp, pp]
                let sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &fmt)
            }
        }
        guard status == noErr, let f = fmt else { return nil }
        let dim = CMVideoFormatDescriptionGetDimensions(f)
        videoSize = CGSize(width: CGFloat(dim.width), height: CGFloat(dim.height))
        return f
    }

    private func makeSample(_ data: Data, _ fmt: CMVideoFormatDescription) -> CMSampleBuffer? {
        let count = data.count
        var block: CMBlockBuffer?
        var st = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: count, flags: 0, blockBufferOut: &block)
        guard st == kCMBlockBufferNoErr, let bb = block else { return nil }
        st = data.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> OSStatus in
            guard let base = p.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: bb, offsetIntoDestination: 0, dataLength: count)
        }
        guard st == kCMBlockBufferNoErr else { return nil }

        var sample: CMSampleBuffer?
        var sizes: [Int] = [count]
        st = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: bb, formatDescription: fmt,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &sizes, sampleBufferOut: &sample)
        guard st == noErr, let s = sample else { return nil }

        // Hiện ngay khi nhận, không chờ đồng hồ -> độ trễ thấp nhất
        if let atts = CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: true),
           CFArrayGetCount(atts) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return s
    }
}
