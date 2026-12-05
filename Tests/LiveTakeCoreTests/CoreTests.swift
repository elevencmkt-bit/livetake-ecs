import XCTest
@testable import LiveTakeCore

/// Synthetic music: a kick on every beat (accent on the "1"), a hat on the off-beat,
/// and a quiet first half / loud second half.
func clickTrack(bpm: Double, seconds: Double, sr: Double = BeatAnalyzer.preferredSampleRate,
                offset: Double = 0.25) -> [Float] {
    var x = [Float](repeating: 0, count: Int(seconds * sr))
    let period = 60 / bpm
    var t = offset
    var n = 0
    var noise = SplitMix64(seed: 7)
    while t < seconds {
        let loud: Float = t < seconds / 2 ? 0.35 : 1.0
        let accent: Float = n % 4 == 0 ? 1.0 : 0.6
        let start = Int(t * sr)
        for i in 0..<Int(0.12 * sr) where start + i < x.count {
            let env = Float(exp(-Double(i) / (0.025 * sr)))
            x[start + i] += loud * accent * env * Float(sin(2 * Double.pi * 70 * Double(i) / sr))
        }
        let hat = Int((t + period / 2) * sr)
        for i in 0..<Int(0.03 * sr) where hat + i < x.count {
            let env = Float(exp(-Double(i) / (0.006 * sr)))
            x[hat + i] += 0.15 * loud * env * Float(noise.unit() * 2 - 1)
        }
        t += period
        n += 1
    }
    return x
}

func fakeClip(_ id: String, duration: Double, motion: Double = 0.4, recorded: Double? = nil,
              shakyEdges: Bool = true, peakAt: Double? = nil) -> ClipAnalysis {
    var samples: [FrameSample] = []
    var t = 0.0
    while t <= duration {
        var m = motion
        if let p = peakAt { m = max(0, motion + 0.5 * (1 - min(1, abs(t - p) / 1.0))) }
        let edge = shakyEdges && (t < 0.4 || t > duration - 0.4)
        samples.append(FrameSample(time: t, motion: m, shake: edge ? 0.9 : 0.05, sharpness: 0.7,
                                   exposure: 0.9, faces: 1, focusX: 0.4))
        t += 0.25
    }
    return ClipAnalysis(id: id, fileName: "\(id).MP4", duration: duration,
                        recordedAt: recorded.map { Date(timeIntervalSince1970: $0) }, samples: samples)
}

final class BeatAnalyzerTests: XCTestCase {
    func testTempoAndBeatsAt120() {
        let sr = BeatAnalyzer.preferredSampleRate
        let a = BeatAnalyzer.analyze(samples: clickTrack(bpm: 120, seconds: 40), sampleRate: sr)
        XCTAssertEqual(a.bpm, 120, accuracy: 3)
        XCTAssertGreaterThan(a.beats.count, 70)
        // Beats land on the clicks (offset 0.25 s, every 0.5 s) within 50 ms.
        let mid = a.beats.filter { $0 > 5 && $0 < 35 }
        for b in mid {
            let phase = (b - 0.25).truncatingRemainder(dividingBy: 0.5)
            XCTAssertLessThan(min(phase, 0.5 - phase), 0.05, "beat at \(b)")
        }
    }

    func testTempoAt95AndEnergyRises() {
        let sr = BeatAnalyzer.preferredSampleRate
        let a = BeatAnalyzer.analyze(samples: clickTrack(bpm: 95, seconds: 40), sampleRate: sr)
        XCTAssertEqual(a.bpm, 95, accuracy: 3)
        let half = a.energy.count / 2
        let first = a.energy[..<half].reduce(0, +) / Double(half)
        let second = a.energy[half...].reduce(0, +) / Double(a.energy.count - half)
        XCTAssertGreaterThan(second, first + 0.2)
    }

