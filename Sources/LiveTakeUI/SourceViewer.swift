import LiveTakeCore
import SwiftUI
import UniformTypeIdentifiers

/// Source viewer: a gallery clip opened in the preview area. Levi plays it, marks IN and OUT
/// (buttons or the I and O keys) and drags the piece to the timeline, or adds it at the playhead.
/// It shows the original clip; on the timeline the piece takes the project's look like any shot.
struct SourceViewer: View {
    @ObservedObject var model: EditorModel
    let clip: ClipItem
    let analysis: ClipAnalysis

    var body: some View {
        let range = model.mark(for: clip.id)
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                CompareTag(text: "CLIP", highlight: true)
                Text(clip.url.lastPathComponent).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(formatTime(analysis.duration)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.muted)
                Spacer()
                Button { model.closeSource() } label: { Label("Back to the edit", systemImage: "xmark") }
                    .buttonStyle(PillButtonStyle(kind: .ghost))
                    .keyboardShortcut(.escape, modifiers: [])
                    .help("Close the clip and show the edit again (Esc)")
            }
            GeometryReader { g in
                let aspect: CGFloat = 16.0 / 9.0
                let w = min(g.size.width, g.size.height * aspect)
                ZStack {
                    Color.black
                    if model.isDemo {
                        if let img = model.thumb(for: clip.id, at: model.sourceTime) ?? clip.thumbnail {
                            Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        }
                    } else {
                        PlayerLayerView(player: model.sourcePlayer)
                    }
                    // The 9:16 window the shot will use (framing can change later in Edit).
                    let frameW = w / aspect * 9 / 16
                    Rectangle().stroke(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .frame(width: frameW)
                        .allowsHitTesting(false)
                    if range.contains(model.sourceTime) {
                        CompareTag(text: "IN THE PIECE", highlight: true).padding(10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: w, height: w / aspect)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onTapGesture { model.toggleSourcePlay() }
                .onDrag { NSItemProvider(object: EditorModel.dragToken(clip.id) as NSString) }
                .help("Click to play · drag the picture to the timeline to add the marked piece")
            }
            SourceScrubber(model: model, clipID: clip.id, duration: analysis.duration, range: range)
                .frame(height: 46)
            HStack(spacing: 10) {
                Text(formatTime(model.sourceTime)).font(.system(size: 12, weight: .semibold, design: .monospaced))
                Button { model.toggleSourcePlay() } label: {
                    Image(systemName: model.sourcePlaying ? "pause.fill" : "play.fill").font(.system(size: 16))
                        .frame(width: 36, height: 30)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.space, modifiers: [])
                Button { model.markIn() } label: { Label("Mark IN", systemImage: "arrow.right.to.line") }
                    .buttonStyle(PillButtonStyle())
                    .keyboardShortcut("i", modifiers: [])
                    .help("The piece starts here (I)")
                Button { model.markOut() } label: { Label("Mark OUT", systemImage: "arrow.left.to.line") }
                    .buttonStyle(PillButtonStyle())
                    .keyboardShortcut("o", modifiers: [])
                    .help("The piece ends here (O)")
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                PieceChip(clipID: clip.id, range: range)
                Button { model.insertPiece(clip.id) } label: {
                    Label("Add at playhead", systemImage: "plus.rectangle.on.rectangle")
                }
                .buttonStyle(PillButtonStyle(kind: .primary))
                .help("Adds the piece to the timeline where the playhead is; the cut snaps to the beat")
            }
        }
        .padding(16)
    }
}

/// The marked piece as something to drag: "IN 0:01.2 → OUT 0:03.4 · 2.2 s".
struct PieceChip: View {
    let clipID: String
    let range: ClosedRange<Double>

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").foregroundStyle(Theme.yellow)
            VStack(alignment: .leading, spacing: 1) {
                Text("Drag to the timeline").font(.system(size: 12, weight: .semibold))
                Text("IN \(formatTime(range.lowerBound)) → OUT \(formatTime(range.upperBound)) · \(String(format: "%.1f s", range.upperBound - range.lowerBound))")
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.panel2))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.yellow.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [5, 3])))
        .contentShape(Rectangle())
        .onDrag { NSItemProvider(object: EditorModel.dragToken(clipID) as NSString) }
        .help("Drop it between two shots on the timeline; it becomes a new shot there and the cut snaps to the beat")
    }
}

