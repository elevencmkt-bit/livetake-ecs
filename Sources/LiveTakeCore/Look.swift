import Foundation

/// Light and colour of one clip (every shot of the clip shares it), like LiveFrame's
/// adjustments. All values are 0 when untouched.
public struct ClipLook: Codable, Hashable, Sendable {
    /// −2…+2 stops.
    public var exposure: Double = 0
    /// −1…+1 for the rest.
    public var contrast: Double = 0
    public var highlights: Double = 0
    public var shadows: Double = 0
    public var saturation: Double = 0
    public var temperature: Double = 0
    public var tint: Double = 0
    /// Creative LUT (imported .cube) and how much of it, 0…1.
    public var lutID: String?
    public var lutAmount: Double = 1
    /// S-Log conversion for this clip when the project has one (on by default).
    public var convert: Bool = true

    public init() {}

    public var hasAdjustments: Bool {
        exposure != 0 || contrast != 0 || highlights != 0 || shadows != 0 || saturation != 0 || temperature != 0 || tint != 0
    }

    public var isNeutral: Bool { !hasAdjustments && lutID == nil }

    /// Same colour, without touching the per-clip conversion switch.
    public func colourOnly(onto other: ClipLook) -> ClipLook {
        var o = self
        o.convert = other.convert
        return o
    }

    enum CodingKeys: String, CodingKey {
        case exposure, contrast, highlights, shadows, saturation, temperature, tint, lutID, lutAmount, convert
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? 0
        lutID = try c.decodeIfPresent(String.self, forKey: .lutID)
        lutAmount = try c.decodeIfPresent(Double.self, forKey: .lutAmount) ?? 1
        convert = try c.decodeIfPresent(Bool.self, forKey: .convert) ?? true
    }
}

/// Optional text (title at the start, end card at the end). Off by default.
public struct TextCard: Codable, Equatable, Sendable {
    public var enabled = false
    public var line1 = ""
    public var line2 = ""

    public init(enabled: Bool = false, line1: String = "", line2: String = "") {
        self.enabled = enabled
        self.line1 = line1
        self.line2 = line2
    }

    /// Shown only when switched on and there is something to show.
    public var isVisible: Bool {
        enabled && !(line1.trimmingCharacters(in: .whitespaces).isEmpty && line2.trimmingCharacters(in: .whitespaces).isEmpty)
    }
}

public enum ExportQuality: String, Codable, CaseIterable, Sendable {
    /// 1080×1920 H.264: the default, for social media.
    case hd1080
    /// 2160×3840 HEVC: keeps the 4K detail, efficient compression.
    case uhd4K

    public var width: Int { self == .hd1080 ? 1080 : 2160 }
    public var height: Int { self == .hd1080 ? 1920 : 3840 }
    public var isHEVC: Bool { self == .uhd4K }
    public var videoBitrate: Int { self == .hd1080 ? 16_000_000 : 28_000_000 }
    public static let audioBitrate = 192_000

    public var label: String { self == .hd1080 ? "1080×1920" : "2160×3840 (4K)" }
    public var codecLabel: String { self == .hd1080 ? "H.264 · for social media" : "HEVC · maximum quality" }

    /// File size for a video of `seconds`, in bytes (bitrates are averages, so it is close).
    public func estimatedBytes(seconds: Double) -> Double {
        Double(videoBitrate + Self.audioBitrate) * max(0, seconds) / 8 * 1.01
    }
}

/// Everything about the look of a project: conversion, per-clip colour, effects, text, output.
public struct ProjectLook: Codable, Equatable, Sendable {
    /// Technical conversion applied before anything else (per clip it can be switched off).
    public var logProfile: LogProfile = .none
    /// Light and colour per clip ID.
    public var clips: [String: ClipLook] = [:]
    public var fadeIn = false
    public var fadeOut = false
    /// How far the Dynamic Zoom starts in (0.08 = 8% closer), for shots that have it on.
    public var zoomAmount = 0.08
    public var title = TextCard()
    public var endCard = TextCard()
    /// Sharpening on the output, 0…1. "A little" by default.
    public var sharpen = 0.25
    public var exportQuality: ExportQuality = .hd1080

    public static let defaultSharpen = 0.25

    public init() {}

    public func clip(_ id: String) -> ClipLook { clips[id] ?? ClipLook() }

    /// Does this clip get the S-Log conversion?
    public func converts(_ clipID: String) -> Bool { logProfile != .none && clip(clipID).convert }

