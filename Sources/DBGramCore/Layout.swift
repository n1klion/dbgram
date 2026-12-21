import CoreGraphics
import Foundation

/// Layered (Sugiyama-style) layout: referenced tables go left, referencing tables right.
/// Each connected component is laid out on its own and the components are shelf-packed.
public enum LayeredLayout {
    public struct Node: Sendable {
        public var id: String
        public var size: CGSize
        public init(id: String, size: CGSize) { self.id = id; self.size = size }
    }

    /// A relationship: `parent` goes left of `child`. Two edges are the same when parent and child match;
    /// their weights are added up.
    public struct Edge: Hashable, Sendable {
        public var parent: String
        public var child: String
        /// How strongly the two nodes want to be close and level with each other.
        public var weight: CGFloat
        /// The direction must hold (data lineage): such a component is never folded into bands,
        /// so the parent always ends up left of the child.
        public var strict: Bool
        public init(parent: String, child: String, weight: CGFloat = 1, strict: Bool = false) {
            self.parent = parent; self.child = child; self.weight = weight; self.strict = strict
        }
        public static func == (a: Edge, b: Edge) -> Bool { a.parent == b.parent && a.child == b.child }
        public func hash(into h: inout Hasher) { h.combine(parent); h.combine(child) }
    }

    fileprivate struct Link { var a: Int; var b: Int; var weight: CGFloat; var strict: Bool }

    public struct Spacing {
        public var horizontal: CGFloat
        public var vertical: CGFloat
        public var component: CGFloat
        public init(horizontal: CGFloat = 110, vertical: CGFloat = 36, component: CGFloat = 90) {
            self.horizontal = horizontal; self.vertical = vertical; self.component = component
        }
    }

    /// Defaults give the classic left-right layout, folded to stay roughly 16:10.
    public struct Options {
        /// Split very tall layers into several columns.
        public var splitTallLayers = true
        /// Wrap a long chain of columns into stacked bands.
        public var wrapBands = true
        public init(splitTallLayers: Bool = true, wrapBands: Bool = true) {
            self.splitTallLayers = splitTallLayers; self.wrapBands = wrapBands
        }
    }

