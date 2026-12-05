import LiveTakeCore
import UniformTypeIdentifiers
import SwiftUI

/// Timeline: ruler, beat grid, the video track (drag to reorder, handles to trim, cuts snap to
/// the beat) and the music track with its waveform.
struct TimelinePanel: View {
    @ObservedObject var model: EditorModel
    static let gutter: CGFloat = 18

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                SectionTitle(text: "Timeline")
                Text("Drag a shot to reorder · drag its edges to trim · drop a clip piece between shots (all snap to the beat)")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
                Spacer()
                Image(systemName: "minus.magnifyingglass").foregroundStyle(Theme.muted)
                ThinSlider(value: $model.zoom, range: 18...140).frame(width: 120)
                Image(systemName: "plus.magnifyingglass").foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)

            MaybeScroll(axis: .horizontal) {
                let span = max(model.montage.totalDuration, model.maxDuration) + 1
                let width = CGFloat(span * model.zoom)
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 6) {
                        RulerView(model: model, span: span).frame(width: width, height: 20)
                        BeatRow(model: model, span: span).frame(width: width, height: 12)
                        VideoTrack(model: model).frame(width: width, height: 84, alignment: .leading)
                        MusicTrack(model: model, span: span).frame(width: width, height: 44)
                    }
                    Rectangle().fill(Theme.yellow).frame(width: 2, height: 190)
                        .offset(x: CGFloat(model.currentTime * model.zoom) - 1)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, Self.gutter)
                .padding(.bottom, 8)
            }
        }
        .background(Theme.panel)
    }
}

struct RulerView: View {
    @ObservedObject var model: EditorModel
    let span: Double

    var body: some View {
        Canvas { ctx, size in
            let z = model.zoom
            let step = z < 30 ? 2.0 : 1.0
            var t = 0.0
            while t <= span {
                let x = CGFloat(t * z)
                ctx.fill(Path(CGRect(x: x, y: size.height - 6, width: 1, height: 6)), with: .color(Theme.muted))
                ctx.draw(Text(formatTime(t, tenths: false)).font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(Theme.muted), at: CGPoint(x: x + 2, y: 6), anchor: .leading)
                t += step
            }
            let limit = CGFloat(model.maxDuration * z)
            ctx.fill(Path(CGRect(x: limit, y: 0, width: 1, height: size.height)), with: .color(Theme.red.opacity(0.7)))
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
            model.closeSource()
            model.seek(to: Double(v.location.x) / model.zoom)
        })
        .help("Click or drag to move the playhead")
    }
}

/// Beats of the part of the track in use; the "1" of each bar is yellow.
struct BeatRow: View {
    @ObservedObject var model: EditorModel
    let span: Double

