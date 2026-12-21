import CoreGraphics
import Foundation
import SchmKit
import XCTest

@testable import DBGramCore

private let samplesDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../samples")

private func parsed(_ source: String, _ view: DiagramView = .main) throws -> DiagramModel {
    try XCTUnwrap(DiagramModel(file: SchmKit.parse(source), view: view, source: source))
}

private func sample(_ name: String, _ view: DiagramView = .main) throws -> DiagramModel {
    try parsed(String(contentsOf: samplesDir.appendingPathComponent(name + ".schm"), encoding: .utf8), view)
}

private func sizes(_ m: DiagramModel) -> [String: CGSize] {
    Dictionary(uniqueKeysWithValues: m.tables.map {
        ($0.id, CGSize(width: 220 + CGFloat($0.name.count * 3), height: 40 + 26 * CGFloat(max($0.columns.count, 1))))
    })
}

/// Mongo: nested named and inline embeds, an embed shared by two collections, groups that share a table.
private let mongoSource = """
mongodb m {
  embed Geo { lat Double, lng Double }
  embed Address { street String, city String, geo Geo }
  collection c1 {
    _id ObjectId [pk]
    home Address
    work Address
    items object[] {
      sku String
      dims { w Double, h Double }
    }
  }
  collection c2 {
    _id ObjectId [pk]
    c1Id ObjectId [ref: > c1]
    addr Address
  }
  collection c3 {
    _id ObjectId [pk]
    c2Id ObjectId [ref: > c2]
    c1Id ObjectId [ref: > c1]
  }
  collection c4 { _id ObjectId [pk] }
  collection c5 { _id ObjectId [pk], c4Id ObjectId [ref: > c4] }
}
group g1 { c1, c2 }
group g2 { c2, c3 }
group g3 { c4, c5 }
diagram "Only" { c4, c5 }
"""

/// ClickHouse lineage chain src -> mv -> dst, plus a postgres table referencing across databases.
private let lineageSource = """
postgres pg {
  table users { id bigint [pk] }
  table orders { id bigint [pk], user_id bigint [ref: > users.id] }
}
clickhouse ch {
  table events { id UInt64, user_id UInt64 [ref: > pg.users.id] }
  table daily { day Date }
  materialized view daily_mv [from: events, to: daily] { as: 'select 1' }
  table other { x UInt8 }
}
group stage1 { pg.users, ch.events }
group stage2 { ch.daily_mv, ch.daily }
"""

private func sources() throws -> [(String, DiagramModel)] {
    var out: [(String, DiagramModel)] = []
    for n in ["shop-postgres", "shop-mongo", "analytics"] { out.append((n, try sample(n))) }
    out.append(("synthetic-mongo", try parsed(mongoSource)))
    out.append(("synthetic-lineage", try parsed(lineageSource)))
    return out
}

private func rect(_ id: String, _ pos: [String: CGPoint], _ sz: [String: CGSize]) -> CGRect { CGRect(origin: pos[id]!, size: sz[id]!) }

private func frame(_ ids: [String], _ pos: [String: CGPoint], _ sz: [String: CGSize]) -> CGRect {
    let u = ids.map { rect($0, pos, sz) }.reduce(CGRect.null) { $0.union($1) }
    let pad = SchemaLayout.groupPadding
    return CGRect(x: u.minX - pad, y: u.minY - pad - SchemaLayout.groupTitleHeight,
                  width: u.width + pad * 2, height: u.height + pad * 2 + SchemaLayout.groupTitleHeight)
}

final class SchemaLayoutTests: XCTestCase {
    func testEveryTableIsPlacedWithoutOverlap() throws {
        for (name, m) in try sources() {
            let sz = sizes(m)
            for style in LayoutStyle.allCases {
                let pos = SchemaLayout.compute(graph: m.layoutGraph, sizes: sz, style: style)
                XCTAssertEqual(Set(pos.keys), Set(m.tables.map(\.id)), "\(name) \(style)")
                let rects = m.tables.map { rect($0.id, pos, sz).insetBy(dx: -8, dy: -8) }
                for i in rects.indices { for j in rects.indices where j > i {
                    XCTAssertFalse(rects[i].intersects(rects[j]), "\(name) \(style): \(m.tables[i].id) crowds \(m.tables[j].id)")
                } }
            }
        }
    }