    /// Returns the top-left origin of every node.
    public static func layout(nodes: [Node], edges: [Edge], spacing: Spacing = Spacing(), options: Options = Options()) -> [String: CGPoint] {
        guard !nodes.isEmpty else { return [:] }
        let index = Dictionary(nodes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        var linkAt: [Edge: Int] = [:]
        var pairs: [Link] = []
        for e in edges where e.parent != e.child {
            guard let a = index[e.parent], let b = index[e.child] else { continue }
            if let i = linkAt[e] {
                pairs[i].weight = min(pairs[i].weight + e.weight, 4)
                pairs[i].strict = pairs[i].strict || e.strict
            } else {
                linkAt[e] = pairs.count
                pairs.append(Link(a: a, b: b, weight: e.weight, strict: e.strict))
            }
        }

        // Union-find for connected components.
        var root = Array(0..<nodes.count)
        func find(_ x: Int) -> Int {
            var x = x
            while root[x] != x { root[x] = root[root[x]]; x = root[x] }
            return x
        }
        for l in pairs { root[find(l.a)] = find(l.b) }
        var components: [Int: [Int]] = [:]
        for i in nodes.indices { components[find(i), default: []].append(i) }
        var linksOf: [Int: [Link]] = [:]
        for l in pairs { linksOf[find(l.a), default: []].append(l) }

        var placed: [(members: [Int], positions: [Int: CGPoint], size: CGSize)] = []
        for (key, members) in components {
            let positions = layoutComponent(members: members.sorted(), edges: linksOf[key] ?? [], nodes: nodes, spacing: spacing, options: options)
            var maxX: CGFloat = 0, maxY: CGFloat = 0
            for (i, p) in positions {
                maxX = max(maxX, p.x + nodes[i].size.width)
                maxY = max(maxY, p.y + nodes[i].size.height)
            }
            placed.append((members.sorted(), positions, CGSize(width: maxX, height: maxY)))
        }

        // Biggest components first, then by source order so the result is stable.
        placed.sort {
            let a = $0.members.count, b = $1.members.count
            return a != b ? a > b : $0.members[0] < $1.members[0]
        }
        let totalArea = placed.reduce(0) { $0 + ($1.size.width + spacing.component) * ($1.size.height + spacing.component) }
        let rowLimit = max(placed.map(\.size.width).max() ?? 0, (totalArea * 1.6).squareRoot())

        var result: [String: CGPoint] = [:]
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for comp in placed {
            if x > 0, x + comp.size.width > rowLimit {
                x = 0
                y += rowHeight + spacing.component
                rowHeight = 0
            }
            for (i, p) in comp.positions {
                result[nodes[i].id] = CGPoint(x: x + p.x, y: y + p.y)
            }
            x += comp.size.width + spacing.component
            rowHeight = max(rowHeight, comp.size.height)
        }
        return result
    }

    private static func layoutComponent(members: [Int], edges: [Link], nodes: [Node], spacing: Spacing, options: Options) -> [Int: CGPoint] {
        if members.count == 1 { return [members[0]: .zero] }

        var children: [Int: [Int]] = [:]
        var parents: [Int: [Int]] = [:]
        var neighbors: [Int: [(n: Int, w: CGFloat)]] = [:]
        for l in edges {
            children[l.a, default: []].append(l.b)
            neighbors[l.a, default: []].append((l.b, l.weight))
            neighbors[l.b, default: []].append((l.a, l.weight))
        }
        let hasStrict = edges.contains { $0.strict }

        // Break cycles: drop DFS back edges for layering purposes.
        var state: [Int: Int] = [:]  // 1 = on stack, 2 = done
        var dag: [Int: [Int]] = [:]
        func dfs(_ n: Int) {
            state[n] = 1
            for c in children[n] ?? [] {
                if state[c] == 1 { continue }
                dag[n, default: []].append(c)
                if state[c] == nil { dfs(c) }
            }
            state[n] = 2
        }
        // Start from nodes with the most children so hubs anchor the left side.
        for n in members.sorted(by: { (children[$0]?.count ?? 0) > (children[$1]?.count ?? 0) }) where state[n] == nil {
            dfs(n)
        }
        for (a, cs) in dag { for c in cs { parents[c, default: []].append(a) } }

        // Longest-path layering in topological order.
        var indegree: [Int: Int] = [:]
        for n in members { indegree[n] = parents[n]?.count ?? 0 }
        var queue = members.filter { indegree[$0] == 0 }
        var qHead = 0
        var topo: [Int] = []
        var layer: [Int: Int] = [:]
        while qHead < queue.count {
            let n = queue[qHead]
            qHead += 1
            topo.append(n)
            for c in dag[n] ?? [] {
                layer[c] = max(layer[c] ?? 0, (layer[n] ?? 0) + 1)
                indegree[c]! -= 1
                if indegree[c] == 0 { queue.append(c) }
            }
        }
        for n in members where layer[n] == nil { layer[n] = 0 }
        // Pull pure parents (no parents themselves) right, next to their nearest child.
        for n in topo.reversed() where (parents[n] ?? []).isEmpty {
            if let minChild = (dag[n] ?? []).compactMap({ layer[$0] }).min(), minChild - 1 > layer[n]! {
                layer[n] = minChild - 1
            }
        }

        let layerCount = (layer.values.max() ?? 0) + 1
        var layers: [[Int]] = Array(repeating: [], count: layerCount)
        for n in members { layers[layer[n]!].append(n) }

        // Crossing reduction: barycenter sweeps using normalized positions of all neighbors.
        var order: [Int: Double] = [:]
        func renumber() {
            for l in layers {
                for (k, n) in l.enumerated() { order[n] = Double(k) / Double(max(1, l.count - 1)) }
            }
        }
        renumber()
        for sweep in 0..<8 {
            let range: [Int] = sweep % 2 == 0 ? Array(0..<layerCount) : Array((0..<layerCount).reversed())
            for li in range {
                let current = layers[li]
                let keys = current.map { n -> Double in
                    let ns = (neighbors[n] ?? []).filter { sweep % 2 == 0 ? layer[$0.n]! < li : layer[$0.n]! > li }
                    let use = ns.isEmpty ? (neighbors[n] ?? []).filter { layer[$0.n]! != li } : ns
                    guard !use.isEmpty else { return order[n]! }
                    let total = use.reduce(0) { $0 + Double($1.w) }
                    return use.reduce(0) { $0 + order[$1.n]! * Double($1.w) } / total
                }
                layers[li] = zip(current, keys).enumerated()
                    .sorted { $0.element.1 != $1.element.1 ? $0.element.1 < $1.element.1 : $0.offset < $1.offset }
                    .map { $0.element.0 }
                for (k, n) in layers[li].enumerated() { order[n] = Double(k) / Double(max(1, layers[li].count - 1)) }
            }
        }

        // Split very tall layers into several columns so the diagram stays roughly 16:10.
        let area = members.reduce(CGFloat(0)) { $0 + (nodes[$1].size.width + spacing.horizontal) * (nodes[$1].size.height + spacing.vertical) }
        let tallest = members.map { nodes[$0].size.height }.max() ?? 0
        // Never split a column that is only a few tables tall: its edges would cross the extra column.
        let targetHeight = max(tallest * 2.5, (area * 10 / 16).squareRoot())
        var columns: [[Int]] = []
        for l in layers {
            let height = l.reduce(CGFloat(0)) { $0 + nodes[$1].size.height + spacing.vertical }
            let parts = options.splitTallLayers ? max(1, Int((height / targetHeight).rounded(.up))) : 1
            if parts == 1 { columns.append(l); continue }
            let per = height / CGFloat(parts)
            var col: [Int] = [], acc: CGFloat = 0
            for n in l {
                let h = nodes[n].size.height + spacing.vertical
                if !col.isEmpty, acc + h / 2 > per, columns.count < Int.max {
                    columns.append(col); col = []; acc = 0
                }
                col.append(n); acc += h
            }
            if !col.isEmpty { columns.append(col) }
        }

        // X: one column after another.
        var x: [Int: CGFloat] = [:]
        var cursor: CGFloat = 0
        for col in columns {
            let width = col.map { nodes[$0].size.width }.max() ?? 0
            for n in col { x[n] = cursor }
            cursor += width + spacing.horizontal
        }

        // Y: start stacked, then repeatedly move nodes toward the mean of their neighbors
        // while keeping column order and spacing (exact least-squares via block merging).
        var y: [Int: CGFloat] = [:]
        for col in columns {
            var acc: CGFloat = 0
            for n in col { y[n] = acc; acc += nodes[n].size.height + spacing.vertical }
        }
        let columnOf = Dictionary(uniqueKeysWithValues: columns.enumerated().flatMap { ci, col in col.map { ($0, ci) } })
        for iteration in 0..<12 {
            let range: [Int] = iteration % 2 == 0 ? Array(columns.indices) : Array(columns.indices.reversed())
            for ci in range {
                let col = columns[ci]
                let desired = col.map { n -> CGFloat in
                    let ns = (neighbors[n] ?? []).filter { columnOf[$0.n] != ci }
                    guard !ns.isEmpty else { return y[n]! }
                    let total = ns.reduce(CGFloat(0)) { $0 + $1.w }
                    let center = ns.reduce(CGFloat(0)) { $0 + ($1.w) * (y[$1.n]! + nodes[$1.n].size.height / 2) } / total
                    return center - nodes[n].size.height / 2
                }
                let placed = resolveOverlaps(desired: desired, heights: col.map { nodes[$0].size.height }, gap: spacing.vertical)
                for (k, n) in col.enumerated() { y[n] = placed[k] }
            }
        }

        // Wrap a long chain of columns into stacked bands so the result isn't a thin strip.
        let colWidths = columns.map { col in col.map { nodes[$0].size.width }.max() ?? 0 }
        let totalWidth = colWidths.reduce(0) { $0 + $1 + spacing.horizontal }
        let targetWidth = (area * 16 / 10).squareRoot() * 1.3
        var bands: [[Int]] = [Array(columns.indices)]
        if options.wrapBands, !hasStrict, totalWidth > targetWidth * 1.5 {
            bands = []
            var band: [Int] = [], w: CGFloat = 0
            for ci in columns.indices {
                if !band.isEmpty, w + colWidths[ci] > targetWidth { bands.append(band); band = []; w = 0 }
                band.append(ci); w += colWidths[ci] + spacing.horizontal
            }
            if !band.isEmpty { bands.append(band) }
        }

        var result: [Int: CGPoint] = [:]
        var bandTop: CGFloat = 0
        for band in bands {
            let bandNodes = band.flatMap { columns[$0] }
            let minY = bandNodes.map { y[$0]! }.min() ?? 0
            let minX = bandNodes.map { x[$0]! }.min() ?? 0
            var bottom: CGFloat = 0
            for n in bandNodes {
                let p = CGPoint(x: x[n]! - minX, y: (bandTop + y[n]! - minY).rounded())
                result[n] = p
                bottom = max(bottom, p.y + nodes[n].size.height)
            }
            bandTop = bottom + spacing.horizontal
        }
        return result
    }

    /// Places items in order with `gap` between them, minimizing squared distance to `desired`.
    static func resolveOverlaps(desired: [CGFloat], heights: [CGFloat], gap: CGFloat) -> [CGFloat] {
        struct Block { var first: Int; var count: Int; var sum: CGFloat; var height: CGFloat; var top: CGFloat { sum / CGFloat(count) } }
        var blocks: [Block] = []
        for i in desired.indices {
            var b = Block(first: i, count: 1, sum: desired[i], height: heights[i])
            while let prev = blocks.last, prev.top + prev.height + gap > b.top {
                blocks.removeLast()
                let shift = prev.height + gap
                b = Block(first: prev.first, count: prev.count + b.count,
                          sum: prev.sum + b.sum - shift * CGFloat(b.count), height: prev.height + gap + b.height)
            }
            blocks.append(b)
        }
        var out = Array(repeating: CGFloat(0), count: desired.count)
        for b in blocks {
            var top = b.top
            for i in b.first..<(b.first + b.count) {
                out[i] = top
                top += heights[i] + gap
            }
        }
        return out
    }
}

/// The auto-arrange styles.
public enum LayoutStyle: String, CaseIterable, Sendable {
    /// Referenced tables on the left, referencing tables on the right, folded to fit the screen.
    case leftRight
    /// One long left-to-right flow along the data lineage; groups become stages.
    case pipeline
    /// As little empty space as possible, related tables kept close.
    case compact

