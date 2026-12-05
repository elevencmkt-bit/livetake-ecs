import Foundation

/// One analysed moment of a clip (sampled a few times per second on a small copy).
public struct FrameSample: Codable, Equatable, Sendable {
    public var time: Double
    /// Action inside the frame, 0...1.
    public var motion: Double
    /// Camera shake (jerky global movement), 0...1.
    public var shake: Double
    /// Focus / detail, 0...1.
    public var sharpness: Double
    /// 1 = well exposed, 0 = black or blown out.
    public var exposure: Double
    public var faces: Int
    /// Horizontal centre of interest (faces, salient object), 0 = left, 1 = right.
    public var focusX: Double
    /// macOS image quality score (macOS 15+), 0...1, if available.
    public var aesthetic: Double?

    public init(time: Double, motion: Double, shake: Double, sharpness: Double, exposure: Double,
                faces: Int = 0, focusX: Double = 0.5, aesthetic: Double? = nil) {
        self.time = time
        self.motion = motion
        self.shake = shake
        self.sharpness = sharpness
        self.exposure = exposure
        self.faces = faces
        self.focusX = focusX
        self.aesthetic = aesthetic
    }
}

public struct ClipAnalysis: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var fileName: String
    public var duration: Double
    public var recordedAt: Date?
    public var samples: [FrameSample]

    public init(id: String, fileName: String, duration: Double, recordedAt: Date? = nil, samples: [FrameSample]) {
        self.id = id
        self.fileName = fileName
        self.duration = duration
        self.recordedAt = recordedAt
        self.samples = samples
    }

    public func samples(in start: Double, _ end: Double) -> ArraySlice<FrameSample> {
        guard let a = samples.firstIndex(where: { $0.time >= start - 1e-6 }) else { return [] }
        let b = samples.lastIndex(where: { $0.time <= end + 1e-6 }) ?? a
        return b >= a ? samples[a...b] : []
    }

    public func meanMotion(_ start: Double, _ end: Double) -> Double {
        let s = samples(in: start, end)
        return s.isEmpty ? 0 : s.map(\.motion).reduce(0, +) / Double(s.count)
    }

    /// Overall quality of the clip (used to choose the opening shot).
    public var overallScore: Double {
        guard !samples.isEmpty else { return 0 }
        let scores = samples.map(SegmentPicker.frameScore).sorted(by: >)
        let top = scores.prefix(max(1, scores.count / 3))
        return top.reduce(0, +) / Double(top.count)
    }
}

/// A chosen piece of a clip.
public struct Segment: Equatable, Sendable {
    public var clipID: String
    public var start: Double
    public var duration: Double
    public var score: Double
    public var focusX: Double
    public var end: Double { start + duration }
}

public enum SegmentPicker {
    /// Seconds ignored at the start and end of a clip (shaky press / release of the record button).
    public static let edgeGuard = 0.4

    public static func frameScore(_ s: FrameSample) -> Double {
        let motion = min(1, s.motion * 1.4)
        let faces = min(Double(s.faces), 2) / 2
        let aesthetic = s.aesthetic ?? 0.5
        return 0.34 * motion + 0.24 * s.sharpness + 0.14 * s.exposure + 0.14 * faces + 0.14 * aesthetic
            - 0.7 * s.shake
    }

    /// Best window of `duration` seconds in the clip, avoiding the given ranges (already used).
    /// Sliding window over the samples; a small bonus for the middle of the clip so that,
    /// without signal, the result is the middle (the old default).
    public static func bestSegment(in clip: ClipAnalysis, duration: Double,
                                   avoiding used: [ClosedRange<Double>] = [],
                                   step: Double = 0.1) -> Segment? {
        guard duration > 0, clip.duration >= duration - 1e-6 else { return nil }
        let room: Double = clip.duration - duration
        let guardSec: Double = room >= 2 * edgeGuard ? edgeGuard : max(0, room / 2)
        let first: Double = guardSec
        let last: Double = room - guardSec
        guard last >= first - 1e-6 else { return nil }
        var best: Segment?
        // Same maths as before, written with explicit types and small steps so the type
        // checker of the Command Line Tools on macOS 26 handles it quickly.
        var t: Double = first
        while t <= last + 1e-6 {
            let range: ClosedRange<Double> = t...(t + duration)
            var overlap: Double = 0
            for u in used { overlap += overlapLength(range, u) }
            if overlap <= duration * 0.25 {
                let window = clip.samples(in: t, t + duration)
                var score: Double = 0
                var focus: Double = 0.5
                if !window.isEmpty {
                    var sum: Double = 0
                    var worst: Double = .infinity
                    var weightSum: Double = 0
                    var focusSum: Double = 0
                    for sample in window {
                        let s: Double = frameScore(sample)
                        sum += s
                        worst = min(worst, s)
                        let weight: Double = max(0.05, s + 0.5)
                        weightSum += weight
                        focusSum += sample.focusX * weight
                    }
                    // The worst moment matters: a single blurred or shaky frame spoils a shot.
                    let mean: Double = sum / Double(window.count)
                    score = 0.8 * mean + 0.2 * worst
                    focus = focusSum / weightSum
                }
                let mid: Double = room / 2
                let span: Double = max(0.5, clip.duration / 2)
                let centred: Double = 1 - min(1, abs(t - mid) / span)
                score += 0.03 * centred
                score -= overlap / duration
                if best == nil || score > best!.score {
                    best = Segment(clipID: clip.id, start: t, duration: duration, score: score, focusX: focus)
                }
            }
            t += step
        }
        return best
    }

    static func overlapLength(_ a: ClosedRange<Double>, _ b: ClosedRange<Double>) -> Double {
        max(0, min(a.upperBound, b.upperBound) - max(a.lowerBound, b.lowerBound))
    }
}
