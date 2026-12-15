import Foundation
import SchmKit
import XCTest

@testable import DBGramCore

private let samplesDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../samples")

private func model(sample name: String) throws -> DiagramModel {
    let src = try String(contentsOf: samplesDir.appendingPathComponent(name + ".schm"), encoding: .utf8)
    return try XCTUnwrap(DiagramModel(file: SchmKit.parse(src), source: src))
}

private func model(_ src: String) throws -> DiagramModel {
    let file = SchmKit.parse(src)
    XCTAssertFalse(file.hasErrors, "\(file.diagnostics)")
    return try XCTUnwrap(DiagramModel(file: file, source: src))
}

private let pg = """
postgres shop {
  enum status { pending, paid [note: 'Money arrived'] }
  table users { id bigserial [pk]
    status status [not null]
    email text [check: `email like '%@%'`] }
  table billing.invoices [partition_by: `RANGE (issued_at)`, unlogged] {
    id bigserial [pk]
    user_id bigint [ref: > users.id]
    issued_at timestamptz
  }
  table billing.invoices_2024 [inherits: billing.invoices] { id bigint }
  table plain { id int [pk] }
  table lines {
    a int
    b int
  }
  table notes {
    a int
    b int
  }
  table tags { id int [pk] }
  view active [from: users] { id bigint
    as: 'SELECT id FROM users' }
  materialized view daily [from: billing.invoices] { day date
    as: 'SELECT 1' }
}
ref: shop.notes.(a, b) > shop.lines.(a, b) [delete: cascade, update: restrict]
ref: shop.users.id <> shop.tags.id
ref: shop.plain.id - shop.users.id [delete: set null, update: no action]
"""

private let ch = """
clickhouse events {
  table page_views [engine: ReplicatedMergeTree, order_by: `(user_id, ts)`, partition_by: `toYYYYMM(ts)`, primary_key: `user_id`, sample_by: `user_id`, ttl: `ts + INTERVAL 90 DAY`, settings: `index_granularity = 8192`, cluster: 'c1'] {
    ts DateTime [ttl: `ts + INTERVAL 30 DAY`]
    user_id UInt64
    props Map(String, String) [codec: `ZSTD(3)`]
    host String [materialized: `domain(url)`]
    day Date [alias: `toDate(ts)`]
  }
  table daily [engine: SummingMergeTree, order_by: `day`] { day Date }
  table other [engine: MergeTree, order_by: `day`] { day Date }
  materialized view mv [from: page_views, to: daily, populate] { as: 'SELECT 1' }
  materialized view mv2 [from: (page_views, daily), to: other] { as: 'SELECT 1' }
  materialized view inner_mv [engine: MergeTree, order_by: `day`, from: daily] { day Date
    as: 'SELECT 1' }
  view recent [from: page_views] { ts DateTime
    as: 'SELECT 1' }
  dictionary users_dict [source: `POSTGRESQL(host 'pg')`, layout: hashed, lifetime: 300, range: `(min 1 max 2)`] { id UInt64 [pk] }
}
"""

final class EngineTests: XCTestCase {
    // MARK: PostgreSQL

    func testSchemaQualifiedTablesKeepTheirSchema() throws {
        let m = try model(pg)
        let inv = try XCTUnwrap(m.table(id: "shop.billing.invoices"))
        XCTAssertEqual(inv.schema, "billing")
        XCTAssertEqual(inv.name, "invoices")
        XCTAssertEqual(inv.displayName, "billing.invoices")
        XCTAssertEqual(RelationText.name(inv.id, model: m), "billing.invoices")
    }

    func testPostgresTableSettingsAndSubtitle() throws {
        let m = try model(pg)
        let inv = try XCTUnwrap(m.table(id: "shop.billing.invoices"))
        XCTAssertEqual(SchemaText.settings(of: inv, engine: .postgres).map(\.text), ["partition_by: RANGE (issued_at)", "unlogged"])
        XCTAssertEqual(m.card(inv).subtitle, "unlogged · partitioned")
        let child = try XCTUnwrap(m.table(id: "shop.billing.invoices_2024"))
        XCTAssertEqual(SchemaText.settings(of: child, engine: .postgres).map(\.text), ["inherits: billing.invoices"])
        XCTAssertEqual(m.card(child).subtitle, "inherits billing.invoices")
        XCTAssertNil(m.card(try XCTUnwrap(m.table(id: "shop.plain"))).subtitle)
        XCTAssertEqual(m.card(inv).badge, "PG")
    }

