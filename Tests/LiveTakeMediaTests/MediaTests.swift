import AVFoundation
import XCTest
import LiveTakeCore
@testable import LiveTakeMedia

final class MediaTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("livetake-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testMusicIsReadAndBeatTracked() async throws {
        let url = dir.appendingPathComponent("beat.wav")
        try SyntheticMedia.writeTestTrack(to: url, bpm: 118, seconds: 30)
        let (music, samples) = try await AudioLoader.analyzeMusic(url: url)
        XCTAssertEqual(Double(samples.count) / BeatAnalyzer.preferredSampleRate, 30, accuracy: 0.2)
        XCTAssertEqual(music.bpm, 118, accuracy: 3)
    }

    func testClipAnalysisSeesMotionAndShakyEdges() async throws {
        let url = dir.appendingPathComponent("C0001.mov")
        try await SyntheticMedia.writeClip(to: url, width: 1280, height: 720, seconds: 5, speed: 0.5)
        let a = try await ClipAnalyzer.analyze(url: url, id: "C0001")
        XCTAssertEqual(a.duration, 5, accuracy: 0.1)
        XCTAssertGreaterThan(a.samples.count, 15)
        let middle: [FrameSample] = a.samples.filter { (s: FrameSample) -> Bool in s.time > 1 && s.time < 4 }
        let motion: Double = middle.map(\.motion).reduce(0, +)
        XCTAssertGreaterThan(motion / Double(middle.count), 0.01)
        let edgeSamples: [FrameSample] = a.samples.filter { (s: FrameSample) -> Bool in s.time <= 0.25 || s.time >= 4.75 }
        let edges: Double = edgeSamples.map(\.shake).max() ?? 0
        let calm: Double = middle.map(\.shake).max() ?? 1
        XCTAssertGreaterThan(edges, calm, "shake at edges \(edges) vs middle \(calm)")
    }

    func testFillTransformCentresAndSlides() {
        let src = CGSize(width: 3840, height: 2160)
        let render = CompositionBuilder.exportSize
        let centre = CompositionBuilder.fillTransform(source: src, preferred: .identity, render: render, cropX: 0.5)
        let r = CGRect(origin: .zero, size: src).applying(centre)
        XCTAssertEqual(r.height, render.height, accuracy: 0.5)
        XCTAssertEqual(r.midX, render.width / 2, accuracy: 0.5)
        let left = CGRect(origin: .zero, size: src).applying(
            CompositionBuilder.fillTransform(source: src, preferred: .identity, render: render, cropX: 0))
        XCTAssertEqual(left.minX, 0, accuracy: 0.5)
        let right = CGRect(origin: .zero, size: src).applying(
            CompositionBuilder.fillTransform(source: src, preferred: .identity, render: render, cropX: 1))
        XCTAssertEqual(right.maxX, render.width, accuracy: 0.5)
    }

    /// Clips + track → AI edit → 1080×1920 file with the right length.
    func testEndToEndExport() async throws {
        let music = dir.appendingPathComponent("beat.wav")
        try SyntheticMedia.writeTestTrack(to: music, seconds: 40)
        var clips: [String: URL] = [:]
        var analyses: [ClipAnalysis] = []
        for i in 0..<4 {
            let id = String(format: "C%04d", i + 1)
            let url = dir.appendingPathComponent("\(id).mov")
            try await SyntheticMedia.writeClip(to: url, width: 1280, height: 720, seconds: 5 + Double(i),
                                               hue: CGFloat(i) / 4, speed: 0.2 + 0.1 * Double(i))
            clips[id] = url
            analyses.append(try await ClipAnalyzer.analyze(url: url, id: id))
        }
        let (track, _) = try await AudioLoader.analyzeMusic(url: music)
        let montage = CutPlanner.plan(music: track, clips: analyses)
        XCTAssertFalse(montage.shots.isEmpty)

        let out = dir.appendingPathComponent("out.mp4")
        try await Exporter.export(montage: montage, clips: clips, music: music, to: out)
        let asset = AVURLAsset(url: out)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, montage.totalDuration, accuracy: 0.15)
        let v = try await asset.loadTracks(withMediaType: .video).first!
        let size = try await v.load(.naturalSize)
        XCTAssertEqual(size.width, 1080)
        XCTAssertEqual(size.height, 1920)
        let a = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertFalse(a.isEmpty)
    }

    /// The whole look (S-Log2 conversion, colour, flash, zoom, fades, text) and the 4K HEVC file.
    func testExport4KHEVCWithTheLook() async throws {
        let music = dir.appendingPathComponent("beat.wav")
        try SyntheticMedia.writeTestTrack(to: music, seconds: 12)
        let url = dir.appendingPathComponent("C0001.mov")
        try await SyntheticMedia.writeClip(to: url, width: 1920, height: 1080, seconds: 4, speed: 0.3)
        let montage = Montage(shots: [
            Shot(clipID: "C0001", sourceStart: 0.5, duration: 1.0, zoom: true),
            Shot(clipID: "C0001", sourceStart: 2.0, duration: 1.0, flash: true),
        ])
        var look = ProjectLook()
        look.logProfile = .sLog2
        look.fadeIn = true
        look.fadeOut = true
        look.title = TextCard(enabled: true, line1: "Test")
        look.endCard = TextCard(enabled: true, line1: "ECS", line2: "elevencreativestudio.com")
        var c = ClipLook()
        c.exposure = 0.3
        look.clips["C0001"] = c
        let out = dir.appendingPathComponent("out4k.mp4")
        try await Exporter.export(montage: montage, clips: ["C0001": url], music: music, to: out,
                                  inputs: LookInputs(look: look), quality: .uhd4K)
        let asset = AVURLAsset(url: out)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 2.0, accuracy: 0.15)
        let v = try await asset.loadTracks(withMediaType: .video).first!
        let size = try await v.load(.naturalSize)
        XCTAssertEqual(size.width, 2160)
        XCTAssertEqual(size.height, 3840)
        let formats = try await v.load(.formatDescriptions)
        XCTAssertEqual(formats.first.map { CMFormatDescriptionGetMediaSubType($0) }, kCMVideoCodecType_HEVC)
    }

    /// 0.2.2: a colour change shows on the paused preview at once (it used to wait for the
    /// next frame played). Paused player → frame A; exposure up → repaint → a new, brighter
    /// frame at the same time.
    @MainActor
    func testPausedPreviewRepaintsWithTheNewColour() async throws {
        let url = dir.appendingPathComponent("C0001.mov")
        try await SyntheticMedia.writeClip(to: url, width: 1280, height: 720, seconds: 3, hue: 0.6, speed: 0.2)
        let montage = Montage(shots: [Shot(clipID: "C0001", sourceStart: 0.5, duration: 2.0)])
        let built = try await CompositionBuilder.build(montage: montage, clips: ["C0001": url], music: nil,
                                                       renderSize: CompositionBuilder.previewSize)
        let item = built.playerItem()
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        defer { player.replaceCurrentItem(with: nil) }

        var waited = 0
        while item.status != .readyToPlay, waited < 100 {
            try await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        try XCTSkipIf(item.status != .readyToPlay, "the player did not open the composition on this runner")
        let time = CMTime(seconds: 1.0, preferredTimescale: 600)
        _ = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        // The last frame of the old look (frames already in the pipeline are drained).
        let before = try await lastFrameLuma(output, at: time)
        try XCTSkipIf(before == nil, "this runner gives no frames to a paused player")
        let base: Double = before ?? 0

        var look = ProjectLook()
        var c = ClipLook()
        c.exposure = 1.5
        look.clips["C0001"] = c
        built.state.update(LookInputs(look: look))
        built.repaint(item)
        _ = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        // A frame with the new look must arrive (old frames still in flight may come first).
        var brightest: Double = -1
        for _ in 0..<60 {
            if output.hasNewPixelBuffer(forItemTime: time),
               let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                brightest = max(brightest, meanLuma(buffer))
                if brightest > base + 0.05 { break }
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertGreaterThan(brightest, base + 0.05, "no brighter frame after the colour change: the preview stayed frozen")
    }

    /// Mean brightness (0…1) of the last frame handed to `output` within ~1 s of the first, or nil.
    private func lastFrameLuma(_ output: AVPlayerItemVideoOutput, at time: CMTime) async throws -> Double? {
        var last: Double?
        var quiet = 0
        for _ in 0..<80 {
            if output.hasNewPixelBuffer(forItemTime: time),
               let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                last = meanLuma(buffer)
                quiet = 0
            } else if last != nil {
                quiet += 1
                if quiet >= 10 { break }
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return last
    }

    private func meanLuma(_ buffer: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0.0
        var count = 0.0
        for y in stride(from: height / 4, to: height * 3 / 4, by: 8) {
            for x in stride(from: width / 4, to: width * 3 / 4, by: 8) {
                let p = bytes + y * row + x * 4
                let b = Double(p[0])
                let g = Double(p[1])
                let r = Double(p[2])
                sum += (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
                count += 1
            }
        }
        return count > 0 ? sum / count : 0
    }
}
