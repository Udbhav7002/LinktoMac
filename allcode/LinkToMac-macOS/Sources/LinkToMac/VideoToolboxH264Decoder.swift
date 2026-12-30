import AppKit
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// In-process H.264 Annex-B hardware decoder backed by VideoToolbox (macOS 13+).
/// Parses 3- and 4-byte Annex-B start codes, caches SPS/PPS parameter sets,
/// wraps slice NAL units into 4-byte length-prefixed AVCC sample buffers, and
/// emits decoded frames as `NSImage`.
final class VideoToolboxH264Decoder {
    private static let maxFrameBytes = 16 * 1024 * 1024

    private let decodeLock = NSLock()
    private let handlerLock = NSLock()
    private let ciContext = CIContext(options: [.cacheIntermediates: false])

    private var sps: Data?
    private var pps: Data?
    private var parameterSetsDirty = false
    private var formatDescription: CMVideoFormatDescription?
    private var decompressionSession: VTDecompressionSession?
    private var frameIndex: Int64 = 0
    private var onFrameHandler: ((NSImage) -> Void)?

    deinit {
        reset()
    }

    /// Decodes an H.264 Annex-B payload and invokes `onFrame` for each decoded image.
    /// Malformed or truncated input is dropped safely without throwing or crashing.
    func decode(annexBData: Data, onFrame: @escaping (NSImage) -> Void) {
        guard annexBData.count >= 4, annexBData.count <= Self.maxFrameBytes else { return }

        let nalUnits = Self.splitAnnexBNALUnits(annexBData)
        guard !nalUnits.isEmpty else { return }

        decodeLock.lock()
        defer { decodeLock.unlock() }

        var sliceNALs: [Data] = []
        for nal in nalUnits {
            guard !nal.isEmpty else { continue }
            let header = nal[nal.startIndex]
            // Skip NAL units with the forbidden_zero_bit set (corrupt framing).
            guard (header & 0x80) == 0 else { continue }
            let nalType = header & 0x1F
            switch nalType {
            case 7: // SPS
                guard nal.count >= 4 else { continue }
                if sps != nal {
                    sps = nal
                    parameterSetsDirty = true
                }
            case 8: // PPS
                guard nal.count >= 2 else { continue }
                if pps != nal {
                    pps = nal
                    parameterSetsDirty = true
                }
            case 1, 5: // Non-IDR coded slice / IDR coded slice
                guard nal.count >= 2 else { continue }
                sliceNALs.append(nal)
            default:
                continue
            }
        }

        guard !sliceNALs.isEmpty, let sps, let pps else { return }

        if parameterSetsDirty || formatDescription == nil || decompressionSession == nil {
            guard rebuildFormatAndSessionLocked(sps: sps, pps: pps) else { return }
            parameterSetsDirty = false
        }

        guard let formatDesc = formatDescription, let session = decompressionSession else { return }
        guard let sampleBuffer = Self.makeAVCCSampleBuffer(
            sliceNALs: sliceNALs,
            formatDescription: formatDesc,
            presentationTimeStamp: CMTime(value: frameIndex, timescale: 30)
        ) else { return }
        frameIndex += 1

        handlerLock.lock()
        onFrameHandler = onFrame
        handlerLock.unlock()

        var infoFlags: VTDecodeInfoFlags = []
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            frameRefcon: nil,
            infoFlagsOut: &infoFlags
        )