    public var title: String {
        switch self {
        case .leftRight: return "Left to Right"
        case .pipeline: return "Pipeline"
        case .compact: return "Compact"
        }
    }
}


/// What the layout needs to know about a diagram: its tables, the relationships between them and its groups.
/// Independent of the schema model; `DiagramModel.layoutGraph` builds it from a `.schm` file.
public struct LayoutGraph: Equatable, Sendable {
    public struct Group: Equatable, Sendable {
        public var name: String
        public var tableIDs: [String]
        public init(name: String, tableIDs: [String]) { self.name = name; self.tableIDs = tableIDs }
    }

    /// Table ids in file order.
    public var tableIDs: [String]
    /// Referenced (or upstream) table first, referencing (or downstream) table second. References, lineage
    /// and cross-database references, never embedding (see `embedParents`).
    public var edges: [LayeredLayout.Edge]
    public var groups: [Group]
    /// Embedded document id -> the table it is drawn beside (the first table that holds it). Embeds are not
    /// laid out on their own: they form one block with their parent, nested embeds beside their parent embed.
    public var embedParents: [String: String]

    public init(tableIDs: [String], edges: [LayeredLayout.Edge] = [], groups: [Group] = [], embedParents: [String: String] = [:]) {
        self.tableIDs = tableIDs
        self.edges = edges
        self.groups = groups
        self.embedParents = embedParents
    }
}

/// Lays out a whole diagram.
///
/// The unit of layout is a *block*: a table together with the embedded documents hanging off it (named and
/// inline, nested ones beside their parent embed). Relationships of an embed count for its block. Blocks are
/// then arranged by the style:
/// - Left to Right: each group is a cluster, ungrouped blocks form clusters by connectivity; clusters and the
///   blocks inside them are laid out in layers (referenced tables left, lineage flowing left to right).
/// - Pipeline: each group is a stage, every ungrouped block its own stage; stages are layered left to right.
/// - Compact: blocks packed in rows or columns, related ones next to each other, clusters packed likewise.
///
/// A table in several groups is placed with the first group (file order) that has it; the frame of the other
/// groups still encloses it, so frames of groups that share tables are kept next to each other.
public enum SchemaLayout {
    public static let groupPadding: CGFloat = 28
    public static let groupTitleHeight: CGFloat = 30
    /// Space between an embed and the table (or embed) it sits beside, and between sibling embeds.
    public static let embedGapX: CGFloat = 40
    public static let embedGapY: CGFloat = 16

