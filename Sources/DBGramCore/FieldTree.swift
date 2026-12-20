import SchmKit

/// Inline documents as rows below the fields that hold them, the way a file browser shows folders.
struct FieldTree {
    /// The rows of every table with inline documents, by table id.
    private(set) var fields: [String: [CardField]] = [:]
    /// The columns in those rows.
    private(set) var columns: [String: [Column]] = [:]
    /// Inline document id -> the table whose card shows it.
    private(set) var cards: [String: String] = [:]
    private let file: Schema

    /// `shown`: indexes of the tables on the diagram. A document whose owner isn't there stays a table.
    init(file: Schema, shown: Set<Int>, closed: Set<String>) {
        self.file = file
        func isNested(_ i: Int) -> Bool { file.tables[i].owner.map { shown.contains($0.table) } ?? false }
        for i in file.tables.indices where shown.contains(i) && !isNested(i) {
            let t = file.tables[i]
            guard t.columns.contains(where: { $0.embed.map { file.tables[$0].owner?.table == i } ?? false }) else { continue }
            var rows: [CardField] = [], shownColumns: [Column] = []
            func add(_ table: Int, depth: Int, isVisible: Bool) {
                let id = file.tables[table].id
                for (c, column) in file.tables[table].columns.enumerated() {
                    let document = column.embed.flatMap { file.tables[$0].owner?.table == table && shown.contains($0) ? $0 : nil }
                    let isOpen = document.map { !closed.contains(file.tables[$0].id) } ?? false
                    if isVisible {
                        rows.append(CardField(table: id, column: c, depth: depth, document: document.map { file.tables[$0].id }, isOpen: isOpen))
                        shownColumns.append(column)
                    }
                    if let document {
                        cards[file.tables[document].id] = t.id
                        add(document, depth: depth + 1, isVisible: isVisible && isOpen)
                    }
                }
            }
            add(i, depth: 0, isVisible: true)
            fields[t.id] = rows
            columns[t.id] = shownColumns
        }
    }

    /// An end of a relationship on a card with documents: columns by their path in the collection, at their rows
    /// or at the row of the closed document they are in.
    func end(_ e: Endpoint, _ columns: [Int]) -> RefEnd? {
        let t = file.tables[e.table]
        let card = cards[t.id] ?? t.id
        guard let rows = fields[card] else { return nil }
        let path = t.id == card ? "" : t.id.dropFirst(card.count + 1) + "."
        let names = columns.map { t.columns[$0].name }
        func row(_ table: Int, _ column: Int) -> Int? {
            if let i = rows.firstIndex(where: { $0.table == file.tables[table].id && $0.column == column }) { return i }
            return file.tables[table].owner.flatMap { row($0.table, $0.column) }
        }
        return RefEnd(table: card, columns: names.map { path + $0 }, columnIndexes: columns.compactMap { row(e.table, $0) },
                      cardinality: e.cardinality, origin: path.isEmpty ? nil : .init(table: t.id, columns: names))
    }
}

extension DiagramModel {
    /// A place a field can be moved to: above a row of its card, or below the last one.
    public struct FieldPlace: Equatable, Sendable {
        public var row: Int
        /// The field it would stand in front of; nil for the last place.
        public var before: String?
    }

    /// Where row `i` of a card can go among the fields of the same table or document.
    public func fieldPlaces(for i: Int, in table: SchmKit.Table) -> [FieldPlace] {
        let rows = table.columns.indices.map { field($0, of: table) }
        guard rows.indices.contains(i), let owner = file.table(rows[i].table), !file.isFixed(table.columns[i], in: owner) else { return [] }
        let siblings = rows.indices.filter { rows[$0].table == rows[i].table }
        let end = rows.indices.dropFirst(siblings.last! + 1).first { rows[$0].depth <= rows[i].depth } ?? rows.count
        return siblings.filter { !file.isFixed(table.columns[$0], in: owner) }.map { FieldPlace(row: $0, before: table.columns[$0].name) }
            + [FieldPlace(row: end, before: nil)]
    }
}
