import AVKit
import LiveTakeCore
import LiveTakeMedia
import SwiftUI
import UniformTypeIdentifiers

/// The editor: media on the left, the 9:16 preview in the middle, the selected shot on the
/// right, and the timeline (video, beats, music) at the bottom. CapCut is the reference.
public struct EditorView: View {
    @ObservedObject var model: EditorModel
    var onBack: (() -> Void)?
    @State private var dropping = false
    @State private var renaming = false

    public init(model: EditorModel, onBack: (() -> Void)? = nil) {
        self.model = model
        self.onBack = onBack
    }

    public var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model, onBack: onBack, renaming: $renaming)
            Divider().overlay(Theme.line)
            HStack(spacing: 0) {
                // Colour comparison: the media panel steps aside so BEFORE / AFTER get the room;
                // the inspector (colour controls) stays.
                if !model.compare {
                    MediaPanel(model: model).frame(width: 268)
                    Divider().overlay(Theme.line)
                }
                if let clip = model.sourceClip, let a = clip.analysis {
                    // A gallery clip open for marking IN / OUT (source viewer).
                    SourceViewer(model: model, clip: clip, analysis: a).frame(maxWidth: .infinity)
                } else {
                    PreviewPanel(model: model).frame(maxWidth: .infinity)
                }
                Divider().overlay(Theme.line)
                InspectorPanel(model: model).frame(width: 268)
            }
            if !model.compareLarge {
                Divider().overlay(Theme.line)
                TimelinePanel(model: model).frame(height: 226)
            }
        }
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        .overlay(alignment: .top) { NoticeBanner(model: model) }
        .overlay { ExportSheet(model: model) }
        .overlay {
            if renaming {
                NameDialog(title: "Rename project", initial: model.projectName, confirm: "Rename",
                           onCancel: { renaming = false },
                           onConfirm: { model.rename($0); renaming = false })
            }
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Theme.yellow, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .background(Theme.yellow.opacity(0.06))
                    .overlay(Text("Drop clips, a music track or a LUT (.cube)").font(.title2.weight(.semibold)).foregroundStyle(Theme.yellow))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            loadURLs(providers) { model.handleDrop($0) }
            return true
        }
    }
}

func loadURLs(_ providers: [NSItemProvider], done: @escaping @MainActor ([URL]) -> Void) {
    let group = DispatchGroup()
    var urls: [URL] = []
    let lock = NSLock()
    for p in providers {
        group.enter()
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            if let url { lock.lock(); urls.append(url); lock.unlock() }
            group.leave()
        }
    }
    group.notify(queue: .main) { MainActor.assumeIsolated { done(urls.sorted { $0.path < $1.path }) } }
}

@MainActor
func openPanel(types: [UTType], multiple: Bool) -> [URL] {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = types
    panel.allowsMultipleSelection = multiple
    panel.canChooseDirectories = false
    return panel.runModal() == .OK ? panel.urls : []
}

// MARK: - Top bar

struct TopBar: View {
    @ObservedObject var model: EditorModel
    var onBack: (() -> Void)?
    @Binding var renaming: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let onBack {
                Button { onBack() } label: { Label("Projects", systemImage: "chevron.left") }
                    .buttonStyle(PillButtonStyle(kind: .ghost))
                    .help("Back to the projects (everything is saved)")
            }
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 4).fill(Theme.yellow).frame(width: 14, height: 14)
                Text("LiveTake").font(.system(size: 15, weight: .bold))
                Text("ECS").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.muted)
            }
            Button { renaming = true } label: {
                HStack(spacing: 5) {
                    Text(model.projectName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Image(systemName: "pencil").font(.system(size: 10)).foregroundStyle(Theme.muted)
                }
            }
            .buttonStyle(.plain)
            .padding(.leading, 6)
            .help("Rename the project")
            Spacer()
            if !model.montage.shots.isEmpty {
                Text("\(model.montage.shots.count) shots · \(formatTime(model.montage.totalDuration)) · 9:16")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.soft)
            }
            Spacer()
            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(IconButtonStyle()).disabled(!model.history.canUndo)
                .keyboardShortcut("z", modifiers: .command).help("Undo")
            Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .buttonStyle(IconButtonStyle()).disabled(!model.history.canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift]).help("Redo")
            if model.montage.shots.isEmpty {
                Button { model.autoEdit() } label: { Label("Auto edit", systemImage: "wand.and.stars") }
                    .buttonStyle(PillButtonStyle(kind: .primary)).disabled(!model.canAutoEdit)
            } else {
                Button { model.autoEdit(newVariation: true) } label: { Label("New edit", systemImage: "wand.and.stars") }
                    .buttonStyle(PillButtonStyle()).disabled(!model.canAutoEdit)
                    .help("The AI builds a new version from the same clips and track")
                Button { model.showExportOptions() } label: { Label("Export 9:16", systemImage: "square.and.arrow.up") }
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .keyboardShortcut("e", modifiers: .command)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .background(Theme.panel)
    }
}