        if status == kVTInvalidSessionErr {
            invalidateSessionLocked()
        }
    }

    /// Tears down the decompression session and clears cached parameter sets.
    func reset() {
        handlerLock.lock()
        onFrameHandler = nil
        handlerLock.unlock()

        decodeLock.lock()
        defer { decodeLock.unlock() }
        invalidateSessionLocked()
        formatDescription = nil
        sps = nil
        pps = nil
        parameterSetsDirty = false
        frameIndex = 0
    }

    // MARK: - Session Setup & Teardown

    private func rebuildFormatAndSessionLocked(sps: Data, pps: Data) -> Bool {
        var newFormatDesc: CMVideoFormatDescription?
        let fmtStatus: OSStatus = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsPtr = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                      let ppsPtr = ppsRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return -1
                }
                let pointers: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [spsRaw.count, ppsRaw.count]
                return pointers.withUnsafeBufferPointer { ptrBuf in
                    sizes.withUnsafeBufferPointer { sizeBuf in
                        guard let ptrBase = ptrBuf.baseAddress,
                              let sizeBase = sizeBuf.baseAddress else {
                            return -1
                        }
                        return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 2,
                            parameterSetPointers: ptrBase,
                            parameterSetSizes: sizeBase,
                            nalUnitHeaderLength: 4,
                            formatDescriptionOut: &newFormatDesc
                        )
                    }
                }
            }
        }

        guard fmtStatus == noErr, let validFormatDesc = newFormatDesc else {
            return false
        }

        if let existing = decompressionSession,
           VTDecompressionSessionCanAcceptFormatDescription(existing, formatDescription: validFormatDesc) {
            formatDescription = validFormatDesc
            return true
        }

        invalidateSessionLocked()

        let destinationAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: NSNumber(value: kCVPixelFormatType_32BGRA)
        ]
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: Self.decompressionCallback,
            decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        var newSession: VTDecompressionSession?
        let sessionStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: validFormatDesc,
            decoderSpecification: nil,
            imageBufferAttributes: destinationAttributes as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &newSession
        )

        guard sessionStatus == noErr, let validSession = newSession else {
            formatDescription = nil
            return false
        }

        formatDescription = validFormatDesc
        decompressionSession = validSession
        return true
    }

    private func invalidateSessionLocked() {
        guard let session = decompressionSession else { return }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        VTDecompressionSessionInvalidate(session)
        decompressionSession = nil
    }

    // MARK: - Output Callback

    private static let decompressionCallback: VTDecompressionOutputCallback = {
        decompressionOutputRefCon, _, status, _, imageBuffer, _, _ in
        guard status == noErr,
              let refCon = decompressionOutputRefCon,
              let pixelBuffer = imageBuffer else {
            return
        }
        let decoder = Unmanaged<VideoToolboxH264Decoder>.fromOpaque(refCon).takeUnretainedValue()
        decoder.emitFrame(from: pixelBuffer)
    }

    private func emitFrame(from pixelBuffer: CVPixelBuffer) {
        handlerLock.lock()
        let handler = onFrameHandler
        handlerLock.unlock()
        guard let handler else { return }

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return }
        guard let cgImage = ciContext.createCGImage(ciImage, from: extent) else { return }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: extent.width, height: extent.height))
        handler(image)
    }

    // MARK: - Annex-B & AVCC Helpers

    private static func splitAnnexBNALUnits(_ data: Data) -> [Data] {
        guard data.count >= 4 else { return [] }
        var units: [Data] = []
        data.withUnsafeBytes { rawBuffer in
            guard let bytes = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = rawBuffer.count
            var i = 0
            var currentStart: Int? = nil

            while i < count {
                var startCodeLen = 0
                if i + 3 <= count && bytes[i] == 0x00 && bytes[i + 1] == 0x00 {
                    if bytes[i + 2] == 0x01 {
                        startCodeLen = 3
                    } else if i + 4 <= count && bytes[i + 2] == 0x00 && bytes[i + 3] == 0x01 {
                        startCodeLen = 4
                    }
                }

                if startCodeLen > 0 {
                    if let start = currentStart, i > start {
                        units.append(Data(bytes: bytes + start, count: i - start))
                    }
                    i += startCodeLen
                    currentStart = i
                } else {
                    i += 1
                }
            }

            if let start = currentStart, start < count {
                units.append(Data(bytes: bytes + start, count: count - start))
            }
        }
        return units
    }

    private static func makeAVCCSampleBuffer(
        sliceNALs: [Data],
        formatDescription: CMVideoFormatDescription,
        presentationTimeStamp: CMTime
    ) -> CMSampleBuffer? {
        var totalBytes = 0
        for nal in sliceNALs {
            guard !nal.isEmpty, nal.count <= maxFrameBytes - 4 else { return nil }
            let (next, overflow) = totalBytes.addingReportingOverflow(4 + nal.count)
            guard !overflow, next <= maxFrameBytes else { return nil }
            totalBytes = next
        }
        guard totalBytes > 0 else { return nil }

        var avccData = Data(capacity: totalBytes)
        for nal in sliceNALs {
            var lengthBE = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &lengthBE) { lenBytes in
                avccData.append(contentsOf: lenBytes)
            }
            avccData.append(nal)
        }

        var blockBuffer: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avccData.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avccData.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard allocStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        let copyStatus: OSStatus = avccData.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: rawBuf.count
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = avccData.count
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: presentationTimeStamp,
            decodeTimeStamp: .invalid
        )
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr else { return nil }
        return sampleBuffer
    }
}
