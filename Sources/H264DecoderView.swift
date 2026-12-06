import UIKit
import AVFoundation
import CoreMedia
import VideoToolbox

final class H264DecoderView: UIView {
    override class var layerClass: AnyClass {
        return AVSampleBufferDisplayLayer.self
    }

    private var cachedLayer: AVSampleBufferDisplayLayer!
    private var sps: [UInt8]?
    private var pps: [UInt8]?
    private var formatDesc: CMFormatDescription?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        cachedLayer = (self.layer as! AVSampleBufferDisplayLayer)
        cachedLayer.videoGravity = .resizeAspect
        cachedLayer.backgroundColor = UIColor.black.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func reset() {
        sps = nil
        pps = nil
        formatDesc = nil
        let layer = cachedLayer!
        DispatchQueue.main.async {
            layer.flushAndRemoveImage()
        }
    }

    /// Декодирует один Annex-B Access Unit (может содержать SPS, PPS, SEI, IDR/P slice).
    func decodeAnnexB(_ data: Data) {
        let bytes = [UInt8](data)
        let nals = splitAnnexBNALs(bytes)
        if nals.isEmpty { return }

        var paramChanged = false
        var avccPayload = [UInt8]()

        for nal in nals {
            guard let first = nal.first else { continue }
            let nalType = first & 0x1F
            switch nalType {
            case 7: // SPS
                if sps != nal {
                    sps = nal
                    paramChanged = true
                }
            case 8: // PPS
                if pps != nal {
                    pps = nal
                    paramChanged = true
                }
            case 1, 5: // Non-IDR или IDR видео-слайс
                let length = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: length) { avccPayload.append(contentsOf: $0) }
                avccPayload.append(contentsOf: nal)
            default:
                break
            }
        }

        if paramChanged {
            rebuildFormatDescription()
        }

        guard !avccPayload.isEmpty, let desc = formatDesc else { return }
        enqueueAVCC(avccPayload, formatDesc: desc)
    }

    private func rebuildFormatDescription() {
        guard let sps = sps, let pps = pps else { return }
        sps.withUnsafeBufferPointer { spsBuf in
            pps.withUnsafeBufferPointer { ppsBuf in
                guard let spsPtr = spsBuf.baseAddress, let ppsPtr = ppsBuf.baseAddress else { return }
                let ptrs: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [spsBuf.count, ppsBuf.count]
                var newDesc: CMFormatDescription?
                let status = ptrs.withUnsafeBufferPointer { ptrsBuf in
                    sizes.withUnsafeBufferPointer { sizesBuf in
                        CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 2,
                            parameterSetPointers: ptrsBuf.baseAddress!,
                            parameterSetSizes: sizesBuf.baseAddress!,
                            nalUnitHeaderLength: 4,
                            formatDescriptionOut: &newDesc
                        )
                    }
                }
                if status == noErr, let valid = newDesc {
                    self.formatDesc = valid
                }
            }
        }
    }

    private func enqueueAVCC(_ avcc: [UInt8], formatDesc: CMFormatDescription) {
        let len = avcc.count
        var blockBuf: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: len,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: len,
            flags: 0,
            blockBufferOut: &blockBuf
        )
        guard status == kCMBlockBufferNoErr, let block = blockBuf else { return }

        status = avcc.withUnsafeBytes { rawPtr -> OSStatus in
            guard let base = rawPtr.baseAddress else { return OSStatus(-1) }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: len
            )
        }
        guard status == kCMBlockBufferNoErr else { return }

        var sampleBuf: CMSampleBuffer?
        let sampleSizes: [Int] = [len]
        status = sampleSizes.withUnsafeBufferPointer { sizePtr in
            CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                formatDescription: formatDesc,
                sampleCount: 1,
                sampleTimingEntryCount: 0,
                sampleTimingArray: nil,
                sampleSizeEntryCount: 1,
                sampleSizeArray: sizePtr.baseAddress,
                sampleBufferOut: &sampleBuf
            )
        }
        guard status == noErr, let sample = sampleBuf else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        let layer = self.cachedLayer!
        if layer.status == .failed {
            layer.flush()
        }
        layer.enqueue(sample)
    }

    private func splitAnnexBNALs(_ b: [UInt8]) -> [[UInt8]] {
        let n = b.count
        var starts = [(offset: Int, scLen: Int)]()
        var i = 0
        while i + 3 <= n {
            if b[i] == 0 && b[i + 1] == 0 {
                if b[i + 2] == 1 {
                    starts.append((i, 3))
                    i += 3
                    continue
                } else if i + 4 <= n && b[i + 2] == 0 && b[i + 3] == 1 {
                    starts.append((i, 4))
                    i += 4
                    continue
                }
            }
            i += 1
        }
        if starts.isEmpty { return [] }
        var result = [[UInt8]]()
        result.reserveCapacity(starts.count)
        for idx in 0..<starts.count {
            let dataStart = starts[idx].offset + starts[idx].scLen
            let dataEnd = (idx + 1 < starts.count) ? starts[idx + 1].offset : n
            if dataStart < dataEnd {
                result.append(Array(b[dataStart..<dataEnd]))
            }
        }
        return result
    }
}