// MARK: - Media

struct MediaPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionTitle(text: "Clips")
                Spacer()
                Button {
                    model.addClips(openPanel(types: [.movie, .mpeg4Movie, .quickTimeMovie], multiple: true))
                } label: { Label("Add clips", systemImage: "plus") }
                    .buttonStyle(PillButtonStyle())
            }
            MaybeScroll(axis: .vertical) {
                if model.clips.isEmpty {
                    DropHint(icon: "film.stack", text: "Drag 3–8 short clips here\n(MP4 / MOV from the camera)")
                } else {
                    Text("Click a clip to mark IN and OUT, then drag it to the timeline.")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        ForEach(model.clips) { ClipTile(model: model, clip: $0) }
                    }
                }
            }
            Divider().overlay(Theme.line)
            SectionTitle(text: "Music")
            MusicSlot(model: model)
        }
        .padding(14)
        .background(Theme.panel)
    }
}

struct DropHint: View {
    let icon: String
    let text: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 26)).foregroundStyle(Theme.muted)
            Text(text).font(.system(size: 12)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .background(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }
}

struct ClipTile: View {
    @ObservedObject var model: EditorModel
    let clip: ClipItem

    var usedCount: Int { model.montage.shots.filter { $0.clipID == clip.id }.count }
    var isOpen: Bool { model.sourceClipID == clip.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let img = clip.thumbnail {
                        Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Theme.panel2
                    }
                }
                .frame(height: 64).frame(maxWidth: .infinity).clipped()
                if let a = clip.analysis {
                    Text(formatTime(a.duration)).font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.black.opacity(0.6)).cornerRadius(3).padding(4)
                }
                if usedCount > 0 {
                    Text("×\(usedCount)").font(.system(size: 10, weight: .bold)).foregroundStyle(.black)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Theme.yellow).cornerRadius(3).padding(4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(isOpen ? Theme.yellow : Color.clear, lineWidth: 2))
            HStack(spacing: 4) {
                switch clip.status {
                case .analyzing:
                    ProgressView().controlSize(.mini).scaleEffect(0.7)
                    Text("Reading…").foregroundStyle(Theme.muted)
                case .ready:
                    Text(clip.id).foregroundStyle(Theme.soft)
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.red)
                    Text("Can't read").foregroundStyle(Theme.red)
                }
            }
            .font(.system(size: 10.5, weight: .medium))
            .lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.openSource(clip.id) }
        .onDrag { NSItemProvider(object: EditorModel.dragToken(clip.id) as NSString) }
        .contextMenu {
            Button("Open to mark IN / OUT") { model.openSource(clip.id) }
            Button("Add marked piece at playhead") { model.insertPiece(clip.id) }
            Divider()
            Button("Remove from project") { model.removeClip(clip.id) }
        }
        .help("\(clip.url.path)\nClick to open and mark IN / OUT · drag to the timeline to add the marked piece")
    }
}