    func testViewsAndMaterializedViews() throws {
        let m = try model(pg)
        let view = m.card(try XCTUnwrap(m.table(id: "shop.active")))
        XCTAssertEqual(view.badge, "view")
        XCTAssertTrue(view.isViewLike)
        XCTAssertEqual(view.subtitle, "from users")
        XCTAssertEqual(view.table.query, "SELECT id FROM users")
        XCTAssertEqual(SchemaText.settings(of: view.table, engine: .postgres).map(\.text), ["from: users"])
        let mv = m.card(try XCTUnwrap(m.table(id: "shop.daily")))
        XCTAssertEqual(mv.badge, "mat. view")
        XCTAssertEqual(mv.subtitle, "from billing.invoices")
        XCTAssertEqual(SchemaText.settingsTitle(engine: .postgres, kind: .materializedView), "Materialized view")
        XCTAssertFalse(m.card(try XCTUnwrap(m.table(id: "shop.users"))).isViewLike)
    }

    func testColumnCheckMarkerAndOptions() throws {
        let m = try model(pg)
        let users = try XCTUnwrap(m.table(id: "shop.users"))
        let email = users.columns[2]
        XCTAssertEqual(SchemaText.columnOptions(of: email).map(\.name), ["check"])
        XCTAssertEqual(SchemaText.columnOptions(of: email)[0].value, "email like '%@%'")
        XCTAssertEqual(m.card(users).markers(2), [.check])
        XCTAssertEqual(m.card(users).markers(0), [])
    }

    func testEnumLinkage() throws {
        let m = try model(pg)
        let users = try XCTUnwrap(m.table(id: "shop.users"))
        let e = try XCTUnwrap(m.enumType(of: users.columns[1]))
        XCTAssertEqual(e.id, "shop.status")
        XCTAssertEqual(e.values.map(\.name), ["pending", "paid"])
        XCTAssertEqual(e.values[1].note, "Money arrived")
        XCTAssertEqual(m.enumUses(of: "shop.status"), [EnumUse(table: "shop.users", column: 1, columnName: "status")])
        XCTAssertEqual(m.card(users).enumColumns, [1])
        XCTAssertEqual(m.enumType(id: "shop.status")?.name, "status")
        XCTAssertNil(m.enumType(id: "shop.nope"))
        XCTAssertEqual(m.enumsByDatabase.map(\.database.name), ["shop"])
        XCTAssertTrue(m.enumUses(of: "shop.nope").isEmpty)
    }

    func testSamplesLinkEnums() throws {
        let m = try model(sample: "shop-postgres")
        XCTAssertEqual(m.enumUses(of: "shop.order_status").map(\.table), ["shop.orders"])
        let a = try model(sample: "analytics")
        XCTAssertEqual(a.enumUses(of: "main.user_status").map(\.columnName), ["status"])
    }

    func testIndexSummariesForPostgres() throws {
        let m = try model("""
        postgres p { table t {
          a int
          b text
          indexes { (a, b desc) [unique]
            b [type: gin] } } }
        """)
        let ix = try XCTUnwrap(m.table(id: "p.t")).indexes
        XCTAssertEqual(ix.map(SchemaText.indexTitle), ["(a, b desc)", "b"])
        XCTAssertEqual(SchemaText.indexBadges(ix[0], engine: .postgres), ["unique"])
        XCTAssertEqual(SchemaText.indexBadges(ix[1], engine: .postgres), ["gin"])
    }

    // MARK: ClickHouse

    func testClickHouseTableSettingsInOrder() throws {
        let m = try model(ch)
        let t = try XCTUnwrap(m.table(id: "events.page_views"))
        XCTAssertEqual(SchemaText.settings(of: t, engine: .clickHouse).map(\.name),
                       ["engine", "order_by", "partition_by", "primary_key", "sample_by", "ttl", "settings", "cluster"])
        XCTAssertEqual(SchemaText.settings(of: t, engine: .clickHouse)[1].value, "(user_id, ts)")
        XCTAssertEqual(SchemaText.settingsTitle(engine: .clickHouse, kind: .table), "Engine and storage")
        let card = m.card(t)
        XCTAssertEqual(card.subtitle, "ReplicatedMergeTree")
        XCTAssertEqual(card.badge, "CH")
    }

