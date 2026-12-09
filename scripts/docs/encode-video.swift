// Encodes raw BGRA frames from stdin into an H.264 MP4 with AVFoundation, so making the
// README demo needs no ffmpeg. Used by scripts/docs/make-media.py:
//
//   swiftc -O scripts/docs/encode-video.swift -o /tmp/encode-video
//   <frames> | /tmp/encode-video <out.mp4> <width> <height> <fps>
//
// Each frame is exactly width × height × 4 bytes (BGRA, top row first). The stream ends at EOF.

import AVFoundation
import CoreVideo
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("encode-video: \(message)\n".utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 5, let width = Int(args[2]), let height = Int(args[3]), let fps = Int32(args[4]),
      width > 0, height > 0, width % 2 == 0, height % 2 == 0, fps > 0 else {
    fail("usage: encode-video <out.mp4> <even width> <even height> <fps>")
}
let output = URL(fileURLWithPath: args[1])
try? FileManager.default.removeItem(at: output)

let writer: AVAssetWriter
do { writer = try AVAssetWriter(outputURL: output, fileType: .mp4) } catch { fail("\(error)") }
// Put the index at the front so browsers start playing before the whole file arrives.
writer.shouldOptimizeForNetworkUse = true

let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264,
    AVVideoWidthKey: width,
    AVVideoHeightKey: height,
    AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: 1_800_000,
        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        AVVideoExpectedSourceFrameRateKey: fps,
        AVVideoMaxKeyFrameIntervalKey: fps * 2,
    ] as [String: Any],
    AVVideoColorPropertiesKey: [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
    ],
])
input.expectsMediaDataInRealTime = false
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: width,
    kCVPixelBufferHeightKey as String: height,
])
guard writer.canAdd(input) else { fail("cannot add video input") }
writer.add(input)
guard writer.startWriting() else { fail("cannot start: \(writer.error.map { "\($0)" } ?? "unknown")") }
writer.startSession(atSourceTime: .zero)

let frameBytes = width * height * 4
let stdin = FileHandle.standardInput
var frameIndex: Int64 = 0

/// Reads exactly `count` bytes, or nil at end of input.
func readFrame(_ count: Int) -> Data? {
    var data = Data(capacity: count)
    while data.count < count {
        guard let chunk = try? stdin.read(upToCount: count - data.count), !chunk.isEmpty else {
            if !data.isEmpty { fail("input ended inside a frame (\(data.count) of \(count) bytes)") }
            return nil
        }
        data.append(chunk)
    }
    return data
}

while let frame = readFrame(frameBytes) {
    while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
    guard let pool = adaptor.pixelBufferPool else { fail("no pixel buffer pool") }
    var buffer: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
        fail("cannot allocate a pixel buffer")
    }
    CVPixelBufferLockBaseAddress(buffer, [])
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    frame.withUnsafeBytes { raw in
        let source = raw.bindMemory(to: UInt8.self).baseAddress!
        for row in 0..<height {
            (base + row * stride).update(from: source + row * width * 4, count: width * 4)
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    guard adaptor.append(buffer, withPresentationTime: CMTime(value: frameIndex, timescale: fps)) else {
        fail("cannot append frame \(frameIndex): \(writer.error.map { "\($0)" } ?? "unknown")")
    }
    frameIndex += 1
}

input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
done.wait()
guard writer.status == .completed else { fail("writing failed: \(writer.error.map { "\($0)" } ?? "unknown")") }
print("Wrote \(frameIndex) frames (\(String(format: "%.1f", Double(frameIndex) / Double(fps))) s) to \(output.path)")
