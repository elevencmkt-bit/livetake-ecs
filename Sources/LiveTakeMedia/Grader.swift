import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import LiveTakeCore

/// One shot as the renderer needs it: where it sits in the video and how its source is oriented.
public struct PlannedShot: Sendable {
    public var start: Double
    public var duration: Double
    public var clipID: String
    public var cropX: Double
    public var zoom: Bool
    public var flash: Bool
    public var naturalSize: CGSize
    public var transform: CGAffineTransform

    public init(start: Double, duration: Double, clipID: String, cropX: Double, zoom: Bool, flash: Bool,
                naturalSize: CGSize, transform: CGAffineTransform) {
        self.start = start
        self.duration = duration
        self.clipID = clipID
        self.cropX = cropX
        self.zoom = zoom
        self.flash = flash
        self.naturalSize = naturalSize
        self.transform = transform
    }
}

/// The timing of the edit, fixed for one composition.
public struct RenderPlan: Sendable {
    public var shots: [PlannedShot]
    public var total: Double
    public var renderSize: CGSize
    public var flashCuts: [Double]
    /// Colour comparison: two full 9:16 frames side by side, BEFORE (framing only) on the
    /// left and AFTER (conversion, light and colour, LUT, sharpness) on the right, same frame.
    /// `renderSize` stays the size of one frame; the composition is `outputSize`.
    public var sideBySide: Bool

    public init(shots: [PlannedShot], renderSize: CGSize, sideBySide: Bool = false) {
        self.shots = shots
        self.renderSize = renderSize
        self.sideBySide = sideBySide
        total = shots.last.map { $0.start + $0.duration } ?? 0
        flashCuts = shots.filter(\.flash).map(\.start)
    }

    /// Space between the two frames of the comparison.
    public static func sideBySideGap(for frame: CGSize) -> CGFloat { (frame.width / 24).rounded() }

    /// Size of what the renderer outputs: one frame, or two side by side.
    public var outputSize: CGSize {
        guard sideBySide else { return renderSize }
        let gap = Self.sideBySideGap(for: renderSize)
        return CGSize(width: renderSize.width * 2 + gap, height: renderSize.height)
    }

    public func shot(at t: Double) -> PlannedShot? {
        guard !shots.isEmpty else { return nil }
        for s in shots where t < s.start + s.duration - 1e-6 { return s }
        return shots.last
    }
}

/// What changes without rebuilding the composition: the look and the LUTs.
public struct LookInputs: @unchecked Sendable {
    public var look: ProjectLook
    public var luts: [String: CubeLUT]
    /// Pre-rendered text at the render size.
    public var titleImage: CGImage?
    public var endCardImage: CGImage?

    public init(look: ProjectLook = ProjectLook(), luts: [String: CubeLUT] = [:],
                titleImage: CGImage? = nil, endCardImage: CGImage? = nil) {
        self.look = look
        self.luts = luts
        self.titleImage = titleImage
        self.endCardImage = endCardImage
    }
}

/// Shared between the editor and the frame renderer. Changing the look here shows on the
/// next frame without rebuilding anything, which keeps the preview instant.
public final class RenderState: @unchecked Sendable {
    private let lock = NSLock()
    private var _plan: RenderPlan
    private var _inputs: LookInputs
    private var textKey: (TextCard, TextCard)?

    public init(plan: RenderPlan, inputs: LookInputs) {
        _plan = plan
        _inputs = inputs
        renderText()
    }

    public var plan: RenderPlan { lock.lock(); defer { lock.unlock() }; return _plan }
    public var inputs: LookInputs { lock.lock(); defer { lock.unlock() }; return _inputs }

    public func update(_ inputs: LookInputs) {
        lock.lock()
        let keepText = textKey.map { $0.0 == inputs.look.title && $0.1 == inputs.look.endCard } ?? false
        var next = inputs
        if keepText {
            next.titleImage = _inputs.titleImage
            next.endCardImage = _inputs.endCardImage
        }
        _inputs = next
        lock.unlock()
        if !keepText { renderText() }
    }

    private func renderText() {
        lock.lock()
        let look = _inputs.look
        let size = _plan.renderSize
        lock.unlock()
        let title = look.title.isVisible ? TextRenderer.title(look.title, size: size) : nil
        let end = look.endCard.isVisible ? TextRenderer.endCard(look.endCard, size: size) : nil
        lock.lock()
        _inputs.titleImage = title
        _inputs.endCardImage = end
        textKey = (look.title, look.endCard)
        lock.unlock()
    }
}