    func testClickHouseColumnOptionsAndMarkers() throws {
        let m = try model(ch)
        let t = try XCTUnwrap(m.table(id: "events.page_views"))
        XCTAssertEqual(SchemaText.columnOptions(of: t.columns[0]).map(\.text), ["ttl: ts + INTERVAL 30 DAY"])
        XCTAssertEqual(SchemaText.columnOptions(of: t.columns[2]).map(\.text), ["codec: ZSTD(3)"])
        XCTAssertEqual(SchemaText.columnOptions(of: t.columns[3]).map(\.text), ["materialized: domain(url)"])
        XCTAssertEqual(SchemaText.columnOptions(of: t.columns[4]).map(\.text), ["alias: toDate(ts)"])
        let card = m.card(t)
        XCTAssertEqual((0..<5).map(card.markers), [[.ttl], [], [], [.computed], [.computed]])
    }

    func testMaterializedViewAndDictionaryCards() throws {
        let m = try model(ch)
        let mv = try XCTUnwrap(m.table(id: "events.mv"))
        XCTAssertEqual(SchemaText.settings(of: mv, engine: .clickHouse).map(\.text), ["from: page_views", "to: daily", "populate"])
        XCTAssertEqual(m.card(mv).badge, "mat. view")
        XCTAssertEqual(m.card(mv).subtitle, "→ daily")
        XCTAssertEqual(m.card(try XCTUnwrap(m.table(id: "events.inner_mv"))).subtitle, "MergeTree")
        XCTAssertEqual(SchemaText.settings(of: try XCTUnwrap(m.table(id: "events.mv2")), engine: .clickHouse)[0].value, "(page_views, daily)")
        XCTAssertEqual(m.card(try XCTUnwrap(m.table(id: "events.recent"))).subtitle, "from page_views")

        let dict = m.card(try XCTUnwrap(m.table(id: "events.users_dict")))
        XCTAssertEqual(dict.badge, "dictionary")
        XCTAssertEqual(dict.subtitle, "layout hashed")
        XCTAssertEqual(SchemaText.settings(of: dict.table, engine: .clickHouse).map(\.name), ["source", "layout", "lifetime", "range"])
        XCTAssertEqual(SchemaText.settingsTitle(engine: .clickHouse, kind: .dictionary), "Dictionary")
    }

    func testMongoViewsAndCollectionsKeepTheirCard() throws {
        let m = try model("mongodb a { collection c { _id ObjectId [pk] }  view v [from: c, pipeline: `[]`] { _id ObjectId } }")
        XCTAssertEqual(m.card(try XCTUnwrap(m.table(id: "a.c"))).badge, "Mongo")
        XCTAssertNil(m.card(try XCTUnwrap(m.table(id: "a.c"))).subtitle)
        XCTAssertNil(m.card(try XCTUnwrap(m.table(id: "a.v"))).subtitle)
        XCTAssertEqual(m.card(try XCTUnwrap(m.table(id: "a.v"))).badge, "view")
    }

    // MARK: relationships

    private func text(_ m: DiagramModel, _ pred: (DiagramRef) -> Bool) throws -> RelationText {
        RelationText(try XCTUnwrap(m.refs.first(where: pred)), model: m)
    }

    func testLineageInPlainWords() throws {
        let m = try model(ch)
        let reads = try text(m) { $0.kind == .lineage && $0.from.table == "events.page_views" && $0.to.table == "events.mv" }
        let writes = try text(m) { $0.kind == .lineage && $0.from.table == "events.mv" && $0.to.table == "events.daily" }
        XCTAssertEqual(reads.lineageRole, .reads)
        XCTAssertEqual(writes.lineageRole, .writes)
        XCTAssertEqual(reads.sentence, "mv reads from page_views and writes to daily.")
        XCTAssertEqual(writes.sentence, reads.sentence)
        XCTAssertEqual(reads.kind, "data lineage")
        XCTAssertEqual(reads.op, "⇢")
        XCTAssertEqual(reads.lineageSummary(for: "events.mv"), "Reads from page_views")
        XCTAssertEqual(reads.lineageSummary(for: "events.page_views"), "Read by mv")
        XCTAssertEqual(writes.lineageSummary(for: "events.mv"), "Writes to daily")
        XCTAssertEqual(writes.lineageSummary(for: "events.daily"), "Filled by mv")
        // Several sources.
        let multi = try text(m) { $0.kind == .lineage && $0.to.table == "events.mv2" }
        XCTAssertEqual(multi.sentence, "mv2 reads from page_views and daily and writes to other.")
        // Without the model the sentence stays generic.
        XCTAssertEqual(RelationText(reads.ref).sentence, "Data flows from events.page_views into events.mv.")
    }