    func testAGrownCardPushesDownWhatItCovers() {
        let size = CGSize(width: 100, height: 100)
        var sizes = ["a": size, "b": size, "c": size, "side": size]
        let positions: [String: CGPoint] = ["a": .zero, "b": CGPoint(x: 20, y: 140), "c": CGPoint(x: 0, y: 280), "side": CGPoint(x: 300, y: 140)]
        XCTAssertEqual(SchemaLayout.makeRoom(for: ["a"], positions: positions, sizes: sizes), positions)
        sizes["a"]!.height = 200
        let moved = SchemaLayout.makeRoom(for: ["a"], positions: positions, sizes: sizes)
        XCTAssertEqual(moved, ["a": .zero, "b": CGPoint(x: 20, y: 240), "c": CGPoint(x: 0, y: 380), "side": CGPoint(x: 300, y: 140)])
        XCTAssertEqual(SchemaLayout.makeRoom(for: ["a"], positions: moved, sizes: sizes), moved)
    }

    func testANewCardGoesWhereItWasAskedForUnlessThatIsTaken() {
        let size = CGSize(width: 100, height: 100)
        let sizes = ["a": size, "b": size]
        let positions: [String: CGPoint] = ["a": .zero, "b": CGPoint(x: 0, y: 140)]
        XCTAssertEqual(SchemaLayout.freeOrigin(near: CGPoint(x: 500, y: 30), size: size, positions: positions, sizes: sizes), CGPoint(x: 500, y: 30))
        let origin = SchemaLayout.freeOrigin(near: CGPoint(x: 50, y: 50), size: size, positions: positions, sizes: sizes)
        XCTAssertEqual(origin.x, 50)
        let placed = CGRect(origin: origin, size: size)
        for p in positions.values { XCTAssertFalse(placed.insetBy(dx: -10, dy: -10).intersects(CGRect(origin: p, size: size))) }
    }

    func testEmbedsSitBesideTheirParent() throws {
        var embeds = 0
        for (name, m) in try sources() {
            let sz = sizes(m), graph = m.layoutGraph
            for style in LayoutStyle.allCases {
                let pos = SchemaLayout.compute(graph: graph, sizes: sz, style: style)
                for (embed, parent) in graph.embedParents {
                    embeds += 1
                    let e = rect(embed, pos, sz), p = rect(parent, pos, sz)
                    XCTAssertEqual(e.minX - p.maxX, SchemaLayout.embedGapX, accuracy: 0.5, "\(name) \(style): \(embed) not right of \(parent)")
                    // Close vertically too: the embed overlaps the parent's height or starts within a few cards of it.
                    let dy = max(0, max(p.minY - e.maxY, e.minY - p.maxY))
                    XCTAssertLessThan(dy, 300, "\(name) \(style): \(embed) far below \(parent)")
                }
            }
        }
        XCTAssertGreaterThan(embeds, 20)
    }

    func testEmbedParentRules() throws {
        let m = try parsed(mongoSource)
        let parents = m.layoutGraph.embedParents
        // A named embed used by several collections goes with the first one (file order); nested ones with their embed.
        XCTAssertEqual(parents["m.Address"], "m.c1")
        XCTAssertEqual(parents["m.Geo"], "m.Address")
        XCTAssertEqual(parents["m.c1.items"], "m.c1")
        XCTAssertEqual(parents["m.c1.items.dims"], "m.c1.items")
        XCTAssertNil(parents["m.c1"])
        // Embedding is never a layered edge.
        let embedding = Set(m.refs.filter { $0.kind == .embedding }.flatMap { [$0.from.table, $0.to.table] })
        XCTAssertFalse(embedding.isEmpty)
        for e in m.layoutGraph.edges { XCTAssertFalse(parents[e.child] == e.parent || parents[e.parent] == e.child) }
        // In a diagram that doesn't show the first owner, the embed follows the next one that is shown.
        let part = try parsed(mongoSource.replacingOccurrences(of: "diagram \"Only\" { c4, c5 }", with: "diagram \"Only\" { c2 }"), .diagram("Only"))
        XCTAssertEqual(part.layoutGraph.embedParents["m.Address"], "m.c2")
    }

