import CoreGraphics
import CoreText
import Foundation
import LiveTakeCore

/// Title and end card drawn once at the output size (transparent images laid over the video).
public enum TextRenderer {
    /// Title: big, upper case, centred, with a soft shadow so it reads on any shot.
    public static func title(_ card: TextCard, size: CGSize) -> CGImage? {
        draw(size: size) { ctx in
            let w = size.width, h = size.height
            var lines: [(String, CTFont, CGColor)] = []
            let main = card.line1.trimmingCharacters(in: .whitespaces)
            let sub = card.line2.trimmingCharacters(in: .whitespaces)
            if !main.isEmpty { lines.append((main.uppercased(), font(h * 0.058, bold: true), white)) }
            if !sub.isEmpty { lines.append((sub, font(h * 0.024, bold: false), white)) }
            ctx.setShadow(offset: .zero, blur: h * 0.012, color: CGColor(gray: 0, alpha: 0.75))
            drawLines(lines, in: ctx, width: w, centerY: h * 0.56, gap: h * 0.012)
        }
    }

    /// End card: centred text with the ECS yellow bar above it (the video is dimmed behind).
    public static func endCard(_ card: TextCard, size: CGSize) -> CGImage? {
        draw(size: size) { ctx in
            let w = size.width, h = size.height
            var lines: [(String, CTFont, CGColor)] = []
            let main = card.line1.trimmingCharacters(in: .whitespaces)
            let sub = card.line2.trimmingCharacters(in: .whitespaces)
            if !main.isEmpty { lines.append((main, font(h * 0.040, bold: true), white)) }
            if !sub.isEmpty { lines.append((sub, font(h * 0.022, bold: false), CGColor(gray: 0.86, alpha: 1))) }
            let block = drawLines(lines, in: ctx, width: w, centerY: h * 0.5, gap: h * 0.014)
            ctx.setFillColor(CGColor(red: 1, green: 0.824, blue: 0.247, alpha: 1))
            let barW = w * 0.09, barH = max(2, h * 0.004)
            ctx.fill(CGRect(x: (w - barW) / 2, y: block.maxY + h * 0.022, width: barW, height: barH))
        }
    }

    static let white = CGColor(gray: 1, alpha: 1)

    static func font(_ size: CGFloat, bold: Bool) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        if bold, let heavy = CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitBold, .traitBold) { return heavy }
        return base
    }

    static func draw(size: CGSize, _ body: (CGContext) -> Void) -> CGImage? {
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldSmoothFonts(false)
        body(ctx)
        return ctx.makeImage()
    }

    /// Draws centred lines (shrinking any line that is too wide) and returns the block's frame.
    @discardableResult
    static func drawLines(_ lines: [(String, CTFont, CGColor)], in ctx: CGContext, width: CGFloat,
                          centerY: CGFloat, gap: CGFloat) -> CGRect {
        let maxW = width * 0.84
        var built: [(CTLine, CGFloat, CGFloat, CGFloat)] = [] // line, width, ascent, descent
        for (text, f, color) in lines {
            var font = f
            var line = makeLine(text, font: font, color: color)
            var lw = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            if lw > maxW, lw > 0 {
                font = CTFontCreateCopyWithAttributes(f, CTFontGetSize(f) * maxW / lw, nil, nil)
                line = makeLine(text, font: font, color: color)
                lw = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            }
            built.append((line, lw, CTFontGetAscent(font), CTFontGetDescent(font)))
        }
        let total = built.reduce(0) { $0 + $1.2 + $1.3 } + gap * CGFloat(max(0, built.count - 1))
        var y = centerY + total / 2 // top of the block (y grows upwards)
        let top = y
        for (line, lw, asc, desc) in built {
            y -= asc
            ctx.textPosition = CGPoint(x: (width - lw) / 2, y: y)
            CTLineDraw(line, ctx)
            y -= desc + gap
        }
        return CGRect(x: (width - maxW) / 2, y: top - total, width: maxW, height: total)
    }

    static func makeLine(_ text: String, font: CTFont, color: CGColor) -> CTLine {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    }
}
