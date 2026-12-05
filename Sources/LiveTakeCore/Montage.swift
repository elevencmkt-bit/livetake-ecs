import Foundation

/// One shot on the timeline: a piece of a clip, framed for 9:16.
public struct Shot: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var clipID: String
    /// In-point inside the source clip, seconds.
    public var sourceStart: Double
    public var duration: Double
    /// Horizontal position of the 9:16 window inside the 16:9 frame: 0 left, 0.5 centre, 1 right.
    public var cropX: Double
    /// How many beats the shot lasts (informative, kept by the planner).
    public var beatCount: Int
    /// Bright transition (flash) on the cut into this shot.
    public var flash: Bool
    /// Dynamic Zoom: starts slightly closer and opens to the whole frame.
    public var zoom: Bool

    public init(id: UUID = UUID(), clipID: String, sourceStart: Double, duration: Double,
                cropX: Double = 0.5, beatCount: Int = 0, flash: Bool = false, zoom: Bool = false) {
        self.id = id
        self.clipID = clipID
        self.sourceStart = sourceStart
        self.duration = duration
        self.cropX = cropX
        self.beatCount = beatCount
        self.flash = flash
        self.zoom = zoom
    }

    enum CodingKeys: String, CodingKey { case id, clipID, sourceStart, duration, cropX, beatCount, flash, zoom }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        clipID = try c.decode(String.self, forKey: .clipID)
        sourceStart = try c.decode(Double.self, forKey: .sourceStart)
        duration = try c.decode(Double.self, forKey: .duration)
        cropX = try c.decodeIfPresent(Double.self, forKey: .cropX) ?? 0.5
        beatCount = try c.decodeIfPresent(Int.self, forKey: .beatCount) ?? 0
        flash = try c.decodeIfPresent(Bool.self, forKey: .flash) ?? false
        zoom = try c.decodeIfPresent(Bool.self, forKey: .zoom) ?? false
    }

    public var sourceEnd: Double { sourceStart + duration }
}

/// The edit: shots in order, laid over the music starting at `musicStart`.
public struct Montage: Codable, Equatable, Sendable {
    public var shots: [Shot]
    /// Where the video starts inside the music track, seconds.
    public var musicStart: Double
    public var seed: UInt64

    public init(shots: [Shot] = [], musicStart: Double = 0, seed: UInt64 = 0) {
        self.shots = shots
        self.musicStart = musicStart
        self.seed = seed
    }

    public var totalDuration: Double { shots.reduce(0) { $0 + $1.duration } }

    public func startTime(of index: Int) -> Double {
        shots.prefix(index).reduce(0) { $0 + $1.duration }
    }

    /// The shot drawn at `time` on the timeline (a click), or nil before 0 and after the end.
    /// Unlike `shotIndex(at:)` it never falls back to the last shot.
    public func shotIndex(clickedAt time: Double) -> Int? {
        guard time >= 0 else { return nil }
        var start = 0.0
        for (i, s) in shots.enumerated() {
            let end: Double = start + s.duration
            if time < end { return i }
            start = end
        }
        return nil
    }

    public func shotIndex(at time: Double) -> Int? {
        var t = 0.0
        for (i, s) in shots.enumerated() {
            if time < t + s.duration { return i }
            t += s.duration
        }
        return shots.isEmpty ? nil : shots.count - 1
    }

    public func index(of id: UUID) -> Int? { shots.firstIndex { $0.id == id } }
}

public struct PlanOptions: Sendable {
    public var maxDuration: Double
    public var minShot: Double
    public var maxShot: Double
    public var seed: UInt64

    public init(maxDuration: Double = 30, minShot: Double = 0.4, maxShot: Double = 4.5, seed: UInt64 = 0) {
        self.maxDuration = maxDuration
        self.minShot = minShot
        self.maxShot = maxShot
        self.seed = seed
    }
}

/// The AI's first edit: picks where the music starts, how long each shot lasts (dynamic,
/// following the energy of the track) and which piece of each clip goes in.
public enum CutPlanner {
    /// Default order: recording time, then file name (numbers in natural order).
    public static func chronological(_ clips: [ClipAnalysis]) -> [ClipAnalysis] {
        clips.sorted { a, b in
            if let x = a.recordedAt, let y = b.recordedAt, x != y { return x < y }
            return a.fileName.localizedStandardCompare(b.fileName) == .orderedAscending
        }
    }