    func testDownbeatFollowsAccent() {
        let sr = BeatAnalyzer.preferredSampleRate
        let a = BeatAnalyzer.analyze(samples: clickTrack(bpm: 120, seconds: 30), sampleRate: sr)
        // The accented click is every 4th starting at 0.25 s: 0.25, 2.25, 4.25…
        var downbeats: [Double] = []
        for i in a.beats.indices where a.isDownbeat(i) {
            let t: Double = a.beats[i]
            if t > 4 && t < 26 { downbeats.append(t) }
        }
        XCTAssertFalse(downbeats.isEmpty)
        for d in downbeats {
            let phase = (d - 0.25).truncatingRemainder(dividingBy: 2.0)
            XCTAssertLessThan(min(phase, 2.0 - phase), 0.06, "downbeat at \(d)")
        }
    }
}

final class PlannerTests: XCTestCase {
    let music = BeatAnalyzer.analyze(samples: clickTrack(bpm: 120, seconds: 60), sampleRate: BeatAnalyzer.preferredSampleRate)

    func clips() -> [ClipAnalysis] {
        var out: [ClipAnalysis] = []
        for i in 0..<5 {
            let k = Double(i)
            out.append(fakeClip("C\(i)", duration: 6 + k, motion: 0.2 + 0.12 * k, recorded: 100 * k))
        }
        return out
    }

    func testMontageFitsThirtySecondsAndCutsOnBeats() {
        let m = CutPlanner.plan(music: music, clips: clips())
        XCTAssertFalse(m.shots.isEmpty)
        XCTAssertLessThanOrEqual(m.totalDuration, 30.05)
        XCTAssertGreaterThan(m.totalDuration, 20)
        var t = m.musicStart
        for s in m.shots {
            t += s.duration
            let b = music.nearestBeat(to: t)!
            XCTAssertLessThan(abs(music.beats[b] - t), 0.01, "cut at \(t) is not on a beat")
        }
    }

    func testDynamicRhythmNotEqualCuts() {
        let m = CutPlanner.plan(music: music, clips: clips())
        let counts = m.shots.map(\.beatCount)
        XCTAssertGreaterThan(Set(counts).count, 1, "all shots have the same length: \(counts)")
        // The last shot is cut to fit the 30 s, so it is left out of the rule.
        for i in 2..<(counts.count - 1) {
            XCTAssertFalse(counts[i] == counts[i - 1] && counts[i] == counts[i - 2], "3 equal in a row: \(counts)")
        }
    }

    func testShotsStayInsideClipsAndAvoidShakyEdges() {
        let cs = clips()
        let m = CutPlanner.plan(music: music, clips: cs)
        for s in m.shots {
            let c = cs.first { $0.id == s.clipID }!
            XCTAssertGreaterThanOrEqual(s.sourceStart, 0.4 - 1e-6)
            XCTAssertLessThanOrEqual(s.sourceEnd, c.duration - 0.4 + 1e-6)
        }
    }

    func testOpensWithBestClipThenChronological() {
        var cs = clips()
        cs[3] = fakeClip("C3", duration: 9, motion: 0.9, recorded: 300)
        let m = CutPlanner.plan(music: music, clips: cs.shuffled())
        XCTAssertEqual(m.shots.first?.clipID, "C3")
        let rest = m.shots.dropFirst().prefix(4).map(\.clipID)
        XCTAssertEqual(rest, ["C0", "C1", "C2", "C4"])
    }

    func testPicksTheMovingPartOfAClip() {
        let c = fakeClip("A", duration: 12, motion: 0.1, peakAt: 9)
        let seg = SegmentPicker.bestSegment(in: c, duration: 1.5)!
        XCTAssertTrue(seg.start <= 9 && seg.end >= 9, "segment \(seg.start)–\(seg.end)")
    }

    func testDefaultIsTheMiddleWithoutSignal() {
        let c = fakeClip("A", duration: 10, motion: 0.3, shakyEdges: false)
        let seg = SegmentPicker.bestSegment(in: c, duration: 2)!
        XCTAssertEqual(seg.start, 4, accuracy: 0.3)
    }

