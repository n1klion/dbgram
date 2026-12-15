import Foundation
import SchmKit

/// What is on screen: every table of the file, one `diagram`, or one `group`.
public enum DiagramView: Hashable, Sendable {
    /// The implicit diagram with all tables.
    case main
    case diagram(String)
    /// A group shown on its own. Shares the layout of the main diagram.
    case group(String)

    /// Stable text form, used in the layout file and in the picker.
    public var storageKey: String {
        switch self {
        case .main: "main"
        case .diagram(let n): "diagram:\(n)"
        case .group(let n): "group:\(n)"
        }
    }

    public init?(storageKey key: String) {
        if key == "main" { self = .main }
        else if key.hasPrefix("diagram:") { self = .diagram(String(key.dropFirst("diagram:".count))) }
        else if key.hasPrefix("group:") { self = .group(String(key.dropFirst("group:".count))) }
        else { return nil }
    }

    /// Key of the stored table positions. Group views show tables where the main diagram has them.
    public var layoutKey: String {
        switch self {
        case .main, .group: "main"
        case .diagram(let n): "diagram:\(n)"
        }
    }

    public var name: String? {
        switch self {
        case .main: nil
        case .diagram(let n), .group(let n): n
        }
    }

    /// Every view of a file in picker order: the main diagram, the diagrams, then the groups.
    public static func all(in file: Schema) -> [DiagramView] {
        [.main] + file.diagrams.map { .diagram($0.name) } + file.groups.map { .group($0.name) }
    }
}

/// One end of a relationship, with table and column names resolved.
public struct RefEnd: Equatable, Sendable {
    /// Table id (`db.name`).
    public var table: String
    public var columns: [String]
    /// Indexes into the table's columns, parallel to `columns`.
    public var columnIndexes: [Int]
    public var cardinality: Cardinality
    /// Rows on this side don't have to have a match (the foreign key is nullable).
    public var isOptional = false
}

/// A relationship between two tables of a diagram.
public struct DiagramRef: Equatable, Sendable {
    public var kind: RefKind
    public var name: String?
    public var from: RefEnd
    public var to: RefEnd
    public var onDelete: String?
    public var onUpdate: String?
    public var color: String?
    public var note: String?
    /// The two tables live in different databases.
    public var crossDatabase: Bool
    public var span: Span

    private var fromIsParent: Bool { from.cardinality == .one && to.cardinality == .many }

    /// The side that is pointed at (the "one" side).
    public var parent: RefEnd { fromIsParent ? from : to }
    /// The side holding the foreign key.
    public var child: RefEnd { fromIsParent ? to : from }

    /// The edge for layout: left side first.
    public var layoutEdge: LayeredLayout.Edge {
        switch kind {
        case .reference: .init(parent: parent.table, child: child.table)
        case .embedding, .lineage: .init(parent: from.table, child: to.table)
        }
    }
}

public struct DiagramGroup: Equatable, Sendable {
    public var name: String
    public var color: String?
    public var note: String?
    /// Ids of the member tables that are on this diagram.
    public var tableIDs: [String]
}

/// Everything the UI needs to draw a table card.
public struct TableCard: Equatable, Sendable {
    public var table: SchmKit.Table
    public var database: String
    public var engine: Engine
    /// More than one database in the file: show where each table lives.
    public var showsDatabase: Bool
}

/// The part of a `.schm` file on screen: the tables of one view, the relationships between them and their
/// groups, with ids instead of table indexes. The whole file stays available as `file`.
public struct DiagramModel: Sendable {
    public let file: SchmKit.Schema
    public let view: DiagramView
    public let tables: [SchmKit.Table]
    public let refs: [DiagramRef]
    public let groups: [DiagramGroup]
    private let index: [String: Int]
    private let lines: LineIndex?

