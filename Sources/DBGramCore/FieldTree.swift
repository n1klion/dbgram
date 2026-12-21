import CoreGraphics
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

/// A field on its way to another place among the fields of the same table or document.
/// An object moves with all its open fields.
public struct FieldMove: Equatable, Sendable {
    /// The rows of each field that can change places, in order.
    public let blocks: [Range<Int>]
    /// The one that moves.
    public let moved: Int
    private let names: [String]

    fileprivate init(blocks: [Range<Int>], moved: Int, names: [String]) {
        self.blocks = blocks
        self.moved = moved
        self.names = names
    }

    /// The place among `blocks` the field takes after it was moved by `distance`: it changes places with a
    /// neighbor once it covers half of it.
    public func place(movedBy distance: CGFloat, heights: [CGFloat]) -> Int {
        let top = self.top(moved, heights) + distance, bottom = top + height(moved, heights)
        var place = moved
        for i in blocks.indices {
            let middle = self.top(i, heights) + height(i, heights) / 2
            if i < moved, top < middle { place -= 1 }
            if i > moved, bottom > middle { place += 1 }
        }
        return place
    }

    /// How far a row stands from its place in the list while the field is at `place`, `distance` away.
    public func offset(ofRow row: Int, at place: Int, movedBy distance: CGFloat, heights: [CGFloat]) -> CGFloat {
        guard let i = blocks.firstIndex(where: { $0.contains(row) }) else { return 0 }
        if i == moved { return distance }
        if i > moved, i <= place { return -height(moved, heights) }
        if i < moved, i >= place { return height(moved, heights) }
        return 0
    }

    /// How far up and down the field can go.
    public func limits(heights: [CGFloat]) -> ClosedRange<CGFloat> {
        let up = top(moved, heights) - top(0, heights)
        let end = top(blocks.count - 1, heights) + height(blocks.count - 1, heights)
        return -up...(end - top(moved, heights) - height(moved, heights))
    }

    /// The field it stands in front of at `place`; nil at the end.
    public func next(at place: Int) -> String? {
        var left = names
        left.remove(at: moved)
        return left.indices.contains(place) ? left[place] : nil
    }

    private func top(_ i: Int, _ heights: [CGFloat]) -> CGFloat { heights[..<blocks[i].lowerBound].reduce(0, +) }
    private func height(_ i: Int, _ heights: [CGFloat]) -> CGFloat { heights[blocks[i]].reduce(0, +) }
}

extension DiagramModel {
    /// Moving the field of row `i` of a card. Nil when it has to stay first.
    public func fieldMove(ofRow i: Int, in table: SchmKit.Table) -> FieldMove? {
        let rows = table.columns.indices.map { field($0, of: table) }
        guard rows.indices.contains(i), let owner = file.table(rows[i].table) else { return nil }
        let movable = rows.indices.filter { rows[$0].table == rows[i].table && !file.isFixed(table.columns[$0], in: owner) }
        guard let moved = movable.firstIndex(of: i) else { return nil }
        let blocks = movable.map { row in row..<(rows.indices.dropFirst(row + 1).first { rows[$0].depth <= rows[row].depth } ?? rows.count) }
        return FieldMove(blocks: blocks, moved: moved, names: movable.map { table.columns[$0].name })
    }
}
