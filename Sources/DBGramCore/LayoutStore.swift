import CoreGraphics
import CryptoKit
import Foundation

/// The saved layout of one file. Version 2 keeps positions per diagram; files written by DBGram 1.x (DBML)
/// have no `version` and are ignored.
public struct LayoutFile: Codable, Equatable, Sendable {
    public static let version = 2

    public struct Viewport: Codable, Equatable, Sendable {
        public var zoom: CGFloat
        public var x: CGFloat
        public var y: CGFloat
        public init(zoom: CGFloat, x: CGFloat, y: CGFloat) { self.zoom = zoom; self.x = x; self.y = y }
    }

    public var version = LayoutFile.version
    /// Table positions by layout key (`DiagramView.layoutKey`), then table id.
    public var positions: [String: [String: [CGFloat]]] = [:]
    /// Zoom and scroll by view key (`DiagramView.storageKey`).
    public var viewports: [String: Viewport] = [:]
    /// A `LayoutStyle` raw value. A plain string so an unknown value never fails decoding
    /// (which would lose the saved positions).
    public var style: String?
    /// Style of each diagram's layout, by layout key (`DiagramView.layoutKey`). Missing for files saved before
    /// diagrams had their own style; `style` is the fallback then.
    public var styles: [String: String]?
    /// The view shown last (`DiagramView.storageKey`).
    public var view: String?
    /// Ids of the embedded documents whose fields are folded away on the card.
    public var closed: [String]?

    public init() {}

    /// Decodes a stored file; anything that isn't a current-version file gives an empty layout.
    public static func decode(_ data: Foundation.Data) -> LayoutFile {
        struct Probe: Decodable { var version: Int? }
        guard (try? JSONDecoder().decode(Probe.self, from: data))?.version == version,
              let file = try? JSONDecoder().decode(LayoutFile.self, from: data) else { return LayoutFile() }
        return file
    }
}

/// Table positions and viewports, stored per file in Application Support so the
/// .schm file (often in a git repo) is never touched.
public final class LayoutStore {
    public typealias Viewport = LayoutFile.Viewport

    private let file: URL
    public private(set) var data: LayoutFile
    private var saveWork: DispatchWorkItem?

    /// `directory` is where layout files go; default `~/Library/Application Support/DBGram/Layouts`.
    public init?(for document: URL, directory: URL? = nil) {
        let dir: URL
        if let directory { dir = directory }
        else {
            guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
            dir = support.appendingPathComponent("DBGram/Layouts", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let hash = SHA256.hash(data: Foundation.Data(document.standardizedFileURL.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        file = dir.appendingPathComponent("\(hash).json")
        data = (try? Foundation.Data(contentsOf: file)).map(LayoutFile.decode) ?? LayoutFile()
    }

    public var fileURL: URL { file }

    public func positions(for layoutKey: String) -> [String: CGPoint] {
        (data.positions[layoutKey] ?? [:]).compactMapValues { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
    }

    public func viewport(for viewKey: String) -> Viewport? { data.viewports[viewKey] }

    /// The file's last-used style (the fallback for a layout that has none of its own).
    public var style: LayoutStyle? { data.style.flatMap(LayoutStyle.init(rawValue:)) }

    /// The style of one layout (`DiagramView.layoutKey`), else the file's last-used style.
    public func style(for layoutKey: String) -> LayoutStyle? {
        data.styles?[layoutKey].flatMap(LayoutStyle.init(rawValue:)) ?? style
    }

    public var lastView: DiagramView? { data.view.flatMap(DiagramView.init(storageKey:)) }

    public func save(positions: [String: CGPoint], for layoutKey: String) {
        data.positions[layoutKey] = positions.mapValues { [$0.x, $0.y] }
        scheduleWrite()
    }

    public func save(viewport: Viewport, for viewKey: String) {
        data.viewports[viewKey] = viewport
        scheduleWrite()
    }

    public func save(style: LayoutStyle, for layoutKey: String) {
        data.style = style.rawValue
        data.styles = (data.styles ?? [:]).merging([layoutKey: style.rawValue]) { _, new in new }
        scheduleWrite()
    }

    public var closedDocuments: Set<String> { Set(data.closed ?? []) }

    public func save(closedDocuments: Set<String>) {
        data.closed = closedDocuments.isEmpty ? nil : closedDocuments.sorted()
        scheduleWrite()
    }

    public func save(view: DiagramView) {
        data.view = view.storageKey
        scheduleWrite()
    }

    /// Moves saved positions to the new ids of renamed tables, in every diagram.
    public func renameTables(_ ids: [String: String]) {
        data.positions = data.positions.mapValues { Self.renaming($0, ids) }
        scheduleWrite()
    }

    /// `values` with the keys in `ids` replaced by their new ids. A renamed table wins over a stale entry.
    public static func renaming<Value>(_ values: [String: Value], _ ids: [String: String]) -> [String: Value] {
        var result = values.filter { ids[$0.key] == nil }
        for (old, new) in ids { if let v = values[old] { result[new] = v } }
        return result
    }

    /// Writes pending changes now.
    public func flush() {
        saveWork?.cancel()
        saveWork = nil
        if let encoded = try? JSONEncoder().encode(data) { try? encoded.write(to: file, options: .atomic) }
    }

    private func scheduleWrite() {
        saveWork?.cancel()
        let snapshot = data, file = file
        let work = DispatchWorkItem {
            if let encoded = try? JSONEncoder().encode(snapshot) { try? encoded.write(to: file, options: .atomic) }
        }
        saveWork = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5, execute: work)
    }
}