    func testLineageFlowsLeftToRight() throws {
        var chains = 0
        for (name, m) in try sources() {
            let sz = sizes(m), graph = m.layoutGraph
            for style in [LayoutStyle.leftRight, .pipeline] {
                let pos = SchemaLayout.compute(graph: graph, sizes: sz, style: style)
                for r in m.refs where r.kind == .lineage {
                    chains += 1
                    let from = rect(r.from.table, pos, sz), to = rect(r.to.table, pos, sz)
                    XCTAssertLessThan(from.maxX, to.minX, "\(name) \(style): \(r.from.table) -> \(r.to.table)")
                }
            }
        }
        XCTAssertGreaterThan(chains, 4)
    }

    func testGroupFramesEncloseMembersAndNothingElse() throws {
        var checked = 0
        for (name, m) in try sources() where name != "synthetic-mongo" && !m.groups.isEmpty {
            checked += 1
            let sz = sizes(m)
            for style in LayoutStyle.allCases {
                let pos = SchemaLayout.compute(graph: m.layoutGraph, sizes: sz, style: style)
                for g in m.groups {
                    let f = frame(g.tableIDs, pos, sz)
                    for id in g.tableIDs { XCTAssertTrue(f.contains(rect(id, pos, sz)), "\(name) \(style): \(id) outside \(g.name)") }
                    for t in m.tables where !g.tableIDs.contains(t.id) {
                        XCTAssertFalse(f.intersects(rect(t.id, pos, sz)), "\(name) \(style): group \(g.name) covers \(t.id)")
                    }
                }
            }
        }
        XCTAssertEqual(checked, 4)  // every source with groups except the synthetic Mongo one
    }

    func testTableInSeveralGroupsIsPlacedWithTheFirst() throws {
        let m = try parsed(mongoSource)
        XCTAssertEqual(m.groups.map(\.name), ["g1", "g2", "g3"])
        let sz = sizes(m)
        for style in LayoutStyle.allCases {
            let pos = SchemaLayout.compute(graph: m.layoutGraph, sizes: sz, style: style)
            XCTAssertEqual(pos.count, m.tables.count)
            let g1 = m.groups[0].tableIDs, g2 = m.groups[1].tableIDs
            XCTAssertTrue(g1.contains("m.c2") && g2.contains("m.c2"))
            // Every frame still encloses all of its members, the shared one included.
            for g in m.groups {
                let f = frame(g.tableIDs, pos, sz)
                for id in g.tableIDs { XCTAssertTrue(f.contains(rect(id, pos, sz)), "\(style): \(id) outside \(g.name)") }
            }
            // The first group (file order) is a clean cluster: no foreign table inside its frame.
            let f1 = frame(g1, pos, sz)
            for t in m.tables where !g1.contains(t.id) { XCTAssertFalse(f1.intersects(rect(t.id, pos, sz)), "\(style): g1 covers \(t.id)") }
            // The group with no shared table is never covered by the other two.
            let f3 = frame(m.groups[2].tableIDs, pos, sz)
            for t in m.tables where !m.groups[2].tableIDs.contains(t.id) { XCTAssertFalse(f3.intersects(rect(t.id, pos, sz)), "\(style): g3 covers \(t.id)") }
        }
    }

