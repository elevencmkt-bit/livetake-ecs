import Foundation

/// What the AI knows about the music track: the beat grid, the "1" of each bar and how
/// much energy each beat carries (calm part, build-up, drop).
public struct MusicAnalysis: Codable, Equatable, Sendable {
    public enum Section: String, Codable, Sendable { case calm, build, peak }

    public var duration: Double
    public var bpm: Double
    /// Beat times in seconds, ascending.
    public var beats: [Double]
    /// Index (0...3) of the first downbeat in `beats`.
    public var downbeatPhase: Int
    /// Energy of each beat, 0...1 (relative to the track).
    public var energy: [Double]

    public init(duration: Double, bpm: Double, beats: [Double], downbeatPhase: Int, energy: [Double]) {
        self.duration = duration
        self.bpm = bpm
        self.beats = beats
        self.downbeatPhase = downbeatPhase
        self.energy = energy
    }

    public var beatInterval: Double { bpm > 0 ? 60 / bpm : 0.5 }

    public func isDownbeat(_ beatIndex: Int) -> Bool {
        ((beatIndex - downbeatPhase) % 4 + 4) % 4 == 0
    }

    /// Smoothed energy around a beat, mapped to a section.
    public func section(atBeat i: Int) -> Section {
        guard !energy.isEmpty else { return .build }
        let lo = max(0, i - 2), hi = min(energy.count - 1, i + 2)
        guard lo <= hi else { return .build }
        let e = energy[lo...hi].reduce(0, +) / Double(hi - lo + 1)
        if e < 0.38 { return .calm }
        if e > 0.68 { return .peak }
        return .build
    }

    /// Index of the beat closest to `time`.
    public func nearestBeat(to time: Double) -> Int? {
        guard !beats.isEmpty else { return nil }
        var lo = 0, hi = beats.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if beats[mid] < time { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(beats[lo - 1] - time) <= abs(beats[lo] - time) { return lo - 1 }
        return lo
    }

    /// First beat index at or after `time`.
    public func firstBeat(atOrAfter time: Double) -> Int? {
        beats.firstIndex { $0 >= time - 1e-6 }
    }
}

/// Beat tracking on raw mono samples (no external libraries, runs on any Mac):
/// spectral-flux onset envelope → tempo by autocorrelation → beat positions by dynamic
/// programming (Ellis 2007) → downbeat phase and per-beat energy.
public enum BeatAnalyzer {
    public static let preferredSampleRate: Double = 22_050
    static let frameSize = 1024
    static let hop = 512

    public static func analyze(samples: [Float], sampleRate: Double) -> MusicAnalysis {
        let duration = Double(samples.count) / sampleRate
        let fps = sampleRate / Double(hop)
        let (onset, rms) = onsetEnvelope(samples, sampleRate: sampleRate)
        guard onset.count > 16 else {
            return MusicAnalysis(duration: duration, bpm: 120, beats: fixedGrid(bpm: 120, duration: duration),
                                 downbeatPhase: 0, energy: [])
        }
        let period = estimatePeriod(onset, fps: fps)            // in frames
        let bpm = 60 * fps / period
        var beatFrames = trackBeats(onset, period: period)
        if beatFrames.count < 4 {
            beatFrames = stride(from: 0.0, to: Double(onset.count), by: period).map { Int($0) }
        }
        // A frame's onset shows up when the attack enters the end of its window.
        let latency = 0.75 * Double(frameSize) / sampleRate
        let beats = beatFrames.map { min(duration, Double($0) / fps + latency) }

        // Downbeat: the phase of 4 whose beats carry the strongest onsets + energy.
        var bestPhase = 0
        var bestScore = -Double.infinity
        for phase in 0..<4 {
            var s = 0.0
            var n = 0
            for (i, f) in beatFrames.enumerated() where i % 4 == phase {
                s += onset[f] + 0.5 * rms[f]
                n += 1
            }
            let mean = n > 0 ? s / Double(n) : 0
            if mean > bestScore { bestScore = mean; bestPhase = phase }
        }

        // Energy per beat: mean loudness over the beat interval, log scaled and normalised.
        var energy: [Double] = []
        for (i, f) in beatFrames.enumerated() {
            let end = i + 1 < beatFrames.count ? beatFrames[i + 1] : min(rms.count, f + Int(period))
            let slice = rms[f..<max(f + 1, min(end, rms.count))]
            let m = slice.reduce(0, +) / Double(max(1, slice.count))
            energy.append(log10(1e-6 + m))
        }
        if let lo = energy.sorted().dropFirst(energy.count / 20).first,
           let hi = energy.sorted().dropLast(energy.count / 20).last, hi > lo {
            energy = energy.map { min(1, max(0, ($0 - lo) / (hi - lo))) }
        } else {
            energy = energy.map { _ in 0.5 }
        }
        return MusicAnalysis(duration: duration, bpm: (bpm * 10).rounded() / 10, beats: beats,
                             downbeatPhase: bestPhase, energy: energy)
    }

