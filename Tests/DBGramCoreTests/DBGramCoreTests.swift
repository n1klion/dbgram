import CoreGraphics
import Foundation
import SchmKit
import XCTest

@testable import DBGramCore

private let samplesDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../samples")

private func sampleSource(_ name: String) throws -> String {
    try String(contentsOf: samplesDir.appendingPathComponent(name + ".schm"), encoding: .utf8)
}

private func model(_ name: String, _ view: DiagramView = .main) throws -> DiagramModel {
    let src = try sampleSource(name)
    return try XCTUnwrap(DiagramModel(file: SchmKit.parse(src), view: view, source: src))
}

private func sizes(_ m: DiagramModel) -> [String: CGSize] {
    Dictionary(uniqueKeysWithValues: m.tables.map { ($0.id, CGSize(width: 220 + CGFloat($0.name.count * 3), height: 40 + 26 * CGFloat($0.columns.count))) })
}

final class LayoutAdapterTests: XCTestCase {
    static let samples = ["shop-postgres", "shop-mongo", "analytics"]

    func testEveryTableGetsAPositionAndNothingOverlaps() throws {
        for name in Self.samples {
            for style in LayoutStyle.allCases {
                let m = try model(name)
                let sz = sizes(m)
                let pos = SchemaLayout.compute(graph: m.layoutGraph, sizes: sz, style: style)
                XCTAssertEqual(Set(pos.keys), Set(m.tables.map(\.id)), "\(name) \(style)")
                let rects = m.tables.map { CGRect(origin: pos[$0.id] ?? .zero, size: sz[$0.id]!) }
                for i in rects.indices { for j in rects.indices where j > i {
                    XCTAssertFalse(rects[i].intersects(rects[j]), "\(name) \(style): \(m.tables[i].id) overlaps \(m.tables[j].id)")
                } }
            }
        }
    }

    func testDiagramShowsOnlyItsTablesAndRefs() throws {
        let all = try model("shop-mongo")
        let checkout = try model("shop-mongo", .diagram("Checkout"))
        // SchmKit adds the embedded documents of the listed tables.
        XCTAssertTrue(Set(checkout.tables.map(\.id)).isSuperset(of: ["shop.customers", "shop.orders", "shop.coupons", "shop.products", "shop.Address", "shop.orders.items"]))
        XCTAssertFalse(checkout.tables.contains { $0.id == "shop.reviews" })
        XCTAssertLessThan(checkout.tables.count, all.tables.count)
        let ids = Set(checkout.tables.map(\.id))
        XCTAssertFalse(checkout.refs.isEmpty)
        XCTAssertTrue(checkout.refs.allSatisfy { ids.contains($0.from.table) && ids.contains($0.to.table) })
        let graph = checkout.layoutGraph
        XCTAssertEqual(Set(graph.tableIDs), ids)
        let pos = SchemaLayout.compute(graph: graph, sizes: sizes(checkout))
        XCTAssertEqual(Set(pos.keys), ids)
        XCTAssertNil(DiagramModel(file: all.file, view: .diagram("nope")))
    }

    func testGroupsBecomeClustersWithoutCoveringOtherTables() throws {
        let m = try model("shop-postgres")
        XCTAssertFalse(m.groups.isEmpty)
        XCTAssertEqual(Set(m.layoutGraph.groups.map(\.name)), Set(m.groups.map(\.name)))
        let sz = sizes(m)
        for style in LayoutStyle.allCases {
            let pos = SchemaLayout.compute(graph: m.layoutGraph, sizes: sz, style: style)
            func rect(_ id: String) -> CGRect { CGRect(origin: pos[id]!, size: sz[id]!) }
            let frames = m.groups.map { g -> CGRect in
                let u = g.tableIDs.map(rect).reduce(CGRect.null) { $0.union($1) }
                let pad = SchemaLayout.groupPadding
                return CGRect(x: u.minX - pad, y: u.minY - pad - SchemaLayout.groupTitleHeight,
                              width: u.width + pad * 2, height: u.height + pad * 2 + SchemaLayout.groupTitleHeight)
            }
            for (a, g) in m.groups.enumerated() {
                for t in m.tables where !g.tableIDs.contains(t.id) {
                    XCTAssertFalse(frames[a].intersects(rect(t.id)), "\(style): group \(g.name) covers \(t.id)")
                }
            }
        }
    }