struct MusicSlot: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let url = model.musicURL {
                HStack(spacing: 8) {
                    Image(systemName: "music.note").foregroundStyle(Theme.yellow)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(url.deletingPathExtension().lastPathComponent).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        if let m = model.music {
                            Text("\(Int(m.bpm.rounded())) BPM · \(formatTime(m.duration, tenths: false))")
                                .font(.system(size: 11)).foregroundStyle(Theme.muted)
                        } else {
                            Text("Finding the beat…").font(.system(size: 11)).foregroundStyle(Theme.muted)
                        }
                    }
                }
                if url.lastPathComponent.hasPrefix("Test beat") {
                    Text("Test beat: for trying only. Client videos use a licensed track.")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.amber)
                }
            } else {
                Text("Drop the licensed track (MP3, M4A, WAV).").font(.system(size: 11.5)).foregroundStyle(Theme.muted)
            }
            HStack(spacing: 6) {
                Button(model.musicURL == nil ? "Choose track" : "Change") {
                    if let u = openPanel(types: [.audio, .mp3, .mpeg4Audio, .wav, .aiff], multiple: false).first { model.setMusic(u) }
                }
                .buttonStyle(PillButtonStyle())
                if model.musicURL == nil {
                    Button("Use test beat") { model.useTestTrack() }.buttonStyle(PillButtonStyle(kind: .ghost))
                }
            }
        }
    }
}

// MARK: - Preview

struct PreviewPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { g in
                let aspect = model.compare ? Self.compareAspect : 9.0 / 16.0
                let w = min(g.size.width, g.size.height * aspect)
                let h = w / aspect
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color.black)
                    if model.montage.shots.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "wand.and.stars").font(.system(size: 30)).foregroundStyle(Theme.yellow)
                            Text(emptyText).font(.system(size: 12.5)).foregroundStyle(Theme.soft)
                                .multilineTextAlignment(.center).padding(.horizontal, 16)
                            if model.isAnalyzing { ProgressView().controlSize(.small) }
                        }
                    } else if model.isDemo {
                        DemoFrame(model: model)
                    } else {
                        PlayerLayerView(player: model.player)
                    }
                    if model.compare, !model.montage.shots.isEmpty {
                        let frameW = w * Self.compareFrameFraction
                        ZStack(alignment: .topLeading) {
                            CompareTag(text: "BEFORE").padding(10)
                            CompareTag(text: "AFTER", highlight: true).padding(10)
                                .offset(x: w - frameW)
                        }
                        .frame(width: w, height: h, alignment: .topLeading)
                        .allowsHitTesting(false)
                    }
                }
                .frame(width: w, height: h)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onTapGesture { model.togglePlay() }
            }
            if model.compareLarge {
                // The timeline is hidden: scrub here (both sides follow the playhead).
                ThinSlider(value: Binding(get: { model.currentTime },
                                          set: { model.scrubCompare(to: $0) }),
                           range: 0...max(0.01, model.montage.totalDuration))
                    .padding(.horizontal, 4)
            }
            HStack(spacing: 14) {
                Text(formatTime(model.currentTime)).font(.system(size: 12, weight: .semibold, design: .monospaced))
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 16))
                        .frame(width: 40, height: 32)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.space, modifiers: [])
                .disabled(model.montage.shots.isEmpty)
                Text(formatTime(model.montage.totalDuration)).font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                Button { model.compare.toggle() } label: {
                    Label("Before / after", systemImage: "rectangle.split.2x1")
                }
                .buttonStyle(PillButtonStyle(kind: model.compare ? .primary : .secondary))
                .keyboardShortcut("b", modifiers: .command)
                .disabled(model.montage.shots.isEmpty)
                .help("Side by side: the original on the left, with conversion, colour, LUT and sharpness on the right (⌘B)")
                if model.compare {
                    Button { model.compareLarge.toggle() } label: {
                        Label(model.compareLarge ? "Smaller" : "Larger",
                              systemImage: model.compareLarge ? "arrow.down.right.and.arrow.up.left"
                                                              : "arrow.up.left.and.arrow.down.right")
                    }
                    .buttonStyle(PillButtonStyle(kind: .ghost))
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .help("Hide the timeline to see both sides as big as possible (⇧⌘F)")
                }
            }
        }
        .padding(16)
    }

    /// Width of one 9:16 frame over the width of the whole comparison.
    static var compareFrameFraction: CGFloat {
        let size = CompositionBuilder.comparePreviewSize
        return size.width / RenderPlan(shots: [], renderSize: size, sideBySide: true).outputSize.width
    }

    static var compareAspect: CGFloat {
        let out = RenderPlan(shots: [], renderSize: CompositionBuilder.comparePreviewSize, sideBySide: true).outputSize
        return out.width / out.height
    }

    var emptyText: String {
        if model.clips.isEmpty { return "Add clips and a track.\nThe AI makes the first edit on the beat." }
        if model.musicURL == nil { return "Now add the music track." }
        if model.isAnalyzing { return "Reading clips and music…" }
        return "Ready for the AI edit."
    }
}

