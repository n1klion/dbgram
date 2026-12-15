import Foundation
import SchmKit

/// Result of looking a name up in a file.
public enum NameMatch: Equatable {
    /// The canonical name (`shop.orders`).
    case found(String)
    /// Several names fit; the caller has to say which.
    case ambiguous([String])
    /// Nothing fits; `suggestion` is the closest name, if any is close.
    case notFound(suggestion: String?)
}

public enum NameKind: String {
    case table, diagram, group
    case ref = "relationship"
}

/// Finds tables, diagrams, groups and relationships by the names people type on the command line
/// and in `dbgram://` links: the full name, a short one when it is unambiguous, any case, or a close typo.
public struct NameResolver {
    public let file: Schema

    public init(file: Schema) { self.file = file }

    // MARK: valid names

    public var tableIDs: [String] { file.tables.map(\.id) }
    public var diagramNames: [String] { file.diagrams.map(\.name) }
    public var groupNames: [String] { file.groups.map(\.name) }

    /// Every `db.table.column` that names a relationship (both ends), referencing side first.
    public var refSpecs: [String] {
        var seen = Set<String>(), out: [String] = []
        for r in file.refs {
            for end in [r.from, r.to] {
                for spec in refSpecs(of: end) where seen.insert(spec).inserted { out.append(spec) }
            }
        }
        return out
    }

    public func validNames(_ kind: NameKind) -> [String] {
        switch kind {
        case .table: tableIDs
        case .diagram: diagramNames
        case .group: groupNames
        case .ref: refSpecs
        }
    }

    // MARK: lookup

    /// A table by id (`shop.orders`), name with schema (`billing.invoices`) or plain name (`orders`), in any case.
    public func table(_ name: String) -> NameMatch {
        let keys: [(key: String, name: String)] = file.tables.flatMap { t in
            [t.id, t.localName, t.name].map { ($0, t.id) }
        }
        return lookup(name, keys: keys)
    }

    public func diagram(_ name: String) -> NameMatch { lookup(name, keys: diagramNames.map { ($0, $0) }) }
    public func group(_ name: String) -> NameMatch { lookup(name, keys: groupNames.map { ($0, $0) }) }

    /// A relationship given as `table.column` (table in any form `table(_:)` takes), either end.
    /// Answers with the canonical `db.table.column` of the end that was named.
    public func ref(_ spec: String) -> NameMatch {
        let notFound = NameMatch.notFound(suggestion: closest(spec, in: refSpecs.map { ($0, $0) }))
        guard let dot = spec.lastIndex(of: ".") else { return notFound }
        let column = String(spec[spec.index(after: dot)...]).lowercased()
        switch table(String(spec[..<dot])) {
        case .found(let id):
            let matches = { (e: Endpoint) -> String? in
                guard self.file.tables[e.table].id == id else { return nil }
                return e.columns.map { self.file.tables[e.table].columns[$0].name }.first { $0.lowercased() == column }
            }
            for r in file.refs { if let c = matches(r.from) { return .found("\(id).\(c)") } }
            for r in file.refs { if let c = matches(r.to) { return .found("\(id).\(c)") } }
            return notFound
        case .ambiguous(let ids):
            return .ambiguous(ids.map { "\($0).\(spec[spec.index(after: dot)...])" })
        case .notFound:
            return notFound
        }
    }

    /// Whether the table is shown in a diagram or group (always true for the main view).
    public func contains(_ view: DiagramView, table id: String) -> Bool {
        let list: [Int]
        switch view {
        case .main: return true
        case .diagram(let n): list = file.diagrams.first { $0.name == n }?.tables ?? []
        case .group(let n): list = file.groups.first { $0.name == n }?.tables ?? []
        }
        return list.contains { file.tables[$0].id == id }
    }

    // MARK: validation

    /// Names as the app and the renderer need them: canonical, and known to exist.
    public struct Resolved: Equatable {
        public var table: String?
        public var diagram: String?
        public var group: String?
        public var ref: String?

        /// The view to open or render: the diagram, the group or the main one.
        public var view: DiagramView {
            if let diagram { return .diagram(diagram) }
            if let group { return .group(group) }
            return .main
        }
    }

