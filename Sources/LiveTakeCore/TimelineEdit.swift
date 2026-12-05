import Foundation

/// Edits Levi makes on the timeline. All functions keep the montage valid
/// (shots inside their clips, at least `minShot` long, total ≤ max duration).
public enum TimelineEdit {
    public static let minShot = 0.4

    public static func move(_ m: inout Montage, from: Int, to: Int) {
        guard m.shots.indices.contains(from) else { return }
        let shot = m.shots.remove(at: from)
        m.shots.insert(shot, at: max(0, min(to, m.shots.count)))
    }

    public static func remove(_ m: inout Montage, at i: Int) {
        guard m.shots.indices.contains(i) else { return }
        m.shots.remove(at: i)
    }

    public static func duplicate(_ m: inout Montage, at i: Int, maxDuration: Double = 30) {
        guard m.shots.indices.contains(i), m.totalDuration + m.shots[i].duration <= maxDuration + 1e-6 else { return }
        var copy = m.shots[i]
        copy.id = UUID()
        m.shots.insert(copy, at: i + 1)
    }

    public static func setCrop(_ m: inout Montage, at i: Int, x: Double) {
        guard m.shots.indices.contains(i) else { return }
        m.shots[i].cropX = min(1, max(0, x))
    }

    /// Flash on the cut into shot `i` (or on every cut when `i` is nil).
    public static func setFlash(_ m: inout Montage, at i: Int?, _ on: Bool) {
        if let i {
            guard m.shots.indices.contains(i) else { return }
            m.shots[i].flash = on
        } else {
            for k in m.shots.indices { m.shots[k].flash = on }
        }
    }

    /// Dynamic Zoom on shot `i` (or on every shot when `i` is nil).
    public static func setZoom(_ m: inout Montage, at i: Int?, _ on: Bool) {
        if let i {
            guard m.shots.indices.contains(i) else { return }
            m.shots[i].zoom = on
        } else {
            for k in m.shots.indices { m.shots[k].zoom = on }
        }
    }

    /// Moves the in-point inside the source clip, keeping the length (slip).
    public static func slip(_ m: inout Montage, at i: Int, sourceStart: Double, clipDuration: Double) {
        guard m.shots.indices.contains(i) else { return }
        let d = m.shots[i].duration
        m.shots[i].sourceStart = min(max(0, sourceStart), max(0, clipDuration - d))
    }

    /// Length a shot can take at index `i`: snapped so its cut lands on the nearest beat
    /// (when `music` is given), at least `minShot`, inside the clip and the max duration.
    public static func snappedDuration(_ m: Montage, at i: Int, proposed: Double, sourceStart: Double,
                                       clipDuration: Double, music: MusicAnalysis?, maxDuration: Double = 30) -> Double {
        let start = m.startTime(of: i)
        var d = proposed
        if let music, !music.beats.isEmpty {
            let absEnd = m.musicStart + start + proposed
            if let b = music.nearestBeat(to: absEnd), abs(music.beats[b] - absEnd) < music.beatInterval * 0.5 {
                d = music.beats[b] - m.musicStart - start
            }
        }
        let others = m.totalDuration - m.shots[i].duration
        let maxD = max(minShot, min(clipDuration - sourceStart, maxDuration - others))
        if d > maxD + 1e-9 {
            d = maxD
            // Hitting a limit: fall back to the last beat that still fits.
            if let music, let b = music.beats.lastIndex(where: { $0 <= m.musicStart + start + maxD + 1e-9 }),
               music.beats[b] - m.musicStart - start >= minShot {
                d = music.beats[b] - m.musicStart - start
            }
        }
        return max(minShot, d)
    }

    /// Changes the length of a shot (its out-point). With `music`, the cut snaps to the nearest beat.
    public static func setDuration(_ m: inout Montage, at i: Int, duration proposed: Double,
                                   clipDuration: Double, music: MusicAnalysis?, maxDuration: Double = 30) {
        guard m.shots.indices.contains(i) else { return }
        let d = snappedDuration(m, at: i, proposed: proposed, sourceStart: m.shots[i].sourceStart,
                                clipDuration: clipDuration, music: music, maxDuration: maxDuration)
        m.shots[i].duration = d
        if let music { m.shots[i].beatCount = max(1, Int((d / music.beatInterval).rounded())) }
    }