    enum CodingKeys: String, CodingKey {
        case logProfile, clips, fadeIn, fadeOut, zoomAmount, title, endCard, sharpen, exportQuality
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        logProfile = try c.decodeIfPresent(LogProfile.self, forKey: .logProfile) ?? .none
        clips = try c.decodeIfPresent([String: ClipLook].self, forKey: .clips) ?? [:]
        fadeIn = try c.decodeIfPresent(Bool.self, forKey: .fadeIn) ?? false
        fadeOut = try c.decodeIfPresent(Bool.self, forKey: .fadeOut) ?? false
        zoomAmount = try c.decodeIfPresent(Double.self, forKey: .zoomAmount) ?? 0.08
        title = try c.decodeIfPresent(TextCard.self, forKey: .title) ?? TextCard()
        endCard = try c.decodeIfPresent(TextCard.self, forKey: .endCard) ?? TextCard()
        sharpen = try c.decodeIfPresent(Double.self, forKey: .sharpen) ?? Self.defaultSharpen
        exportQuality = try c.decodeIfPresent(ExportQuality.self, forKey: .exportQuality) ?? .hd1080
    }
}

/// Timing of the effects. Cuts sit on beats, so the flashes and the fades land on the beat.
public enum Effects {
    /// Flash ramps up just before the cut and decays after it.
    public static let flashRise = 0.06
    public static let flashDecay = 0.32
    public static let flashPeak = 0.85
    public static let fadeInLength = 0.5
    public static let fadeOutLength = 0.8
    public static let titleLength = 2.2
    public static let endCardLength = 2.0

    /// 0…1: how white the frame is at time `t`, given the times of the cuts that flash.
    public static func flash(at t: Double, cuts: [Double]) -> Double {
        var best = 0.0
        for c in cuts {
            let d = t - c
            var v = 0.0
            if d >= 0, d < flashDecay {
                let k = 1 - d / flashDecay
                v = flashPeak * k * k
            } else if d < 0, d > -flashRise, c > 0 {
                let k = 1 + d / flashRise
                v = flashPeak * k * k
            }
            best = max(best, v)
        }
        return best
    }

    /// Brightness multiplier 0…1 for the fade from / to black.
    public static func fade(at t: Double, total: Double, fadeIn: Bool, fadeOut: Bool) -> Double {
        var m = 1.0
        if fadeIn, t < fadeInLength { m = min(m, smooth(t / fadeInLength)) }
        if fadeOut, total > 0, t > total - fadeOutLength { m = min(m, smooth((total - t) / fadeOutLength)) }
        return max(0, min(1, m))
    }

    /// Dynamic Zoom: starts `amount` closer and opens to the whole frame by the end of the shot.
    public static func zoomScale(progress p: Double, amount: Double) -> Double {
        let x = min(1, max(0, p))
        let eased = 1 - (1 - x) * (1 - x) // fast at first, settles gently
        return 1 + max(0, amount) * (1 - eased)
    }

    /// Opacity of a text card: fades in and out.
    public static func titleOpacity(at t: Double, total: Double) -> Double {
        let len = min(titleLength, total)
        guard t >= 0, t < len else { return 0 }
        return min(smooth(t / 0.25), smooth((len - t) / 0.35))
    }

    public static func endCardOpacity(at t: Double, total: Double) -> Double {
        let len = min(endCardLength, total)
        let start = total - len
        guard t >= start, t <= total else { return 0 }
        return smooth((t - start) / 0.3)
    }

    static func smooth(_ x: Double) -> Double {
        let v = min(1, max(0, x))
        return v * v * (3 - 2 * v)
    }
}

/// A saved project: the clips (where they are on the Mac, plus what the AI read from them,
/// so reopening is instant), the track, the edit and the look.
public struct ProjectFile: Codable, Equatable, Sendable {
    public struct Clip: Codable, Equatable, Sendable {
        public var id: String
        public var path: String
        public var analysis: ClipAnalysis?
        public var logHint: LogProfile?

        public init(id: String, path: String, analysis: ClipAnalysis?, logHint: LogProfile? = nil) {
            self.id = id
            self.path = path
            self.analysis = analysis
            self.logHint = logHint
        }
    }

    public var formatVersion = 1
    public var id: UUID
    public var name: String
    public var created: Date
    public var modified: Date
    public var clips: [Clip] = []
    public var musicPath: String?
    public var montage = Montage()
    public var look = ProjectLook()

    public init(id: UUID = UUID(), name: String, created: Date = Date()) {
        self.id = id
        self.name = name
        self.created = created
        modified = created
    }

    enum CodingKeys: String, CodingKey {
        case formatVersion, id, name, created, modified, clips, musicPath, montage, look
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try c.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 1
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled"
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        modified = try c.decodeIfPresent(Date.self, forKey: .modified) ?? created
        clips = try c.decodeIfPresent([Clip].self, forKey: .clips) ?? []
        musicPath = try c.decodeIfPresent(String.self, forKey: .musicPath)
        montage = try c.decodeIfPresent(Montage.self, forKey: .montage) ?? Montage()
        look = try c.decodeIfPresent(ProjectLook.self, forKey: .look) ?? ProjectLook()
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
