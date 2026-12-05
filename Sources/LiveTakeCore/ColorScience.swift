import Foundation

/// Picture profile of the source clips. The A7 III records S-Log2 (with S-Gamut) and
/// S-Log3 (with S-Gamut3.Cine); `none` is a standard profile that needs no conversion.
public enum LogProfile: String, Codable, CaseIterable, Sendable {
    case none, sLog2, sLog3

    public var label: String {
        switch self {
        case .none: return "None (standard profile)"
        case .sLog2: return "S-Log2 → Rec.709"
        case .sLog3: return "S-Log3 → Rec.709"
        }
    }

    public var shortLabel: String {
        switch self {
        case .none: return "None"
        case .sLog2: return "S-Log2"
        case .sLog3: return "S-Log3"
        }
    }

    /// Finds the capture gamma in Sony's clip metadata (the XML the camera writes next to
    /// the clip, or the same XML inside the file):
    /// `<Item name="CaptureGammaEquation" value="s-log2"/>`.
    /// Only that field's own value decides S-Log3 ("s-log3", "s-log3-cine"). When the text
    /// mentions S-Log without that field, it is not certain which one: S-Log2, what Levi
    /// records on the A7 III, is the suggestion.
    public static func detect(inMetadataText text: String) -> LogProfile? {
        let t = text.lowercased()
        if let r = t.range(of: "capturegammaequation") {
            let tail = t[r.upperBound...].prefix(120)
            guard let v = tail.range(of: "value=\"") else { return t.contains("s-log") ? .sLog2 : nil }
            let value = tail[v.upperBound...].prefix { $0 != "\"" }
            return profile(ofGammaValue: String(value))
        }
        return t.contains("s-log") ? .sLog2 : nil
    }

    /// Value of CaptureGammaEquation → profile ("rec709", "hlg"… → nil).
    public static func profile(ofGammaValue value: String) -> LogProfile? {
        let v = value.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
        guard v.contains("slog") else { return nil }
        if v.hasPrefix("slog3") { return .sLog3 }
        return .sLog2
    }
}

/// S-Log → Rec.709 conversion, written from the curves and gamuts Sony publishes
/// (S-Log2/S-Gamut and S-Log3/S-Gamut3.Cine technical summaries). No third-party LUT file
/// is shipped: the conversion cube is computed here.
///
/// Values are the RGB the Mac decodes from the camera's video-range YCbCr
/// (legal black = 0, legal white = 1), before any colour management.
public enum ColorScience {
    // MARK: Log curves → scene linear (18% grey = 0.18)

    public static func sLog2ToLinear(_ v: Double) -> Double {
        let threshold = 0.030001222851889303
        let reflection: Double
        if v >= threshold {
            reflection = pow(10, (v - 0.616596 - 0.03) / 0.432699) - 0.037584
        } else {
            reflection = (v - threshold) / 5.0
        }
        return reflection * 0.9 * 219.0 / 155.0
    }

    public static func sLog3ToLinear(_ v: Double) -> Double {
        let code = v * 876 + 64 // back to 10-bit code values
        if code >= 171.2102946929 {
            return pow(10, (code - 420) / 261.5) * (0.18 + 0.01) - 0.01
        }
        return (code - 95) * 0.01125000 / (171.2102946929 - 95)
    }

    public static func linearToLog(_ profile: LogProfile, _ x: Double) -> Double {
        switch profile {
        case .none:
            return x
        case .sLog2:
            let r = x * 155.0 / 219.0 / 0.9
            if r >= 0 {
                let logPart: Double = 0.432699 * log10(r + 0.037584)
                return logPart + 0.616596 + 0.03
            }
            return r * 5 + 0.030001222851889303
        case .sLog3:
            let code: Double
            if x >= 0.01125000 {
                code = 420 + log10((x + 0.01) / (0.18 + 0.01)) * 261.5
            } else {
                code = x * (171.2102946929 - 95) / 0.01125000 + 95
            }
            return (code - 64) / 876
        }
    }

    public static func toLinear(_ profile: LogProfile, _ v: Double) -> Double {
        switch profile {
        case .none: return rec709Inverse(v)
        case .sLog2: return sLog2ToLinear(v)
        case .sLog3: return sLog3ToLinear(v)
        }
    }

    // MARK: Display rendering

    /// Rec.709 camera curve (OETF).
    public static func rec709(_ l: Double) -> Double {
        let x = max(0, l)
        return x < 0.018 ? 4.5 * x : 1.099 * pow(x, 0.45) - 0.099
    }

    public static func rec709Inverse(_ v: Double) -> Double {
        v < 0.081 ? v / 4.5 : pow((v + 0.099) / 1.099, 1 / 0.45)
    }

    /// Keeps everything up to `knee` as is (skin and mid-tones untouched) and rolls the
    /// highlights the log curve recorded (up to ~8× white) smoothly into the 0–1 range.
    public static func highlightRolloff(_ l: Double, knee: Double = 0.55) -> Double {
        if l <= knee { return l }
        let room = 1 - knee
        return knee + room * (1 - exp(-(l - knee) / room))
    }