    func testGroupViewKeepsOnlyThatGroup() throws {
        let full = try model("shop-postgres")
        let g = try XCTUnwrap(full.groups.first)
        let m = try model("shop-postgres", .group(g.name))
        XCTAssertEqual(m.groups.map(\.name), [g.name])
        XCTAssertEqual(Set(m.tables.map(\.id)), Set(g.tableIDs))
        XCTAssertEqual(DiagramView.group(g.name).layoutKey, "main")
    }

    func testCrossDatabaseRefsAndEngines() throws {
        let m = try model("analytics")
        XCTAssertTrue(m.refs.contains { $0.crossDatabase })
        XCTAssertTrue(m.showsDatabase)
        XCTAssertEqual(Set(m.tables.map { m.card($0).engine }), [.postgres, .mongoDb, .clickHouse])
        XCTAssertEqual(m.tablesByDatabase.map(\.database.name), ["main", "app", "events"])
    }

    func testPlaceNewKeepsExistingAndPlacesNewTables() throws {
        let m = try model("shop-postgres")
        let sz = sizes(m)
        let all = SchemaLayout.compute(graph: m.layoutGraph, sizes: sz)
        var saved = all
        let dropped = try XCTUnwrap(m.tables.last).id
        saved[dropped] = nil
        let placed = SchemaLayout.placeNew(graph: m.layoutGraph, sizes: sz, existing: saved)
        XCTAssertEqual(Set(placed.keys), Set(all.keys))
        for (id, p) in saved { XCTAssertEqual(placed[id], p) }
    }

    func testFindTableAndRef() throws {
        let m = try model("analytics")
        XCTAssertEqual(m.findTable("main.billing.invoices")?.id, "main.billing.invoices")
        XCTAssertEqual(m.findTable("billing.invoices")?.id, "main.billing.invoices")
        XCTAssertEqual(m.findTable("PAGE_VIEWS")?.id, "events.page_views")
        XCTAssertNotNil(m.findRef("events.page_views.user_id"))
    }
}

final class LayoutStoreTests: XCTestCase {
    private func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("dbgram-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func testRoundTripPerDiagram() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = URL(fileURLWithPath: "/tmp/some/shop.schm")
        let store = try XCTUnwrap(LayoutStore(for: doc, directory: dir))
        store.save(positions: ["main.users": CGPoint(x: 10, y: 20)], for: "main")
        store.save(positions: ["main.users": CGPoint(x: 99, y: 5)], for: "diagram:Checkout")
        store.save(viewport: .init(zoom: 0.5, x: 3, y: 4), for: "diagram:Checkout")
        store.save(style: .compact, for: "main")
        store.save(style: .pipeline, for: "diagram:Checkout")
        store.save(view: .diagram("Checkout"))
        store.flush()

        let again = try XCTUnwrap(LayoutStore(for: doc, directory: dir))
        XCTAssertEqual(again.positions(for: "main")["main.users"], CGPoint(x: 10, y: 20))
        XCTAssertEqual(again.positions(for: "diagram:Checkout")["main.users"], CGPoint(x: 99, y: 5))
        XCTAssertEqual(again.positions(for: "diagram:Other"), [:])
        XCTAssertEqual(again.viewport(for: "diagram:Checkout"), .init(zoom: 0.5, x: 3, y: 4))
        XCTAssertEqual(again.style, .pipeline)
        XCTAssertEqual(again.style(for: "main"), .compact)
        XCTAssertEqual(again.style(for: "diagram:Checkout"), .pipeline)
        // A diagram without a style of its own takes the file's last-used one.
        XCTAssertEqual(again.style(for: "diagram:Other"), .pipeline)
        XCTAssertEqual(again.lastView, .diagram("Checkout"))
        // Another file has its own layout.
        let other = try XCTUnwrap(LayoutStore(for: URL(fileURLWithPath: "/tmp/other.schm"), directory: dir))
        XCTAssertEqual(other.positions(for: "main"), [:])
    }

