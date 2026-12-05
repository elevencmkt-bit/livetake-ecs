import Foundation

/// Waveform peaks for drawing the music track.
public enum Waveform {
    public static func peaks(_ samples: [Float], buckets: Int) -> [Float] {
        guard buckets > 0, !samples.isEmpty else { return [] }
        let per = max(1, samples.count / buckets)
        var out: [Float] = []
        out.reserveCapacity(buckets)
        var i = 0
        while i < samples.count, out.count < buckets {
            let end = min(samples.count, i + per)
            var m: Float = 0
            for j in i..<end { m = max(m, abs(samples[j])) }
            out.append(m)
            i = end
        }
        let top = out.max() ?? 1
        return top > 0 ? out.map { $0 / top } : out
    }
}

/// A royalty-free test beat generated in code (kick, snare, hats and a bass line), so the app
/// can be tried before Levi drops the real, licensed track. Never for client videos.
public enum TestTrack {
    public static func generate(bpm: Double = 118, seconds: Double = 45, sampleRate: Double = 44_100) -> [Float] {
        let n = Int(seconds * sampleRate)
        var x = [Float](repeating: 0, count: n)
        let beat = 60 / bpm
        var rng = SplitMix64(seed: 11)
        let bassNotes: [Double] = [55, 55, 65.41, 49]   // A1 A1 C2 G1, one per bar
        func add(_ start: Double, _ len: Double, _ f: (Double) -> Double) {
            let s = Int(start * sampleRate)
            let l = Int(len * sampleRate)
            for i in 0..<l where s + i < n { x[s + i] += Float(f(Double(i) / sampleRate)) }
        }
        var b = 0
        var t = 0.0
        while t < seconds {
            let bar = b / 4
            // Arc: intro (hats + kick), build (snare), drop (everything louder), then repeat.
            let part = (bar / 4) % 3
            let gain = [0.45, 0.7, 1.0][part]
            add(t, 0.35) { u in gain * 0.9 * exp(-u * 9) * sin(2 * .pi * (48 + 90 * exp(-u * 30)) * u) }
            if b % 2 == 1, part > 0 {
                let s = Int(t * sampleRate)
                for i in 0..<Int(0.18 * sampleRate) where s + i < n {
                    let u = Double(i) / sampleRate
                    x[s + i] += Float(gain * 0.35 * exp(-u * 18) * (rng.unit() * 2 - 1) + gain * 0.2 * exp(-u * 25) * sin(2 * .pi * 190 * u))
                }
            }
            for h in 0..<2 {
                let ht = t + Double(h) * beat / 2
                let s = Int(ht * sampleRate)
                for i in 0..<Int(0.04 * sampleRate) where s + i < n {
                    let u = Double(i) / sampleRate
                    x[s + i] += Float(gain * (h == 1 ? 0.12 : 0.07) * exp(-u * 90) * (rng.unit() * 2 - 1))
                }
            }
            if part > 0 {
                let f = bassNotes[bar % 4]
                add(t, beat * 0.9) { u in gain * 0.22 * exp(-u * 2.5) * (sin(2 * .pi * f * u) + 0.3 * sin(4 * .pi * f * u)) }
            }
            t += beat
            b += 1
        }
        let peak = x.map { abs($0) }.max() ?? 1
        return peak > 0 ? x.map { $0 / peak * 0.85 } : x
    }

    /// 16-bit mono PCM WAV.
    public static func wavData(_ samples: [Float], sampleRate: Int) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        for s in samples {
            let v = Int16(max(-1, min(1, s)) * 32767)
            u16(UInt16(bitPattern: v))
        }
        return d
    }
}
