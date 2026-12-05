import AVFoundation
import AppKit
import Combine
import Foundation
import LiveTakeCore
import LiveTakeMedia
import SwiftUI

public struct ClipItem: Identifiable, Equatable {
    public enum Status: Equatable { case analyzing, ready, failed(String) }
    public let id: String
    public let url: URL
    public var analysis: ClipAnalysis?
    public var thumbnail: CGImage?
    public var status: Status

    public static func == (a: ClipItem, b: ClipItem) -> Bool {
        a.id == b.id && a.status == b.status && a.analysis == b.analysis && (a.thumbnail == nil) == (b.thumbnail == nil)
    }
}

/// State of the editor. Everything the views show comes from here.
@MainActor
public final class EditorModel: ObservableObject {
    public enum ExportState: Equatable { case idle, exporting(Double), done(URL, Double), failed(String) }

    @Published public private(set) var clips: [ClipItem] = []
    @Published public private(set) var musicURL: URL?
    @Published public private(set) var music: MusicAnalysis?
    @Published public private(set) var waveform: [Float] = []
    @Published public private(set) var musicBusy = false
    @Published public private(set) var history = EditHistory()
    @Published public var selectedShotID: UUID?
    @Published public private(set) var isPlaying = false
    @Published public private(set) var currentTime: Double = 0
    @Published public var exportState: ExportState = .idle
    @Published public var notice: String?
    @Published public var zoom: Double = 46          // points per second on the timeline
    @Published public private(set) var thumbs: [String: CGImage] = [:]
    @Published public private(set) var lastTimings: [String: Double] = [:]

    public let player = AVPlayer()
    public let isDemo: Bool
    public var maxDuration: Double = 30

    private var seed: UInt64 = 0
    private var replaceAttempts: [UUID: Int] = [:]
    private var liveBase: Montage?
    private var previewTask: Task<Void, Never>?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var pendingThumbs: Set<String> = []
    private var analysisQueue: [URL] = []
    private var runningAnalyses = 0
    private var clipsAddedAt: Date?

    public var montage: Montage { history.current }
    public var selectedIndex: Int? { selectedShotID.flatMap { montage.index(of: $0) } }
    public var readyClips: [ClipAnalysis] { clips.compactMap(\.analysis) }
    public var canAutoEdit: Bool { music != nil && !readyClips.isEmpty }
    public var isAnalyzing: Bool { clips.contains { $0.status == .analyzing } || musicBusy }

