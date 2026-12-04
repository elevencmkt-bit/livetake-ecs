import LiveTakeCore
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
                Text("Drag a shot to reorder · drag its edges to trim (snaps to the beat)")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
                Spacer()
                Image(systemName: "minus.magnifyingglass").foregroundStyle(Theme.muted)
                ThinSlider(value: $model.zoom, range: 18...140).frame(width: 120)
                Image(systemName: "plus.magnifyingglass").foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)

            ScrollView(.horizontal, showsIndicators: true) {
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

struct VideoTrack: View {
    @ObservedObject var model: EditorModel
    @State private var draggingID: UUID?
    @State private var dragDX: CGFloat = 0

    var body: some View {
        let m = model.montage
        let z = model.zoom
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8).fill(Theme.bg.opacity(0.6))
                .frame(width: CGFloat(model.maxDuration * z), height: 84)
            ForEach(Array(m.shots.enumerated()), id: \.element.id) { i, shot in
                let x = CGFloat(m.startTime(of: i) * z)
                let w = max(6, CGFloat(shot.duration * z) - 2)
                ShotBlock(model: model, shot: shot, index: i, width: w,
                          selected: model.selectedShotID == shot.id, dragging: draggingID == shot.id)
                    .offset(x: x + (draggingID == shot.id ? dragDX : 0))
                    .zIndex(draggingID == shot.id ? 2 : (model.selectedShotID == shot.id ? 1 : 0))
                    .onTapGesture {
                        model.selectedShotID = shot.id
                        model.seek(to: m.startTime(of: i) + 0.001)
                    }
                    .gesture(DragGesture(minimumDistance: 5)
                        .onChanged { v in
                            draggingID = shot.id
                            model.selectedShotID = shot.id
                            dragDX = v.translation.width
                        }
                        .onEnded { v in
                            let centre = Double(x + w / 2 + v.translation.width) / z
                            var target = 0
                            for (j, other) in m.shots.enumerated() where j != i {
                                if m.startTime(of: j) + other.duration / 2 < centre { target += 1 }
                            }
                            draggingID = nil
                            dragDX = 0
                            model.move(shot.id, to: target)
                        })
            }
        }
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
                ForEach(0..<count, id: \.self) { k in
                    let t = shot.sourceStart + shot.duration * (Double(k) + 0.5) / Double(count)
                    if let img = model.thumb(for: shot.clipID, at: t) {
                        Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: width / CGFloat(count), height: 84).clipped()
                    } else {
                        Theme.panel2.frame(width: width / CGFloat(count), height: 84)
                    }
                }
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
            if selected {
                HStack {
                    TrimHandle(model: model, shot: shot, edge: .leading)
                    Spacer(minLength: 0)
                    TrimHandle(model: model, shot: shot, edge: .trailing)
                }
                .frame(width: width, height: 84)
            }
        }
        .frame(width: width, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .stroke(selected ? Theme.yellow : Color.white.opacity(0.08), lineWidth: selected ? 2 : 1))
        .shadow(color: .black.opacity(dragging ? 0.6 : 0), radius: 8, y: 4)
        .scaleEffect(dragging ? 1.03 : 1)
    }
}

struct TrimHandle: View {
    enum Edge { case leading, trailing }
    @ObservedObject var model: EditorModel
    let shot: Shot
    let edge: Edge

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Theme.yellow)
            .frame(width: 9, height: 84)
            .overlay(Capsule().fill(Color.black.opacity(0.6)).frame(width: 2, height: 22))
            .contentShape(Rectangle().inset(by: -4))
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