    func testRenamedTablesKeepTheirPositionsInEveryDiagram() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = URL(fileURLWithPath: "/tmp/some/shop.schm")
        let store = try XCTUnwrap(LayoutStore(for: doc, directory: dir))
        let a = CGPoint(x: 1, y: 2), b = CGPoint(x: 3, y: 4), stale = CGPoint(x: 9, y: 9)
        store.save(positions: ["m.users": a, "m.posts": b, "m.people": stale], for: "main")
        store.save(positions: ["m.users": b], for: "diagram:D")
        store.save(positions: ["m.posts": b], for: "diagram:E")
        store.renameTables(["m.users": "m.people"])
        store.flush()
        let again = try XCTUnwrap(LayoutStore(for: doc, directory: dir))
        XCTAssertEqual(again.positions(for: "main"), ["m.people": a, "m.posts": b])
        XCTAssertEqual(again.positions(for: "diagram:D"), ["m.people": b])
        XCTAssertEqual(again.positions(for: "diagram:E"), ["m.posts": b])
        // Two names swapped at once.
        XCTAssertEqual(LayoutStore.renaming(["x": 1, "y": 2], ["x": "y", "y": "x"]), ["x": 2, "y": 1])
    }

    func testOldVersionOneLayoutIsIgnored() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = URL(fileURLWithPath: "/tmp/old.schm")
        let store = try XCTUnwrap(LayoutStore(for: doc, directory: dir))
        let old = #"{"positions":{"users":[1,2]},"viewport":{"zoom":1,"x":0,"y":0},"style":"compact","view":"g"}"#
        try old.write(to: store.fileURL, atomically: true, encoding: .utf8)
        let loaded = try XCTUnwrap(LayoutStore(for: doc, directory: dir))
        XCTAssertEqual(loaded.positions(for: "main"), [:])
        XCTAssertNil(loaded.style)
        XCTAssertNil(loaded.lastView)
        // Garbage doesn't crash either.
        try "not json".write(to: store.fileURL, atomically: true, encoding: .utf8)
        XCTAssertNil(try XCTUnwrap(LayoutStore(for: doc, directory: dir)).style)
    }

    func testViewKeys() {
        for v in [DiagramView.main, .diagram("A: b"), .group("g")] { XCTAssertEqual(DiagramView(storageKey: v.storageKey), v) }
        XCTAssertNil(DiagramView(storageKey: "bogus"))
        XCTAssertEqual(DiagramView.diagram("x").layoutKey, "diagram:x")
    }
}

final class DiagnosticsFormatTests: XCTestCase {
    func testFormatting() {
        let src = "postgres main {\n  table t {\n    id int [ref: > nope.id]\n  }\n}\n"
        let s = SchmKit.parse(src)
        let d = try! XCTUnwrap(s.diagnostics.first)
        XCTAssertEqual(d.severity, .error)
        XCTAssertEqual(DiagnosticFormat.line(d), "\(d.line):\(d.col) error[\(d.code)] \(d.message)")
        XCTAssertEqual(DiagnosticFormat.location(d, path: "/x/a.schm"), "/x/a.schm:\(d.line):\(d.col)")
        XCTAssertEqual(DiagnosticFormat.cli(d, path: "a.schm"), "a.schm:\(d.line):\(d.col): error[\(d.code)]: \(d.message)")
        XCTAssertEqual(d.line, 3)
        XCTAssertTrue(d.line > 0 && d.col > 0)
        XCTAssertEqual(DiagnosticFormat.summary(s.diagnostics), "1 error")
        XCTAssertEqual(DiagnosticFormat.summary([]), "")
        let w = Diagnostic.warning("unknown-type", Span(0, 1), "m")
        XCTAssertEqual(DiagnosticFormat.summary([d, w, w]), "1 error, 2 warnings")
    }

    func testBrokenFileStillProducesModel() {
        let s = SchmKit.parse("postgres main {\n  table a { id int [pk] }\n  table b { x ??? }\n}\n")
        let m = DiagramModel(file: s)
        XCTAssertNotNil(m)
        XCTAssertGreaterThanOrEqual(m?.tables.count ?? 0, 1)
        XCTAssertFalse(s.diagnostics.isEmpty)
    }
}