/// AVPlayerLayer without any system controls.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        v.layer = layer
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView.layer as? AVPlayerLayer)?.player = player
    }
}

/// Screenshot stand-in for the player: the current shot's frame, framed 9:16.
struct DemoFrame: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        GeometryReader { g in
            if let img = model.demoPreviewFrame() {
                Image(decorative: img, scale: 1).resizable().frame(width: g.size.width, height: g.size.height)
            }
        }
        .clipped()
    }
}

struct CompareTag: View {
    let text: String
    var highlight = false
    var body: some View {
        Text(text).font(.system(size: 10, weight: .bold)).tracking(1)
            .foregroundStyle(highlight ? Color.black : Theme.ink)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(highlight ? Theme.yellow : Color.black.opacity(0.6)).cornerRadius(4)
    }
}

// MARK: - Inspector

struct InspectorPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            Segmented(options: EditorModel.InspectorTab.allCases.map { ($0, $0.rawValue) },
                      selected: model.inspectorTab) { model.inspectorTab = $0 }
                .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
            MaybeScroll(axis: .vertical, showsIndicators: false) {
                Group {
                    switch model.inspectorTab {
                    case .edit: EditTab(model: model)
                    case .color: ColorTab(model: model)
                    case .video: VideoTab(model: model)
                    }
                }
                .padding(14)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.panel)
    }
}

struct EditTab: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let i = model.selectedIndex {
                let shot = model.montage.shots[i]
                let clip = model.clip(shot.clipID)
                SectionTitle(text: "Shot \(i + 1) of \(model.montage.shots.count)")
                if let img = model.thumb(for: shot.clipID, at: shot.sourceStart + shot.duration / 2) {
                    Image(decorative: img, scale: 1).resizable().aspectRatio(16 / 9, contentMode: .fill)
                        .frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(clip?.url.lastPathComponent ?? shot.clipID).font(.system(size: 13, weight: .semibold))
                    Text("\(formatTime(shot.duration)) · \(shot.beatCount) beat\(shot.beatCount == 1 ? "" : "s") · from \(formatTime(shot.sourceStart))")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                }
                Button { model.swapShot(shot.id) } label: {
                    Label("Swap this shot", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(kind: .primary))
                .help("The AI picks another moment of the same length. The rest of the edit stays.")

                SectionTitle(text: "Length")
                HStack(spacing: 6) {
                    Button { model.nudgeLength(shot.id, beats: -1) } label: { Text("− 1 beat").frame(maxWidth: .infinity) }
                        .buttonStyle(PillButtonStyle())
                    Button { model.nudgeLength(shot.id, beats: 1) } label: { Text("+ 1 beat").frame(maxWidth: .infinity) }
                        .buttonStyle(PillButtonStyle())
                }

                if let a = clip?.analysis {
                    SectionTitle(text: "Start in the clip")
                    ThinSlider(value: Binding(
                        get: { shot.sourceStart },
                        set: { v in
                            model.beginLive()
                            model.live { TimelineEdit.slip(&$0, at: i, sourceStart: v, clipDuration: a.duration) }
                        }),
                        range: 0...max(0.01, a.duration - shot.duration),
                        onEditingEnded: { model.endLive() })
                }

                SectionTitle(text: "Framing 9:16")
                Segmented(options: [(0.0, "Left"), (0.5, "Center"), (1.0, "Right")],
                          selected: [0.0, 0.5, 1.0].first { abs($0 - shot.cropX) < 0.02 }) { x in
                    model.apply { TimelineEdit.setCrop(&$0, at: i, x: x) }
                }
                ThinSlider(value: Binding(
                    get: { shot.cropX },
                    set: { v in
                        model.beginLive()
                        model.live { TimelineEdit.setCrop(&$0, at: i, x: v) }
                    }),
                    range: 0...1,
                    onEditingEnded: { model.endLive() })

                SectionTitle(text: "Effects")
                ToggleRow(title: "Flash on this cut", subtitle: "Bright transition into this shot, on the beat",
                          isOn: shot.flash) { model.setFlash(shot.id, $0) }
                ToggleRow(title: "Dynamic zoom", subtitle: "Starts slightly closer and opens to the whole frame",
                          isOn: shot.zoom) { model.setZoom(shot.id, $0) }
                HStack(spacing: 6) {
                    Button { model.duplicateShot(shot.id) } label: { Label("Duplicate", systemImage: "plus.square.on.square").frame(maxWidth: .infinity) }
                        .buttonStyle(PillButtonStyle())
                    Button { model.removeShot(shot.id) } label: { Label("Remove", systemImage: "trash").frame(maxWidth: .infinity) }
                        .buttonStyle(PillButtonStyle(kind: .danger))
                        .keyboardShortcut(.delete, modifiers: [])
                }
            } else {
                SectionTitle(text: "Edit")
                Text(model.montage.shots.isEmpty
                     ? "When clips and music are in, the AI cuts them on the beat: calm parts get longer shots, the drop gets quick cuts."
                     : "Click a shot on the timeline to adjust it.")
                    .font(.system(size: 12)).foregroundStyle(Theme.soft)
            }
            Divider().overlay(Theme.line)
            TimingsView(model: model)
        }
    }
}

