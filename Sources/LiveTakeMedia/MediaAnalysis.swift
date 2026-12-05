import AVFoundation
import CoreGraphics
import Foundation
import LiveTakeCore
import Vision

public enum LiveTakeError: LocalizedError {
    case noAudio(URL)
    case noVideo(URL)
    case exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noAudio(let u): return "\(u.lastPathComponent) has no audio."
        case .noVideo(let u): return "\(u.lastPathComponent) has no video."
        case .exportFailed(let m): return "Export failed: \(m)"
        }
    }
}

public enum AudioLoader {
    /// Decodes any audio file (or the audio of a video) to mono Float samples.
    public static func loadMono(url: URL, sampleRate: Double = BeatAnalyzer.preferredSampleRate) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw LiveTakeError.noAudio(url) }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: sampleRate,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? LiveTakeError.noAudio(url) }
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            chunk.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
            }
            samples.append(contentsOf: chunk)
        }
        if reader.status == .failed { throw reader.error ?? LiveTakeError.noAudio(url) }
        return samples
    }

    public static func analyzeMusic(url: URL) async throws -> (MusicAnalysis, [Float]) {
        let samples = try await loadMono(url: url)
        let analysis = await Task.detached(priority: .utility) {
            BeatAnalyzer.analyze(samples: samples, sampleRate: BeatAnalyzer.preferredSampleRate)
        }.value
        return (analysis, samples)
    }
}

/// Looks at a clip a few times per second on a small copy: movement, camera shake, focus,
/// exposure, faces, where the interest is, and the macOS image quality score (macOS 15+).
public enum ClipAnalyzer {
    public static func analyze(url: URL, id: String, samplesPerSecond: Double = 4) async throws -> ClipAnalysis {
        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard !videoTracks.isEmpty else { throw LiveTakeError.noVideo(url) }
        let duration = try await asset.load(.duration).seconds
        var recorded: Date?
        if let item = try? await asset.load(.creationDate) { recorded = try? await item.load(.dateValue) }
        if recorded == nil {
            recorded = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.creationDate] as? Date
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        // A little tolerance lets the decoder use nearby frames instead of seeking exactly (much faster on 4K).
        let tol = CMTime(value: 1, timescale: 8)
        generator.requestedTimeToleranceBefore = tol
        generator.requestedTimeToleranceAfter = tol

        var samples: [FrameSample] = []
        var prevGray: GrayFrame?
        var prevShift = CGPoint.zero
        var index = 0
        var t = 0.0
        while t < duration - 0.02 {
            let time = CMTime(seconds: t, preferredTimescale: 600)
            guard let frame = try? await generator.image(at: time) else { t += 1 / samplesPerSecond; continue }
            let image = frame.image
            let gray = GrayFrame(image, width: 160)
            var motion = 0.0
            var shake = 0.0
            if let p = prevGray {
                // Camera movement = best global shift; action = what still differs after it.
                let reg = gray.register(to: p, radius: 8)
                motion = min(1, reg.residual * 6)
                let shift = CGPoint(x: reg.dx, y: reg.dy)
                let jerk = hypot(shift.x - prevShift.x, shift.y - prevShift.y) / Double(gray.width)
                shake = min(1, jerk / 0.035)
                prevShift = shift
            }
            let vision = visionInfo(image, aesthetics: index % 4 == 0)
            samples.append(FrameSample(time: t, motion: motion, shake: shake, sharpness: gray.sharpness,
                                       exposure: gray.exposure, faces: vision.faces, focusX: vision.focusX,
                                       aesthetic: vision.aesthetic))
            prevGray = gray
            index += 1
            t += 1 / samplesPerSecond
        }
        // First sample has no previous frame: copy the motion of the second.
        if samples.count > 1 { samples[0].motion = samples[1].motion }
        // Aesthetic score is computed once a second: carry it forward.
        var last: Double?
        for i in samples.indices {
            if let a = samples[i].aesthetic { last = a } else { samples[i].aesthetic = last }
        }
        return ClipAnalysis(id: id, fileName: url.lastPathComponent, duration: duration, recordedAt: recorded,
                            samples: samples)
    }

    struct VisionInfo { var faces = 0; var focusX = 0.5; var aesthetic: Double? }