    func testSameSeedSameEditOtherSeedVaries() {
        let a = CutPlanner.plan(music: music, clips: clips(), options: PlanOptions(seed: 3))
        let b = CutPlanner.plan(music: music, clips: clips(), options: PlanOptions(seed: 3))
        XCTAssertEqual(a.shots.map(\.duration), b.shots.map(\.duration))
        let variants = Set((1...6).map { s in
            CutPlanner.plan(music: music, clips: clips(), options: PlanOptions(seed: UInt64(s))).shots.map(\.beatCount)
        })
        XCTAssertGreaterThan(variants.count, 1)
    }

    func testNoMomentIsRepeated() {
        let cs = (0..<3).map { fakeClip("R\($0)", duration: 5, recorded: Double($0)) }
        let m = CutPlanner.plan(music: music, clips: cs)
        XCTAssertFalse(m.shots.isEmpty)
        for (i, a) in m.shots.enumerated() {
            for b in m.shots[(i + 1)...] where b.clipID == a.clipID {
                let overlap = max(0, min(a.sourceEnd, b.sourceEnd) - max(a.sourceStart, b.sourceStart))
                XCTAssertLessThanOrEqual(overlap, 0.26 * min(a.duration, b.duration) + 1e-6, "\(a.clipID) repeated")
            }
        }
        // With enough clips, the same clip never appears twice in a row.
        let full = CutPlanner.plan(music: music, clips: clips())
        XCTAssertGreaterThan(full.totalDuration, 20)
        for (x, y) in zip(full.shots, full.shots.dropFirst()) { XCTAssertNotEqual(x.clipID, y.clipID) }
    }

    func testFewShortClipsStillWork() {
        let cs = [fakeClip("A", duration: 3), fakeClip("B", duration: 2.5)]
        let m = CutPlanner.plan(music: music, clips: cs)
        XCTAssertFalse(m.shots.isEmpty)
        XCTAssertLessThanOrEqual(m.totalDuration, 30)
    }

    func testNaturalFileOrderWithoutDates() {
        let cs = ["C0010", "C0002", "C0001"].map { fakeClip($0, duration: 5) }
        XCTAssertEqual(CutPlanner.chronological(cs).map(\.id), ["C0001", "C0002", "C0010"])
    }
}

final class TimelineEditTests: XCTestCase {
    let music = BeatAnalyzer.analyze(samples: clickTrack(bpm: 120, seconds: 60), sampleRate: BeatAnalyzer.preferredSampleRate)

    func sample() -> (Montage, [ClipAnalysis]) {
        let cs = (0..<4).map { fakeClip("C\($0)", duration: 8, recorded: Double($0)) }
        return (CutPlanner.plan(music: music, clips: cs), cs)
    }

    func testMoveRemoveDuplicateUndoRedo() {
        let (m, _) = sample()
        var h = EditHistory(m)
        let ids = m.shots.map(\.id)
        h.apply { TimelineEdit.move(&$0, from: 0, to: 2) }
        XCTAssertEqual(h.current.shots[2].id, ids[0])
        h.apply { TimelineEdit.remove(&$0, at: 1) }
        XCTAssertEqual(h.current.shots.count, ids.count - 1)
        h.undo()
        h.undo()
        XCTAssertEqual(h.current, m)
        h.redo()
        XCTAssertEqual(h.current.shots[2].id, ids[0])
        XCTAssertTrue(h.canRedo)
        h.apply { TimelineEdit.setCrop(&$0, at: 0, x: 0) }
        XCTAssertFalse(h.canRedo)
    }

    func testDurationSnapsToBeatAndRespectsLimits() {
        let (m0, cs) = sample()
        var m = m0
        let i = 1
        TimelineEdit.setDuration(&m, at: i, duration: m.shots[i].duration + 0.43, clipDuration: 8, music: music)
        let end = m.musicStart + m.startTime(of: i) + m.shots[i].duration
        let b = music.nearestBeat(to: end)!
        XCTAssertLessThan(abs(music.beats[b] - end), 0.01)
        XCTAssertLessThanOrEqual(m.totalDuration, 30.01)
        TimelineEdit.setDuration(&m, at: i, duration: 100, clipDuration: 8, music: nil)
        XCTAssertLessThanOrEqual(m.shots[i].sourceEnd, 8 + 1e-6)
        _ = cs
    }

