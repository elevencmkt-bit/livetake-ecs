import AVFoundation
import CoreImage
import XCTest
import LiveTakeCore
@testable import LiveTakeMedia

final class GraderTests: XCTestCase {
    let size = CGSize(width: 90, height: 160)

    func flat(_ r: Double, _ g: Double, _ b: Double) -> CIImage {
        CIImage(color: CIColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b)))
            .cropped(to: CGRect(x: 0, y: 0, width: 320, height: 180))
    }

    func plan(flash: Bool = false, zoom: Bool = false, duration: Double = 2) -> RenderPlan {
        RenderPlan(shots: [
            PlannedShot(start: 0, duration: duration, clipID: "A", cropX: 0.5, zoom: zoom, flash: false,
                        naturalSize: CGSize(width: 320, height: 180), transform: .identity),
            PlannedShot(start: duration, duration: duration, clipID: "A", cropX: 0.5, zoom: zoom, flash: flash,
                        naturalSize: CGSize(width: 320, height: 180), transform: .identity),
        ], renderSize: size)
    }

    func centre(_ img: CIImage) -> [Float] { Grader.pixel(img, at: CGPoint(x: 45, y: 80)) }

    func testUntouchedLookKeepsTheColour() {
        var look = ProjectLook()
        look.sharpen = 0
        let out = Grader.render(source: flat(0.3, 0.5, 0.7), time: 1, plan: plan(), inputs: LookInputs(look: look))
        XCTAssertEqual(out.extent, CGRect(origin: .zero, size: size))
        let p = centre(out)
        XCTAssertEqual(p[0], 0.3, accuracy: 0.01)
        XCTAssertEqual(p[1], 0.5, accuracy: 0.01)
        XCTAssertEqual(p[2], 0.7, accuracy: 0.01)
    }

    func testSLog2GreyBecomesRec709Grey() {
        var look = ProjectLook()
        look.sharpen = 0
        look.logProfile = .sLog2
        let v = ColorScience.linearToLog(.sLog2, 0.18)
        let p = centre(Grader.render(source: flat(v, v, v), time: 1, plan: plan(), inputs: LookInputs(look: look)))
        XCTAssertEqual(Double(p[0]), 0.409, accuracy: 0.03)
        XCTAssertEqual(p[0], p[2], accuracy: 0.01)
        // Switched off for this clip: untouched.
        var off = ClipLook()
        off.convert = false
        look.clips["A"] = off
        let q = centre(Grader.render(source: flat(v, v, v), time: 1, plan: plan(), inputs: LookInputs(look: look)))
        XCTAssertEqual(Double(q[0]), v, accuracy: 0.01)
    }

    func testAdjustmentsGoTheRightWay() {
        var look = ProjectLook()
        look.sharpen = 0
        var c = ClipLook()
        c.exposure = 1
        look.clips["A"] = c
        let brighter = centre(Grader.render(source: flat(0.4, 0.4, 0.4), time: 1, plan: plan(), inputs: LookInputs(look: look)))
        XCTAssertGreaterThan(brighter[1], 0.5)
        c = ClipLook()
        c.temperature = 1
        look.clips["A"] = c
        let warm = centre(Grader.render(source: flat(0.5, 0.5, 0.5), time: 1, plan: plan(), inputs: LookInputs(look: look)))
        XCTAssertGreaterThan(warm[0], warm[2] + 0.05)
        c = ClipLook()
        c.saturation = -1
        look.clips["A"] = c
        let grey = centre(Grader.render(source: flat(0.8, 0.3, 0.2), time: 1, plan: plan(), inputs: LookInputs(look: look)))
        XCTAssertEqual(grey[0], grey[2], accuracy: 0.02)
    }

    func testLUTAndIntensity() throws {
        var text = "LUT_3D_SIZE 2\n"
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { text += "\(b) \(g) \(r)\n" } } } // swap red / blue
        let lut = try CubeLUTParser.parse(text)
        var look = ProjectLook()
        look.sharpen = 0
        var c = ClipLook()
        c.lutID = "swap"
        look.clips["A"] = c
        let full = centre(Grader.render(source: flat(0.8, 0.5, 0.2), time: 1, plan: plan(), inputs: LookInputs(look: look, luts: ["swap": lut])))
        XCTAssertEqual(full[0], 0.2, accuracy: 0.02)
        XCTAssertEqual(full[2], 0.8, accuracy: 0.02)
        c.lutAmount = 0.5
        look.clips["A"] = c
        let half = centre(Grader.render(source: flat(0.8, 0.5, 0.2), time: 1, plan: plan(), inputs: LookInputs(look: look, luts: ["swap": lut])))
        XCTAssertEqual(half[0], 0.5, accuracy: 0.03)
    }

    func testFlashFadeAndCompare() {
        var look = ProjectLook()
        look.sharpen = 0
        let p = plan(flash: true)
        let atCut = centre(Grader.render(source: flat(0.2, 0.2, 0.2), time: 2.0, plan: p, inputs: LookInputs(look: look)))
        XCTAssertGreaterThan(atCut[0], 0.8)
        look.fadeIn = true
        let first = centre(Grader.render(source: flat(0.6, 0.6, 0.6), time: 0, plan: p, inputs: LookInputs(look: look)))
        XCTAssertLessThan(first[0], 0.02)
    }

    func testSideBySideShowsTheSameFrameBeforeAndAfter() {
        var look = ProjectLook()
        look.fadeIn = true          // ignored in the comparison: both sides show the picture
        look.title = TextCard(enabled: true, line1: "Title", line2: "")
        var c = ClipLook()
        c.exposure = 2
        look.clips["A"] = c
        var p = plan(flash: true)
        p.sideBySide = true
        let gap = RenderPlan.sideBySideGap(for: size)
        XCTAssertEqual(p.outputSize, CGSize(width: size.width * 2 + gap, height: size.height))
        let img = Grader.render(source: flat(0.3, 0.3, 0.3), time: 0, plan: p, inputs: LookInputs(look: look))
        XCTAssertEqual(img.extent, CGRect(origin: .zero, size: p.outputSize))
        let before = Grader.pixel(img, at: CGPoint(x: 45, y: 80))
        let after = Grader.pixel(img, at: CGPoint(x: size.width + gap + 45, y: 80))
        XCTAssertEqual(before[0], 0.3, accuracy: 0.01)
        XCTAssertGreaterThan(after[0], 0.45)
        // Flash at the cut is not drawn in the comparison either.
        let atCut = Grader.pixel(Grader.render(source: flat(0.3, 0.3, 0.3), time: 2.0, plan: p,
                                               inputs: LookInputs(look: look)), at: CGPoint(x: 45, y: 80))
        XCTAssertEqual(atCut[0], 0.3, accuracy: 0.01)
    }

    func testFramingFillsAndZoomStaysInside() {
        let src = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 3840, height: 2160))
        let render = CGSize(width: 1080, height: 1920)
        let framed = Grader.frame(src, natural: CGSize(width: 3840, height: 2160), transform: .identity, render: render, cropX: 0.5, zoom: 1)
        XCTAssertEqual(framed.extent.height, 1920, accuracy: 1)
        XCTAssertEqual(framed.extent.midX, 540, accuracy: 1)
        let zoomed = Grader.frame(src, natural: CGSize(width: 3840, height: 2160), transform: .identity, render: render, cropX: 0, zoom: 1.08)
        XCTAssertLessThanOrEqual(zoomed.extent.minX, 0)
        XCTAssertLessThanOrEqual(zoomed.extent.minY, 0)
        XCTAssertGreaterThanOrEqual(zoomed.extent.maxY, 1920)
    }

    func testTextIsDrawn() {
        let img = TextRenderer.title(TextCard(enabled: true, line1: "Ferrari", line2: "Orlando"), size: CGSize(width: 540, height: 960))
        XCTAssertNotNil(img)
        XCTAssertNotNil(TextRenderer.endCard(TextCard(enabled: true, line1: "ECS"), size: CGSize(width: 540, height: 960)))
    }

    func testLogDetectorReadsTheSidecar() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lt-log-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = dir.appendingPathComponent("C0007.MP4")
        try Data(repeating: 0, count: 1000).write(to: clip)
        XCTAssertNil(LogDetector.detect(url: clip))
        try #"<NonRealTimeMeta><Item name="CaptureGammaEquation" value="s-log2"/></NonRealTimeMeta>"#
            .write(to: dir.appendingPathComponent("C0007M01.XML"), atomically: true, encoding: .utf8)
        XCTAssertEqual(LogDetector.detect(url: clip), .sLog2)
    }

    func testLUTLibraryImports() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lt-lut-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = LUTLibrary(folder: dir.appendingPathComponent("lib"))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let src = dir.appendingPathComponent("Warm.cube")
        var text = "LUT_3D_SIZE 2\n"
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { text += "\(r) \(g) \(b)\n" } } }
        try text.write(to: src, atomically: true, encoding: .utf8)
        let id = try lib.importLUT(from: src)
        XCTAssertEqual(id, "Warm.cube")
        XCTAssertEqual(lib.entries().map(\.title), ["Warm"])
        let bad = dir.appendingPathComponent("Bad.cube")
        try "LUT_1D_SIZE 4\n0 0 0\n".write(to: bad, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try lib.importLUT(from: bad))
    }
}