    // MARK: Gamuts

    public typealias Matrix3 = [[Double]]
    public typealias Chromaticity = (x: Double, y: Double)

    public static let d65: Chromaticity = (0.3127, 0.3290)
    public static let rec709Primaries: [Chromaticity] = [(0.64, 0.33), (0.30, 0.60), (0.15, 0.06)]
    public static let sGamutPrimaries: [Chromaticity] = [(0.73, 0.28), (0.14, 0.855), (0.10, -0.05)]
    public static let sGamut3CinePrimaries: [Chromaticity] = [(0.766, 0.275), (0.225, 0.800), (0.089, -0.087)]

    public static func primaries(for profile: LogProfile) -> [Chromaticity] {
        switch profile {
        case .none: return rec709Primaries
        case .sLog2: return sGamutPrimaries
        case .sLog3: return sGamut3CinePrimaries
        }
    }

    /// RGB → XYZ for a set of primaries and white point.
    public static func rgbToXYZ(_ p: [Chromaticity], white: Chromaticity = d65) -> Matrix3 {
        func xyz(_ c: Chromaticity) -> [Double] { [c.x / c.y, 1, (1 - c.x - c.y) / c.y] }
        let cols = p.map(xyz)
        var m: Matrix3 = [[0, 0, 0], [0, 0, 0], [0, 0, 0]]
        for r in 0..<3 {
            for c in 0..<3 { m[r][c] = cols[c][r] }
        }
        let w: [Double] = xyz(white)
        let s: [Double] = multiply(inverse(m), w)
        var out: Matrix3 = m
        for r in 0..<3 {
            for c in 0..<3 { out[r][c] = m[r][c] * s[c] }
        }
        return out
    }

    /// Linear camera gamut → linear Rec.709.
    public static func gamutMatrix(for profile: LogProfile) -> Matrix3 {
        if profile == .none { return [[1, 0, 0], [0, 1, 0], [0, 0, 1]] }
        return multiply(inverse(rgbToXYZ(rec709Primaries)), rgbToXYZ(primaries(for: profile)))
    }

    /// Full conversion of one encoded RGB value: log curve → linear → Rec.709 gamut →
    /// highlight roll-off → Rec.709 curve.
    public static func convert(_ rgb: [Double], from profile: LogProfile, matrix: Matrix3? = nil) -> [Double] {
        guard profile != .none else { return rgb }
        let m = matrix ?? gamutMatrix(for: profile)
        let lin = rgb.map { toLinear(profile, $0) }
        let out = multiply(m, lin)
        return out.map { min(1, max(0, rec709(highlightRolloff(max(0, $0))))) }
    }

    /// 3D cube (RGBA Float32, red fastest) for the conversion.
    public static func conversionCube(_ profile: LogProfile, size: Int = 33) -> CubeLUT {
        let m = gamutMatrix(for: profile)
        var values: [Float] = []
        values.reserveCapacity(size * size * size * 4)
        let n = Double(size - 1)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let c = convert([Double(r) / n, Double(g) / n, Double(b) / n], from: profile, matrix: m)
                    values.append(contentsOf: [Float(c[0]), Float(c[1]), Float(c[2]), 1])
                }
            }
        }
        return CubeLUT(title: profile.label, size: size, rgba: values)
    }

    // MARK: Small linear algebra

    // Plain loops with explicit types: the nested-closure versions were too slow for the
    // type checker of the Command Line Tools on macOS 26 ("unable to type-check").

    public static func multiply(_ a: Matrix3, _ v: [Double]) -> [Double] {
        var out: [Double] = [0, 0, 0]
        for r in 0..<3 {
            var sum: Double = 0
            for k in 0..<3 {
                let term: Double = a[r][k] * v[k]
                sum += term
            }
            out[r] = sum
        }
        return out
    }

    public static func multiply(_ a: Matrix3, _ b: Matrix3) -> Matrix3 {
        var out: Matrix3 = [[0, 0, 0], [0, 0, 0], [0, 0, 0]]
        for r in 0..<3 {
            for c in 0..<3 {
                var sum: Double = 0
                for k in 0..<3 {
                    let term: Double = a[r][k] * b[k][c]
                    sum += term
                }
                out[r][c] = sum
            }
        }
        return out
    }

    public static func inverse(_ m: Matrix3) -> Matrix3 {
        let a = m[0][0], b = m[0][1], c = m[0][2]
        let d = m[1][0], e = m[1][1], f = m[1][2]
        let g = m[2][0], h = m[2][1], i = m[2][2]
        let A = e * i - f * h, B = -(d * i - f * g), C = d * h - e * g
        let det = a * A + b * B + c * C
        guard abs(det) > 1e-12 else { return [[1, 0, 0], [0, 1, 0], [0, 0, 1]] }
        let inv: Matrix3 = [
            [A, -(b * i - c * h), b * f - c * e],
            [B, a * i - c * g, -(a * f - c * d)],
            [C, -(a * h - b * g), a * e - b * d],
        ]
        return inv.map { $0.map { $0 / det } }
    }
}