/// The whole clip as a strip: the marked piece in yellow, the playhead in white. Click or drag
/// to move through the clip; drag the yellow edges to move IN and OUT.
struct SourceScrubber: View {
    @ObservedObject var model: EditorModel
    let clipID: String
    let duration: Double
    let range: ClosedRange<Double>

    var body: some View {
        GeometryReader { g in
            let width = max(1, g.size.width)
            let x: (Double) -> CGFloat = { t in CGFloat(t / max(0.01, duration)) * width }
            let count = max(1, Int(width / 70))
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { k in
                        let t = duration * (Double(k) + 0.5) / Double(count)
                        if let img = model.thumb(for: clipID, at: t) {
                            Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                                .frame(width: width / CGFloat(count), height: g.size.height).clipped()
                        } else {
                            Theme.panel2.frame(width: width / CGFloat(count), height: g.size.height)
                        }
                    }
                }
                .opacity(0.55)
                .allowsHitTesting(false)
                // Marked piece.
                Rectangle().fill(Theme.yellow.opacity(0.22))
                    .overlay(Rectangle().stroke(Theme.yellow, lineWidth: 2))
                    .frame(width: max(2, x(range.upperBound) - x(range.lowerBound)), height: g.size.height)
                    .offset(x: x(range.lowerBound))
                    .allowsHitTesting(false)
                // Playhead.
                Rectangle().fill(Color.white).frame(width: 2, height: g.size.height)
                    .offset(x: x(model.sourceTime) - 1)
                    .allowsHitTesting(false)
            }
            .frame(width: width, height: g.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                model.seekSource(to: Double(v.location.x / width) * duration)
            })
            .overlay(alignment: .topLeading) {
                MarkHandle(height: g.size.height)
                    .offset(x: x(range.lowerBound) - MarkHandle.width / 2)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("scrubber")).onChanged { v in
                        let t = Double(v.location.x / width) * duration
                        model.markIn(at: t)
                        model.seekSource(to: model.mark(for: clipID).lowerBound)
                    })
                    .help("Drag to move IN")
            }
            .overlay(alignment: .topLeading) {
                MarkHandle(height: g.size.height)
                    .offset(x: x(range.upperBound) - MarkHandle.width / 2)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("scrubber")).onChanged { v in
                        let t = Double(v.location.x / width) * duration
                        model.markOut(at: t)
                        model.seekSource(to: model.mark(for: clipID).upperBound)
                    })
                    .help("Drag to move OUT")
            }
            .coordinateSpace(name: "scrubber")
        }
    }
}

struct MarkHandle: View {
    static let width: CGFloat = 10
    let height: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: 3).fill(Theme.yellow)
            .frame(width: Self.width, height: height)
            .overlay(Capsule().fill(Color.black.opacity(0.6)).frame(width: 2, height: 16))
            .contentShape(Rectangle())
    }
}

/// Drop target on the video track for pieces dragged from the gallery or the source viewer.
/// It only places the piece; clicks on the track keep their own gesture.
struct PieceDropDelegate: DropDelegate {
    let model: EditorModel
    @Binding var dropX: CGFloat?

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.plainText]) }

    func dropEntered(info: DropInfo) { dropX = info.location.x }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        dropX = info.location.x
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) { dropX = nil }

    func performDrop(info: DropInfo) -> Bool {
        let time = Double(info.location.x) / model.zoom
        dropX = nil
        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
        let model = self.model
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let token = object as? NSString else { return }
            let text = token as String
            DispatchQueue.main.async {
                MainActor.assumeIsolated { model.dropPiece(token: text, at: time) }
            }
        }
        return true
    }
}