    /// Checks every name given and that the table and relationship are inside the chosen diagram or group.
    /// The error (status 1) names the file, lists what is valid and suggests the closest name.
    public func resolve(table: String? = nil, diagram: String? = nil, group: String? = nil, ref: String? = nil, path: String) throws -> Resolved {
        func pick(_ kind: NameKind, _ name: String?, _ match: (String) -> NameMatch) throws -> String? {
            guard let name else { return nil }
            switch match(name) {
            case .found(let canonical): return canonical
            case let result: throw failure(kind, name, result, path: path)
            }
        }
        var r = Resolved()
        r.diagram = try pick(.diagram, diagram, self.diagram)
        r.group = try pick(.group, group, self.group)
        r.table = try pick(.table, table, self.table)
        r.ref = try pick(.ref, ref, self.ref)

        let view = r.view
        if let t = r.table, !contains(view, table: t) {
            throw CLIError("\(path): table '\(t)' is not in \(describe(view))", status: 1)
        }
        if let spec = r.ref, let ends = refEnds(spec), !ends.allSatisfy({ contains(view, table: $0) }) {
            throw CLIError("\(path): relationship '\(spec)' is not inside \(describe(view))", status: 1)
        }
        return r
    }

    /// Ids of the two tables of the relationship that `ref(_:)` picks for a canonical `db.table.column`.
    private func refEnds(_ spec: String) -> [String]? {
        let matches = { (e: Endpoint) in self.refSpecs(of: e).contains(spec) }
        let r = file.refs.first { matches($0.from) } ?? file.refs.first { matches($0.to) }
        return r.map { [file.tables[$0.from.table].id, file.tables[$0.to.table].id] }
    }

    private func describe(_ view: DiagramView) -> String {
        switch view {
        case .main: "the file"
        case .diagram(let n): "diagram '\(n)'"
        case .group(let n): "group '\(n)'"
        }
    }

    /// `shop.schm: no table 'ordrs'; did you mean 'shop.orders'?` and the valid names.
    public func failure(_ kind: NameKind, _ name: String, _ match: NameMatch, path: String) -> CLIError {
        var text: String
        if case .ambiguous(let options) = match {
            text = "\(path): \(kind.rawValue) '\(name)' is ambiguous: it matches \(options.joined(separator: ", ")); write the full name"
        } else {
            text = "\(path): no \(kind.rawValue) '\(name)'"
            if case .notFound(let s?) = match { text += "; did you mean '\(s)'?" }
            if kind == .ref { text += " (write DB.TABLE.COLUMN)" }
            let names = validNames(kind)
            let shown = names.prefix(30).joined(separator: ", ")
            text += names.isEmpty
                ? "\n  the file has no \(kind.rawValue == "relationship" ? "relationships" : "\(kind.rawValue)s")"
                : "\n  valid \(kind == .ref ? "relationships" : "\(kind.rawValue)s"): \(shown)\(names.count > 30 ? ", … (\(names.count) in total)" : "")"
        }
        return CLIError(text, status: 1)
    }

    // MARK: helpers

    private func refSpecs(of end: Endpoint) -> [String] {
        let t = file.tables[end.table]
        return end.columns.map { "\(t.id).\(t.columns[$0].name)" }
    }

    /// Exact match, then case-insensitive; a key shared by several different names is ambiguous.
    private func lookup(_ name: String, keys: [(key: String, name: String)]) -> NameMatch {
        if keys.contains(where: { $0.key == name && $0.name == name }) { return .found(name) }
        for fold in [false, true] {
            let norm: (String) -> String = { fold ? $0.lowercased() : $0 }
            var hits: [String] = []
            for k in keys where norm(k.key) == norm(name) && !hits.contains(k.name) { hits.append(k.name) }
            if hits.count == 1 { return .found(hits[0]) }
            if hits.count > 1 { return .ambiguous(hits) }
        }
        return .notFound(suggestion: closest(name, in: keys))
    }

    /// The canonical name whose key is nearest to `name` by edit distance (or contains it), if near enough.
    private func closest(_ name: String, in keys: [(key: String, name: String)]) -> String? {
        let target = Array(name.lowercased())
        guard !target.isEmpty else { return nil }
        let limit = max(2, target.count / 3)
        var best: (distance: Int, name: String)?
        for k in keys {
            let key = Array(k.key.lowercased())
            var d = Self.distance(target, key)
            // `ord` is a fine abbreviation of `orders`; `customers` of `shop.customers`.
            if target.count >= 3, d > limit, String(key).contains(String(target)) { d = limit }
            if d <= limit, best == nil || d < best!.distance { best = (d, k.name) }
        }
        return best?.name
    }

    /// Levenshtein distance.
    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let up = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1))
                diagonal = up
            }
        }
        return row[b.count]
    }
}