    /// Nil when the view names a diagram or group the file doesn't have.
    public init?(file: SchmKit.Schema, view: DiagramView = .main, source: String? = nil) {
        let selected: [Int]
        switch view {
        case .main:
            selected = Array(file.tables.indices)
        case .diagram(let name):
            guard let d = file.diagrams.first(where: { $0.name == name }) else { return nil }
            selected = d.tables
        case .group(let name):
            guard let g = file.groups.first(where: { $0.name == name }) else { return nil }
            selected = g.tables
        }
        let wanted = Set(selected.filter { file.tables.indices.contains($0) })
        // Keep file order whatever the order in the diagram.
        let kept = file.tables.indices.filter(wanted.contains)
        self.file = file
        self.view = view
        tables = kept.map { file.tables[$0] }
        index = Dictionary(tables.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        lines = source.map(LineIndex.init)

        func end(_ e: Endpoint) -> RefEnd {
            let t = file.tables[e.table]
            let cols = e.columns.filter { t.columns.indices.contains($0) }
            return RefEnd(table: t.id, columns: cols.map { t.columns[$0].name }, columnIndexes: cols, cardinality: e.cardinality)
        }
        refs = file.refs.compactMap { r in
            guard wanted.contains(r.from.table), wanted.contains(r.to.table) else { return nil }
            var ref = DiagramRef(
                kind: r.kind, name: r.name, from: end(r.from), to: end(r.to), onDelete: r.onDelete, onUpdate: r.onUpdate,
                color: r.color, note: r.note, crossDatabase: r.crossDatabase, span: r.span)
            // `optional`: the foreign key may be null, so a row doesn't need a match on the pointed-at side.
            if r.optional, r.kind == .reference {
                if ref.from.cardinality == .one && ref.to.cardinality == .many { ref.from.isOptional = true }
                else { ref.to.isOptional = true }
            }
            return ref
        }

        let shown: [SchmKit.Group] = if case .group(let name) = view { file.groups.filter { $0.name == name } } else { file.groups }
        groups = shown.compactMap { g in
            let ids = g.tables.filter(wanted.contains).sorted().map { file.tables[$0].id }
            return ids.isEmpty ? nil : DiagramGroup(name: g.name, color: g.color, note: g.note, tableIDs: ids)
        }
    }

    // MARK: lookup

    public func table(id: String) -> SchmKit.Table? { index[id].map { tables[$0] } }

    public var project: Project? { file.project }
    public var enums: [SchmKit.Enum] { file.enums }
    public var diagnostics: [Diagnostic] { file.diagnostics }
    public var databases: [Database] { file.databases }
    public var showsDatabase: Bool { file.databases.count > 1 }

    public func database(of table: SchmKit.Table) -> Database? {
        file.databases.indices.contains(table.database) ? file.databases[table.database] : nil
    }

    public func card(_ table: SchmKit.Table) -> TableCard {
        let db = database(of: table)
        return TableCard(table: table, database: db?.name ?? "", engine: db?.engine ?? .postgres, showsDatabase: showsDatabase)
    }

    /// The enum a column's type names.
    public func enumType(of column: SchmKit.Column) -> SchmKit.Enum? {
        column.enumType.flatMap { file.enums.indices.contains($0) ? file.enums[$0] : nil }
    }

    public func line(of span: Span) -> Int? {
        lines.map { Int($0.lineCol(span.start).line) }
    }

    /// Tables grouped by database, in file order of the databases; empty databases are left out.
    public var tablesByDatabase: [(database: Database, tables: [SchmKit.Table])] {
        var buckets: [Int: [SchmKit.Table]] = [:]
        for t in tables { buckets[t.database, default: []].append(t) }
        return file.databases.indices.compactMap { i in
            buckets[i].map { (file.databases[i], $0) }
        }
    }

    // MARK: layout

    public var layoutGraph: LayoutGraph {
        LayoutGraph(
            tableIDs: tables.map(\.id),
            edges: refs.map(\.layoutEdge),
            groups: groups.map { .init(name: $0.name, tableIDs: $0.tableIDs) })
    }

    // MARK: find

    /// A table by id, name with schema, plain name, or a case-insensitive match of any of these.
    /// A name shared by several databases matches only when it is unambiguous.
    public func findTable(_ name: String) -> SchmKit.Table? {
        if let t = table(id: name) { return t }
        let keys: (SchmKit.Table) -> [String] = { [$0.localName, $0.name] }
        for fold in [false, true] {
            let norm: (String) -> String = { fold ? $0.lowercased() : $0 }
            let hits = tables.filter { t in norm(t.id) == norm(name) || keys(t).contains { norm($0) == norm(name) } }
            if hits.count == 1 { return hits[0] }
            if hits.count > 1 { return nil }
        }
        return nil
    }

    /// The index in `refs` of a relationship given as `table.column` (either end; the referencing side wins).
    public func findRef(_ spec: String) -> Int? {
        guard let dot = spec.lastIndex(of: ".") else { return nil }
        guard let table = findTable(String(spec[..<dot])) else { return nil }
        let column = spec[spec.index(after: dot)...].lowercased()
        let matches: (RefEnd) -> Bool = { $0.table == table.id && $0.columns.contains { $0.lowercased() == column } }
        return refs.firstIndex { matches($0.from) } ?? refs.firstIndex { matches($0.to) }
    }

    public func findGroup(_ name: String) -> SchmKit.Group? {
        file.groups.first { $0.name == name } ?? file.groups.first { $0.name.lowercased() == name.lowercased() }
    }

    public func findView(_ name: String) -> DiagramView? {
        if let d = file.diagrams.first(where: { $0.name == name }) ?? file.diagrams.first(where: { $0.name.lowercased() == name.lowercased() }) {
            return .diagram(d.name)
        }
        return findGroup(name).map { .group($0.name) }
    }
}

public extension Engine {
    /// Short label for the badge on a table card.
    var badge: String {
        switch self {
        case .postgres: "PG"
        case .mongoDb: "Mongo"
        case .clickHouse: "CH"
        }
    }

    var title: String {
        switch self {
        case .postgres: "PostgreSQL"
        case .mongoDb: "MongoDB"
        case .clickHouse: "ClickHouse"
        }
    }
}

public extension SchmKit.Table {
    /// Name for lists and headers: `billing.invoices`, `orders.shipping`.
    var displayName: String { localName }
}