    func testDiagramsHaveTheirOwnLayout() throws {
        let main = try parsed(mongoSource)
        let only = try parsed(mongoSource, .diagram("Only"))
        XCTAssertLessThan(only.tables.count, main.tables.count)
        let mainBefore = SchemaLayout.compute(graph: main.layoutGraph, sizes: sizes(main), style: .compact)
        for style in LayoutStyle.allCases {
            let pos = SchemaLayout.compute(graph: only.layoutGraph, sizes: sizes(only), style: style)
            XCTAssertEqual(Set(pos.keys), Set(only.tables.map(\.id)))
        }
        // Arranging the diagram leaves the main layout (a pure function of the main graph) as it was.
        XCTAssertEqual(SchemaLayout.compute(graph: main.layoutGraph, sizes: sizes(main), style: .compact), mainBefore)
        // Group views share the main layout.
        XCTAssertEqual(DiagramView.group("g1").layoutKey, DiagramView.main.layoutKey)
        XCTAssertNotEqual(DiagramView.diagram("Only").layoutKey, DiagramView.main.layoutKey)
        // The styles are chosen per diagram.
        XCTAssertEqual(LayoutStyle(rawValue: "pipeline"), .pipeline)
    }

    func testSameInputGivesSameOutput() throws {
        for (name, m) in try sources() {
            let sz = sizes(m)
            for style in LayoutStyle.allCases {
                let a = SchemaLayout.compute(graph: m.layoutGraph, sizes: sz, style: style)
                for _ in 0..<3 { XCTAssertEqual(SchemaLayout.compute(graph: m.layoutGraph, sizes: sz, style: style), a, "\(name) \(style)") }
            }
        }
    }

    func testPlaceNewKeepsExistingAndPutsNewTablesNearRelatedOnes() throws {
        for (name, m) in try sources() {
            let sz = sizes(m)
            let graph = m.layoutGraph
            let all = SchemaLayout.compute(graph: graph, sizes: sz)
            // Drop each root table together with its embeds, one at a time.
            for root in m.tables where !graph.embedParents.keys.contains(root.id) {
                let gone = Set([root.id] + graph.embedParents.filter { owner(of: $0.key, graph) == root.id }.keys)
                var saved = all
                for g in gone { saved[g] = nil }
                let placed = SchemaLayout.placeNew(graph: graph, sizes: sz, existing: saved)
                XCTAssertEqual(Set(placed.keys), Set(all.keys), name)
                for (id, p) in saved { XCTAssertEqual(placed[id], p, "\(name): \(id) moved") }
                // No overlaps with anything.
                let rects = m.tables.map { rect($0.id, placed, sz) }
                for i in rects.indices { for j in rects.indices where j > i {
                    XCTAssertFalse(rects[i].intersects(rects[j]), "\(name): \(m.tables[i].id) overlaps \(m.tables[j].id) after placeNew")
                } }
                // Embeds beside their parent.
                for g in gone where g != root.id {
                    let e = rect(g, placed, sz), p = rect(graph.embedParents[g]!, placed, sz)
                    XCTAssertEqual(e.minX - p.maxX, SchemaLayout.embedGapX, accuracy: 0.5, "\(name): new embed \(g)")
                }
                // The root is near a table it relates to (a neighbor on an edge, else anywhere is fine).
                let related = graph.edges.compactMap { e -> String? in
                    e.parent == root.id && !gone.contains(e.child) ? e.child : e.child == root.id && !gone.contains(e.parent) ? e.parent : nil
                }
                if let near = related.map({ rect($0, placed, sz) }).map({ distance(rect(root.id, placed, sz), $0) }).min() {
                    XCTAssertLessThan(near, 600, "\(name): \(root.id) placed far from its relatives")
                }
            }
        }
    }

    func testPlaceNewIntoEmptyLayoutComputesEverything() throws {
        let m = try parsed(mongoSource)
        let sz = sizes(m)
        let placed = SchemaLayout.placeNew(graph: m.layoutGraph, sizes: sz, existing: [:], style: .compact)
        XCTAssertEqual(placed, SchemaLayout.compute(graph: m.layoutGraph, sizes: sz, style: .compact))
    }

    func testEdgesWeighLineageAndSkipEmbedding() throws {
        let m = try parsed(lineageSource)
        XCTAssertTrue(m.layoutGraph.edges.contains { $0.strict && $0.weight > 1 })
        let mongo = try parsed(mongoSource)
        XCTAssertEqual(mongo.layoutGraph.edges.count, mongo.refs.filter { $0.kind != .embedding }.count)
        // Cross-database references are plain edges.
        XCTAssertTrue(m.refs.contains { $0.crossDatabase })
        XCTAssertTrue(m.layoutGraph.edges.contains { $0.parent == "pg.users" && $0.child == "ch.events" && !$0.strict })
    }

