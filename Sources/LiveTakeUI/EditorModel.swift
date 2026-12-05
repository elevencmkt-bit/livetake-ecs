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
    /// S-Log found in the camera metadata.
    public var logHint: LogProfile? = nil

    public static func == (a: ClipItem, b: ClipItem) -> Bool {
        a.id == b.id && a.status == b.status && a.analysis == b.analysis && (a.thumbnail == nil) == (b.thumbnail == nil)
            && a.logHint == b.logHint
    }
}

/// State of the editor. Everything the views show comes from here.
@MainActor
public final class EditorModel: ObservableObject {
    public enum ExportState: Equatable { case idle, options, exporting(Double), done(URL, Double), failed(String) }
    public enum InspectorTab: String, CaseIterable { case edit = "Edit", color = "Color", video = "Video" }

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
    /// Conversion, colour per clip, effects, text and output. Changes show on the next frame.
    @Published public var look = ProjectLook() { didSet { if look != oldValue { lookChanged() } } }
    /// Colour comparison: BEFORE and AFTER side by side, large, same frame as the playhead.
    @Published public var compare = false {
        didSet {
            guard compare != oldValue else { return }
            if compare {
                // Straight to the colour controls, for the shot under the playhead.
                inspectorTab = .color
                if selectedShotID == nil, let i = montage.shotIndex(at: currentTime) { selectedShotID = montage.shots[i].id }
            } else {
                compareLarge = false
            }
            refreshPreview()
        }
    }
    /// Comparison over the whole window (the timeline hides; a scrub bar stays).
    @Published public var compareLarge = false
    @Published public var inspectorTab: InspectorTab = .edit
    @Published public private(set) var lutEntries: [LUTLibrary.Entry] = []
    /// The clips look like S-Log (camera metadata) and the project has no conversion yet.
    @Published public var logSuggestion: LogProfile?
    @Published public private(set) var projectName = "Untitled"
    /// Source viewer: the gallery clip open for marking IN and OUT (nil = the edit is on screen).
    @Published public private(set) var sourceClipID: String?
    @Published public private(set) var sourceTime: Double = 0
    @Published public private(set) var sourcePlaying = false
    /// IN…OUT marked per clip (kept while the project is open).
    @Published public private(set) var sourceMarks: [String: ClosedRange<Double>] = [:]
    public private(set) var projectID = UUID()
    public private(set) var projectCreated = Date()
    /// Called (debounced) when anything worth saving changes.
    public var onSave: ((ProjectFile, CGImage?) -> Void)?

    public let player = AVPlayer()
    /// Plays the original clip in the source viewer (separate from the edit).
    public let sourcePlayer = AVPlayer()
    private var sourceObserver: Any?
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
    private var renderState: RenderState?
    /// The composition on the player, kept to repaint the paused frame when the look changes.
    private var previewBuild: CompositionBuilder.Result?
    private var redrawing = false
    private var redrawPending = false
    private var lastRedraw = Date.distantPast
    private var saveTask: Task<Void, Never>?
    private var suggestionDismissed = false
    public let lutLibrary: LUTLibrary

    public var montage: Montage { history.current }
    public var selectedIndex: Int? { selectedShotID.flatMap { montage.index(of: $0) } }
    public var readyClips: [ClipAnalysis] { clips.compactMap(\.analysis) }
    public var canAutoEdit: Bool { music != nil && !readyClips.isEmpty }
    public var isAnalyzing: Bool { clips.contains { $0.status == .analyzing } || musicBusy }