/// Every frame goes through here (preview and export):
/// framing 9:16 + Dynamic Zoom → S-Log conversion → light and colour → creative LUT →
/// sharpening → fades / flash → title and end card.
///
/// Colour runs on the camera's encoded values without colour management, the way a grading
/// app treats Rec.709 video, so LUTs made for Rec.709 (and Sony's log curves) apply exactly.
public enum Grader {
    public static let context: CIContext = CIContext(options: [
        .workingColorSpace: NSNull(),
        .outputColorSpace: NSNull(),
        .workingFormat: NSNumber(value: CIFormat.RGBAh.rawValue),
        .cacheIntermediates: false,
    ])

    static let conversionCubes: [LogProfile: CubeLUT] = [
        .sLog2: ColorScience.conversionCube(.sLog2),
        .sLog3: ColorScience.conversionCube(.sLog3),
    ]
    private static let cubeDataCache = CubeDataCache()

    /// One frame of the video at composition time `t`.
    public static func render(source: CIImage, time t: Double, plan: RenderPlan, inputs: LookInputs) -> CIImage {
        let size = plan.renderSize
        let rect = CGRect(origin: .zero, size: size)
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: rect)
        guard let shot = plan.shot(at: t) else { return black }

        // Framing
        let zoom = shot.zoom
            ? Effects.zoomScale(progress: (t - shot.start) / max(0.001, shot.duration), amount: inputs.look.zoomAmount)
            : 1
        let framed = frame(source, natural: shot.naturalSize, transform: shot.transform, render: size,
                           cropX: shot.cropX, zoom: zoom).composited(over: black).cropped(to: rect)

        // Colour
        var image = grade(framed, clipID: shot.clipID, inputs: inputs)
        image = sharpen(image, amount: inputs.look.sharpen, renderHeight: size.height)
        if plan.sideBySide {
            // Colour check: no fades, flash or text, so both sides show the picture itself.
            return sideBySide(before: framed, after: image.cropped(to: rect), frame: size)
        }

        // Effects
        let look = inputs.look
        let fade = Effects.fade(at: t, total: plan.total, fadeIn: look.fadeIn, fadeOut: look.fadeOut)
        let flash = Effects.flash(at: t, cuts: plan.flashCuts)
        let endOpacity = inputs.endCardImage != nil ? Effects.endCardOpacity(at: t, total: plan.total) : 0
        if endOpacity > 0 { image = scale(image, by: 1 - 0.62 * endOpacity, lift: 0) }
        if flash > 0 { image = scale(image, by: 1 - flash, lift: flash) }