    func testLineageRefsAreMarkedAsLineage() throws {
        let m = try model(sample: "analytics")
        let lineage = m.refs.filter { $0.kind == .lineage }
        XCTAssertEqual(lineage.count, 2)
        XCTAssertTrue(lineage.allSatisfy { $0.from.columns.isEmpty && $0.to.columns.isEmpty })
        let t = RelationText(lineage[0], model: m)
        XCTAssertEqual(t.sentence, "events.daily_views_mv reads from events.page_views and writes to events.daily_views.")
    }

    func testCompositeRefText() throws {
        let m = try model(pg)
        let t = try text(m) { $0.from.columns == ["a", "b"] }
        XCTAssertEqual(t.from, "notes.(a, b)")
        XCTAssertEqual(t.to, "lines.(a, b)")
        XCTAssertEqual(t.ref.from.columnIndexes, [0, 1])
        XCTAssertEqual(t.ref.to.columnIndexes, [0, 1])
        XCTAssertTrue(t.sentence.contains("The key has 2 columns (a, b) that are matched together with (a, b)."))
        XCTAssertEqual(t.kind, "many-to-one, optional")
    }

    func testManyToManyAndOneToOne() throws {
        let m = try model(pg)
        let mm = try text(m) { $0.from.table == "shop.users" && $0.to.table == "shop.tags" }
        XCTAssertEqual(mm.kind, "many-to-many")
        XCTAssertEqual(mm.op, "<>")
        XCTAssertTrue(mm.sentence.hasPrefix("Rows of users and tags can be linked in any combination."))
        XCTAssertNil(mm.compositeNote)
        let oo = try text(m) { $0.from.table == "shop.plain" }
        XCTAssertEqual(oo.kind, "one-to-one")
        XCTAssertEqual(oo.op, "-")
        XCTAssertTrue(oo.sentence.hasPrefix("Each row of plain matches at most one row of users"))
    }

    func testOnDeleteAndOnUpdateText() throws {
        let m = try model(pg)
        let t = try text(m) { $0.from.columns == ["a", "b"] }
        XCTAssertEqual(t.deleteSentence, "Deleting a row of lines also deletes its rows in notes.")
        XCTAssertEqual(t.updateSentence, "The key of a row of lines can't change while rows in notes point to it.")
        XCTAssertTrue(t.sentence.contains(t.deleteSentence ?? "?"))
        XCTAssertTrue(t.sentence.contains(t.updateSentence ?? "?"))
        // The inspector shows the actions in their own section, so its sentence leaves them out.
        XCTAssertFalse(t.sentenceWithoutActions.contains(t.deleteSentence ?? "?"))
        XCTAssertFalse(t.sentenceWithoutActions.contains(t.updateSentence ?? "?"))
        XCTAssertTrue(t.sentenceWithoutActions.contains("The key has 2 columns"))
        let o = try text(m) { $0.from.table == "shop.plain" }
        XCTAssertEqual(o.updateSentence, "Changing the key of a row of users fails if rows in plain still point to it (checked at the end of the statement).")
        XCTAssertEqual(o.ref.onDelete, "set null")
        XCTAssertEqual(o.deleteSentence, "Deleting a row of users sets the key of its rows in plain to null.")
        let plain = try text(m) { $0.from.table == "shop.billing.invoices" }
        XCTAssertNil(plain.deleteSentence)
        XCTAssertNil(plain.updateSentence)
        XCTAssertEqual(RelationText.action("weird", deleting: true, parent: "a", child: "b", childNoun: "row"), "On delete: weird.")
        XCTAssertEqual(RelationText.action("set default", deleting: false, parent: "a", child: "b", childNoun: "row"),
                       "Changing the key of a row of a resets the key of its rows in b to the default.")
    }

    func testSamplesRenderEveryConstruct() throws {
        let m = try model(sample: "analytics")
        let pv = try XCTUnwrap(m.table(id: "events.page_views"))
        XCTAssertEqual(m.card(pv).subtitle, "ReplicatedMergeTree")
        XCTAssertEqual(m.card(try XCTUnwrap(m.table(id: "events.users_dict"))).badge, "dictionary")
        XCTAssertEqual(SchemaText.markers(of: pv.columns[5]), [])
        XCTAssertEqual(SchemaText.columnOptions(of: pv.columns[5]).map(\.name), ["codec"])
        let inv = try XCTUnwrap(m.table(id: "main.billing.invoices"))
        XCTAssertEqual(m.card(inv).markers(2), [.check])
    }
}