    var body: some View {
        Canvas { ctx, size in
            guard let music = model.music else { return }
            let z = model.zoom
            let start = model.montage.musicStart
            for (i, b) in music.beats.enumerated() {
                let t = b - start
                if t < -0.01 { continue }
                if t > span { break }
                let down = music.isDownbeat(i)
                let h: CGFloat = down ? size.height : size.height * 0.5
                ctx.fill(Path(CGRect(x: CGFloat(t * z) - 0.5, y: size.height - h, width: down ? 2 : 1, height: h)),
                         with: .color(down ? Theme.yellow : Theme.muted.opacity(0.7)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// The video track. Clicks and drags are resolved here from the cursor position on the
/// timeline (time = x / zoom), so a click always selects the shot drawn under the cursor at
/// any zoom or scroll position. The blocks themselves take no clicks: their thumbnails are
/// wider than the block before clipping and used to catch clicks meant for their neighbours.
/// Only the trim handles of the selected shot have their own hit area, inside that shot.
struct VideoTrack: View {
    @ObservedObject var model: EditorModel
    @State private var pressedID: UUID?
    @State private var draggingID: UUID?
    @State private var dragDX: CGFloat = 0
    /// Where a clip piece is being dragged over the track (nil when nothing is).
    @State private var dropX: CGFloat?

    static let height: CGFloat = 84
    /// Movement (points) before a press becomes a drag to reorder; less is a click.
    static let dragThreshold: CGFloat = 5

    var body: some View {
        let m = model.montage
        let z = model.zoom
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8).fill(Theme.bg.opacity(0.6))
                .frame(width: CGFloat(model.maxDuration * z), height: Self.height)
            ForEach(Array(m.shots.enumerated()), id: \.element.id) { i, shot in
                let x = CGFloat(m.startTime(of: i) * z)
                let w = Self.blockWidth(shot, zoom: z)
                ShotBlock(model: model, shot: shot, index: i, width: w,
                          selected: model.selectedShotID == shot.id, dragging: draggingID == shot.id)
                    .offset(x: x + (draggingID == shot.id ? dragDX : 0))
                    .zIndex(draggingID == shot.id ? 2 : (model.selectedShotID == shot.id ? 1 : 0))
                    .allowsHitTesting(false)
            }
            if draggingID == nil, let i = model.selectedIndex {
                let shot = m.shots[i]
                TrimHandles(model: model, shot: shot, width: Self.blockWidth(shot, zoom: z))
                    .padding(.leading, CGFloat(m.startTime(of: i) * z))
                    .zIndex(3)
            }
            if let dropX {
                // Where the dragged piece will go: the gap between two shots, as drawn.
                let at = TimelineEdit.insertionIndex(m, at: Double(dropX) / z)
                RoundedRectangle(cornerRadius: 2).fill(Theme.yellow)
                    .frame(width: 4, height: Self.height + 8)
                    .offset(x: CGFloat(m.startTime(of: at) * z) - 3, y: -4)
                    .shadow(color: Theme.yellow.opacity(0.6), radius: 6)
                    .zIndex(4)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { v in pressChanged(v) }
            .onEnded { v in pressEnded(v) })
        .onDrop(of: [.plainText], delegate: PieceDropDelegate(model: model, dropX: $dropX))
    }

    static func blockWidth(_ shot: Shot, zoom: Double) -> CGFloat {
        max(6, CGFloat(shot.duration * zoom) - 2)
    }

    private func pressChanged(_ v: DragGesture.Value) {
        let m = model.montage
        if pressedID == nil {
            if onTrimHandle(v.startLocation.x) { return }
            guard let i = m.shotIndex(clickedAt: Double(v.startLocation.x) / model.zoom) else { return }
            pressedID = m.shots[i].id
        }
        guard let id = pressedID else { return }
        if draggingID == nil, abs(v.translation.width) < Self.dragThreshold { return }
        draggingID = id
        if model.selectedShotID != id { model.selectedShotID = id }
        dragDX = v.translation.width
    }

    /// The handles have their own gesture; this keeps the track from also acting on them.
    private func onTrimHandle(_ x: CGFloat) -> Bool {
        guard let i = model.selectedIndex else { return false }
        let m = model.montage
        let start = CGFloat(m.startTime(of: i) * model.zoom)
        let w = Self.blockWidth(m.shots[i], zoom: model.zoom)
        let handle = TrimHandles.handleWidth(for: w)
        return (x >= start && x <= start + handle) || (x >= start + w - handle && x <= start + w)
    }

    private func pressEnded(_ v: DragGesture.Value) {
        defer { pressedID = nil; draggingID = nil; dragDX = 0 }
        let m = model.montage
        let z = model.zoom
        guard let id = pressedID, let i = m.index(of: id) else { return }
        if draggingID == nil {
            // A click: select the shot and put the playhead on it (the edit comes back to the preview).
            model.closeSource()
            model.selectedShotID = id
            model.seek(to: m.startTime(of: i) + 0.001)
            return
        }
        let x = CGFloat(m.startTime(of: i) * z)
        let w = Self.blockWidth(m.shots[i], zoom: z)
        let centre = Double(x + w / 2 + v.translation.width) / z
        var target = 0
        for (j, other) in m.shots.enumerated() where j != i {
            if m.startTime(of: j) + other.duration / 2 < centre { target += 1 }
        }
        model.move(id, to: target)
    }
}

struct ShotBlock: View {
    @ObservedObject var model: EditorModel
    let shot: Shot
    let index: Int
    let width: CGFloat
    let selected: Bool
    let dragging: Bool

    var body: some View {
        let frameW: CGFloat = 84 * 16 / 9 * 0.62
        let count = max(1, Int((width / frameW).rounded(.up)))
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { k in filmFrame(k, of: count) }
            }
            LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .center)
            if width > 44 {
                Text("\(index + 1)  \(shot.clipID)")
                    .font(.system(size: 10, weight: .bold)).lineLimit(1)
                    .padding(.horizontal, 6).padding(.top, 4)
            }
            if width > 40 {
                Text(String(format: "%.1fs", shot.duration))
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Color.black.opacity(0.6)).cornerRadius(3)
                    .padding(4)
                    .frame(width: width, height: 84, alignment: .bottomTrailing)
            }
        }
        .frame(width: width, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .stroke(selected ? Theme.yellow : Color.white.opacity(0.08), lineWidth: selected ? 2 : 1))
        .shadow(color: .black.opacity(dragging ? 0.6 : 0), radius: 8, y: 4)
        .scaleEffect(dragging ? 1.03 : 1)
    }

    /// One thumbnail of the filmstrip (own function: keeps `body` quick to type-check).
    @ViewBuilder
    func filmFrame(_ k: Int, of count: Int) -> some View {
        let w: CGFloat = width / CGFloat(count)
        let t: Double = shot.sourceStart + shot.duration * (Double(k) + 0.5) / Double(count)
        if let img = model.thumb(for: shot.clipID, at: t) {
            Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                .frame(width: w, height: 84).clipped()
        } else {
            Theme.panel2.frame(width: w, height: 84)
        }
    }
}

/// The two trim handles of the selected shot. They sit inside the shot, take at most a quarter
/// of its width each (so the middle of a short shot stays clickable) and never reach over
/// the neighbouring shots.
struct TrimHandles: View {
    @ObservedObject var model: EditorModel
    let shot: Shot
    let width: CGFloat