    public static func compute(graph: LayoutGraph, sizes: [String: CGSize], style: LayoutStyle = .leftRight) -> [String: CGPoint] {
        let prepared = prepare(graph, sizes)
        switch style {
        case .leftRight: return leftRight(prepared)
        case .pipeline: return pipeline(prepared)
        case .compact: return compact(prepared)
        }
    }

    private static func size(_ id: String, _ sizes: [String: CGSize]) -> CGSize { sizes[id] ?? CGSize(width: 200, height: 100) }

    // MARK: blocks

    /// Something laid out as a whole: member positions relative to its top-left corner.
    private struct Unit {
        var id: String
        var local: [String: CGPoint]
        var size: CGSize
    }

    private struct Cluster {
        var id: String
        var units: [String]
        var isGroup: Bool
    }

    private struct Prepared {
        var graph: LayoutGraph
        /// Blocks in file order of their root.
        var blocks: [Unit]
        var blockOf: [String: String]
        /// Edges between blocks, aggregated.
        var edges: [LayeredLayout.Edge]
        /// Groups holding at least one block, with each table in the first group that lists it only.
        var groups: [LayoutGraph.Group]
        /// Index in `groups` of the group each block is placed with.
        var groupOfBlock: [String: Int]
    }

    private static func prepare(_ graph: LayoutGraph, _ sizes: [String: CGSize]) -> Prepared {
        let known = Set(graph.tableIDs)
        // Embed -> parent, cutting cycles (a malformed schema) by making one table of the cycle a root.
        var parent: [String: String] = [:]
        for id in graph.tableIDs {
            if let p = graph.embedParents[id], p != id, known.contains(p) { parent[id] = p }
        }
        for id in graph.tableIDs where parent[id] != nil {
            var seen: Set<String> = [id], cur = id
            while let p = parent[cur] {
                if !seen.insert(p).inserted { parent[id] = nil; break }
                cur = p
            }
        }
        var children: [String: [String]] = [:]
        for id in graph.tableIDs { if let p = parent[id] { children[p, default: []].append(id) } }

        var blockOf: [String: String] = [:]
        var blocks: [Unit] = []
        var memberOrder: [String: [String]] = [:]
        for id in graph.tableIDs where parent[id] == nil {
            let tree = treeLayout(id, children: children, sizes: sizes)
            blocks.append(Unit(id: id, local: tree.local, size: tree.size))
            memberOrder[id] = tree.order
            for m in tree.order { blockOf[m] = id }
        }

        var edgeAt: [LayeredLayout.Edge: Int] = [:]
        var edges: [LayeredLayout.Edge] = []
        for e in graph.edges {
            guard let a = blockOf[e.parent], let b = blockOf[e.child], a != b else { continue }
            let be = LayeredLayout.Edge(parent: a, child: b, weight: e.weight, strict: e.strict)
            if let i = edgeAt[be] {
                edges[i].weight = min(edges[i].weight + e.weight, 4)
                edges[i].strict = edges[i].strict || e.strict
            } else {
                edgeAt[be] = edges.count
                edges.append(be)
            }
        }

        // Groups: a table belongs to the first group that lists it.
        var seen: Set<String> = []
        var groups: [LayoutGraph.Group] = []
        var groupOfTable: [String: Int] = [:]
        for g in graph.groups {
            let ids = g.tableIDs.filter { known.contains($0) && seen.insert($0).inserted }
            guard !ids.isEmpty else { continue }
            for t in ids { groupOfTable[t] = groups.count }
            groups.append(.init(name: g.name, tableIDs: ids))
        }
        var groupOfBlock: [String: Int] = [:]
        for b in blocks {
            // The root decides; an embed in a group while its root isn't only matters then.
            if let g = (memberOrder[b.id] ?? []).lazy.compactMap({ groupOfTable[$0] }).first { groupOfBlock[b.id] = g }
        }
        return Prepared(graph: graph, blocks: blocks, blockOf: blockOf, edges: edges, groups: groups, groupOfBlock: groupOfBlock)
    }