    // MARK: performance

    /// Run with `SCHMKIT_BENCH=1 swift test -c release --filter testLayout2200TablesPerformance`.
    func testLayout2200TablesPerformance() throws {
        guard ProcessInfo.processInfo.environment["SCHMKIT_BENCH"] == "1" else { throw XCTSkip("set SCHMKIT_BENCH=1 to run the benchmark") }
        let m = try parsed(bigSource(tables: 2200))
        XCTAssertGreaterThan(m.tables.count, 2200)
        XCTAssertFalse(m.layoutGraph.embedParents.isEmpty)
        let sz = sizes(m)
        let graph = m.layoutGraph
        for style in LayoutStyle.allCases {
            var best = Double.infinity
            var pos: [String: CGPoint] = [:]
            for _ in 0..<3 {
                let t = DispatchTime.now().uptimeNanoseconds
                pos = SchemaLayout.compute(graph: graph, sizes: sz, style: style)
                best = min(best, Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
            }
            print("Layout \(style): \(m.tables.count) tables, \(m.layoutGraph.edges.count) edges in \(String(format: "%.0f", best)) ms (best of 3)")
            XCTAssertEqual(pos.count, m.tables.count)
            XCTAssertLessThan(best, 500, "\(style) took \(best) ms")
        }
        var saved = SchemaLayout.compute(graph: graph, sizes: sz)
        for t in m.tables.suffix(300) { saved[t.id] = nil }
        let t = DispatchTime.now().uptimeNanoseconds
        let placed = SchemaLayout.placeNew(graph: graph, sizes: sz, existing: saved)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
        print("placeNew: 300 of \(m.tables.count) tables in \(String(format: "%.0f", ms)) ms")
        XCTAssertEqual(placed.count, m.tables.count)
        XCTAssertLessThan(ms, 500)
    }
}

private func owner(of id: String, _ graph: LayoutGraph) -> String {
    var cur = id
    while let p = graph.embedParents[cur] { cur = p }
    return cur
}

private func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
    let dx = max(0, max(a.minX - b.maxX, b.minX - a.maxX)), dy = max(0, max(a.minY - b.maxY, b.minY - a.maxY))
    return (dx * dx + dy * dy).squareRoot()
}

/// About `count` tables over a postgres, a mongodb (with embeds) and a clickhouse database (with views), groups included.
private func bigSource(tables count: Int) -> String {
    let pg = count * 4 / 11, mongo = count * 4 / 11, ch = count - pg - mongo
    var out = "postgres main {\n"
    for i in 0..<pg {
        out += "  table t\(i) {\n    id bigserial [pk]\n    name varchar(255)\n"
        if i > 0 { out += "    parent_id bigint [ref: > t\(i / 2).id]\n" }
        if i > 3 { out += "    other_id bigint [ref: > t\(i - 3).id]\n" }
        out += "  }\n"
    }
    out += "}\nmongodb app {\n  embed Address { street String, city String, geo { lat Double, lng Double } }\n"
    for i in 0..<mongo {
        out += "  collection c\(i) {\n    _id ObjectId [pk]\n    userId Long [ref: > main.t\(i % pg).id]\n    address Address\n"
        out += "    items object[] {\n      sku String\n      qty Int\n    }\n"
        if i > 0 { out += "    prev ObjectId [ref: > c\(i - 1)]\n" }
        out += "  }\n"
    }
    out += "}\nclickhouse events {\n"
    for i in 0..<ch {
        if i % 3 == 2 {
            out += "  materialized view v\(i) [from: e\(i - 2), to: e\(i - 1)] { as: 'select 1' }\n"
        } else {
            out += "  table e\(i) [engine: MergeTree, order_by: `id`] {\n    id UInt64\n    user_id UInt64 [ref: > main.t\(i % pg).id]\n  }\n"
        }
    }
    out += "}\n"
    for g in 0..<40 { out += "group g\(g) { main.t\(g), app.c\(g), events.e\(g * 3) }\n" }
    return out
}