    func testReplaceChangesOnlyThatShot() {
        let (m0, cs) = sample()
        var m = m0
        XCTAssertTrue(TimelineEdit.replace(&m, at: 2, clips: cs, attempt: 0))
        for i in m.shots.indices where i != 2 { XCTAssertEqual(m.shots[i], m0.shots[i]) }
        XCTAssertEqual(m.shots[2].duration, m0.shots[2].duration)
        XCTAssertNotEqual([m.shots[2].clipID, "\(m.shots[2].sourceStart)"],
                          [m0.shots[2].clipID, "\(m0.shots[2].sourceStart)"])
    }

    func testTrimStartKeepsOutPoint() {
        let (m0, _) = sample()
        var m = m0
        let out = m.shots[0].sourceEnd
        TimelineEdit.trimStart(&m, at: 0, sourceStart: m.shots[0].sourceStart + 0.3)
        XCTAssertEqual(m.shots[0].sourceEnd, out, accuracy: 1e-9)
    }

    /// A click on the timeline selects exactly the shot drawn under the cursor, at any zoom,
    /// with short and long shots, at the start and at the end; nothing outside the edit.
    func testClickSelectsTheShotUnderTheCursor() {
        let durations: [Double] = [0.25, 3.5, 0.4, 0.3, 2.0, 0.26]
        let m = Montage(shots: durations.map { Shot(clipID: "c", sourceStart: 0, duration: $0) })
        for zoom in [18.0, 46.0, 140.0] {
            var start = 0.0
            for (i, d) in durations.enumerated() {
                // Left edge, middle and right edge (in points) of each block as drawn.
                let left: Double = start * zoom + 0.5
                let right: Double = (start + d) * zoom - 2.5
                for x in [left, (left + right) / 2, right] {
                    XCTAssertEqual(m.shotIndex(clickedAt: x / zoom), i, "zoom \(zoom), shot \(i), x \(x)")
                }
                start += d
            }
            XCTAssertNil(m.shotIndex(clickedAt: -1 / zoom))
            XCTAssertNil(m.shotIndex(clickedAt: m.totalDuration + 4 / zoom))
        }
    }
    // MARK: Pieces marked in the source viewer

    func testDropPositionPicksTheGapUnderTheCursor() {
        let m = Montage(shots: [2.0, 1.0, 3.0].map { Shot(clipID: "c", sourceStart: 0, duration: $0) })
        XCTAssertEqual(TimelineEdit.insertionIndex(m, at: -1), 0)
        XCTAssertEqual(TimelineEdit.insertionIndex(m, at: 0.9), 0)   // left half of shot 1
        XCTAssertEqual(TimelineEdit.insertionIndex(m, at: 1.1), 1)   // right half of shot 1
        XCTAssertEqual(TimelineEdit.insertionIndex(m, at: 2.6), 2)
        XCTAssertEqual(TimelineEdit.insertionIndex(m, at: 5.0), 3)
        XCTAssertEqual(TimelineEdit.insertionIndex(m, at: 40), 3)
        XCTAssertEqual(TimelineEdit.insertionIndex(Montage(), at: 3), 0)
    }