    public static func plan(music: MusicAnalysis, clips: [ClipAnalysis], options: PlanOptions = PlanOptions()) -> Montage {
        var rng = SplitMix64(seed: options.seed)
        let usable = chronological(clips).filter { $0.duration >= options.minShot }
        guard !usable.isEmpty else { return Montage(seed: options.seed) }

        var music = music
        if music.beats.count < 4 {
            music.beats = BeatAnalyzer.fixedGrid(bpm: 120, duration: max(music.duration, options.maxDuration + 1))
            music.bpm = 120
        }
        let beats = music.beats

        // How much video the clips can give without repeating a moment (25% overlap allowed).
        let material = usable.reduce(0) { $0 + max(0, $1.duration - 2 * SegmentPicker.edgeGuard) * 1.25 }
        var target = min(options.maxDuration, material)

        // Where in the track: a downbeat window with high energy that rises toward the end.
        let startBeat = chooseStart(music: music, target: target, rng: &rng, vary: options.seed != 0)
        let musicStart = beats[startBeat]
        target = min(target, music.duration - musicStart)
        let endLimit = musicStart + target

        // Opening shot = best clip, then the rest in recording order, cycling.
        let best = usable.max { $0.overallScore < $1.overallScore }!
        var order = [best] + usable.filter { $0.id != best.id }
        if order.count > 1, options.seed != 0, rng.unit() < 0.5 {
            // Variation: shuffle the middle a little, keep the opener.
            let i = 1 + Int(rng.unit() * Double(order.count - 1))
            let j = 1 + Int(rng.unit() * Double(order.count - 1))
            order.swapAt(min(i, order.count - 1), min(j, order.count - 1))
        }

        var shots: [Shot] = []
        var used: [String: [ClosedRange<Double>]] = [:]
        var beatIndex = startBeat
        var k = 0
        var skipped = 0
        var forcedShorter = false
        var lastCounts: [Int] = []

        while beatIndex < beats.count - 1, beats[beatIndex] < endLimit - options.minShot {
            let clip = order[k % order.count]
            k += 1
            let section = music.section(atBeat: beatIndex)
            let motion = clip.meanMotion(0, clip.duration)
            var count = pickBeatCount(section: section, motion: motion, beatInterval: music.beatInterval,
                                      options: options, recent: lastCounts, rng: &rng)
            if forcedShorter { count = max(1, count - skipped) }

            // Fit inside the remaining time, the beat grid and the clip.
            func endTime(_ c: Int) -> Double? {
                let e = beatIndex + c
                return e < beats.count ? beats[e] : nil
            }
            while count > 1, (endTime(count) ?? .infinity) > endLimit + 0.05 { count -= 1 }
            while count > 1, let e = endTime(count), e - beats[beatIndex] > clip.duration - 0.05 { count -= 1 }
            guard let end = endTime(count), end <= endLimit + 0.05 else { break }
            var duration = end - beats[beatIndex]
            if duration < options.minShot {
                // Very fast track: group beats until the shot is readable.
                var c = count
                while let e = endTime(c + 1), e - beats[beatIndex] < options.minShot { c += 1 }
                if let e = endTime(c + 1), e <= endLimit + 0.05 { count = c + 1; duration = e - beats[beatIndex] }
            }
            // Fresh material only (≤25% overlap with what is already in): the planned clip first,
            // then the others; avoid the same clip twice in a row.
            var pick: (clip: ClipAnalysis, seg: Segment)?
            search: for pass in 0..<2 {
                for off in 0..<order.count {
                    let c = order[(k - 1 + off) % order.count]
                    if pass == 0, order.count > 1, c.id == shots.last?.clipID { continue }
                    guard duration <= c.duration + 1e-6 else { continue }
                    if let seg = SegmentPicker.bestSegment(in: c, duration: duration, avoiding: used[c.id] ?? []) {
                        pick = (c, seg)
                        break search
                    }
                }
            }
            guard let pick else {
                // Shorter shot may still fit somewhere; otherwise the clips are used up and the video ends here.
                if count > 1, skipped < 3 { skipped += 1; k -= 1; forcedShorter = true; continue }
                break
            }
            skipped = 0
            forcedShorter = false
            let seg = pick.seg
            used[pick.clip.id, default: []].append(seg.start...seg.end)
            shots.append(Shot(clipID: pick.clip.id, sourceStart: seg.start, duration: duration,
                              cropX: seg.focusX, beatCount: count))
            lastCounts.append(count)
            beatIndex += count
        }
        return Montage(shots: shots, musicStart: musicStart, seed: options.seed)
    }

