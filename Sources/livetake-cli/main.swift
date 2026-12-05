import AppKit
import Foundation
import LiveTakeCore
import LiveTakeMedia
import LiveTakeUI
import SwiftUI

// livetake-cli: headless helper used by CI and for measuring times on a Mac.
//   livetake-cli auto-edit <clips folder> <music file> <out.mp4> [seed]
//   livetake-cli screenshot <out.png>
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

case "auto-edit":
    guard args.count >= 5 else { fail("usage: livetake-cli auto-edit <clips folder> <music> <out.mp4> [seed]") }
    let dir = URL(fileURLWithPath: args[2])
    let music = URL(fileURLWithPath: args[3])
    let out = URL(fileURLWithPath: args[4])
    let seed = args.count >= 6 ? UInt64(args[5]) ?? 0 : 0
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
    let montage = CutPlanner.plan(music: track, clips: analyses, options: PlanOptions(seed: seed))
    print("edit: \(montage.shots.count) shots, \(String(format: "%.2f", montage.totalDuration)) s, music from \(String(format: "%.2f", montage.musicStart)) s — \(seconds(since: t2))")
    for (i, s) in montage.shots.enumerated() {
        print(String(format: "  %2d  %@  in %.2f  %.2f s  %d beats  crop %.2f", i + 1, s.clipID, s.sourceStart, s.duration, s.beatCount, s.cropX))
    }

    let t3 = Date()
    _ = try await CompositionBuilder.build(montage: montage, clips: clips, music: music, renderSize: CompositionBuilder.previewSize)
    print("preview ready — \(seconds(since: t3))")
    print("folder → preview: \(seconds(since: t0))")

    let t4 = Date()
    try await Exporter.export(montage: montage, clips: clips, music: music, to: out)
    print("export 1080×1920 — \(seconds(since: t4))")
    print("folder → final file: \(seconds(since: t0))")

case "screenshot":
    guard args.count >= 3 else { fail("usage: livetake-cli screenshot <out.png>") }
    let out = URL(fileURLWithPath: args[2])
    await MainActor.run {
        _ = NSApplication.shared
        let model = EditorModel.demo()
        let view = EditorView(model: model)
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
