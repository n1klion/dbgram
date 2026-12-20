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
    /// The document and field as the file has them, when the field is shown inside the card of its collection.
    public var origin: RefSpec.End?

    public var spec: RefSpec.End { origin ?? .init(table: table, columns: columns) }

    /// The same columns, also when they moved to other rows.
    public func isSame(as other: RefEnd) -> Bool { table == other.table && columns == other.columns }
}

/// One row of a card: a column of its table or, below a field that holds a document, a field of that document.
public struct CardField: Equatable, Sendable {
    /// Id of the table the column belongs to: the card's own, or an inline document in it.
    public var table: String
    public var column: Int
    public var depth = 0
    /// Id of the inline document this field holds; its fields follow when it is open.
    public var document: String?
    public var isOpen = false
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

    /// The relationship as written: both ends and the arrow between them.
    public var spec: RefSpec {
        let op: Op =
            switch (from.cardinality, to.cardinality) {
            case (.many, .one): .gt
            case (.one, .many): .lt
            case (.one, .one): .minus
            case (.many, .many): .ltGt
            }
        return RefSpec(from: from.spec, op: op, to: to.spec)
    }

    private var fromIsParent: Bool { from.cardinality == .one && to.cardinality == .many }

    /// The side that is pointed at (the "one" side).
    public var parent: RefEnd { fromIsParent ? from : to }
    /// The side holding the foreign key.
    public var child: RefEnd { fromIsParent ? to : from }

