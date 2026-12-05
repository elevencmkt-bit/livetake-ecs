import XCTest
@testable import LiveTakeCore

final class LookTests: XCTestCase {
    // MARK: S-Log → Rec.709

    func testSLog2And3DecodeMiddleGrey() {
        // Sony: 18% grey sits at code 347 (S-Log2) and 420 (S-Log3) of 1023.
        let slog2Grey = (347.0 - 64) / 876
        XCTAssertEqual(ColorScience.sLog2ToLinear(slog2Grey), 0.18, accuracy: 0.003)
        let slog3Grey = (420.0 - 64) / 876
        XCTAssertEqual(ColorScience.sLog3ToLinear(slog3Grey), 0.18, accuracy: 0.0005)
        for p in [LogProfile.sLog2, .sLog3] {
            for x in [0.01, 0.18, 0.9, 3.0] {
                XCTAssertEqual(ColorScience.toLinear(p, ColorScience.linearToLog(p, x)), x, accuracy: x * 0.001 + 1e-6, "\(p) \(x)")
            }
        }
    }

    func testConversionKeepsGreyNeutralAndAt41Percent() {
        for p in [LogProfile.sLog2, .sLog3] {
            let v = ColorScience.linearToLog(p, 0.18)
            let out = ColorScience.convert([v, v, v], from: p)
            XCTAssertEqual(out[0], 0.409, accuracy: 0.01, "\(p)")
            XCTAssertEqual(out[0], out[1], accuracy: 0.002)
            XCTAssertEqual(out[1], out[2], accuracy: 0.002)
            // Black stays black, the brightest log value lands just under white.
            XCTAssertLessThan(ColorScience.convert([0, 0, 0], from: p)[0], 0.02)
            XCTAssertGreaterThan(ColorScience.convert([1, 1, 1], from: p)[0], 0.95)
        }
    }

    func testConversionIsMonotonic() {
        for p in [LogProfile.sLog2, .sLog3] {
            var last = -1.0
            for i in 0...100 {
                let v = Double(i) / 100
                let o = ColorScience.convert([v, v, v], from: p)[1]
                XCTAssertGreaterThanOrEqual(o, last - 1e-9)
                last = o
            }
        }
    }

    func testGamutMatrixMapsWhiteToWhite() {
        for p in [LogProfile.sLog2, .sLog3] {
            let m = ColorScience.gamutMatrix(for: p)
            let w = ColorScience.multiply(m, [1, 1, 1])
            for c in w { XCTAssertEqual(c, 1, accuracy: 1e-6) }
            // S-Gamut is wider: its pure red is more saturated than Rec.709 red.
            let red = ColorScience.multiply(m, [1, 0, 0])
            XCTAssertGreaterThan(red[0], 1)
            XCTAssertLessThan(red[1], 0)
        }
    }

    func testConversionCubeHasTheRightShape() {
        let small = ColorScience.conversionCube(.sLog2, size: 9)
        XCTAssertEqual(small.rgba.count, 9 * 9 * 9 * 4)
        XCTAssertEqual(small.data.count, 9 * 9 * 9 * 16)
        // The app's cube (33 points) is close to the exact curve between its points.
        let cube = ColorScience.conversionCube(.sLog2)
        XCTAssertEqual(cube.size, 33)
        let grey = ColorScience.linearToLog(.sLog2, 0.18)
        XCTAssertEqual(cube.lookup(grey, grey, grey)[0], 0.409, accuracy: 0.015)
    }