    static func fixedGrid(bpm: Double, duration: Double) -> [Double] {
        stride(from: 0.0, to: duration, by: 60 / bpm).map { $0 }
    }

    /// Onset strength per hop: flux of log energy in 24 log-spaced bands (40 Hz–10 kHz, like a
    /// mel scale, so kicks and snares count as much as hi-hats), half-wave rectified; plus RMS.
    static func onsetEnvelope(_ x: [Float], sampleRate: Double = preferredSampleRate) -> (onset: [Double], rms: [Double]) {
        let n = frameSize
        let frames = x.count >= n ? (x.count - n) / hop + 1 : 0
        guard frames > 0 else { return ([], []) }
        var window = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let phase: Double = 2 * Double.pi * Double(i) / Double(n)
            window[i] = 0.5 - 0.5 * cos(phase)
        }
        let fft = FFT(size: n)
        let bandCount = 24
        let lo = 40.0, hi = min(10_000, sampleRate / 2 - 1)
        var bands: [Range<Int>] = []
        for b in 0..<bandCount {
            let ratio: Double = hi / lo
            let f0: Double = lo * pow(ratio, Double(b) / Double(bandCount))
            let f1: Double = lo * pow(ratio, Double(b + 1) / Double(bandCount))
            let bin0: Double = (f0 * Double(n) / sampleRate).rounded(.down)
            let bin1: Double = (f1 * Double(n) / sampleRate).rounded(.down)
            let k0: Int = max(1, Int(bin0))
            let k1: Int = max(k0 + 1, min(n / 2, Int(bin1)))
            bands.append(k0..<k1)
        }
        var prev = [Double](repeating: 0, count: bandCount)
        var flux = [Double](repeating: 0, count: frames)
        var rms = [Double](repeating: 0, count: frames)
        var re = [Double](repeating: 0, count: n)
        var im = [Double](repeating: 0, count: n)
        for f in 0..<frames {
            let base = f * hop
            var e = 0.0
            for i in 0..<n {
                let v = Double(x[base + i])
                e += v * v
                re[i] = v * window[i]
                im[i] = 0
            }
            rms[f] = (e / Double(n)).squareRoot()
            fft.transform(&re, &im)
            var s = 0.0
            for (b, r) in bands.enumerated() {
                var p = 0.0
                for k in r { p += re[k] * re[k] + im[k] * im[k] }
                let mag = log1p(100 * p)
                let d = mag - prev[b]
                if f > 0, d > 0 { s += d }
                prev[b] = mag
            }
            flux[f] = s
        }
        // Remove the slowly moving average so only attacks remain.
        let w = 16
        var out = [Double](repeating: 0, count: frames)
        var acc = 0.0
        var q: [Double] = []
        q.reserveCapacity(frames)
        for f in 0..<frames {
            acc += flux[f]
            q.append(flux[f])
            if q.count > 2 * w { acc -= q[q.count - 2 * w - 1] }
            let mean = acc / Double(min(q.count, 2 * w))
            out[f] = max(0, flux[f] - mean)
        }
        let peak = out.max() ?? 1
        if peak > 0 { out = out.map { $0 / peak } }
        return (out, rms)
    }