    /// The edge for layout: left side first. Lineage pulls harder than a reference and must keep its direction
    /// (source, view, target from left to right). Embedding is not an edge: embeds are placed beside their parent.
    public var layoutEdge: LayeredLayout.Edge? {
        switch kind {
        case .reference: .init(parent: parent.table, child: child.table, weight: 1)
        case .lineage: .init(parent: from.table, child: to.table, weight: 2, strict: true)
        case .embedding: nil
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
    /// The type text shown for each column; a field holding an embedded document shows `Address[]` or `{…}`.
    public var fieldTypes: [String] = []
    /// An inline embed that is an array of documents (`items object[] { … }`): its name gets a `[]`.
    public var isArrayEmbed = false
    /// Columns whose type is an enum of the file (PostgreSQL).
    public var enumColumns: Set<Int> = []
    /// Marks on each column row, parallel to the columns: `ttl`, computed, `check`.
    public var markers: [[ColumnMarker]] = []
    /// The place of each row in the tree of fields; empty when the table holds no inline documents.
    public var fields: [CardField] = []

    /// Embedded document types (named and inline) are drawn as dashed boxes.
    public var isEmbed: Bool { table.kind == .embed }
    /// A view or materialized view: drawn with a light header and a solid outline.
    public var isViewLike: Bool { SchemaText.isViewLike(table.kind) }
    /// Label of the pill in the header: "embedded", "view", "mat. view", "dictionary", else the engine.
    public var badge: String { SchemaText.badge(of: table, engine: engine) }
    /// Small second line under the title: the ClickHouse engine, where a view reads from, the dictionary layout.
    public var subtitle: String? { SchemaText.subtitle(of: table, engine: engine) }

    public func depth(_ i: Int) -> Int { fields.indices.contains(i) ? fields[i].depth : 0 }
    /// Whether the document of a row is open; nil for a row that holds none.
    public func isOpen(_ i: Int) -> Bool? { fields.indices.contains(i) && fields[i].document != nil ? fields[i].isOpen : nil }

    public func markers(_ i: Int) -> [ColumnMarker] { markers.indices.contains(i) ? markers[i] : [] }
    /// Mongo fields get required and array markers; other engines keep their rows plain.
    public var showsFieldFlags: Bool { engine == .mongoDb }

    /// Type text of a column.
    public func fieldType(_ i: Int) -> String {
        fieldTypes.indices.contains(i) ? fieldTypes[i] : table.columns[i].ty.text
    }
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
    private let uses: [String: [EmbedUse]]
    private let enumUseIndex: [String: [EnumUse]]
    /// The rows of the cards that show inline documents, by table id.
    private let fields: [String: [CardField]]
    /// Inline document id -> the table whose card shows it.
    private let cards: [String: String]

    /// Nil when the view names a diagram or group the file doesn't have.
    /// With `nested`, inline documents are rows below the field that holds them instead of tables of their own;
    /// the ones in `closed` show only that field.
    public init?(file: SchmKit.Schema, view: DiagramView = .main, source: String? = nil, nested: Bool = false, closed: Set<String> = []) {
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
        let tree = FieldTree(file: file, shown: nested ? wanted : [], closed: closed)
        fields = tree.fields
        cards = tree.cards
        tables = kept.filter { tree.cards[file.tables[$0].id] == nil }.map { i in
            var t = file.tables[i]
            if let columns = tree.columns[t.id] { t.columns = columns }
            return t
        }
        index = Dictionary(tables.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        lines = source.map(LineIndex.init)
        uses = EmbedUse.index(of: file)
        var enumUses: [String: [EnumUse]] = [:]
        for t in file.tables {
            for (i, c) in t.columns.enumerated() {
                guard let e = c.enumType, file.enums.indices.contains(e) else { continue }
                enumUses[file.enums[e].id, default: []].append(EnumUse(table: t.id, column: i, columnName: c.name))
            }
        }
        enumUseIndex = enumUses

        func end(_ e: Endpoint) -> RefEnd {
            let t = file.tables[e.table]
            let cols = e.columns.filter { t.columns.indices.contains($0) }
            if let end = tree.end(e, cols) { return end }
            return RefEnd(table: t.id, columns: cols.map { t.columns[$0].name }, columnIndexes: cols, cardinality: e.cardinality)
        }
        refs = file.refs.compactMap { r in
            guard wanted.contains(r.from.table), wanted.contains(r.to.table) else { return nil }
            if r.kind == .embedding, tree.cards[file.tables[r.to.table].id] != nil { return nil }
            var ref = DiagramRef(
                kind: r.kind, name: r.name, from: end(r.from), to: end(r.to), onDelete: r.onDelete, onUpdate: r.onUpdate,
                color: r.color, note: r.note, crossDatabase: r.crossDatabase, span: r.span)
            // `optional`: the foreign key may be null, so a row doesn't need a match on the pointed-at side.
            if r.optional, r.kind == .reference {
                if ref.from.cardinality == .one && ref.to.cardinality == .many { ref.from.isOptional = true }
                else { ref.to.isOptional = true }
            }
            // An optional embedding: the field may be absent from the document.
            if r.optional, r.kind == .embedding { ref.from.isOptional = true }
            return ref
        }

        let shown: [SchmKit.Group] = if case .group(let name) = view { file.groups.filter { $0.name == name } } else { file.groups }
        groups = shown.compactMap { g in
            let ids = g.tables.filter(wanted.contains).sorted().map { file.tables[$0].id }.filter { tree.cards[$0] == nil }
            return ids.isEmpty ? nil : DiagramGroup(name: g.name, color: g.color, note: g.note, tableIDs: ids)
        }
    }

    // MARK: lookup

    public func table(id: String) -> SchmKit.Table? { index[id].map { tables[$0] } }

    /// The table whose card shows this one: itself, or the collection an inline document is in.
    public func card(holding id: String) -> String { cards[id] ?? id }

    /// Whether a card shows inline documents as rows.
    public func hasDocuments(_ table: SchmKit.Table) -> Bool { fields[table.id] != nil }

    /// Row `i` of a card in the terms of the file.
    public func field(_ i: Int, of table: SchmKit.Table) -> CardField {
        fields[table.id].flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? CardField(table: table.id, column: i)
    }

    /// Where a card shows a column of the file; nil when it is in a closed document.
    public func row(of column: String, in id: String) -> (card: String, row: Int)? {
        let card = card(holding: id)
        guard let t = table(id: card), let i = file.table(id)?.column(column) else { return nil }
        guard let rows = fields[card] else { return card == id ? (card, i) : nil }
        return rows.firstIndex { $0.table == id && $0.column == i }.map { (t.id, $0) }
    }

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
        var card = TableCard(table: table, database: db?.name ?? "", engine: db?.engine ?? .postgres, showsDatabase: showsDatabase)
        card.fieldTypes = table.columns.map { fieldType($0) }
        card.enumColumns = Set(table.columns.indices.filter { table.columns[$0].enumType != nil })
        card.markers = table.columns.map(SchemaText.markers)
        card.fields = fields[table.id] ?? []
        card.isArrayEmbed = table.kind == .embed && table.owner != nil && embedUses(of: table.id).first?.isArray == true
        return card
    }

    // MARK: embedded documents (MongoDB)

    /// Where an embed is used: the fields of other tables that hold it, in file order.
    /// Taken from the whole file, so an embed keeps its owner when a diagram shows only part of it.
    public func embedUses(of id: String) -> [EmbedUse] { uses[id] ?? [] }

    /// The embeds written in a table's fields, as `(column index, embed table)`.
    public func embeds(in table: SchmKit.Table) -> [(column: Int, embed: SchmKit.Table)] {
        table.columns.enumerated().compactMap { i, c in
            guard let e = c.embed, file.tables.indices.contains(e), cards[file.tables[e].id] == nil else { return nil }
            return (i, file.tables[e])
        }
    }

    /// The collection an embed belongs to: the first table that holds it, followed up through nested embeds.
    /// A named embed used by several collections belongs to the first one in file order. Nil for an unused embed.
    public func ownerCollection(of id: String) -> String? {
        var current = id, seen: Set<String> = [id]
        while let parent = uses[current]?.first?.parent {
            if file.table(parent)?.kind != .embed { return parent }
            guard seen.insert(parent).inserted else { return nil }
            current = parent
        }
        return nil
    }

    /// The text for a field's type: a field that holds an embedded document shows the embed's name
    /// (`Address[]`) or `{…}` / `{…}[]` for an inline one; every other field shows its type as written.
    public func fieldType(_ column: SchmKit.Column) -> String {
        guard let e = column.embed, file.tables.indices.contains(e) else { return column.ty.text }
        let brackets = String(repeating: "[]", count: Int(column.ty.arrayDims))
        return file.tables[e].owner != nil ? "{…}" + brackets : column.ty.text
    }

    /// The part of a table's name that a rename changes: the field of an inline embed, the name without its schema otherwise.
    public func editableName(of table: SchmKit.Table) -> String {
        table.owner.map { file.tables[$0.table].columns[$0.column].name } ?? table.name
    }

    /// The enum a column's type names.
    public func enumType(of column: SchmKit.Column) -> SchmKit.Enum? {
        column.enumType.flatMap { file.enums.indices.contains($0) ? file.enums[$0] : nil }
    }

    /// The enum with this id (`db.name`).
    public func enumType(id: String) -> SchmKit.Enum? { file.enums.first { $0.id == id } }

    /// Columns (of the whole file) whose type is this enum, in file order.
    public func enumUses(of id: String) -> [EnumUse] { enumUseIndex[id] ?? [] }

    /// Enums by database, in file order of the databases; databases without enums are left out.
    public var enumsByDatabase: [(database: Database, enums: [SchmKit.Enum])] {
        file.databases.indices.compactMap { i in
            let list = file.enums.filter { $0.database == i }
            return list.isEmpty ? nil : (file.databases[i], list)
        }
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
            edges: refs.compactMap(\.layoutEdge),
            groups: groups.map { .init(name: $0.name, tableIDs: $0.tableIDs) },
            embedParents: embedParents)
    }

    /// Embed id -> the table it is drawn beside: the first table holding it (file order, the owner rule of the
    /// colours) that is on this diagram. A named embed used by several collections sits beside the first one.
    var embedParents: [String: String] {
        var result: [String: String] = [:]
        for t in tables where t.kind == .embed {
            let parents = uses[t.id]?.lazy.map { card(holding: $0.parent) }
            if let p = parents?.first(where: { $0 != t.id && index[$0] != nil }) { result[t.id] = p }
        }
        return result
    }

    // MARK: find

    /// A table by id, name with schema, plain name, or a case-insensitive match of any of these.
    /// A name shared by several databases matches only when it is unambiguous.
    public func findTable(_ name: String) -> SchmKit.Table? {
        if let t = table(id: card(holding: name)) { return t }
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
        let written: (RefEnd) -> Bool = { e in e.origin.map { o in o.columns.contains { "\(o.table).\($0)".lowercased() == spec.lowercased() } } ?? false }
        if let i = refs.firstIndex(where: { written($0.from) }) ?? refs.firstIndex(where: { written($0.to) }) { return i }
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

    /// An inline embed (`shipping { … }`): written inside a field, named after its path.
    var isInlineEmbed: Bool { kind == .embed && owner != nil }
}
