import Foundation
import LiveTakeCore

/// Tells whether a Sony clip was shot in S-Log, from the camera's metadata.
public enum LogDetector {
    /// 1) the XML the camera writes next to the clip (C0001.MP4 → C0001M01.XML),
    /// 2) the same XML inside the file (start and end of the file are scanned, a few MB).
    public static func detect(url: URL) -> LogProfile? {
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        if let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let wanted = ["\(base)M01.XML".lowercased(), "\(base).XML".lowercased()]
            for name in names where wanted.contains(name.lowercased()) {
                if let text = try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8),
                   let p = LogProfile.detect(inMetadataText: text) {
                    return p
                }
            }
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let chunk = 3 * 1024 * 1024
        let size = (try? handle.seekToEnd()) ?? 0
        var pieces: [Data] = []
        try? handle.seek(toOffset: 0)
        if let head = try? handle.read(upToCount: chunk) { pieces.append(head) }
        if size > UInt64(chunk) {
            try? handle.seek(toOffset: size - UInt64(chunk))
            if let tail = try? handle.read(upToCount: chunk) { pieces.append(tail) }
        }
        for data in pieces {
            // Only the XML matters: look for it as plain bytes, then read just that part.
            guard let start = data.range(of: Data("<NonRealTimeMeta".utf8)) ?? data.range(of: Data("CaptureGammaEquation".utf8)) else { continue }
            let end = min(data.count, start.lowerBound + 64 * 1024)
            let text = String(decoding: data[start.lowerBound..<end], as: UTF8.self)
            if let p = LogProfile.detect(inMetadataText: text) { return p }
        }
        return nil
    }
}

/// Imported .cube LUTs, copied into Application Support so projects keep working when the
/// original file moves. The LUT's ID is its file name.
public final class LUTLibrary: @unchecked Sendable {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let size: Int

        public init(id: String, title: String, size: Int) {
            self.id = id
            self.title = title
            self.size = size
        }
    }

    public let folder: URL
    private let lock = NSLock()
    private var cache: [String: CubeLUT] = [:]

    public static let shared = LUTLibrary(folder: defaultFolder)

    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiveTake/LUTs", isDirectory: true)
    }

    public init(folder: URL) {
        self.folder = folder
    }

    public func entries() -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "cube" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { url in
                let id = url.lastPathComponent
                guard let lut = lut(id) else { return nil }
                return Entry(id: id, title: url.deletingPathExtension().lastPathComponent, size: lut.size)
            }
    }

    public func lut(_ id: String) -> CubeLUT? {
        lock.lock()
        if let l = cache[id] { lock.unlock(); return l }
        lock.unlock()
        let url = folder.appendingPathComponent(id)
        guard let text = Self.readText(url),
              let lut = try? CubeLUTParser.parse(text, fallbackTitle: url.deletingPathExtension().lastPathComponent) else { return nil }
        lock.lock()
        cache[id] = lut
        lock.unlock()
        return lut
    }

    /// Checks and copies a .cube file; returns its ID. Importing the same file again replaces it.
    @discardableResult
    public func importLUT(from url: URL) throws -> String {
        guard let text = Self.readText(url) else { throw CubeLUTError.notCube }
        let lut = try CubeLUTParser.parse(text, fallbackTitle: url.deletingPathExtension().lastPathComponent)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = url.deletingPathExtension().lastPathComponent + ".cube"
        let dest = folder.appendingPathComponent(id)
        if dest.standardizedFileURL != url.standardizedFileURL {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: url, to: dest)
        }
        lock.lock()
        cache[id] = lut
        lock.unlock()
        return id
    }

    static func readText(_ url: URL) -> String? {
        if let t = try? String(contentsOf: url, encoding: .utf8) { return t }
        return try? String(contentsOf: url, encoding: .isoLatin1)
    }

    /// LUTs used by a look, ready for the renderer.
    public func luts(for look: ProjectLook) -> [String: CubeLUT] {
        var out: [String: CubeLUT] = [:]
        for c in look.clips.values {
            if let id = c.lutID, out[id] == nil, let l = lut(id) { out[id] = l }
        }
        return out
    }
}