    public static var outputFolder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("LiveTake")
    }

    public init(demo: Bool = false, lutLibrary: LUTLibrary = .shared) {
        isDemo = demo
        self.lutLibrary = lutLibrary
        if !demo { lutEntries = lutLibrary.entries() }
        player.actionAtItemEnd = .pause
        sourcePlayer.actionAtItemEnd = .pause
        if !demo {
            sourceObserver = sourcePlayer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self, self.sourceClipID != nil else { return }
                    self.sourceTime = t.seconds.isFinite ? t.seconds : 0
                    self.sourcePlaying = self.sourcePlayer.rate != 0
                }
            }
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
        let cubes = urls.filter { $0.pathExtension.lowercased() == "cube" }
        if !videos.isEmpty { addClips(videos) }
        if let audio { setMusic(audio) }
        if !cubes.isEmpty { importLUTs(cubes) }
        if videos.isEmpty, audio == nil, cubes.isEmpty {
            notice = "Drop video clips (MP4/MOV), a music file (MP3/M4A/WAV) or a LUT (.cube)."
        }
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
        scheduleSave()
    }

    public func removeClip(_ id: String) {
        if sourceClipID == id { closeSource() }
        sourceMarks[id] = nil
        clips.removeAll { $0.id == id }
        if montage.shots.contains(where: { $0.clipID == id }) {
            apply { m in m.shots.removeAll { $0.clipID == id } }
        }
        scheduleSave()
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
                let hint = LogDetector.detect(url: url)
                await MainActor.run {
                    self.update(id) { $0.thumbnail = thumb; $0.logHint = hint }
                    self.suggestConversionIfNeeded()
                }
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
        scheduleSave()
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
                scheduleSave()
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
        scheduleSave()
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
        scheduleSave()
    }

    public func undo() { history.undo(); refreshPreview(); scheduleSave() }
    public func redo() { history.redo(); refreshPreview(); scheduleSave() }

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
        scheduleSave()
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

    // MARK: Source viewer (mark IN / OUT on a gallery clip, then put it on the timeline)

    /// What a gallery tile or the source viewer carries when dragged to the timeline.
    public static let dragPrefix = "livetake-piece:"
    public static func dragToken(_ clipID: String) -> String { dragPrefix + clipID }

    public var sourceClip: ClipItem? { sourceClipID.flatMap { clip($0) } }

    /// Opens a gallery clip in the source viewer, where the preview is.
    public func openSource(_ id: String) {
        guard let item = clip(id) else { return }
        guard item.analysis != nil else {
            notice = item.status == .analyzing ? "Still reading \(id)… one moment." : "\(id) can't be read."
            return
        }
        player.pause()
        isPlaying = false
        compare = false
        sourcePlayer.pause()
        sourceClipID = id
        sourcePlaying = false
        let range = mark(for: id)
        sourceTime = range.lowerBound
        if !isDemo {
            sourcePlayer.replaceCurrentItem(with: AVPlayerItem(url: item.url))
            sourcePlayer.seek(to: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
                              toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    /// Back to the edit in the preview.
    public func closeSource() {
        guard sourceClipID != nil else { return }
        sourcePlayer.pause()
        sourcePlayer.replaceCurrentItem(with: nil)
        sourcePlaying = false
        sourceClipID = nil
    }

    public func toggleSourcePlay() {
        guard let id = sourceClipID, let a = clip(id)?.analysis else { return }
        if sourcePlayer.rate != 0 { sourcePlayer.pause(); sourcePlaying = false; return }
        if sourceTime >= a.duration - 0.05 { seekSource(to: mark(for: id).lowerBound) }
        sourcePlayer.play()
        sourcePlaying = true
    }

    public func seekSource(to t: Double) {
        guard let id = sourceClipID, let a = clip(id)?.analysis else { return }
        let time = max(0, min(t, a.duration))
        sourceTime = time
        sourcePlayer.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// IN…OUT of a clip: what Levi marked, or a first suggestion (the clip's best moment,
    /// about four beats long) so a tile can be dragged straight away.
    public func mark(for id: String) -> ClosedRange<Double> {
        if let r = sourceMarks[id] { return r }
        guard let a = clip(id)?.analysis else { return 0...0 }
        let beat: Double = music?.beatInterval ?? 0.5
        let length: Double = min(a.duration, min(3, max(1, beat * 4)))
        if let seg = SegmentPicker.bestSegment(in: a, duration: length) { return seg.start...seg.end }
        return 0...length
    }

    public func markIn(at t: Double? = nil) {
        guard let id = sourceClipID, let a = clip(id)?.analysis else { return }
        let r = mark(for: id)
        let time: Double = min(max(0, t ?? sourceTime), max(0, a.duration - TimelineEdit.minShot))
        var out: Double = r.upperBound
        if out < time + TimelineEdit.minShot { out = min(a.duration, time + max(TimelineEdit.minShot, r.upperBound - r.lowerBound)) }
        sourceMarks[id] = time...out
    }

    public func markOut(at t: Double? = nil) {
        guard let id = sourceClipID, let a = clip(id)?.analysis else { return }
        let r = mark(for: id)
        let time: Double = min(a.duration, max(TimelineEdit.minShot, t ?? sourceTime))
        var inPoint: Double = r.lowerBound
        if inPoint > time - TimelineEdit.minShot { inPoint = max(0, time - max(TimelineEdit.minShot, r.upperBound - r.lowerBound)) }
        sourceMarks[id] = inPoint...time
    }

    /// Puts the marked piece of `clipID` on the timeline as a new shot: at `time` on the
    /// timeline (where it was dropped) or, without it, at the playhead. It snaps to the beat
    /// and takes the project's conversion, colour and LUT like the other shots of that clip.
    public func insertPiece(_ clipID: String? = nil, at time: Double? = nil) {
        guard let id = clipID ?? sourceClipID, let a = clip(id)?.analysis else { return }
        let r = mark(for: id)
        let index = TimelineEdit.insertionIndex(montage, at: time ?? currentTime)
        var focus: Double = 0.5
        let window = a.samples(in: r.lowerBound, r.upperBound)
        if !window.isEmpty { focus = window.map(\.focusX).reduce(0, +) / Double(window.count) }
        let music = self.music
        let maxD = maxDuration
        let before = montage
        var newID: UUID?
        apply { m in
            newID = TimelineEdit.insert(&m, clipID: id, sourceIn: r.lowerBound, sourceOut: r.upperBound,
                                        clipDuration: a.duration, at: index, cropX: focus, music: music, maxDuration: maxD)
        }
        guard let newID, let i = montage.index(of: newID) else {
            notice = "No room there: the video is already at \(Int(maxD)) s at that point."
            return
        }
        closeSource()
        selectedShotID = newID
        seek(to: montage.startTime(of: i) + 0.001)
        let dropped = before.shots.filter { s in !montage.shots.contains { $0.id == s.id } }.count
        let added = montage.shots[i].duration
        var text = "Shot \(i + 1) added: \(formatTime(added)) of \(id), on the beat."
        if montage.totalDuration < before.totalDuration + added - 0.01 {
            text += dropped > 0
                ? " The end was shortened to stay at \(Int(maxD)) s (\(dropped) shot\(dropped == 1 ? "" : "s") out). ⌘Z undoes."
                : " The last shot was shortened to stay at \(Int(maxD)) s. ⌘Z undoes."
        }
        notice = text
    }

    /// A drop on the timeline: only pieces dragged from this window.
    public func dropPiece(token: String, at time: Double) {
        guard token.hasPrefix(Self.dragPrefix) else { return }
        let id = String(token.dropFirst(Self.dragPrefix.count))
        guard clip(id)?.analysis != nil else { return }
        insertPiece(id, at: time)
    }

    // MARK: Playback

    public func togglePlay() {
        if player.rate != 0 { player.pause(); isPlaying = false; return }
        if currentTime >= montage.totalDuration - 0.05 { seek(to: 0) }
        player.play()
        isPlaying = true
    }

    /// Scrub bar of the large comparison: moves the playhead and selects the shot under it,
    /// so the colour controls act on what is on screen.
    public func scrubCompare(to t: Double) {
        seek(to: t)
        if let i = montage.shotIndex(at: currentTime), selectedShotID != montage.shots[i].id {
            selectedShotID = montage.shots[i].id
        }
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
        let side = compare
        previewTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            let start = Date()
            do {
                let built = try await CompositionBuilder.build(montage: m, clips: urls, music: music,
                                                               renderSize: side ? CompositionBuilder.comparePreviewSize
                                                                                : CompositionBuilder.previewSize,
                                                               inputs: lookInputs(), sideBySide: side)
                guard !Task.isCancelled else { return }
                // Look may have changed while building.
                built.state.update(lookInputs())
                renderState = built.state
                previewBuild = built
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

    /// Opens the export options (resolution, estimated size, sharpness).
    public func showExportOptions() {
        guard !montage.shots.isEmpty else { return }
        player.pause()
        exportState = .options
    }

    public func export() {
        guard !montage.shots.isEmpty else { return }
        player.pause()
        let folder = Self.outputFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let quality = look.exportQuality
        let safeName = projectName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let out = folder.appendingPathComponent("\(safeName) \(quality == .uhd4K ? "4K " : "")\(f.string(from: Date())).mp4")
        let inputs = lookInputs(forExport: true)
        let m = montage
        let urls = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0.url) })
        let music = musicURL
        exportState = .exporting(0)
        let start = Date()
        Task.detached(priority: .utility) {
            do {
                try await Exporter.export(montage: m, clips: urls, music: music, to: out,
                                          inputs: inputs, quality: quality) { p in
                    Task { @MainActor in
                        if case .exporting = self.exportState { self.exportState = .exporting(p) }
                    }
                }
                let secs = Date().timeIntervalSince(start)
                await MainActor.run {
                    self.lastTimings[quality == .uhd4K ? "export4K" : "export"] = secs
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

    // MARK: Look (conversion, colour, effects, text, output)

    public func lookInputs(forExport: Bool = false) -> LookInputs {
        LookInputs(look: look, luts: lutLibrary.luts(for: look))
    }

    private func lookChanged() {
        pushLook()
        scheduleSave()
    }

    /// Sends the look to the frame renderer; when paused, redraws the current frame.
    private func pushLook() {
        guard !isDemo else { return }
        renderState?.update(lookInputs())
        if player.rate == 0 { redraw() }
    }

    /// Re-renders the paused frame with the new look, in the main preview (single or the
    /// AFTER side of the comparison), while a slider is being dragged.
    /// A seek to the frame already on screen is not enough: a paused AVPlayer keeps that
    /// frame, so the change only showed on the next frame played (0.2.1 bug). The item gets
    /// a new video composition (same renderer, same look state), which renders it again.
    /// At most 30 repaints a second; the last value of a drag is always drawn.
    private func redraw() {
        guard player.currentItem != nil else { return }
        if redrawing { redrawPending = true; return }
        redrawing = true
        let wait: Double = max(0, 1.0 / 30 - Date().timeIntervalSince(lastRedraw))
        Task { @MainActor in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            self.lastRedraw = Date()
            guard let item = self.player.currentItem else { self.redrawing = false; return }
            if self.player.rate == 0, let built = self.previewBuild { built.repaint(item) }
            let t = CMTime(seconds: self.currentTime, preferredTimescale: 600)
            self.player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.redrawing = false
                    if self.redrawPending {
                        self.redrawPending = false
                        self.redraw()
                    }
                }
            }
        }
    }

    public func clipLook(_ clipID: String) -> ClipLook { look.clip(clipID) }

    public func updateClipLook(_ clipID: String, _ change: (inout ClipLook) -> Void) {
        var c = look.clip(clipID)
        change(&c)
        look.clips[clipID] = c
    }

    /// Same light, colour and LUT on every clip (each keeps its own conversion switch).
    public func copyLookToAllClips(from clipID: String) {
        let source = look.clip(clipID)
        var next = look
        for c in clips where c.id != clipID {
            next.clips[c.id] = source.colourOnly(onto: next.clip(c.id))
        }
        look = next
        notice = "Colour of \(clipID) applied to all \(clips.count) clips."
    }

    public func resetClipLook(_ clipID: String) {
        updateClipLook(clipID) { c in
            let keep = c.convert
            c = ClipLook()
            c.convert = keep
        }
    }

    public func setLogProfile(_ p: LogProfile) {
        look.logProfile = p
        if p != .none { logSuggestion = nil }
    }

    public func dismissLogSuggestion() {
        logSuggestion = nil
        suggestionDismissed = true
    }

    private func suggestConversionIfNeeded() {
        guard look.logProfile == .none, !suggestionDismissed else { return }
        let hints = clips.compactMap(\.logHint)
        guard let first = hints.first else { return }
        // S-Log2 is what Levi records; it wins when the clips disagree.
        let pick: LogProfile = hints.contains(.sLog2) ? .sLog2 : first
        if logSuggestion != pick {
            logSuggestion = pick
            notice = "\(hints.count == 1 ? "A clip was" : "\(hints.count) clips were") shot in \(pick.shortLabel). Turn on the conversion in Video › Colour conversion."
        }
    }

    // MARK: Effects

    public func setFlash(_ shotID: UUID?, _ on: Bool) {
        let i = shotID.flatMap { montage.index(of: $0) }
        if shotID != nil, i == nil { return }
        apply { TimelineEdit.setFlash(&$0, at: i, on) }
    }

    public func setZoom(_ shotID: UUID?, _ on: Bool) {
        let i = shotID.flatMap { montage.index(of: $0) }
        if shotID != nil, i == nil { return }
        apply { TimelineEdit.setZoom(&$0, at: i, on) }
    }

    // MARK: LUTs

    public func importLUTs(_ urls: [URL]) {
        var last: String?
        var failed: [String] = []
        for url in urls {
            do { last = try lutLibrary.importLUT(from: url) } catch {
                failed.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        lutEntries = lutLibrary.entries()
        if let last, let i = selectedIndex {
            let clipID = montage.shots[i].clipID
            updateClipLook(clipID) { $0.lutID = last; $0.lutAmount = 1 }
            inspectorTab = .color
        }
        if !failed.isEmpty { notice = "Could not import " + failed.joined(separator: " · ") }
        else if let last { notice = "LUT \((last as NSString).deletingPathExtension) imported." }
    }

    // MARK: Project

    public func rename(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        projectName = n
        scheduleSave()
    }

    public func projectFile() -> ProjectFile {
        var f = ProjectFile(id: projectID, name: projectName, created: projectCreated)
        f.modified = Date()
        f.clips = clips.map { ProjectFile.Clip(id: $0.id, path: $0.url.path, analysis: $0.analysis, logHint: $0.logHint) }
        f.musicPath = musicURL?.path
        f.montage = montage
        f.look = look
        return f
    }

    /// Opens a saved project where it was left: clips (already read), track, edit and look.
    public func load(_ f: ProjectFile) {
        projectID = f.id
        projectName = f.name
        projectCreated = f.created
        var missing: [String] = []
        clips = f.clips.map { c in
            let url = URL(fileURLWithPath: c.path)
            let exists = FileManager.default.fileExists(atPath: c.path)
            if !exists { missing.append(url.lastPathComponent) }
            let status: ClipItem.Status = !exists ? .failed("File not found") : (c.analysis != nil ? .ready : .analyzing)
            return ClipItem(id: c.id, url: url, analysis: exists ? c.analysis : nil, thumbnail: nil, status: status, logHint: c.logHint)
        }
        history = EditHistory(f.montage)
        look = f.look
        suggestionDismissed = f.look.logProfile != .none
        selectedShotID = f.montage.shots.first?.id
        for c in clips where c.status == .analyzing { analysisQueue.append(c.url) }
        pumpAnalysis()
        for c in clips where c.status == .ready {
            let id = c.id, url = c.url
            Task.detached(priority: .utility) {
                let thumb = await Thumbnailer.image(url: url, at: 1.0)
                // Read the camera metadata again: projects saved before 0.2.2 kept the old reading.
                let hint = LogDetector.detect(url: url)
                await MainActor.run { self.update(id) { $0.thumbnail = thumb; $0.logHint = hint } }
            }
        }
        if let path = f.musicPath {
            if FileManager.default.fileExists(atPath: path) { setMusic(URL(fileURLWithPath: path)) }
            else { missing.append(URL(fileURLWithPath: path).lastPathComponent) }
        }
        if !missing.isEmpty {
            notice = "Not found on this Mac: \(missing.joined(separator: ", ")). Connect the drive and reopen the project."
        }
        if !f.montage.shots.isEmpty, missing.isEmpty { refreshPreview(seekTo: 0) }
    }

    public func scheduleSave() {
        guard onSave != nil, !isDemo else { return }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    public func saveNow() {
        saveTask?.cancel()
        let poster = montage.shots.first.flatMap { clip($0.clipID)?.thumbnail } ?? clips.first?.thumbnail
        onSave?(projectFile(), poster)
    }

    /// Leaving the editor: save, stop playback.
    public func close() {
        saveNow()
        closeSource()
        if let sourceObserver { sourcePlayer.removeTimeObserver(sourceObserver) }
        sourceObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        previewBuild = nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        previewTask?.cancel()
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
        model.projectName = "Ferrari · Orlando"
        model.history.apply { m in
            for k in m.shots.indices where k % 3 == 0 { m.shots[k].flash = true }
            for k in m.shots.indices where k % 2 == 1 { m.shots[k].zoom = true }
        }
        var look = ProjectLook()
        var c = ClipLook()
        c.exposure = 0.3
        c.contrast = 0.15
        c.temperature = 0.2
        c.saturation = 0.1
        c.lutID = "Warm film.cube"
        c.lutAmount = 0.8
        if let sel = model.selectedIndex { look.clips[model.montage.shots[sel].clipID] = c }
        look.endCard = TextCard(enabled: true, line1: "Ferrari of Central Florida", line2: "elevencreativestudio.com")
        model.look = look
        model.lutEntries = [LUTLibrary.Entry(id: "Warm film.cube", title: "Warm film", size: 33),
                            LUTLibrary.Entry(id: "Teal & orange.cube", title: "Teal & orange", size: 33),
                            LUTLibrary.Entry(id: "Mono.cube", title: "Mono", size: 33)]
        return model
    }

    /// Screenshot stand-in for the player: the current shot's frame through the real renderer.
    func demoPreviewFrame() -> CGImage? {
        guard let i = montage.shotIndex(at: currentTime), let img = clip(montage.shots[i].clipID)?.thumbnail else { return nil }
        let size = compare ? CGSize(width: 540, height: 960) : CGSize(width: 360, height: 640)
        var planned: [PlannedShot] = []
        var t = 0.0
        for s in montage.shots {
            planned.append(PlannedShot(start: t, duration: s.duration, clipID: s.clipID, cropX: s.cropX, zoom: s.zoom,
                                       flash: s.flash, naturalSize: CGSize(width: img.width, height: img.height),
                                       transform: .identity))
            t += s.duration
        }
        let plan = RenderPlan(shots: planned, renderSize: size, sideBySide: compare)
        let state = RenderState(plan: plan, inputs: LookInputs(look: look, luts: demoLUTs()))
        return Grader.renderStill(img, clipID: montage.shots[i].clipID, inputs: state.inputs, renderSize: size,
                                  time: currentTime, plan: plan)
    }

    /// Stand-in LUTs for screenshots (no files): simple generated looks.
    func demoLUTs() -> [String: CubeLUT] {
        func make(_ f: ([Double]) -> [Double]) -> CubeLUT {
            let n = 17
            var v: [Float] = []
            for b in 0..<n { for g in 0..<n { for r in 0..<n {
                let o = f([Double(r) / 16, Double(g) / 16, Double(b) / 16])
                v.append(contentsOf: [Float(o[0]), Float(o[1]), Float(o[2]), 1])
            } } }
            return CubeLUT(title: "demo", size: n, rgba: v)
        }
        return [
            "Warm film.cube": make { c in [min(1, c[0] * 1.08 + 0.03), c[1] * 1.0 + 0.01, c[2] * 0.85] },
            "Teal & orange.cube": make { c in
                let l = 0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2]
                return [min(1, c[0] + 0.12 * l), c[1], min(1, c[2] + 0.12 * (1 - l))]
            },
            "Mono.cube": make { c in let l = 0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2]; return [l, l, l] },
        ]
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
