import AppKit
import Foundation
import LiveTakeCore
import LiveTakeMedia
import LiveTakeUI
import SwiftUI

// livetake-cli: headless helper used by CI and for measuring times on a Mac.
//   livetake-cli auto-edit <clips folder> <music file> <out.mp4> [seed] [--4k] [--slog2] [--effects]
//   livetake-cli screenshot <out.png> [editor|color|video|export|projects|source]
//   livetake-cli lut-test <out.cube>          (a warm test LUT, generated)
//   livetake-cli test-track <out.wav>
//   livetake-cli demo-clips <folder> [count]

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

func seconds(since d: Date) -> String { String(format: "%.2f s", Date().timeIntervalSince(d)) }

let args = CommandLine.arguments
guard args.count >= 2 else { fail("usage: livetake-cli auto-edit|screenshot|test-track|demo-clips …") }

switch args[1] {
case "test-track":
    guard args.count >= 3 else { fail("usage: livetake-cli test-track <out.wav>") }
    try SyntheticMedia.writeTestTrack(to: URL(fileURLWithPath: args[2]))
    print("ok")

case "demo-clips":
    guard args.count >= 3 else { fail("usage: livetake-cli demo-clips <folder> [count]") }
    let dir = URL(fileURLWithPath: args[2])
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let n = args.count >= 4 ? Int(args[3]) ?? 5 : 5
    let size = ProcessInfo.processInfo.environment["LIVETAKE_DEMO_4K"] == "1" ? (3840, 2160) : (1920, 1080)
    for i in 0..<n {
        let url = dir.appendingPathComponent(String(format: "C%04d.MOV", i + 1))
        try await SyntheticMedia.writeClip(to: url, width: size.0, height: size.1, seconds: 5 + Double(i % 3) * 2,
                                           hue: CGFloat(i) / CGFloat(n), speed: 0.15 + 0.1 * Double(i % 4))
        print(url.lastPathComponent)
    }

case "lut-test":
    guard args.count >= 3 else { fail("usage: livetake-cli lut-test <out.cube>") }
    var text = "TITLE \"Warm test\"\nLUT_3D_SIZE 17\n"
    for b in 0..<17 { for g in 0..<17 { for r in 0..<17 {
        let x = [Double(r) / 16, Double(g) / 16, Double(b) / 16]
        text += String(format: "%.6f %.6f %.6f\n", min(1, x[0] * 1.06 + 0.02), x[1], x[2] * 0.88)
    } } }
    try text.write(to: URL(fileURLWithPath: args[2]), atomically: true, encoding: .utf8)
    print("ok")

case "auto-edit":
    let positional = args.filter { !$0.hasPrefix("--") }
    let flags = Set(args.filter { $0.hasPrefix("--") })
    guard positional.count >= 5 else { fail("usage: livetake-cli auto-edit <clips folder> <music> <out.mp4> [seed] [--4k] [--slog2] [--effects]") }
    let dir = URL(fileURLWithPath: positional[2])
    let music = URL(fileURLWithPath: positional[3])
    let out = URL(fileURLWithPath: positional[4])
    let seed = positional.count >= 6 ? UInt64(positional[5]) ?? 0 : 0
    let quality: ExportQuality = flags.contains("--4k") ? .uhd4K : .hd1080
    var look = ProjectLook()
    if flags.contains("--slog2") { look.logProfile = .sLog2 }
    if flags.contains("--effects") {
        look.fadeIn = true
        look.fadeOut = true
        look.title = TextCard(enabled: true, line1: "LiveTake test", line2: "generated clips")
        look.endCard = TextCard(enabled: true, line1: "Eleven Creative Studio", line2: "elevencreativestudio.com")
    }
    let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        .filter { ["mp4", "mov", "m4v"].contains($0.pathExtension.lowercased()) }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    guard !files.isEmpty else { fail("no clips in \(dir.path)") }

    let t0 = Date()
    let (track, _) = try await AudioLoader.analyzeMusic(url: music)
    print("music: \(Int(track.bpm)) BPM, \(track.beats.count) beats, \(String(format: "%.1f", track.duration)) s — \(seconds(since: t0))")

    let t1 = Date()
    var clips: [String: URL] = [:]
    let analyses = try await withThrowingTaskGroup(of: ClipAnalysis.self) { group in
        var out: [ClipAnalysis] = []
        var it = files.makeIterator()
        for _ in 0..<2 {
            if let f = it.next() { group.addTask { try await ClipAnalyzer.analyze(url: f, id: f.deletingPathExtension().lastPathComponent) } }
        }
        while let a = try await group.next() {
            out.append(a)
            if let f = it.next() { group.addTask { try await ClipAnalyzer.analyze(url: f, id: f.deletingPathExtension().lastPathComponent) } }
        }
        return out
    }
    for f in files { clips[f.deletingPathExtension().lastPathComponent] = f }
    print("clips: \(analyses.count) read — \(seconds(since: t1))")
    for a in CutPlanner.chronological(analyses) {
        print(String(format: "  %@  %.1f s  score %.2f", a.fileName, a.duration, a.overallScore))
    }

    let t2 = Date()
    var montage = CutPlanner.plan(music: track, clips: analyses, options: PlanOptions(seed: seed))
    if flags.contains("--effects") {
        for k in montage.shots.indices {
            montage.shots[k].flash = k % 2 == 1
            montage.shots[k].zoom = true
        }
        var c = ClipLook()
        c.exposure = 0.2
        c.contrast = 0.2
        c.temperature = 0.15
        for a in analyses { look.clips[a.id] = c }
    }
    let inputs = LookInputs(look: look)
    print("edit: \(montage.shots.count) shots, \(String(format: "%.2f", montage.totalDuration)) s, music from \(String(format: "%.2f", montage.musicStart)) s — \(seconds(since: t2))")
    for (i, s) in montage.shots.enumerated() {
        print(String(format: "  %2d  %@  in %.2f  %.2f s  %d beats  crop %.2f", i + 1, s.clipID, s.sourceStart, s.duration, s.beatCount, s.cropX))
    }

    let t3 = Date()
    _ = try await CompositionBuilder.build(montage: montage, clips: clips, music: music, renderSize: CompositionBuilder.previewSize,
                                           inputs: inputs)
    print("preview ready — \(seconds(since: t3))")
    print("folder → preview: \(seconds(since: t0))")

    let t4 = Date()
    try await Exporter.export(montage: montage, clips: clips, music: music, to: out, inputs: inputs, quality: quality)
    let bytes = ((try? FileManager.default.attributesOfItem(atPath: out.path))?[.size] as? NSNumber)?.doubleValue ?? 0
    print("export \(quality.label)\(flags.contains("--slog2") ? " + S-Log2 conversion" : "")\(flags.contains("--effects") ? " + colour, flash, zoom, fades, text" : "") — \(seconds(since: t4)), \(String(format: "%.1f MB (estimated %.1f MB)", bytes / 1e6, quality.estimatedBytes(seconds: montage.totalDuration) / 1e6))")
    print("folder → final file: \(seconds(since: t0))")

case "screenshot":
    guard args.count >= 3 else { fail("usage: livetake-cli screenshot <out.png> [editor|color|video|export|projects|source]") }
    let out = URL(fileURLWithPath: args[2])
    let mode = args.count >= 4 ? args[3] : "editor"
    await MainActor.run {
        _ = NSApplication.shared
        let model = EditorModel.demo()
        let content: AnyView
        switch mode {
        case "projects":
            content = AnyView(ProjectsView(library: ProjectLibrary.demo()))
        default:
            switch mode {
            case "color":
                model.inspectorTab = .color
                model.compare = true
            case "video": model.inspectorTab = .video
            case "export": model.exportState = .options
            case "source": model.openSource("C0042")
            default: break
            }
            content = AnyView(EditorView(model: model, onBack: {}))
        }
        let view = content
            .frame(width: 1440, height: 900)
            .environment(\.colorScheme, .dark)
            .environment(\.snapshotMode, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cg = renderer.cgImage else { fail("render failed") }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { fail("png failed") }
        do { try png.write(to: out) } catch { fail("\(error)") }
        print("screenshot \(cg.width)×\(cg.height) → \(out.path)")
    }

default:
    fail("unknown command \(args[1])")
}