    /// A table with its embeds: embeds right of their parent, nested ones further right, siblings stacked.
    /// A parent shorter than its embeds is centered on them.
    private static func treeLayout(_ root: String, children: [String: [String]], sizes: [String: CGSize]) -> (local: [String: CGPoint], size: CGSize, order: [String]) {
        var height: [String: CGFloat] = [:]
        func subtree(_ id: String) -> CGFloat {
            let own = size(id, sizes).height
            let kids = children[id] ?? []
            guard !kids.isEmpty else { height[id] = own; return own }
            let stack = kids.reduce(CGFloat(0)) { $0 + subtree($1) } + embedGapY * CGFloat(kids.count - 1)
            height[id] = max(own, stack)
            return height[id]!
        }
        _ = subtree(root)
        var local: [String: CGPoint] = [:]
        var order: [String] = []
        var width: CGFloat = 0
        func place(_ id: String, x: CGFloat, top: CGFloat) {
            let s = size(id, sizes)
            let total = height[id]!
            local[id] = CGPoint(x: x, y: (top + (total - s.height) / 2).rounded())
            order.append(id)
            width = max(width, x + s.width)
            var y = top
            for k in children[id] ?? [] {
                place(k, x: x + s.width + embedGapX, top: y)
                y += height[k]! + embedGapY
            }
        }
        place(root, x: 0, top: 0)
        return (local, CGSize(width: width, height: height[root]!), order)
    }

    // MARK: composing

    /// Puts `parts` at `positions` inside one unit; a group box adds padding and room for the title.
    private static func compose(_ id: String, parts: [Unit], positions: [String: CGPoint], padded: Bool) -> Unit {
        let dx = padded ? groupPadding : 0, dy = padded ? groupPadding + groupTitleHeight : 0
        var local: [String: CGPoint] = [:]
        var w: CGFloat = 0, h: CGFloat = 0
        for part in parts {
            let o = positions[part.id] ?? .zero
            for (m, p) in part.local { local[m] = CGPoint(x: o.x + p.x + dx, y: o.y + p.y + dy) }
            w = max(w, o.x + part.size.width); h = max(h, o.y + part.size.height)
        }
        return Unit(id: id, local: local, size: CGSize(width: w + dx * 2, height: h + dy + (padded ? groupPadding : 0)))
    }

    private static func flatten(_ units: [Unit], at origins: [String: CGPoint]) -> [String: CGPoint] {
        var result: [String: CGPoint] = [:]
        result.reserveCapacity(units.reduce(0) { $0 + $1.local.count })
        for u in units {
            let o = origins[u.id] ?? .zero
            for (m, p) in u.local { result[m] = CGPoint(x: o.x + p.x, y: o.y + p.y) }
        }
        return result
    }

    private static func nodes(_ units: [Unit]) -> [LayeredLayout.Node] { units.map { .init(id: $0.id, size: $0.size) } }

    /// Each group is a cluster; ungrouped blocks form clusters by connected component.
    private static func clusters(_ p: Prepared) -> (clusters: [Cluster], clusterOf: [String: String]) {
        var clusters: [Cluster] = []
        var clusterOf: [String: String] = [:]
        var members: [[String]] = Array(repeating: [], count: p.groups.count)
        for b in p.blocks { if let g = p.groupOfBlock[b.id] { members[g].append(b.id) } }
        for (i, g) in p.groups.enumerated() where !members[i].isEmpty {
            let id = "group:\(g.name)"
            clusters.append(Cluster(id: id, units: members[i], isGroup: true))
            for m in members[i] { clusterOf[m] = id }
        }
        let free = p.blocks.map(\.id).filter { p.groupOfBlock[$0] == nil }
        if !free.isEmpty {
            var root = Dictionary(uniqueKeysWithValues: free.map { ($0, $0) })
            func find(_ x: String) -> String {
                var x = x
                while root[x]! != x { root[x] = root[root[x]!]!; x = root[x]! }
                return x
            }
            for e in p.edges where root[e.parent] != nil && root[e.child] != nil { root[find(e.parent)] = find(e.child) }
            var comps: [String: [String]] = [:]
            var keys: [String] = []
            for t in free {
                let r = find(t)
                if comps[r] == nil { keys.append(r) }
                comps[r, default: []].append(t)
            }
            for r in keys {
                let id = "free:\(r)"
                clusters.append(Cluster(id: id, units: comps[r]!, isGroup: false))
                for t in comps[r]! { clusterOf[t] = id }
            }
        }
        return (clusters, clusterOf)
    }