    /// Beat period in frames: autocorrelation weighted toward ~115 BPM.
    static func estimatePeriod(_ onset: [Double], fps: Double) -> Double {
        let minLag = Int(60 * fps / 200), maxLag = min(onset.count - 1, Int(60 * fps / 60))
        guard maxLag > minLag + 2 else { return 60 * fps / 120 }
        var ac = [Double](repeating: 0, count: maxLag + 2)
        for lag in minLag...(maxLag + 1) where lag < onset.count {
            var s = 0.0
            for i in lag..<onset.count { s += onset[i] * onset[i - lag] }
            ac[lag] = s / Double(onset.count - lag)
        }
        var best = minLag
        var bestScore = -Double.infinity
        for lag in minLag...maxLag {
            let bpm = 60 * fps / Double(lag)
            // Tempo prior around 115 BPM: avoids locking on half or double time.
            let weight = exp(-0.5 * pow(log2(bpm / 115) / 0.6, 2))
            // Reward lags whose double also correlates (true beat, not off-beat).
            let harmonic = 2 * lag <= maxLag + 1 ? 0.5 * ac[min(ac.count - 1, 2 * lag)] : 0
            let score = (ac[lag] + harmonic) * weight
            if score > bestScore { bestScore = score; best = lag }
        }
        // Parabolic refinement for a fractional period.
        if best > minLag, best < maxLag {
            let a = ac[best - 1], b = ac[best], c = ac[best + 1]
            let denom = a - 2 * b + c
            if denom != 0 {
                let delta = 0.5 * (a - c) / denom
                if abs(delta) < 1 { return Double(best) + delta }
            }
        }
        return Double(best)
    }

    /// Dynamic-programming beat tracker: each beat lands on an onset while keeping the
    /// spacing close to the tempo.
    static func trackBeats(_ onset: [Double], period: Double, tightness: Double = 100) -> [Int] {
        let n = onset.count
        var score = [Double](repeating: 0, count: n)
        var back = [Int](repeating: -1, count: n)
        let lo = Int((period / 2).rounded(.down)), hi = Int((period * 2).rounded(.up))
        for t in 0..<n {
            var best = 0.0
            var arg = -1
            if t - lo >= 0 {
                for prev in max(0, t - hi)...(t - max(1, lo)) {
                    let r = log(Double(t - prev) / period)
                    let s = score[prev] - tightness * r * r
                    if arg < 0 || s > best { best = s; arg = prev }
                }
            }
            score[t] = onset[t] + (arg >= 0 ? max(0, best) : 0)
            back[t] = (arg >= 0 && best > 0) ? arg : -1
        }
        // Start from the best-scoring frame in the last beat period.
        let tailStart = max(0, n - Int(period.rounded(.up)))
        var t = (tailStart..<n).max { score[$0] < score[$1] } ?? (n - 1)
        var beats: [Int] = []
        while t >= 0 {
            beats.append(t)
            t = back[t]
        }
        beats.reverse()
        // Extend the grid to the very beginning if the tracker started late.
        if let first = beats.first {
            var f = Double(first) - period
            var head: [Int] = []
            while f >= 0 { head.append(Int(f.rounded())); f -= period }
            beats = head.reversed() + beats
        }
        return beats
    }
}

/// Small radix-2 FFT (in place).
struct FFT {
    let size: Int
    let cosT: [Double]
    let sinT: [Double]
    let rev: [Int]

    init(size: Int) {
        precondition(size > 1 && size & (size - 1) == 0)
        self.size = size
        cosT = (0..<size / 2).map { cos(-2 * Double.pi * Double($0) / Double(size)) }
        sinT = (0..<size / 2).map { sin(-2 * Double.pi * Double($0) / Double(size)) }
        let bits = Int(log2(Double(size)))
        rev = (0..<size).map { i in
            var r = 0
            var v = i
            for _ in 0..<bits { r = (r << 1) | (v & 1); v >>= 1 }
            return r
        }
    }

    func transform(_ re: inout [Double], _ im: inout [Double]) {
        for i in 0..<size where i < rev[i] {
            re.swapAt(i, rev[i])
            im.swapAt(i, rev[i])
        }
        var len = 2
        while len <= size {
            let half = len / 2
            let step = size / len
            var i = 0
            while i < size {
                for j in 0..<half {
                    let c = cosT[j * step], s = sinT[j * step]
                    let a = i + j, b = a + half
                    let tr = re[b] * c - im[b] * s
                    let ti = re[b] * s + im[b] * c
                    re[b] = re[a] - tr
                    im[b] = im[a] - ti
                    re[a] += tr
                    im[a] += ti
                }
                i += len
            }
            len <<= 1
        }
    }
}
