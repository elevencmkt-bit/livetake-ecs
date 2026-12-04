import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import LiveTakeCore

/// Generated test material (CI and first-run tests): clips with a moving subject and the
/// code-generated test beat. Nothing here is real footage or music.
public enum SyntheticMedia {
    public static func writeTestTrack(to url: URL, bpm: Double = 118, seconds: Double = 45) throws {
        let sr = 44_100
        try TestTrack.wavData(TestTrack.generate(bpm: bpm, seconds: seconds, sampleRate: Double(sr)), sampleRate: sr)
            .write(to: url)
    }

    /// A clip with a coloured background and a bright ball moving at `speed` (frame widths per second),
    /// with a shaky first and last 0.3 s.
    public static func writeClip(to url: URL, width: Int = 1920, height: Int = 1080, seconds: Double = 6,
                                 fps: Int32 = 30, hue: CGFloat = 0.6, speed: Double = 0.3) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? LiveTakeError.exportFailed("writer") }
        writer.startSession(atSourceTime: .zero)
        let frames = Int(seconds * Double(fps))
        let space = CGColorSpaceCreateDeviceRGB()
        var rng = SplitMix64(seed: UInt64(hue * 1000))
        for f in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            guard let pool = adaptor.pixelBufferPool else { throw LiveTakeError.exportFailed("pool") }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let buffer = pb else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                let t = Double(f) / Double(fps)
                let shaky = t < 0.3 || t > seconds - 0.3
                let jx = shaky ? CGFloat(rng.unit() * 80 - 40) : 0
                let jy = shaky ? CGFloat(rng.unit() * 80 - 40) : 0
                ctx.setFillColor(CGColor(red: 0.15 + 0.5 * hue, green: 0.25, blue: 0.6 - 0.4 * hue, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                // Stripes so camera shake is visible to the analyser.
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.12))
                for s in stride(from: 0, to: width, by: width / 12) {
                    ctx.fill(CGRect(x: CGFloat(s) + jx, y: jy, width: CGFloat(width / 48), height: CGFloat(height)))
                }
                let phase = (t * speed).truncatingRemainder(dividingBy: 1)
                let x = CGFloat(phase) * CGFloat(width) + jx
                let r = CGFloat(height) * 0.12
                ctx.setFillColor(CGColor(red: 1, green: 0.82, blue: 0.25, alpha: 1))
                ctx.fillEllipse(in: CGRect(x: x - r, y: CGFloat(height) / 2 - r + jy, width: 2 * r, height: 2 * r))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? LiveTakeError.exportFailed("writer") }
    }
}
