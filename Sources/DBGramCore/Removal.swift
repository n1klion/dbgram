import SchmKit

/// What deleting some tables takes with it, to ask first when it is more than an empty card.
public struct RemovalLoss: Equatable, Sendable {
    /// Fields of the tables and of the objects in them, `_id` aside.
    public var fields: Int
    /// Relationships (`ref`) from or to them.
    public var refs: Int

    public var isNothing: Bool { fields == 0 && refs == 0 }
}

extension SchmKit.Schema {
    public func removalLoss(of ids: Set<String>) -> RemovalLoss {
        var gone = Set(tables.indices.filter { ids.contains(tables[$0].id) })
        var grew = true
        while grew {
            let owned = tables.indices.filter { !gone.contains($0) && tables[$0].owner.map { gone.contains($0.table) } == true }
            gone.formUnion(owned)
            grew = !owned.isEmpty
        }
        let fields = gone.reduce(0) { $0 + tables[$1].columns.filter { $0.name != "_id" }.count }
        let refs = refs.filter { $0.kind == .reference && (gone.contains($0.from.table) || gone.contains($0.to.table)) }.count
        return RemovalLoss(fields: fields, refs: refs)
    }
}