    static func visionInfo(_ image: CGImage, aesthetics: Bool) -> VisionInfo {
        var info = VisionInfo()
        let faces = VNDetectFaceRectanglesRequest()
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        var requests: [VNRequest] = [faces, saliency]
        var aestheticsRequest: VNRequest?
        if aesthetics, #available(macOS 15.0, *) {
            let r = VNCalculateImageAestheticsScoresRequest()
            aestheticsRequest = r
            requests.append(r)
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform(requests)
        let faceBoxes = faces.results ?? []
        info.faces = faceBoxes.count
        if !faceBoxes.isEmpty {
            // Biggest faces weigh more.
            var weighted = 0.0
            var total = 0.0
            for face in faceBoxes {
                let box: CGRect = face.boundingBox
                let area = Double(box.width * box.height)
                weighted += Double(box.midX) * area
                total += area
            }
            info.focusX = weighted / max(1e-6, total)
        } else if let obj = saliency.results?.first?.salientObjects?.first {
            info.focusX = Double(obj.boundingBox.midX)
        }
        if #available(macOS 15.0, *), let r = aestheticsRequest as? VNCalculateImageAestheticsScoresRequest,
           let obs = r.results?.first {
            info.aesthetic = Double(obs.overallScore + 1) / 2
        }
        return info
    }
}

/// Small grayscale copy of a frame for cheap image maths.
struct GrayFrame {
    let width: Int
    let height: Int
    var pixels: [Float]

    init(_ image: CGImage, width w: Int) {
        let h = max(1, Int(Double(w) * Double(image.height) / Double(max(1, image.width))))
        var bytes = [UInt8](repeating: 0, count: w * h)
        let space = CGColorSpaceCreateDeviceGray()
        bytes.withUnsafeMutableBytes { raw in
            if let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: w, space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                ctx.interpolationQuality = .low
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        width = w
        height = h
        pixels = bytes.map { Float($0) / 255 }
    }

    /// Global shift (in pixels of this small frame) that best aligns `other` onto this frame,
    /// searched in ±radius on every 2nd pixel, and the mean difference left after the shift.
    func register(to other: GrayFrame, radius: Int) -> (dx: Double, dy: Double, residual: Double) {
        guard other.width == width, other.height == height, width > 2 * radius + 4, height > 2 * radius + 4 else {
            return (0, 0, meanAbsDiff(other))
        }
        var best = (dx: 0, dy: 0, err: Float.greatestFiniteMagnitude)
        for dy in -radius...radius {
            for dx in -radius...radius {
                var s: Float = 0
                var n = 0
                var y = radius
                while y < height - radius {
                    let row = y * width
                    let orow = (y + dy) * width
                    var x = radius
                    while x < width - radius {
                        s += abs(pixels[row + x] - other.pixels[orow + x + dx])
                        n += 1
                        x += 2
                    }
                    y += 2
                }
                let e = s / Float(max(1, n))
                // Tiny preference for no shift, so flat images do not drift.
                let penalized = e + 0.0004 * Float(abs(dx) + abs(dy))
                if penalized < best.err { best = (dx, dy, penalized) }
            }
        }
        let residual = best.err - 0.0004 * Float(abs(best.dx) + abs(best.dy))
        return (Double(best.dx), Double(best.dy), Double(residual))
    }

    func meanAbsDiff(_ other: GrayFrame) -> Double {
        guard other.pixels.count == pixels.count, !pixels.isEmpty else { return 0 }
        var s: Float = 0
        for i in pixels.indices { s += abs(pixels[i] - other.pixels[i]) }
        return Double(s) / Double(pixels.count)
    }

    /// 1 = well exposed, low when mostly black or blown out.
    var exposure: Double {
        guard !pixels.isEmpty else { return 0 }
        var sum: Float = 0
        var clipped = 0
        for p in pixels {
            sum += p
            if p > 0.97 || p < 0.03 { clipped += 1 }
        }
        let mean = Double(sum) / Double(pixels.count)
        let frac = Double(clipped) / Double(pixels.count)
        return max(0, 1 - 2 * abs(mean - 0.47)) * (1 - frac)
    }

    /// Variance of the Laplacian, mapped to 0...1.
    var sharpness: Double {
        guard width > 2, height > 2 else { return 0 }
        var values: [Float] = []
        values.reserveCapacity((width - 2) * (height - 2))
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                values.append(4 * pixels[i] - pixels[i - 1] - pixels[i + 1] - pixels[i - width] - pixels[i + width])
            }
        }
        let mean = values.reduce(0, +) / Float(values.count)
        let v = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(values.count)
        return min(1, log10(1 + Double(v) * 2000) / log10(41))
    }
}

public enum Thumbnailer {
    public static func image(url: URL, at seconds: Double, maxSize: CGSize = CGSize(width: 240, height: 240)) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        let tol = CMTime(value: 1, timescale: 10)
        generator.requestedTimeToleranceBefore = tol
        generator.requestedTimeToleranceAfter = tol
        return try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }
}