    func testInsertedPieceLandsOnTheBeatAndKeepsTheOthersOnIt() {
        let (m0, _) = sample()
        var m = m0
        // Make room under 30 s so nothing is trimmed in this check.
        while m.totalDuration > 24 { m.shots.removeLast() }
        let before = m
        let id = TimelineEdit.insert(&m, clipID: "C2", sourceIn: 1.3, sourceOut: 2.77, clipDuration: 8,
                                     at: 2, cropX: 0.3, music: music)
        XCTAssertNotNil(id)
        XCTAssertEqual(m.shots.count, before.shots.count + 1)
        XCTAssertEqual(m.shots[2].id, id)
        XCTAssertEqual(m.shots[2].clipID, "C2")
        XCTAssertEqual(m.shots[2].sourceStart, 1.3, accuracy: 1e-9)      // in-point as marked
        XCTAssertEqual(m.shots[2].cropX, 0.3, accuracy: 1e-9)
        XCTAssertEqual(m.shots[2].duration, 1.47, accuracy: music.beatInterval / 2 + 1e-6)
        // Shots before it untouched; shots after it unchanged, only later.
        XCTAssertEqual(Array(m.shots[0..<2]), Array(before.shots[0..<2]))
        XCTAssertEqual(Array(m.shots[3...]), Array(before.shots[2...]))
        // Every cut still on a beat. The new cut is exact; the later ones move by whole beats,
        // and detected beats can differ by one analysis hop (23 ms, less than a frame).
        for k in m.shots.indices {
            let end = m.musicStart + m.startTime(of: k) + m.shots[k].duration
            let b = music.nearestBeat(to: end)!
            XCTAssertLessThan(abs(music.beats[b] - end), k <= 2 ? 0.001 : 0.04, "cut after shot \(k)")
        }
        // One undo step brings the edit back.
        var h = EditHistory(before)
        h.apply { _ = TimelineEdit.insert(&$0, clipID: "C2", sourceIn: 1.3, sourceOut: 2.77, clipDuration: 8, at: 2, music: self.music) }
        h.undo()
        XCTAssertEqual(h.current, before)
    }

    func testInsertKeepsTheVideoUnderTheLimit() {
        // 29 s on the beat grid: 14 shots of 4 beats and one of 2.
        let b = music.beats
        var shots: [Shot] = []
        var k = 4
        for n in 0..<15 {
            let len = n < 14 ? 4 : 2
            shots.append(Shot(clipID: "C\(n % 4)", sourceStart: 1, duration: b[k + len] - b[k], beatCount: len))
            k += len
        }
        var m = Montage(shots: shots, musicStart: b[4])
        XCTAssertGreaterThan(m.totalDuration, 28)
        XCTAssertLessThan(m.totalDuration, 30)
        let id = TimelineEdit.insert(&m, clipID: "C1", sourceIn: 2, sourceOut: 4, clipDuration: 8, at: 1, music: music)!
        XCTAssertLessThanOrEqual(m.totalDuration, 30 + 1e-6)
        XCTAssertEqual(m.index(of: id), 1)
        XCTAssertEqual(m.shots[1].sourceStart, 2, accuracy: 1e-9)
        XCTAssertTrue(m.shots.allSatisfy { $0.duration >= TimelineEdit.minShot - 1e-9 })
        // The last cut is still on a beat.
        let end = m.musicStart + m.totalDuration
        XCTAssertLessThan(abs(music.beats[music.nearestBeat(to: end)!] - end), 0.01)
    }

    func testInsertStaysInsideTheClipAndNeedsRoom() {
        var m = Montage()
        // Out-point past the end of the clip, no music: clamped to the clip.
        let id = TimelineEdit.insert(&m, clipID: "c", sourceIn: 4.5, sourceOut: 9, clipDuration: 5, at: 0, music: nil)
        XCTAssertNotNil(id)
        XCTAssertLessThanOrEqual(m.shots[0].sourceEnd, 5 + 1e-9)
        XCTAssertGreaterThanOrEqual(m.shots[0].duration, TimelineEdit.minShot - 1e-9)
        // A full 30 s video has no room at its very end.
        var full = Montage(shots: [Shot(clipID: "c", sourceStart: 0, duration: 30)])
        XCTAssertNil(TimelineEdit.insert(&full, clipID: "c", sourceIn: 0, sourceOut: 2, clipDuration: 5,
                                         at: 1, music: nil))
        XCTAssertEqual(full.shots.count, 1)
    }
}
