import AVFoundation
import CoreVideo
import Foundation
import ServerCore

/// 補助プログラムが書いた RGB のコマを、OS の部品で MP4（H.264）にする
enum MovieWriter {
    static func write(_ raw: URL, width: Int, height: Int, fps: Int, sound: URL? = nil, to out: URL) async throws {
        let sound = try sound.map { try Sound($0) }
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
        if let sound { writer.add(sound.track) }
        func failed() -> APIError { APIError(500, "could not save the video: \(writer.error?.localizedDescription ?? "unknown error")") }
        guard writer.startWriting() else { throw failed() }
        writer.startSession(atSourceTime: .zero)
        func ready(_ t: AVAssetWriterInput) async throws {
            while !t.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw failed() }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        let count = Int(bytes / UInt64(size))
        for i in 0..<count {
            do { try Task.checkCancellation() } catch { writer.cancelWriting(); throw error }
            // 音は、絵と同じ時刻まで少しずつ入れる（片方だけ先に入れると、書き込みが止まることがある）
            if let sound, let part = try sound.next(until: Double(i + 1) / Double(fps), end: Double(count) / Double(fps)) {
                try await ready(sound.track)
                guard sound.track.append(part) else { throw failed() }
            }
            try await ready(track)
            guard let frame = try input.read(upToCount: size), frame.count == size, let pool = feed.pixelBufferPool else { throw failed() }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let buffer = made else { throw failed() }
            fill(buffer, frame, width, height)
            guard feed.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))) else { throw failed() }
        }
        track.markAsFinished()
        sound?.track.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw failed() }
    }

    /// 補助プログラムが書いた音（頭に 1 秒の数と左右の数、続きは float32）を、AAC にして入れる
    private final class Sound {
        let track: AVAssetWriterInput
        private let samples: Data, rate: Int, channels: Int, format: CMAudioFormatDescription
        private var at = 0

        init(_ file: URL) throws {
            let d = try Data(contentsOf: file)
            guard d.count > 8 else { throw APIError(500, "the sound data was incomplete") }
            let head = d.prefix(8).withUnsafeBytes { [$0.loadUnaligned(fromByteOffset: 0, as: Int32.self), $0.loadUnaligned(fromByteOffset: 4, as: Int32.self)] }
            (rate, channels) = (Int(head[0]), Int(head[1]))
            samples = Data(d.dropFirst(8))
            guard (8_000...48_000).contains(rate), (1...2).contains(channels), samples.count % (channels * 4) == 0 else { throw APIError(500, "the sound data was incomplete") }
            let bytes = UInt32(channels * 4)
            var a = AudioStreamBasicDescription(mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                mBytesPerPacket: bytes, mFramesPerPacket: 1, mBytesPerFrame: bytes, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
            var f: CMAudioFormatDescription?
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &a, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &f)
            guard let f else { throw APIError(500, "could not read the sound") }
            format = f
            track = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 64_000 * channels])
        }

        /// この時刻までの、まだ入れていない分。end（絵の終わり）より先は捨てる
        func next(until: Double, end: Double) throws -> CMSampleBuffer? {
            let frame = channels * 4, to = min(Int(min(until, end) * Double(rate)), samples.count / frame)
            guard to > at else { return nil }
            defer { at = to }
            let part = samples.subdata(in: at * frame..<to * frame)
            var block: CMBlockBuffer?, out: CMSampleBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: part.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: part.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            guard let block, part.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: part.count) }) == noErr else { throw APIError(500, "could not read the sound") }
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: to - at, presentationTimeStamp: CMTime(value: CMTimeValue(at), timescale: CMTimeScale(rate)), packetDescriptions: nil, sampleBufferOut: &out)
            guard let out else { throw APIError(500, "could not read the sound") }
            return out
        }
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
