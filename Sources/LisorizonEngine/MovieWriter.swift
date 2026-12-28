import AVFoundation
import CoreVideo
import Foundation
import ServerCore

/// 補助プログラムが書いた RGB のコマを、OS の部品で MP4（H.264）にする
enum MovieWriter {
    static func write(_ raw: URL, width: Int, height: Int, fps: Int, to out: URL) async throws {
        let size = width * height * 3
        let input = try FileHandle(forReadingFrom: raw)
        defer { try? input.close() }
        let bytes = try input.seekToEnd()
        guard bytes > 0, bytes % UInt64(size) == 0 else { throw APIError(500, "the video data was incomplete") }
        try input.seek(toOffset: 0)

        try? FileManager.default.removeItem(at: out)
        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        // AI で作った印
        let mark = AVMutableMetadataItem()
        mark.identifier = .commonIdentifierDescription
        mark.value = "AI-generated (trainedAlgorithmicMedia)" as NSString
        mark.extendedLanguageTag = "und"
        writer.metadata = [mark]
        let track = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(2_000_000, width * height * fps / 3)],
        ])
        let feed = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: track, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(track)
        func failed() -> APIError { APIError(500, "could not save the video: \(writer.error?.localizedDescription ?? "unknown error")") }
        guard writer.startWriting() else { throw failed() }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<Int(bytes / UInt64(size)) {
            do { try Task.checkCancellation() } catch { writer.cancelWriting(); throw error }
            while !track.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw failed() }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard let frame = try input.read(upToCount: size), frame.count == size, let pool = feed.pixelBufferPool else { throw failed() }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let buffer = made else { throw failed() }
            fill(buffer, frame, width, height)
            guard feed.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))) else { throw failed() }
        }
        track.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw failed() }
    }

    private static func fill(_ b: CVPixelBuffer, _ rgb: Data, _ w: Int, _ h: Int) {
        CVPixelBufferLockBaseAddress(b, []); defer { CVPixelBufferUnlockBaseAddress(b, []) }
        guard let base = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self) else { return }
        let stride = CVPixelBufferGetBytesPerRow(b)
        rgb.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for y in 0..<h {
                var to = base + y * stride, from = y * w * 3
                for _ in 0..<w { to[0] = p[from + 2]; to[1] = p[from + 1]; to[2] = p[from]; to[3] = 255; to += 4; from += 3 }
            }
        }
    }
}
