import Foundation

/// A 3D colour lookup table: `size`³ entries, RGBA Float32, red changing fastest
/// (the order of .cube files and of Core Image's colour cube).
public struct CubeLUT: Equatable, Sendable {
    public var title: String
    public var size: Int
    public var rgba: [Float]
    /// Input range of the table (from DOMAIN_MIN / DOMAIN_MAX); almost always 0…1.
    public var domainMin: [Double] = [0, 0, 0]
    public var domainMax: [Double] = [1, 1, 1]

    public init(title: String, size: Int, rgba: [Float], domainMin: [Double] = [0, 0, 0], domainMax: [Double] = [1, 1, 1]) {
        self.title = title
        self.size = size
        self.rgba = rgba
        self.domainMin = domainMin
        self.domainMax = domainMax
    }

    public var hasDefaultDomain: Bool { domainMin == [0, 0, 0] && domainMax == [1, 1, 1] }

    /// Bytes for CIColorCube's `inputCubeData`.
    public var data: Data { rgba.withUnsafeBufferPointer { Data(buffer: $0) } }

    public static func identity(size: Int = 2) -> CubeLUT {
        var v: [Float] = []
        let n = Float(size - 1)
        for b in 0..<size { for g in 0..<size { for r in 0..<size {
            v.append(contentsOf: [Float(r) / n, Float(g) / n, Float(b) / n, 1])
        } } }
        return CubeLUT(title: "Identity", size: size, rgba: v)
    }

    /// Value at a lattice point.
    func entry(_ r: Int, _ g: Int, _ b: Int) -> (Float, Float, Float) {
        let i = ((b * size + g) * size + r) * 4
        return (rgba[i], rgba[i + 1], rgba[i + 2])
    }

    /// Trilinear lookup of an input 0…1 colour.
    public func lookup(_ r: Double, _ g: Double, _ b: Double) -> [Double] {
        func axis(_ v: Double, _ k: Int) -> (Int, Int, Double) {
            let x = (v - domainMin[k]) / max(1e-9, domainMax[k] - domainMin[k])
            let p = min(1, max(0, x)) * Double(size - 1)
            let i0 = min(size - 2, Int(p.rounded(.down)))
            return (i0, i0 + 1, p - Double(i0))
        }
        guard size >= 2 else { return [r, g, b] }
        let (r0, r1, fr) = axis(r, 0), (g0, g1, fg) = axis(g, 1), (b0, b1, fb) = axis(b, 2)
        var out = [0.0, 0.0, 0.0]
        for (bi, wb) in [(b0, 1 - fb), (b1, fb)] {
            for (gi, wg) in [(g0, 1 - fg), (g1, fg)] {
                for (ri, wr) in [(r0, 1 - fr), (r1, fr)] {
                    let w = wr * wg * wb
                    if w == 0 { continue }
                    let e = entry(ri, gi, bi)
                    out[0] += Double(e.0) * w
                    out[1] += Double(e.1) * w
                    out[2] += Double(e.2) * w
                }
            }
        }
        return out
    }

    /// Same table at another size (Core Image takes up to 64 per side; 65-point LUTs
    /// from DaVinci are brought to 33 with no visible difference).
    public func resampled(to n: Int) -> CubeLUT {
        guard n != size, n >= 2 else { return self }
        var v: [Float] = []
        v.reserveCapacity(n * n * n * 4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let x = [Double(r), Double(g), Double(b)].enumerated().map { k, t in
                domainMin[k] + t / Double(n - 1) * (domainMax[k] - domainMin[k])
            }
            let o = lookup(x[0], x[1], x[2])
            v.append(contentsOf: [Float(o[0]), Float(o[1]), Float(o[2]), 1])
        } } }
        return CubeLUT(title: title, size: n, rgba: v, domainMin: domainMin, domainMax: domainMax)
    }
}

public enum CubeLUTError: LocalizedError, Equatable {
    case notCube
    case oneDimensional
    case badSize(Int)
    case wrongCount(expected: Int, found: Int)
    case badLine(Int)

    public var errorDescription: String? {
        switch self {
        case .notCube: return "This is not a .cube LUT."
        case .oneDimensional: return "This is a 1D LUT. LiveTake takes 3D .cube LUTs."
        case .badSize(let n): return "Unsupported LUT size (\(n))."
        case .wrongCount(let e, let f): return "The LUT is incomplete (\(f) of \(e) values)."
        case .badLine(let l): return "The LUT has an unreadable line (\(l))."
        }
    }
}

/// Reader for Adobe/Resolve .cube files (3D).
public enum CubeLUTParser {
    public static let maxCoreImageSize = 64

    public static func parse(_ text: String, fallbackTitle: String = "LUT") throws -> CubeLUT {
        var title = fallbackTitle
        var size = 0
        var domainMin = [0.0, 0.0, 0.0]
        var domainMax = [1.0, 1.0, 1.0]
        var values: [Float] = []
        var lineNo = 0
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            lineNo += 1
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let head = parts.first else { continue }
            let key = head.uppercased()
            switch key {
            case "TITLE":
                let t = line.dropFirst(5).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if !t.isEmpty { title = t }
            case "LUT_1D_SIZE":
                throw CubeLUTError.oneDimensional
            case "LUT_3D_SIZE":
                guard parts.count >= 2, let n = Int(parts[1]), (2...256).contains(n) else {
                    throw CubeLUTError.badSize(parts.count >= 2 ? Int(parts[1]) ?? 0 : 0)
                }
                size = n
                values.reserveCapacity(n * n * n * 4)
            case "DOMAIN_MIN", "DOMAIN_MAX":
                let nums = parts.dropFirst().compactMap { Double($0) }
                guard nums.count == 3 else { throw CubeLUTError.badLine(lineNo) }
                if key == "DOMAIN_MIN" { domainMin = nums } else { domainMax = nums }
            case "LUT_3D_INPUT_RANGE":
                let nums = parts.dropFirst().compactMap { Double($0) }
                guard nums.count == 2 else { throw CubeLUTError.badLine(lineNo) }
                domainMin = [nums[0], nums[0], nums[0]]
                domainMax = [nums[1], nums[1], nums[1]]
            default:
                if let first = head.first, first.isLetter { continue } // other keywords
                guard parts.count >= 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) else {
                    throw CubeLUTError.badLine(lineNo)
                }
                values.append(contentsOf: [r, g, b, 1])
            }
        }
        guard size > 0 else { throw values.isEmpty ? CubeLUTError.notCube : CubeLUTError.badSize(0) }
        let expected = size * size * size
        guard values.count / 4 == expected else { throw CubeLUTError.wrongCount(expected: expected, found: values.count / 4) }
        var lut = CubeLUT(title: title, size: size, rgba: values, domainMin: domainMin, domainMax: domainMax)
        if size > maxCoreImageSize { lut = lut.resampled(to: 33) }
        return lut
    }
}