    func testMetadataDetection() {
        let xml = #"<NonRealTimeMeta><AcquisitionRecord><Group name="CameraUnitMetadataSet"><Item name="CaptureGammaEquation" value="s-log2"/></Group></AcquisitionRecord></NonRealTimeMeta>"#
        XCTAssertEqual(LogProfile.detect(inMetadataText: xml), .sLog2)
        XCTAssertEqual(LogProfile.detect(inMetadataText: xml.replacingOccurrences(of: "s-log2", with: "s-log3-cine")), .sLog3)
        XCTAssertNil(LogProfile.detect(inMetadataText: xml.replacingOccurrences(of: "s-log2", with: "rec709")))
        // Only the field's own value says S-Log3: a "s-log3" elsewhere in the XML doesn't.
        let gamut = xml.replacingOccurrences(of: "</Group>", with: #"<Item name="LutFile" value="s-log3-to-709"/></Group>"#)
        XCTAssertEqual(LogProfile.detect(inMetadataText: gamut), .sLog2)
        // S-Log without the field: not certain which one, so S-Log2 (what the A7 III is set to).
        XCTAssertEqual(LogProfile.detect(inMetadataText: "<Meta>picture profile s-log3</Meta>"), .sLog2)
        XCTAssertNil(LogProfile.detect(inMetadataText: "<Meta>standard</Meta>"))
        XCTAssertEqual(LogProfile.profile(ofGammaValue: "S-Log3-Cine"), .sLog3)
        XCTAssertEqual(LogProfile.profile(ofGammaValue: "s-log2"), .sLog2)
        XCTAssertNil(LogProfile.profile(ofGammaValue: "rec709-xvycc"))
    }

    // MARK: .cube

    func testCubeParserReadsAndLooksUp() throws {
        var text = "# comment\nTITLE \"Swap\"\nLUT_3D_SIZE 2\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n"
        // Swaps red and blue.
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { text += "\(b) \(g) \(r)\n" } } }
        let lut = try CubeLUTParser.parse(text)
        XCTAssertEqual(lut.title, "Swap")
        XCTAssertEqual(lut.size, 2)
        let o = lut.lookup(0.8, 0.5, 0.1)
        XCTAssertEqual(o[0], 0.1, accuracy: 1e-5)
        XCTAssertEqual(o[1], 0.5, accuracy: 1e-5)
        XCTAssertEqual(o[2], 0.8, accuracy: 1e-5)
    }

    func testCubeParserErrors() {
        XCTAssertThrowsError(try CubeLUTParser.parse("LUT_1D_SIZE 1024\n0 0 0\n")) { XCTAssertEqual($0 as? CubeLUTError, .oneDimensional) }
        XCTAssertThrowsError(try CubeLUTParser.parse("LUT_3D_SIZE 2\n0 0 0\n1 1 1\n")) {
            XCTAssertEqual($0 as? CubeLUTError, .wrongCount(expected: 8, found: 2))
        }
        XCTAssertThrowsError(try CubeLUTParser.parse("hello")) { XCTAssertEqual($0 as? CubeLUTError, .notCube) }
    }

    func testBigCubeIsResampledTo33() throws {
        var text = "LUT_3D_SIZE 65\n"
        text.reserveCapacity(65 * 65 * 65 * 30)
        for b in 0..<65 { for g in 0..<65 { for r in 0..<65 {
            text += "\(Double(r) / 64) \(Double(g) / 64) \(Double(b) / 64)\n"
        } } }
        let lut = try CubeLUTParser.parse(text)
        XCTAssertEqual(lut.size, 33)
        let o = lut.lookup(0.3, 0.6, 0.9)
        XCTAssertEqual(o[0], 0.3, accuracy: 1e-4)
        XCTAssertEqual(o[2], 0.9, accuracy: 1e-4)
    }

    // MARK: Effects

    func testFlashPeaksOnTheCut() {
        let cuts = [2.0]
        XCTAssertEqual(Effects.flash(at: 2.0, cuts: cuts), Effects.flashPeak, accuracy: 1e-9)
        XCTAssertGreaterThan(Effects.flash(at: 2.05, cuts: cuts), Effects.flash(at: 2.2, cuts: cuts))
        XCTAssertGreaterThan(Effects.flash(at: 1.98, cuts: cuts), 0)
        XCTAssertEqual(Effects.flash(at: 1.5, cuts: cuts), 0)
        XCTAssertEqual(Effects.flash(at: 2.5, cuts: cuts), 0)
    }

    func testFades() {
        XCTAssertEqual(Effects.fade(at: 0, total: 10, fadeIn: true, fadeOut: false), 0)
        XCTAssertEqual(Effects.fade(at: 0, total: 10, fadeIn: false, fadeOut: false), 1)
        XCTAssertEqual(Effects.fade(at: 5, total: 10, fadeIn: true, fadeOut: true), 1)
        XCTAssertEqual(Effects.fade(at: 10, total: 10, fadeIn: false, fadeOut: true), 0)
        XCTAssertLessThan(Effects.fade(at: 9.6, total: 10, fadeIn: false, fadeOut: true), 1)
    }

    func testDynamicZoomOpensToTheWholeFrame() {
        XCTAssertEqual(Effects.zoomScale(progress: 0, amount: 0.08), 1.08, accuracy: 1e-9)
        XCTAssertEqual(Effects.zoomScale(progress: 1, amount: 0.08), 1, accuracy: 1e-9)
        XCTAssertGreaterThan(Effects.zoomScale(progress: 0.3, amount: 0.08), Effects.zoomScale(progress: 0.6, amount: 0.08))
    }

    func testTextIsOffByDefault() {
        let look = ProjectLook()
        XCTAssertFalse(look.title.isVisible)
        XCTAssertFalse(look.endCard.isVisible)
        XCTAssertFalse(TextCard(enabled: true, line1: "  ", line2: "").isVisible)
        XCTAssertTrue(TextCard(enabled: true, line1: "Ferrari").isVisible)
        XCTAssertEqual(look.sharpen, 0.25)
        XCTAssertEqual(look.exportQuality, .hd1080)
    }

    func testExportEstimate() {
        // 30 s at 16 Mb/s + audio ≈ 61 MB; 4K HEVC 28 Mb/s ≈ 106 MB.
        XCTAssertEqual(ExportQuality.hd1080.estimatedBytes(seconds: 30) / 1e6, 61.3, accuracy: 1)
        XCTAssertEqual(ExportQuality.uhd4K.estimatedBytes(seconds: 30) / 1e6, 106.8, accuracy: 1.5)
    }

    // MARK: Projects

    func testProjectRoundTrip() throws {
        var f = ProjectFile(name: "Ferrari", created: Date(timeIntervalSince1970: 1_765_000_000))
        f.clips = [ProjectFile.Clip(id: "C0001", path: "/Volumes/T7/C0001.MP4",
                                    analysis: ClipAnalysis(id: "C0001", fileName: "C0001.MP4", duration: 5, samples: []),
                                    logHint: .sLog2)]
        f.musicPath = "/Music/track.m4a"
        f.montage = Montage(shots: [Shot(clipID: "C0001", sourceStart: 1, duration: 2, flash: true, zoom: true)], musicStart: 0.5)
        var c = ClipLook()
        c.exposure = 0.5
        c.lutID = "Warm.cube"
        f.look.clips["C0001"] = c
        f.look.logProfile = .sLog2
        f.look.endCard = TextCard(enabled: true, line1: "ECS")
        let data = try ProjectFile.encoder().encode(f)
        let back = try ProjectFile.decoder().decode(ProjectFile.self, from: data)
        XCTAssertEqual(back, f)
    }

    func testOldShotsAndLooksDecodeWithDefaults() throws {
        let shot = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","clipID":"C1","sourceStart":1,"duration":2,"cropX":0.5,"beatCount":4}"#
        let s = try JSONDecoder().decode(Shot.self, from: Data(shot.utf8))
        XCTAssertFalse(s.flash)
        XCTAssertFalse(s.zoom)
        let look = try JSONDecoder().decode(ProjectLook.self, from: Data(#"{"fadeIn":true}"#.utf8))
        XCTAssertTrue(look.fadeIn)
        XCTAssertEqual(look.sharpen, 0.25)
        XCTAssertEqual(look.logProfile, .none)
    }

    func testEffectEditsAndCopyLook() {
        var m = Montage(shots: [Shot(clipID: "A", sourceStart: 0, duration: 1), Shot(clipID: "B", sourceStart: 0, duration: 1)])
        TimelineEdit.setFlash(&m, at: 1, true)
        XCTAssertEqual(m.shots.map(\.flash), [false, true])
        TimelineEdit.setZoom(&m, at: nil, true)
        XCTAssertEqual(m.shots.map(\.zoom), [true, true])
        var a = ClipLook()
        a.exposure = 1
        var b = ClipLook()
        b.convert = false
        let copied = a.colourOnly(onto: b)
        XCTAssertEqual(copied.exposure, 1)
        XCTAssertFalse(copied.convert)
    }
}