    /// Trims the start of the shot: in-point and length change together, the out-point in the
    /// clip stays. With `music`, the new length keeps the next cut on a beat.
    public static func trimStart(_ m: inout Montage, at i: Int, sourceStart proposed: Double,
                                 music: MusicAnalysis? = nil, maxDuration: Double = 30) {
        guard m.shots.indices.contains(i) else { return }
        let shot = m.shots[i]
        let wanted = shot.sourceEnd - min(max(0, proposed), shot.sourceEnd - minShot)
        // Out-point is fixed, so the room is limited by the in-point reaching 0.
        var d = snappedDuration(m, at: i, proposed: wanted, sourceStart: 0, clipDuration: shot.sourceEnd,
                                music: music, maxDuration: maxDuration)
        d = min(d, shot.sourceEnd)
        m.shots[i].sourceStart = shot.sourceEnd - d
        m.shots[i].duration = d
        if let music { m.shots[i].beatCount = max(1, Int((d / music.beatInterval).rounded())) }
    }

    // MARK: Pieces marked by hand (source viewer → timeline)

    /// Where a piece dropped at `time` (seconds on the timeline) goes: before the first shot
    /// whose middle is after `time`, so dropping on the left half of a shot puts it before,
    /// on the right half after. Past the end it goes last.
    public static func insertionIndex(_ m: Montage, at time: Double) -> Int {
        var start: Double = 0
        for (i, s) in m.shots.enumerated() {
            let middle: Double = start + s.duration / 2
            if time < middle { return i }
            start += s.duration
        }
        return m.shots.count
    }

    /// Length for a piece starting at `absStart` in the music: the beat nearest to the length
    /// Levi marked, between `minShot` and `room`. Without a beat that fits, the marked length.
    static func beatLength(absStart: Double, proposed: Double, room: Double, music: MusicAnalysis) -> Double {
        var best: Double? = nil
        for b in music.beats {
            let len: Double = b - absStart
            if len < minShot - 1e-9 { continue }
            if len > room + 1e-9 { break }
            if best == nil || abs(len - proposed) < abs(best! - proposed) { best = len }
        }
        return best ?? min(proposed, room)
    }

    /// Puts the piece `sourceIn…sourceOut` of a clip on the timeline as a new shot at `index`.
    /// The in-point stays where Levi marked it; the out-point moves to the nearest beat (with
    /// `music`), so this cut and every cut after it stay on the beat. The shots after it move
    /// later; if the video passes `maxDuration`, the end is shortened (on a beat) or the last
    /// shots drop out. Returns the new shot's id, or nil when there is no room at that point.
    @discardableResult
    public static func insert(_ m: inout Montage, clipID: String, sourceIn: Double, sourceOut: Double,
                              clipDuration: Double, at index: Int, cropX: Double = 0.5,
                              music: MusicAnalysis?, maxDuration: Double = 30) -> UUID? {
        guard clipDuration >= minShot else { return nil }
        let i: Int = max(0, min(index, m.shots.count))
        let inPoint: Double = min(max(0, sourceIn), clipDuration - minShot)
        let outPoint: Double = min(clipDuration, max(sourceOut, inPoint + minShot))
        let start: Double = m.startTime(of: i)
        let room: Double = min(clipDuration - inPoint, maxDuration - start)
        guard room >= minShot - 1e-9 else { return nil }
        var d: Double = min(outPoint - inPoint, room)
        var beats = 0
        if let music, !music.beats.isEmpty {
            d = beatLength(absStart: m.musicStart + start, proposed: d, room: room, music: music)
            beats = max(1, Int((d / music.beatInterval).rounded()))
        }
        let shot = Shot(clipID: clipID, sourceStart: inPoint, duration: max(minShot, d),
                        cropX: min(1, max(0, cropX)), beatCount: beats)
        m.shots.insert(shot, at: i)
        fitTail(&m, keeping: shot.id, music: music, maxDuration: maxDuration)
        return shot.id
    }