    /// Edges between clusters (or stages) from the block edges, plus a link between groups that share tables.
    private static func unitEdges(_ p: Prepared, unitOf: [String: String]) -> [LayeredLayout.Edge] {
        var out: [LayeredLayout.Edge] = []
        for e in p.edges {
            guard let a = unitOf[e.parent], let b = unitOf[e.child], a != b else { continue }
            out.append(.init(parent: a, child: b, weight: e.weight, strict: e.strict))
        }
        // A table listed in several groups sits with the first; keep the other groups next to it.
        for g in p.graph.groups {
            guard let mine = p.groups.firstIndex(where: { $0.name == g.name }) else { continue }
            let myUnit = "group:\(p.groups[mine].name)"
            for t in g.tableIDs {
                guard let b = p.blockOf[t], let u = unitOf[b], u != myUnit else { continue }
                out.append(.init(parent: min(u, myUnit), child: max(u, myUnit), weight: 1.5))
            }
        }
        return out
    }

    // MARK: styles

    /// Referenced tables on the left, referencing tables on the right; groups are clusters.
    private static func leftRight(_ p: Prepared) -> [String: CGPoint] {
        let blockByID = Dictionary(uniqueKeysWithValues: p.blocks.map { ($0.id, $0) })
        if p.groups.isEmpty {
            return flatten(p.blocks, at: LayeredLayout.layout(nodes: nodes(p.blocks), edges: p.edges))
        }
        let (clusters, clusterOf) = clusters(p)
        var units: [Unit] = []
        for c in clusters {
            let members = Set(c.units)
            let parts = c.units.compactMap { blockByID[$0] }
            let positions = LayeredLayout.layout(
                nodes: nodes(parts), edges: p.edges.filter { members.contains($0.parent) && members.contains($0.child) })
            units.append(compose(c.id, parts: parts, positions: positions, padded: c.isGroup))
        }
        let origins = LayeredLayout.layout(
            nodes: nodes(units), edges: unitEdges(p, unitOf: clusterOf),
            spacing: .init(horizontal: 160, vertical: 60, component: 120))
        return flatten(units, at: origins)
    }

    /// Left to right along the data lineage. Each group is a stage: its blocks stacked in one column, upstream
    /// first (a group with lineage inside keeps its own columns, so data still flows left to right). Every
    /// ungrouped block is its own stage. A stage sits right of every stage it depends on (except along
    /// cycles); stages at the same depth share a column.
    private static func pipeline(_ p: Prepared) -> [String: CGPoint] {
        let blockByID = Dictionary(uniqueKeysWithValues: p.blocks.map { ($0.id, $0) })
        var units: [Unit] = []
        var unitOf: [String: String] = [:]
        let gap = LayeredLayout.Spacing().vertical
        let (clusters, _) = clusters(p)
        for c in clusters {
            if c.isGroup {
                let members = Set(c.units)
                let parts = c.units.compactMap { blockByID[$0] }
                let inner = p.edges.filter { members.contains($0.parent) && members.contains($0.child) }
                let layered = LayeredLayout.layout(nodes: nodes(parts), edges: inner, options: .init(splitTallLayers: false, wrapBands: false))
                var positions = layered
                if !inner.contains(where: \.strict) {
                    let order = parts.map(\.id).sorted { a, b in
                        let pa = layered[a] ?? .zero, pb = layered[b] ?? .zero
                        return pa.x != pb.x ? pa.x < pb.x : pa.y < pb.y
                    }
                    positions = [:]
                    var y: CGFloat = 0
                    for id in order { positions[id] = CGPoint(x: 0, y: y); y += blockByID[id]!.size.height + gap }
                }
                units.append(compose(c.id, parts: parts, positions: positions, padded: true))
                for b in c.units { unitOf[b] = c.id }
            }
        }
        for b in p.blocks where p.groupOfBlock[b.id] == nil {
            units.append(b)
            unitOf[b.id] = b.id
        }
        let origins = LayeredLayout.layout(
            nodes: nodes(units), edges: unitEdges(p, unitOf: unitOf),
            spacing: .init(horizontal: 180, vertical: 50, component: 120),
            options: .init(splitTallLayers: false, wrapBands: false))
        return flatten(units, at: origins)
    }

    /// As little empty space as possible: each group (and each set of connected ungrouped blocks) is packed
    /// into rows or columns with related blocks next to each other, then the clusters are packed.
    private static func compact(_ p: Prepared) -> [String: CGPoint] {
        let blockByID = Dictionary(uniqueKeysWithValues: p.blocks.map { ($0.id, $0) })
        let (clusters, _) = clusters(p)
        var neighbors: [String: [String]] = [:]
        for e in p.edges {
            neighbors[e.parent, default: []].append(e.child)
            neighbors[e.child, default: []].append(e.parent)
        }
        var units: [Unit] = []
        for c in clusters {
            let order = relatedOrder(c.units, neighbors: neighbors)
            let parts = order.compactMap { blockByID[$0] }
            let packed = shelfPack(parts.map { ($0.id, $0.size) }, gapX: 50, gapY: 36)
            units.append(compose(c.id, parts: parts, positions: packed, padded: c.isGroup))
        }
        // Big clusters first; ties keep the order of the file.
        let ordered = units.enumerated().sorted {
            let a = $0.element.size.width * $0.element.size.height, b = $1.element.size.width * $1.element.size.height
            return a != b ? a > b : $0.offset < $1.offset
        }.map(\.element)
        let origins = shelfPack(ordered.map { ($0.id, $0.size) }, gapX: 70, gapY: 60)
        return flatten(units, at: origins)
    }