    static func chooseStart(music: MusicAnalysis, target: Double, rng: inout SplitMix64, vary: Bool) -> Int {
        let beats = music.beats
        var best = 0
        var bestScore = -Double.infinity
        for i in 0..<beats.count where music.isDownbeat(i) || beats.count < 8 {
            let start = beats[i]
            guard start + target <= music.duration + 0.05 else { break }
            guard let endIdx = music.firstBeat(atOrAfter: start + target - 0.01) ?? Optional(beats.count - 1),
                  endIdx > i else { continue }
            let e = music.energy
            guard e.count == beats.count else { return i }
            let window = e[i..<min(endIdx, e.count)]
            let mean = window.reduce(0, +) / Double(max(1, window.count))
            let head = e[i..<min(i + 4, e.count)].reduce(0, +) / 4
            let tail = e[max(i, endIdx - 4)..<min(endIdx, e.count)].reduce(0, +) / 4
            var score = mean + 0.3 * (tail - head) - 0.002 * start / 10
            if vary { score += 0.08 * rng.unit() }
            if score > bestScore { bestScore = score; best = i }
        }
        return bestScore == -Double.infinity ? (music.downbeatPhase < beats.count ? music.downbeatPhase : 0) : best
    }

    /// Dynamic rhythm: calm → 2–4 beats, build → 1–3, peak → 1–2. Moving shots get longer,
    /// static ones shorter, and never three shots in a row with the same length.
    static func pickBeatCount(section: MusicAnalysis.Section, motion: Double, beatInterval: Double,
                              options: PlanOptions, recent: [Int], rng: inout SplitMix64) -> Int {
        var choices: [(Int, Double)]
        switch section {
        case .calm: choices = [(2, 0.8), (3, 1.0), (4, 1.0)]
        case .build: choices = [(1, 0.4), (2, 1.2), (3, 0.8)]
        case .peak: choices = [(1, 0.9), (2, 1.2)]
        }
        let m = min(1, max(0, motion * 1.4))
        let maxCount = Swift.max(1, Int(options.maxShot / Swift.max(0.2, beatInterval)))
        // Fast tracks: a shot needs at least `minShot` seconds to read.
        let minCount = Swift.max(1, Int((options.minShot / Swift.max(0.05, beatInterval) - 1e-6).rounded(.up)))
        if minCount > 1 { choices = choices.map { ($0.0 + minCount - 1, $0.1) } }
        choices = choices.filter { $0.0 <= Swift.max(maxCount, minCount) }
        if choices.isEmpty { choices = [(Swift.max(minCount, Swift.min(maxCount, 2)), 1)] }
        // Motion bias: longer shots for action.
        let minC = Double(choices.map { $0.0 }.min()!), maxC = Double(choices.map { $0.0 }.max()!)
        choices = choices.map { c in
            let pos = maxC > minC ? (Double(c.0) - minC) / (maxC - minC) : 0.5
            return (c.0, c.1 * (0.6 + 0.8 * (m * pos + (1 - m) * (1 - pos))))
        }
        if recent.count >= 2, recent[recent.count - 1] == recent[recent.count - 2] {
            let banned = recent[recent.count - 1]
            let others = choices.filter { $0.0 != banned }
            choices = others.isEmpty ? [(banned + (banned > 1 ? -1 : 1), 1)] : others
        }
        let total = choices.reduce(0) { $0 + $1.1 }
        var r = rng.unit() * total
        for c in choices {
            r -= c.1
            if r <= 0 { return c.0 }
        }
        return choices.last!.0
    }
}

/// Deterministic random numbers so the same seed gives the same edit.
public struct SplitMix64: Sendable {
    var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    public mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