    /// Shortens the end of the video to `maxDuration`: the last shot ends on an earlier beat,
    /// or drops out when too little of it would stay. The shot `keeping` is never touched.
    static func fitTail(_ m: inout Montage, keeping id: UUID, music: MusicAnalysis?, maxDuration: Double) {
        while m.totalDuration > maxDuration + 1e-6, let last = m.shots.last, last.id != id {
            let k: Int = m.shots.count - 1
            let excess: Double = m.totalDuration - maxDuration
            var d: Double = last.duration - excess
            if d < minShot {
                m.shots.removeLast()
                continue
            }
            if let music {
                let shotStart: Double = m.musicStart + m.startTime(of: k)
                if let b = music.beats.lastIndex(where: { $0 <= shotStart + d + 1e-9 }),
                   music.beats[b] - shotStart >= minShot {
                    d = music.beats[b] - shotStart
                }
                m.shots[k].beatCount = max(1, Int((d / music.beatInterval).rounded()))
            }
            m.shots[k].duration = d
        }
    }

    /// "Swap this shot": the AI picks another piece of the same length (another moment of the
    /// same clip, or another clip) and leaves the rest of the edit untouched.
    @discardableResult
    public static func replace(_ m: inout Montage, at i: Int, clips: [ClipAnalysis], attempt: Int) -> Bool {
        guard m.shots.indices.contains(i) else { return false }
        let shot = m.shots[i]
        var usedByClip: [String: [ClosedRange<Double>]] = [:]
        for s in m.shots { usedByClip[s.clipID, default: []].append(s.sourceStart...s.sourceEnd) }
        // Neighbours should not show the same clip if we can avoid it.
        let neighbours = Set([i - 1, i + 1].compactMap { m.shots.indices.contains($0) ? m.shots[$0].clipID : nil })

        func collect(_ used: [String: [ClosedRange<Double>]]) -> [Segment] {
            var out: [Segment] = []
            for clip in clips where clip.duration >= shot.duration {
                if let seg = SegmentPicker.bestSegment(in: clip, duration: shot.duration, avoiding: used[clip.id] ?? []) {
                    var s = seg
                    if clip.id != shot.clipID, neighbours.contains(clip.id) { s.score -= 0.3 }
                    out.append(s)
                }
            }
            return out
        }
        var candidates = collect(usedByClip)
        if candidates.isEmpty {
            // Everything is in use: allow repeating material, but never the same piece again.
            candidates = collect([shot.clipID: [shot.sourceStart...shot.sourceEnd]])
        }
        candidates.sort { $0.score > $1.score }
        guard !candidates.isEmpty else { return false }
        let pick = candidates[attempt % candidates.count]
        m.shots[i].clipID = pick.clipID
        m.shots[i].sourceStart = pick.start
        m.shots[i].cropX = pick.focusX
        return true
    }
}

/// Undo / redo of montages.
public struct EditHistory: Sendable {
    public private(set) var current: Montage
    private var past: [Montage] = []
    private var future: [Montage] = []
    public let limit: Int

    public init(_ m: Montage = Montage(), limit: Int = 200) {
        current = m
        self.limit = limit
    }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    public mutating func apply(_ edit: (inout Montage) -> Void) {
        var next = current
        edit(&next)
        guard next != current else { return }
        commit(next)
    }

    public mutating func commit(_ next: Montage) {
        past.append(current)
        if past.count > limit { past.removeFirst() }
        future.removeAll()
        current = next
    }

    /// Replace without an undo step (used while a handle is being dragged).
    public mutating func setLive(_ next: Montage) { current = next }

    /// Ends a drag that started from `base`: one undo step for the whole gesture.
    public mutating func finishLive(from base: Montage) {
        guard base != current else { return }
        past.append(base)
        if past.count > limit { past.removeFirst() }
        future.removeAll()
    }

    public mutating func undo() {
        guard let prev = past.popLast() else { return }
        future.append(current)
        current = prev
    }

    public mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(current)
        current = next
    }
}