    /// Breadth-first from the most connected table, so related tables end up next to each other.
    static func relatedOrder(_ members: [String], neighbors: [String: [String]]) -> [String] {
        let set = Set(members)
        let degree = Dictionary(members.map { ($0, neighbors[$0]?.filter(set.contains).count ?? 0) }, uniquingKeysWith: { a, _ in a })
        let byDegree = members.enumerated().sorted { degree[$0.element]! != degree[$1.element]! ? degree[$0.element]! > degree[$1.element]! : $0.offset < $1.offset }.map(\.element)
        var seen: Set<String> = [], order: [String] = []
        for start in byDegree where !seen.contains(start) {
            var queue = [start], head = 0
            seen.insert(start)
            while head < queue.count {
                let n = queue[head]
                head += 1
                order.append(n)
                let next = (neighbors[n] ?? []).filter { set.contains($0) && !seen.contains($0) }
                for m in next.sorted(by: { degree[$0]! > degree[$1]! }) where seen.insert(m).inserted { queue.append(m) }
            }
        }
        return order
    }

    /// Rows (or columns) of items in the given order. Tries every width (height) at which the wrapping
    /// changes, in both directions, and keeps the smallest bounding box, penalizing shapes far from 16:10.
    /// Columns suit blocks that are about as wide as each other but differ a lot in height.
    static func shelfPack(_ items: [(id: String, size: CGSize)], gapX: CGFloat, gapY: CGFloat) -> [String: CGPoint] {
        func pack(_ limit: CGFloat, columns: Bool) -> (positions: [String: CGPoint], size: CGSize) {
            var result: [String: CGPoint] = [:]
            result.reserveCapacity(items.count)
            var main: CGFloat = 0, cross: CGFloat = 0, shelf: CGFloat = 0, extent: CGFloat = 0
            let gapMain = columns ? gapY : gapX, gapCross = columns ? gapX : gapY
            for item in items {
                let len = columns ? item.size.height : item.size.width
                let depth = columns ? item.size.width : item.size.height
                if main > 0, main + len > limit {
                    main = 0; cross += shelf + gapCross; shelf = 0
                }
                result[item.id] = columns ? CGPoint(x: cross, y: main) : CGPoint(x: main, y: cross)
                extent = max(extent, main + len)
                main += len + gapMain
                shelf = max(shelf, depth)
            }
            let size = CGSize(width: extent, height: cross + shelf)
            return (result, columns ? CGSize(width: size.height, height: size.width) : size)
        }
        func score(_ s: CGSize) -> CGFloat {
            guard s.width > 0, s.height > 0 else { return 0 }
            let ratio = s.width / s.height
            return s.width * s.height * max(ratio / 1.6, 1.6 / ratio)
        }
        var best = pack(.infinity, columns: false)
        var bestScore = score(best.size)
        for columns in [false, true] {
            var candidates: [CGFloat] = []
            var acc: CGFloat = 0
            for item in items {
                acc += columns ? item.size.height : item.size.width
                candidates.append(acc)
                acc += columns ? gapY : gapX
            }
            // Big inputs: a sample of limits is plenty and keeps this linear-ish.
            let stride = max(1, candidates.count / 100)
            for i in Swift.stride(from: 0, to: candidates.count, by: stride) {
                let r = pack(candidates[i], columns: columns)
                let sc = score(r.size)
                if sc < bestScore { best = r; bestScore = sc }
            }
        }
        return best.positions
    }

    // MARK: new tables

    /// Free-space lookup on a coarse grid, so placing many new tables stays fast.
    private struct Occupancy {
        struct Cell: Hashable { var x: Int; var y: Int }
        static let cell: CGFloat = 400
        var grid: [Cell: [CGRect]] = [:]

        private static func cells(_ r: CGRect) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
            (Int((r.minX / cell).rounded(.down))...Int((r.maxX / cell).rounded(.down)),
             Int((r.minY / cell).rounded(.down))...Int((r.maxY / cell).rounded(.down)))
        }

        mutating func insert(_ r: CGRect) {
            let c = Self.cells(r)
            for x in c.x { for y in c.y { grid[Cell(x: x, y: y), default: []].append(r) } }
        }

        func isFree(_ r: CGRect, margin: CGFloat = 20) -> Bool {
            let probe = r.insetBy(dx: -margin, dy: -margin)
            let c = Self.cells(probe)
            for x in c.x { for y in c.y {
                if grid[Cell(x: x, y: y)]?.contains(where: { $0.intersects(probe) }) == true { return false }
            } }
            return true
        }
    }