        // Text
        if let title = inputs.titleImage {
            let a = Effects.titleOpacity(at: t, total: plan.total)
            if a > 0 { image = overlay(title, opacity: a, over: image) }
        }
        if let end = inputs.endCardImage, endOpacity > 0 {
            image = overlay(end, opacity: endOpacity, over: image)
        }
        if fade < 1 { image = scale(image, by: fade, lift: 0) }
        return image.cropped(to: rect)
    }

    /// BEFORE on the left, AFTER on the right, a dark gap between them.
    public static func sideBySide(before: CIImage, after: CIImage, frame size: CGSize) -> CIImage {
        let gap = RenderPlan.sideBySideGap(for: size)
        let full = CGRect(x: 0, y: 0, width: size.width * 2 + gap, height: size.height)
        let background = CIImage(color: CIColor(red: 0.06, green: 0.06, blue: 0.07)).cropped(to: full)
        let right = after.transformed(by: CGAffineTransform(translationX: size.width + gap, y: 0))
        return right.composited(over: before.composited(over: background)).cropped(to: full)
    }

    // MARK: Framing

    /// Puts the source upright, fills the 9:16 frame (cropX slides the window left/right)
    /// and applies the Dynamic Zoom around the centre.
    public static func frame(_ source: CIImage, natural: CGSize, transform: CGAffineTransform, render: CGSize,
                             cropX: Double, zoom: Double) -> CIImage {
        var img = source.transformed(by: CGAffineTransform(translationX: -source.extent.minX, y: -source.extent.minY))
        if !transform.isIdentity, abs(img.extent.width - natural.width) < 1, abs(img.extent.height - natural.height) < 1 {
            img = img.oriented(orientation(of: transform))
            img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        }
        let w = img.extent.width, h = img.extent.height
        guard w > 0, h > 0, w.isFinite, h.isFinite else { return img }
        let s = max(render.width / w, render.height / h)
        let tx = -(w * s - render.width) * CGFloat(min(1, max(0, cropX)))
        let ty = -(h * s - render.height) / 2
        var t = CGAffineTransform(scaleX: s, y: s).concatenating(CGAffineTransform(translationX: tx, y: ty))
        if zoom > 1.0001 {
            let cx = render.width / 2, cy = render.height / 2
            t = t.concatenating(CGAffineTransform(translationX: -cx, y: -cy))
                .concatenating(CGAffineTransform(scaleX: CGFloat(zoom), y: CGFloat(zoom)))
                .concatenating(CGAffineTransform(translationX: cx, y: cy))
        }
        return img.samplingLinear().transformed(by: t)
    }

    static func orientation(of t: CGAffineTransform) -> CGImagePropertyOrientation {
        if abs(t.b - 1) < 0.01, abs(t.c + 1) < 0.01 { return .right }  // 90°
        if abs(t.b + 1) < 0.01, abs(t.c - 1) < 0.01 { return .left }   // 270°
        if abs(t.a + 1) < 0.01, abs(t.d + 1) < 0.01 { return .down }   // 180°
        return .up
    }

    // MARK: Colour

    /// Conversion → light and colour → creative LUT, for one clip.
    public static func grade(_ input: CIImage, clipID: String, inputs: LookInputs) -> CIImage {
        let look = inputs.look
        let clip = look.clip(clipID)
        var img = input
        if look.converts(clipID), let cube = conversionCubes[look.logProfile] {
            img = applyCube(img, cube, key: "conv-\(look.logProfile.rawValue)")
        }
        img = adjust(img, clip)
        if let id = clip.lutID, let lut = inputs.luts[id], clip.lutAmount > 0.001 {
            let graded = applyCube(img, lut, key: "lut-\(id)")
            img = clip.lutAmount >= 0.999 ? graded : mix(img, graded, amount: clip.lutAmount)
        }
        return img
    }

    /// Exposure, temperature and tint as channel gains; highlights and shadows as a tone curve;
    /// contrast and saturation with Core Image's colour controls.
    public static func adjust(_ input: CIImage, _ c: ClipLook) -> CIImage {
        guard c.hasAdjustments else { return input }
        var img = input
        let gain = pow(2, c.exposure / 2.2) // exposure in stops, on gamma-encoded values
        let r = gain * (1 + 0.12 * c.temperature) * (1 + 0.03 * c.tint)
        let g = gain * (1 - 0.07 * c.tint)
        let b = gain * (1 - 0.12 * c.temperature) * (1 + 0.03 * c.tint)
        if abs(r - 1) > 1e-6 || abs(g - 1) > 1e-6 || abs(b - 1) > 1e-6 {
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: CGFloat(r), y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: CGFloat(g), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(b), w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            ])
        }
        if c.highlights != 0 || c.shadows != 0 {
            let sh = CGFloat(c.shadows), hl = CGFloat(c.highlights)
            img = img.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0),
                "inputPoint1": CIVector(x: 0.25, y: 0.25 + 0.10 * sh),
                "inputPoint2": CIVector(x: 0.5, y: 0.5 + 0.03 * (sh + hl)),
                "inputPoint3": CIVector(x: 0.75, y: 0.75 + 0.10 * hl),
                "inputPoint4": CIVector(x: 1, y: 1),
            ])
        }
        if c.contrast != 0 || c.saturation != 0 {
            img = img.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1 + 0.6 * c.contrast,
                kCIInputSaturationKey: 1 + c.saturation,
                kCIInputBrightnessKey: 0,
            ])
        }
        return img.applyingFilter("CIColorClamp")
    }

    static func applyCube(_ img: CIImage, _ lut: CubeLUT, key: String) -> CIImage {
        var input = img
        if !lut.hasDefaultDomain {
            // Domain → 0…1 per channel: v × k + o (explicit types keep the type checker fast).
            var k: [CGFloat] = [1, 1, 1]
            var o: [CGFloat] = [0, 0, 0]
            for i in 0..<3 {
                let lo: Double = lut.domainMin[i]
                let width: Double = max(1e-9, lut.domainMax[i] - lo)
                k[i] = CGFloat(1 / width)
                o[i] = CGFloat(-lo / width)
            }
            let parameters: [String: Any] = [
                "inputRVector": CIVector(x: k[0], y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: k[1], z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: k[2], w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: o[0], y: o[1], z: o[2], w: 0),
            ]
            input = input.applyingFilter("CIColorMatrix", parameters: parameters)
        }
        return input.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": lut.size,
            "inputCubeData": cubeDataCache.data(for: key, lut: lut),
        ])
    }

    static func mix(_ a: CIImage, _ b: CIImage, amount: Double) -> CIImage {
        let f = CIFilter(name: "CIDissolveTransition", parameters: [
            kCIInputImageKey: a,
            kCIInputTargetImageKey: b,
            kCIInputTimeKey: NSNumber(value: amount),
        ])
        return f?.outputImage ?? b
    }

    /// Output sharpening; `amount` 0…1 ("a little" = 0.25). Scaled to the output size so
    /// the preview and the 1080 / 4K files look alike.
    public static func sharpen(_ img: CIImage, amount: Double, renderHeight: CGFloat) -> CIImage {
        guard amount > 0.001 else { return img }
        let scale = renderHeight / 1920
        return img.applyingFilter("CISharpenLuminance", parameters: [
            "inputSharpness": 1.6 * amount,
            "inputRadius": 1.7 * scale,
        ])
    }

    /// rgb × k + lift (fade to black, flash to white, dimming).
    static func scale(_ img: CIImage, by k: Double, lift: Double) -> CIImage {
        let v = CGFloat(max(0, k)), l = CGFloat(lift)
        return img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: v, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: v, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: v, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: l, y: l, z: l, w: 0),
        ])
    }

    static func overlay(_ cg: CGImage, opacity: Double, over image: CIImage) -> CIImage {
        let a = CGFloat(min(1, max(0, opacity)))
        // Premultiplied: scale every channel.
        let text = CIImage(cgImage: cg, options: [.colorSpace: NSNull()]).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: a, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: a, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: a, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: a),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
        ])
        return text.composited(over: image)
    }

    // MARK: Stills (filter thumbnails, screenshots)

    /// A still through the same chain: used for the LUT thumbnails and the CI screenshots.
    public static func renderStill(_ cg: CGImage, clipID: String, inputs: LookInputs, renderSize: CGSize,
                                   cropX: Double = 0.5, zoom: Double = 1, time: Double? = nil, plan: RenderPlan? = nil) -> CGImage? {
        let src = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
        let out: CIImage
        if let time, let plan {
            out = render(source: src, time: time, plan: plan, inputs: inputs)
        } else {
            let rect = CGRect(origin: .zero, size: renderSize)
            let framed = frame(src, natural: CGSize(width: cg.width, height: cg.height), transform: .identity,
                               render: renderSize, cropX: cropX, zoom: zoom).cropped(to: rect)
            out = sharpen(grade(framed, clipID: clipID, inputs: inputs), amount: inputs.look.sharpen,
                          renderHeight: renderSize.height).cropped(to: rect)
        }
        let outSize = plan?.outputSize ?? renderSize
        return context.createCGImage(out, from: CGRect(origin: .zero, size: outSize), format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Reads one pixel (tests).
    public static func pixel(_ image: CIImage, at p: CGPoint) -> [Float] {
        var px = [Float](repeating: 0, count: 4)
        px.withUnsafeMutableBytes { raw in
            context.render(image, toBitmap: raw.baseAddress!, rowBytes: 16,
                           bounds: CGRect(x: p.x, y: p.y, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        }
        return px
    }
}

/// Cube bytes are built once per LUT and reused for every frame.
final class CubeDataCache: @unchecked Sendable {
    private let lock = NSLock()
    private var store: [String: (Int, Data)] = [:]

    func data(for key: String, lut: CubeLUT) -> Data {
        lock.lock(); defer { lock.unlock() }
        let k = "\(key)#\(lut.size)#\(lut.title)#\(lut.rgba.count)"
        if let e = store[k] { return e.1 }
        let d = lut.data
        store[k] = (lut.size, d)
        return d
    }
}
