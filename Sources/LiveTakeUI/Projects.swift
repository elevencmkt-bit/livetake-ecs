import AppKit
import LiveTakeCore
import LiveTakeMedia
import SwiftUI

/// Saved projects, each in its own folder:
/// ~/Library/Application Support/LiveTake/Projects/<id>/project.json (+ cover.jpg).
/// Clips and music stay where they are on the Mac; the project remembers their paths.
@MainActor
public final class ProjectLibrary: ObservableObject {
    public struct Summary: Identifiable, Equatable {
        public let id: UUID
        public var name: String
        public var modified: Date
        public var created: Date
        public var clipCount: Int
        public var shotCount: Int
        public var duration: Double
        public var conversion: LogProfile
        public var cover: CGImage?

        public static func == (a: Summary, b: Summary) -> Bool {
            a.id == b.id && a.name == b.name && a.modified == b.modified && a.shotCount == b.shotCount
                && (a.cover == nil) == (b.cover == nil)
        }
    }

    @Published public private(set) var projects: [Summary] = []
    @Published public private(set) var editor: EditorModel?
    @Published public var notice: String?
    public let folder: URL
    public let isDemo: Bool

    nonisolated public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiveTake/Projects", isDirectory: true)
    }

    public init(folder: URL = ProjectLibrary.defaultFolder, demo: Bool = false) {
        self.folder = folder
        isDemo = demo
        if !demo {
            reload()
            // Quitting the app saves the open project right away.
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.editor?.saveNow() }
            }
        }
    }

    func projectFolder(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString, isDirectory: true) }

    public func reload() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var list: [Summary] = []
        for dir in dirs {
            guard let f = read(dir.appendingPathComponent("project.json")) else { continue }
            list.append(summary(f, cover: loadCover(dir.appendingPathComponent("cover.jpg"))))
        }
        projects = list.sorted { $0.modified > $1.modified }
    }

    func read(_ url: URL) -> ProjectFile? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? ProjectFile.decoder().decode(ProjectFile.self, from: data)
    }

    func summary(_ f: ProjectFile, cover: CGImage?) -> Summary {
        Summary(id: f.id, name: f.name, modified: f.modified, created: f.created, clipCount: f.clips.count,
                shotCount: f.montage.shots.count, duration: f.montage.totalDuration, conversion: f.look.logProfile,
                cover: cover)
    }

    func loadCover(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    public func save(_ f: ProjectFile, cover: CGImage?) {
        guard !isDemo else { return }
        let dir = projectFolder(f.id)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try ProjectFile.encoder().encode(f)
            try data.write(to: dir.appendingPathComponent("project.json"), options: .atomic)
            if let cover {
                let rep = NSBitmapImageRep(cgImage: cover)
                if let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) {
                    try? jpg.write(to: dir.appendingPathComponent("cover.jpg"), options: .atomic)
                }
            }
            let s = summary(f, cover: cover ?? projects.first(where: { $0.id == f.id })?.cover)
            if let i = projects.firstIndex(where: { $0.id == f.id }) { projects[i] = s } else { projects.insert(s, at: 0) }
        } catch {
            notice = "Could not save the project: \(error.localizedDescription)"
        }
    }

    // MARK: Actions

    public func create(name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let f = ProjectFile(name: n.isEmpty ? "Untitled" : n)
        save(f, cover: nil)
        open(f)
    }

    public func open(_ id: UUID) {
        guard let f = read(projectFolder(id).appendingPathComponent("project.json")) else {
            notice = "This project could not be opened."
            reload()
            return
        }
        open(f)
    }

    private func open(_ f: ProjectFile) {
        editor?.close()
        let model = EditorModel()
        model.load(f)
        model.onSave = { [weak self] file, cover in self?.save(file, cover: cover) }
        editor = model
    }

    public func closeEditor() {
        editor?.close()
        editor = nil
        reload()
    }

    public func rename(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, var f = read(projectFolder(id).appendingPathComponent("project.json")) else { return }
        f.name = n
        f.modified = Date()
        save(f, cover: nil)
        reload()
    }

    /// Moves the project folder to the Trash (the clips themselves are never touched).
    public func delete(_ id: UUID) {
        let dir = projectFolder(id)
        do {
            try FileManager.default.trashItem(at: dir, resultingItemURL: nil)
        } catch {
            try? FileManager.default.removeItem(at: dir)
        }
        projects.removeAll { $0.id == id }
    }

    // MARK: Demo (CI screenshots)

    public static func demo() -> ProjectLibrary {
        let lib = ProjectLibrary(demo: true)
        let names = ["Ferrari · Orlando", "Avenue booth · day 2", "Sarah 30 mm test", "Coverings recap"]
        let hues: [Double] = [0.0, 0.58, 0.08, 0.33]
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        var list: [Summary] = []
        for (i, n) in names.enumerated() {
            // Plain steps, explicit types: quick for the compiler (CI type-check limit).
            let k: Double = Double(i)
            let modified: Date = now.addingTimeInterval(-k * 129_600)
            let created: Date = now.addingTimeInterval(-k * 172_800)
            let duration: Double = 30 - k * 2.5
            let conversion: LogProfile = i == 0 ? .sLog2 : .none
            let cover: CGImage? = EditorModel.demoFrame(hue: hues[i], seed: i)
            list.append(Summary(id: UUID(), name: n, modified: modified, created: created, clipCount: 5 + i,
                                shotCount: 11 + i * 2, duration: duration, conversion: conversion, cover: cover))
        }
        lib.projects = list
        return lib
    }
}