    public static var outputFolder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("LiveTake")
    }

    public init(demo: Bool = false) {
        isDemo = demo
        player.actionAtItemEnd = .pause
        if !demo {
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.currentTime = t.seconds.isFinite ? t.seconds : 0
                    self.isPlaying = self.player.rate != 0
                }
            }
        }
    }

    // MARK: Media

    public static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "mts", "mxf"]
    public static let audioExtensions: Set<String> = ["mp3", "m4a", "wav", "aif", "aiff", "aac", "caf"]

    public func handleDrop(_ urls: [URL]) {
        let videos = urls.filter { Self.videoExtensions.contains($0.pathExtension.lowercased()) }
        let audio = urls.first { Self.audioExtensions.contains($0.pathExtension.lowercased()) }
        if !videos.isEmpty { addClips(videos) }
        if let audio { setMusic(audio) }
        if videos.isEmpty, audio == nil { notice = "Drop video clips (MP4/MOV) or a music file (MP3/M4A/WAV)." }
    }

    public func addClips(_ urls: [URL]) {
        clipsAddedAt = Date()
        for url in urls {
            var id = url.deletingPathExtension().lastPathComponent
            if clips.contains(where: { $0.url == url }) { continue }
            var n = 2
            while clips.contains(where: { $0.id == id }) { id = "\(url.deletingPathExtension().lastPathComponent) (\(n))"; n += 1 }
            clips.append(ClipItem(id: id, url: url, analysis: nil, thumbnail: nil, status: .analyzing))
            analysisQueue.append(url)
        }
        pumpAnalysis()
    }

    public func removeClip(_ id: String) {
        clips.removeAll { $0.id == id }
        if montage.shots.contains(where: { $0.clipID == id }) {
            apply { m in m.shots.removeAll { $0.clipID == id } }
        }
    }

    /// Two clips at a time, at low priority: LiveFrame keeps the Mac.
    private func pumpAnalysis() {
        while runningAnalyses < 2, !analysisQueue.isEmpty {
            let url = analysisQueue.removeFirst()
            guard let item = clips.first(where: { $0.url == url }) else { continue }
            runningAnalyses += 1
            let id = item.id
            Task.detached(priority: .utility) {
                let thumb = await Thumbnailer.image(url: url, at: 1.0)
                await MainActor.run { self.update(id) { $0.thumbnail = thumb } }
                do {
                    let a = try await ClipAnalyzer.analyze(url: url, id: id)
                    await MainActor.run { self.update(id) { $0.analysis = a; $0.status = .ready } }
                } catch {
                    await MainActor.run { self.update(id) { $0.status = .failed(error.localizedDescription) } }
                }
                await MainActor.run {
                    self.runningAnalyses -= 1
                    self.pumpAnalysis()
                    self.analysisFinishedIfIdle()
                }
            }
        }
    }

    private func update(_ id: String, _ change: (inout ClipItem) -> Void) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        change(&clips[i])
    }

    private func analysisFinishedIfIdle() {
        guard !isAnalyzing else { return }
        if let start = clipsAddedAt {
            lastTimings["analysis"] = Date().timeIntervalSince(start)
            clipsAddedAt = nil
        }
        // First edit happens by itself once clips and music are ready.
        if montage.shots.isEmpty, canAutoEdit { autoEdit() }
    }

    public func setMusic(_ url: URL) {
        musicURL = url
        music = nil
        waveform = []
        musicBusy = true
        Task {
            do {
                let (analysis, samples) = try await AudioLoader.analyzeMusic(url: url)
                music = analysis
                waveform = Waveform.peaks(samples, buckets: max(200, Int(analysis.duration * 40)))
                musicBusy = false
                if montage.shots.isEmpty { analysisFinishedIfIdle() } else { refreshPreview() }
            } catch {
                musicBusy = false
                musicURL = nil
                notice = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    /// Generated beat for trying the app. Not for client videos.
    public func useTestTrack() {
        let folder = Self.outputFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Test beat (not for clients).wav")
        do {
            if !FileManager.default.fileExists(atPath: url.path) { try SyntheticMedia.writeTestTrack(to: url) }
            setMusic(url)
        } catch {
            notice = "Could not create the test beat: \(error.localizedDescription)"
        }
    }

    // MARK: AI edit

    public func autoEdit(newVariation: Bool = false) {
        guard let music else { notice = "Add a music track first."; return }
        let ready = readyClips
        guard !ready.isEmpty else { notice = "Add clips first."; return }
        if newVariation { seed &+= 1 }
        let start = Date()
        var m = CutPlanner.plan(music: music, clips: ready, options: PlanOptions(maxDuration: maxDuration, seed: seed))
        m.seed = seed
        lastTimings["edit"] = Date().timeIntervalSince(start)
        history.commit(m)
        if m.totalDuration < maxDuration - 1.5 {
            notice = String(format: "The clips give %.0f s without repeating a moment. Add clips for a longer video.", m.totalDuration)
        }
        selectedShotID = m.shots.first?.id
        replaceAttempts = [:]
        refreshPreview(seekTo: 0)
    }

    // MARK: Edits

    public func apply(_ edit: (inout Montage) -> Void) {
        history.apply(edit)
        refreshPreview()
    }

    public func undo() { history.undo(); refreshPreview() }
    public func redo() { history.redo(); refreshPreview() }

    public func beginLive() { if liveBase == nil { liveBase = montage } }

    public func live(_ edit: (inout Montage) -> Void) {
        guard let base = liveBase else { return }
        var m = base
        edit(&m)
        history.setLive(m)
    }

    public func endLive() {
        guard let base = liveBase else { return }
        history.finishLive(from: base)
        liveBase = nil
        refreshPreview()
    }

    public func clip(_ id: String) -> ClipItem? { clips.first { $0.id == id } }

    public func swapShot(_ id: UUID) {
        guard let i = montage.index(of: id) else { return }
        let attempt = replaceAttempts[id, default: 0]
        replaceAttempts[id] = attempt + 1
        let ready = readyClips
        apply { _ = TimelineEdit.replace(&$0, at: i, clips: ready, attempt: attempt) }
        seek(to: montage.startTime(of: i))
    }

    public func removeShot(_ id: UUID) {
        guard let i = montage.index(of: id) else { return }
        apply { TimelineEdit.remove(&$0, at: i) }
        selectedShotID = montage.shots.indices.contains(i) ? montage.shots[i].id : montage.shots.last?.id
    }

    public func duplicateShot(_ id: UUID) {
        guard let i = montage.index(of: id) else { return }
        let before = montage.totalDuration
        apply { TimelineEdit.duplicate(&$0, at: i, maxDuration: maxDuration) }
        if montage.totalDuration == before { notice = "The video is already at the \(Int(maxDuration)) s limit." }
    }

    /// Adds or removes one beat at the end of the shot.
    public func nudgeLength(_ id: UUID, beats: Int) {
        guard let i = montage.index(of: id), let clip = clip(montage.shots[i].clipID)?.analysis else { return }
        let step = (music?.beatInterval ?? 0.5) * Double(beats)
        let target = montage.shots[i].duration + step
        let music = self.music
        let max = maxDuration
        apply { TimelineEdit.setDuration(&$0, at: i, duration: target, clipDuration: clip.duration, music: music, maxDuration: max) }
    }

    public func move(_ id: UUID, to index: Int) {
        guard let i = montage.index(of: id), i != index else { return }
        apply { TimelineEdit.move(&$0, from: i, to: index) }
    }

    // MARK: Playback

    public func togglePlay() {
        if player.rate != 0 { player.pause(); isPlaying = false; return }
        if currentTime >= montage.totalDuration - 0.05 { seek(to: 0) }
        player.play()
        isPlaying = true
    }

    public func seek(to t: Double) {
        let time = max(0, min(t, montage.totalDuration))
        currentTime = time
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Rebuilds the composition (no rendering: takes milliseconds) and keeps the playhead.
    public func refreshPreview(seekTo: Double? = nil) {
        guard !isDemo else { return }
        previewTask?.cancel()
        let m = montage
        let urls = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0.url) })
        let music = musicURL
        let wasPlaying = player.rate != 0
        let time = seekTo ?? currentTime
        previewTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            let start = Date()
            do {
                let built = try await CompositionBuilder.build(montage: m, clips: urls, music: music,
                                                               renderSize: CompositionBuilder.previewSize)
                guard !Task.isCancelled else { return }
                player.replaceCurrentItem(with: built.playerItem())
                seek(to: min(time, m.totalDuration))
                if wasPlaying { player.play() }
                lastTimings["preview"] = Date().timeIntervalSince(start)
            } catch {
                notice = "Preview: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Export

    public func export() {
        guard !montage.shots.isEmpty else { return }
        player.pause()
        let folder = Self.outputFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let out = folder.appendingPathComponent("LiveTake \(f.string(from: Date())).mp4")
        let m = montage
        let urls = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0.url) })
        let music = musicURL
        exportState = .exporting(0)
        let start = Date()
        Task.detached(priority: .utility) {
            do {
                try await Exporter.export(montage: m, clips: urls, music: music, to: out) { p in
                    Task { @MainActor in
                        if case .exporting = self.exportState { self.exportState = .exporting(p) }
                    }
                }
                let secs = Date().timeIntervalSince(start)
                await MainActor.run {
                    self.lastTimings["export"] = secs
                    self.exportState = .done(out, secs)
                }
            } catch {
                await MainActor.run { self.exportState = .failed(error.localizedDescription) }
            }
        }
    }

    public func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Thumbnails

    static func thumbKey(_ clipID: String, _ t: Double) -> String { "\(clipID)@\(Int((t * 4).rounded()))" }

    public func thumb(for clipID: String, at t: Double) -> CGImage? {
        let key = Self.thumbKey(clipID, t)
        if let img = thumbs[key] { return img }
        guard !isDemo, !pendingThumbs.contains(key), let url = clip(clipID)?.url else {
            return clip(clipID)?.thumbnail
        }
        pendingThumbs.insert(key)
        Task.detached(priority: .utility) {
            let img = await Thumbnailer.image(url: url, at: t, maxSize: CGSize(width: 200, height: 200))
            await MainActor.run {
                if let img { self.thumbs[key] = img }
            }
        }
        return clip(clipID)?.thumbnail
    }

    // MARK: Demo (screenshots in CI, no files needed)

    public static func demo() -> EditorModel {
        let model = EditorModel(demo: true)
        let sr = BeatAnalyzer.preferredSampleRate
        let samples = TestTrack.generate(bpm: 118, seconds: 45, sampleRate: sr)
        let music = BeatAnalyzer.analyze(samples: samples, sampleRate: sr)
        model.music = music
        model.musicURL = URL(fileURLWithPath: "/Music/Test beat (not for clients).wav")
        model.waveform = Waveform.peaks(samples, buckets: 1800)
        let names = ["C0041", "C0042", "C0043", "C0044", "C0045", "C0046"]
        let hues: [Double] = [0.08, 0.55, 0.95, 0.33, 0.7, 0.14]
        for (i, name) in names.enumerated() {
            let dur = 6 + Double(i % 3) * 2.5
            var samples: [FrameSample] = []
            var t = 0.0
            while t <= dur {
                let m = 0.25 + 0.3 * sin(t * 0.9 + Double(i)) * sin(t * 0.9 + Double(i))
                samples.append(FrameSample(time: t, motion: m, shake: t < 0.4 || t > dur - 0.4 ? 0.8 : 0.05,
                                           sharpness: 0.7, exposure: 0.85, faces: i % 2, focusX: 0.35 + 0.05 * Double(i)))
                t += 0.25
            }
            let a = ClipAnalysis(id: name, fileName: "\(name).MP4", duration: dur,
                                 recordedAt: Date(timeIntervalSince1970: 1_765_000_000 + Double(i) * 60), samples: samples)
            model.clips.append(ClipItem(id: name, url: URL(fileURLWithPath: "/Clips/\(name).MP4"), analysis: a,
                                        thumbnail: demoFrame(hue: hues[i], seed: i), status: .ready))
        }
        let m = CutPlanner.plan(music: music, clips: model.readyClips)
        model.history = EditHistory(m)
        model.selectedShotID = m.shots.count > 2 ? m.shots[2].id : m.shots.first?.id
        model.currentTime = m.shots.count > 2 ? m.startTime(of: 2) + 0.3 : 0
        model.lastTimings = ["analysis": 6.8, "edit": 0.01, "preview": 0.05]
        return model
    }

    /// Stand-in frame for the demo: a gradient "scene" with a light and a subject silhouette.
    static func demoFrame(hue: Double, seed: Int) -> CGImage? {
        let w = 320, h = 180
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let c1 = NSColor(hue: hue, saturation: 0.55, brightness: 0.35, alpha: 1).cgColor
        let c2 = NSColor(hue: hue + 0.08, saturation: 0.7, brightness: 0.9, alpha: 1).cgColor
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [c1, c2] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: 0), end: CGPoint(x: CGFloat(w), y: CGFloat(h)), options: [])
        }
        ctx.setFillColor(NSColor(white: 1, alpha: 0.35).cgColor)
        ctx.fillEllipse(in: CGRect(x: 40 + seed * 30, y: 110, width: 40, height: 40))
        ctx.setFillColor(NSColor(white: 0.05, alpha: 0.85).cgColor)
        let x = CGFloat(110 + (seed * 37) % 90)
        ctx.fillEllipse(in: CGRect(x: x + 14, y: 80, width: 28, height: 28))
        ctx.fill(CGRect(x: x, y: 0, width: 56, height: 82))
        return ctx.makeImage()
    }
}