struct TimingsView: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        let t = model.lastTimings
        if !t.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                SectionTitle(text: "Times on this Mac")
                if let a = t["analysis"] { row("Reading clips", a) }
                if let e = t["edit"] { row("AI edit", e) }
                if let p = t["preview"] { row("Preview update", p) }
                if let x = t["export"] { row("Export 1080", x) }
                if let x = t["export4K"] { row("Export 4K", x) }
            }
        }
    }
    func row(_ label: String, _ v: Double) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.muted)
            Spacer()
            Text(v < 1 ? String(format: "%.0f ms", v * 1000) : String(format: "%.1f s", v)).foregroundStyle(Theme.soft)
        }
        .font(.system(size: 11, design: .monospaced))
    }
}

// MARK: - Notices and export

struct NoticeBanner: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        if let n = model.notice {
            HStack(spacing: 10) {
                Image(systemName: "info.circle.fill").foregroundStyle(Theme.yellow)
                Text(n).font(.system(size: 12.5))
                Button { model.notice = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel2))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
            .padding(.top, 58)
            .task(id: n) {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if model.notice == n { model.notice = nil }
            }
        }
    }
}

struct ExportSheet: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        if model.exportState != .idle {
            ZStack {
                Color.black.opacity(0.55).ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    switch model.exportState {
                    case .options:
                        ExportOptions(model: model)
                    case .exporting(let p):
                        Text("Exporting \(model.look.exportQuality.label)").font(.system(size: 15, weight: .bold))
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.line).frame(height: 6)
                            GeometryReader { g in Capsule().fill(Theme.yellow).frame(width: g.size.width * CGFloat(p), height: 6) }
                                .frame(height: 6)
                        }
                        Text("\(Int(p * 100))% · low priority, LiveFrame keeps running normally")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                    case .done(let url, let secs):
                        Label("Video ready", systemImage: "checkmark.circle.fill").font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Theme.green)
                        Text("\(url.lastPathComponent)\nSaved in Movies › LiveTake (\(String(format: "%.1f", secs)) s).")
                            .font(.system(size: 12)).foregroundStyle(Theme.soft)
                        HStack {
                            Button("Show in Finder") { model.revealInFinder(url) }.buttonStyle(PillButtonStyle(kind: .primary))
                            Button("Close") { model.exportState = .idle }.buttonStyle(PillButtonStyle())
                        }
                    case .failed(let msg):
                        Label("Export failed", systemImage: "exclamationmark.triangle.fill").font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Theme.red)
                        Text(msg).font(.system(size: 12)).foregroundStyle(Theme.soft)
                        Button("Close") { model.exportState = .idle }.buttonStyle(PillButtonStyle())
                    case .idle:
                        EmptyView()
                    }
                }
                .padding(22)
                .frame(width: model.exportState == .options ? 430 : 380)
                .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
            }
        }
    }
}