/// App root: the projects, or the editor of the open project.
public struct RootView: View {
    @ObservedObject var library: ProjectLibrary

    public init(library: ProjectLibrary) { self.library = library }

    public var body: some View {
        Group {
            if let editor = library.editor {
                EditorView(model: editor, onBack: { library.closeEditor() })
                    .id(editor.projectID)
            } else {
                ProjectsView(library: library)
            }
        }
    }
}

/// Home screen, like LiveFrame's events: every project with its cover; create, open,
/// rename and delete (with confirmation).
public struct ProjectsView: View {
    @ObservedObject var library: ProjectLibrary
    @State private var creating = false
    @State private var renaming: ProjectLibrary.Summary?
    @State private var deleting: ProjectLibrary.Summary?

    public init(library: ProjectLibrary) { self.library = library }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 4).fill(Theme.yellow).frame(width: 14, height: 14)
                    Text("LiveTake").font(.system(size: 15, weight: .bold))
                    Text("ECS").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Text("v\(LiveTakeVersion.string)").font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
            .background(Theme.panel)
            Divider().overlay(Theme.line)

            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Projects").font(.system(size: 24, weight: .bold))
                    Spacer()
                    Button { creating = true } label: { Label("New project", systemImage: "plus") }
                        .buttonStyle(PillButtonStyle(kind: .primary))
                        .keyboardShortcut("n", modifiers: .command)
                }
                if library.projects.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "film.stack").font(.system(size: 30)).foregroundStyle(Theme.muted)
                        Text("No projects yet. Create one, drop the clips and a track, and the AI makes the first edit.")
                            .font(.system(size: 13)).foregroundStyle(Theme.soft).multilineTextAlignment(.center)
                        Button { creating = true } label: { Label("New project", systemImage: "plus") }
                            .buttonStyle(PillButtonStyle())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                    .background(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                } else {
                    MaybeScroll(axis: .vertical) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 360), spacing: 16)], alignment: .leading, spacing: 14) {
                            ForEach(library.projects) { p in
                                ProjectCard(project: p,
                                            onOpen: { library.open(p.id) },
                                            onRename: { renaming = p },
                                            onDelete: { deleting = p })
                            }
                        }
                        .padding(.bottom, 20)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        .overlay(alignment: .top) {
            if let n = library.notice {
                Text(n).font(.system(size: 12.5)).padding(.horizontal, 14).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel2))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                    .padding(.top, 58)
                    .onTapGesture { library.notice = nil }
            }
        }
        .overlay {
            if creating {
                NameDialog(title: "New project", initial: "", confirm: "Create",
                           onCancel: { creating = false },
                           onConfirm: { library.create(name: $0); creating = false })
            }
        }
        .overlay {
            if let p = renaming {
                NameDialog(title: "Rename project", initial: p.name, confirm: "Rename",
                           onCancel: { renaming = nil },
                           onConfirm: { library.rename(p.id, to: $0); renaming = nil })
            }
        }
        .overlay {
            if let p = deleting {
                ConfirmDialog(title: "Delete “\(p.name)”?",
                              message: "The project goes to the Trash. The clips, the music and the exported videos stay where they are.",
                              confirm: "Delete",
                              onCancel: { deleting = nil },
                              onConfirm: { library.delete(p.id); deleting = nil })
            }
        }
    }
}

struct ProjectCard: View {
    let project: ProjectLibrary.Summary
    let onOpen: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                Group {
                    if let c = project.cover {
                        Image(decorative: c, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        ZStack {
                            Theme.panel2
                            Image(systemName: "film").font(.system(size: 24)).foregroundStyle(Theme.muted)
                        }
                    }
                }
                .frame(height: 150).frame(maxWidth: .infinity).clipped()
                if project.shotCount > 0 {
                    Text("\(project.shotCount) shots · \(formatTime(project.duration))")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.black.opacity(0.6)).cornerRadius(4).padding(8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack(alignment: .firstTextBaseline) {
                Text(project.name).font(.system(size: 14, weight: .bold)).lineLimit(1)
                Spacer()
                if project.conversion != .none {
                    Text(project.conversion.shortLabel).font(.system(size: 10, weight: .bold)).foregroundStyle(.black)
                        .padding(.horizontal, 5).padding(.vertical, 1).background(Theme.yellow).cornerRadius(3)
                }
            }
            Text("\(project.clipCount) clip\(project.clipCount == 1 ? "" : "s") · edited \(Self.date(project.modified))")
                .font(.system(size: 11)).foregroundStyle(Theme.muted)
            HStack(spacing: 6) {
                Button("Open") { onOpen() }.buttonStyle(PillButtonStyle(kind: .primary))
                Button("Rename") { onRename() }.buttonStyle(PillButtonStyle())
                Spacer()
                Button { onDelete() } label: { Image(systemName: "trash") }
                    .buttonStyle(PillButtonStyle(kind: .danger)).help("Delete…")
            }
        }
        .padding(12)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(hover ? Color(hex: 0x3A404A) : Theme.line))
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { onOpen() }
        .contextMenu {
            Button("Open") { onOpen() }
            Button("Rename…") { onRename() }
            Divider()
            Button("Delete…") { onDelete() }
        }
    }

    static func date(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: d)
    }
}