    static func handleWidth(for width: CGFloat) -> CGFloat { max(3, min(9, width / 4)) }

    var body: some View {
        let handle = Self.handleWidth(for: width)
        HStack(spacing: 0) {
            TrimHandle(model: model, shot: shot, edge: .leading, width: handle)
            Spacer(minLength: 0).allowsHitTesting(false)
            TrimHandle(model: model, shot: shot, edge: .trailing, width: handle)
        }
        .frame(width: width, height: VideoTrack.height)
    }
}

struct TrimHandle: View {
    enum Edge { case leading, trailing }
    @ObservedObject var model: EditorModel
    let shot: Shot
    let edge: Edge
    var width: CGFloat = 9

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Theme.yellow)
            .frame(width: width, height: VideoTrack.height)
            .overlay(Capsule().fill(Color.black.opacity(0.6)).frame(width: min(2, width / 3), height: 22))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { v in
                    guard let clip = model.clip(shot.clipID)?.analysis else { return }
                    model.beginLive()
                    let dt = Double(v.translation.width) / model.zoom
                    let music = model.music
                    let maxD = model.maxDuration
                    model.live { m in
                        guard let i = m.index(of: shot.id) else { return }
                        switch edge {
                        case .trailing:
                            TimelineEdit.setDuration(&m, at: i, duration: m.shots[i].duration + dt,
                                                     clipDuration: clip.duration, music: music, maxDuration: maxD)
                        case .leading:
                            TimelineEdit.trimStart(&m, at: i, sourceStart: m.shots[i].sourceStart + dt,
                                                   music: music, maxDuration: maxD)
                        }
                    }
                }
                .onEnded { _ in model.endLive() })
            .help(edge == .leading ? "Drag to change where the shot starts in the clip"
                                   : "Drag to change the length (snaps to the beat)")
    }
}

struct MusicTrack: View {
    @ObservedObject var model: EditorModel
    let span: Double

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6).fill(Theme.panel2)
            Canvas { ctx, size in
                guard let music = model.music, !model.waveform.isEmpty, music.duration > 0 else { return }
                let perSec = Double(model.waveform.count) / music.duration
                let z = model.zoom
                let used = model.montage.shots.isEmpty ? model.maxDuration : model.montage.totalDuration
                let mid = size.height / 2
                var x: CGFloat = 0
                while x < size.width {
                    let t = Double(x) / z
                    let idx = Int((model.montage.musicStart + t) * perSec)
                    guard idx < model.waveform.count else { break }
                    let a = CGFloat(model.waveform[max(0, idx)])
                    let h = max(1, a * (size.height - 8))
                    let color = t <= used ? Theme.yellow.opacity(0.75) : Theme.muted.opacity(0.35)
                    ctx.fill(Path(CGRect(x: x, y: mid - h / 2, width: 2, height: h)), with: .color(color))
                    x += 3
                }
            }
            if let url = model.musicURL {
                Label(url.deletingPathExtension().lastPathComponent, systemImage: "music.note")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.black.opacity(0.55)).cornerRadius(4)
                    .padding(.leading, 6)
                    .frame(maxHeight: .infinity, alignment: .top).padding(.top, 4)
            } else {
                Text("Music track").font(.system(size: 11)).foregroundStyle(Theme.muted).padding(.leading, 10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