    /// Where a new card of `size` can go: at `point` when that is free, else the nearest free place below it.
    public static func freeOrigin(near point: CGPoint, size: CGSize, positions: [String: CGPoint], sizes: [String: CGSize]) -> CGPoint {
        var occupied = Occupancy()
        for (id, p) in positions { if let s = sizes[id] { occupied.insert(CGRect(origin: p, size: s)) } }
        var candidate = CGRect(origin: point, size: size)
        for _ in 0..<400 where !occupied.isFree(candidate) { candidate.origin.y += 20 }
        return candidate.origin
    }

    /// Moves down what a card covers after it grew, and what those cards then cover. Cards above it and beside it stay.
    public static func makeRoom(for ids: [String], positions: [String: CGPoint], sizes: [String: CGSize], gap: CGFloat = 40) -> [String: CGPoint] {
        var result = positions, queue = ids
        let others = positions.keys.filter { sizes[$0] != nil }.sorted()
        func rect(_ id: String) -> CGRect { CGRect(origin: result[id]!, size: sizes[id] ?? .zero) }
        while let id = queue.popLast() {
            guard result[id] != nil, sizes[id] != nil else { continue }
            let r = rect(id)
            for other in others where other != id && result[other]!.y > r.minY {
                let o = rect(other)
                guard o.intersects(r) else { continue }
                result[other] = CGPoint(x: o.minX, y: (r.maxY + gap).rounded())
                queue.append(other)
            }
        }
        return result
    }

    /// Places tables that have no position yet, without moving existing tables. An embed goes right of its
    /// parent (nested ones right of their parent embed); any other table goes next to its strongest placed
    /// neighbor (left of it when the new table feeds it, right otherwise), else next to the other members of
    /// its group, else to the right of everything.
    public static func placeNew(graph: LayoutGraph, sizes: [String: CGSize], existing: [String: CGPoint], style: LayoutStyle = .leftRight) -> [String: CGPoint] {
        let known = Set(graph.tableIDs)
        var result = existing.filter { known.contains($0.key) }
        let missing = graph.tableIDs.filter { result[$0] == nil }
        guard !missing.isEmpty else { return result }
        if result.isEmpty { return compute(graph: graph, sizes: sizes, style: style) }

        func rect(_ id: String) -> CGRect { CGRect(origin: result[id]!, size: sizes[id] ?? .zero) }
        var occupied = Occupancy()
        for id in graph.tableIDs where result[id] != nil { occupied.insert(rect(id)) }
        let bounds = result.keys.map(rect).reduce(CGRect.null) { $0.union($1) }
        var fallbackX = bounds.maxX + 160

        var neighbors: [String: [(id: String, isChild: Bool, weight: CGFloat)]] = [:]
        for e in graph.edges where e.parent != e.child {
            neighbors[e.parent, default: []].append((e.child, true, e.weight))
            neighbors[e.child, default: []].append((e.parent, false, e.weight))
        }
        var groupOf: [String: Int] = [:]
        for (i, g) in graph.groups.enumerated() { for t in g.tableIDs where groupOf[t] == nil { groupOf[t] = i } }

        // Parents before their embeds.
        func depth(_ id: String) -> Int {
            var d = 0, cur = id
            while let p = graph.embedParents[cur], known.contains(p), d < 64 { d += 1; cur = p }
            return d
        }
        var keyed: [(id: String, depth: Int, offset: Int)] = []
        for (i, id) in missing.enumerated() { keyed.append((id, depth(id), i)) }
        keyed.sort { $0.depth != $1.depth ? $0.depth < $1.depth : $0.offset < $1.offset }
        let order = keyed.map(\.id)

        func settle(_ id: String, _ origin: CGPoint, step: CGFloat) {
            var candidate = CGRect(origin: origin, size: sizes[id] ?? CGSize(width: 200, height: 100))
            for _ in 0..<400 where !occupied.isFree(candidate) { candidate.origin.y += step }
            result[id] = candidate.origin
            occupied.insert(candidate)
        }

        for id in order {
            let size = sizes[id] ?? CGSize(width: 200, height: 100)
            if let p = graph.embedParents[id], p != id, result[p] != nil {
                let pr = rect(p)
                settle(id, CGPoint(x: pr.maxX + embedGapX, y: pr.minY), step: 20)
                continue
            }
            let best = (neighbors[id] ?? []).filter { result[$0.id] != nil }
                .reduce(nil as (id: String, isChild: Bool, weight: CGFloat)?) { $0 == nil || $1.weight > $0!.weight ? $1 : $0 }
            if let n = best {
                let nr = rect(n.id)
                let x = n.isChild ? nr.minX - size.width - 110 : nr.maxX + 110
                settle(id, CGPoint(x: x, y: nr.minY), step: 40)
            } else if let g = groupOf[id] {
                let placed = graph.groups[g].tableIDs.filter { result[$0] != nil }.map(rect)
                if placed.isEmpty {
                    settle(id, CGPoint(x: fallbackX, y: bounds.minY), step: 40)
                    fallbackX += size.width + 60
                } else {
                    let u = placed.reduce(CGRect.null) { $0.union($1) }
                    settle(id, CGPoint(x: u.maxX + groupPadding + 40, y: u.minY), step: 40)
                }
            } else {
                settle(id, CGPoint(x: fallbackX, y: bounds.minY), step: 40)
                fallbackX += size.width + 60
            }
        }
        return result
    }
}
