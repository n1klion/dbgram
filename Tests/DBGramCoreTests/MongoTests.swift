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

private let nested = """
mongodb app {
  collection users {
    _id ObjectId [pk]
    email String
    created Date
    expireAt Date
    uid String
    loc Object
    home Address
    work Address
    profile {
      bio String
      links { url String }
    }
    sessions object[] [not null] {
      token String
      geo { lat Number }
    }
    indexes {
      email [unique, sparse]
      (email, created desc)
      expireAt [ttl: 3600]
      uid hashed
      loc 2dsphere
    }
  }
  collection orgs {
    _id ObjectId [pk]
    hq Address [not null]
    owner ObjectId [ref: > users]
  }
  collection logs [capped: true, size: 1048576, max: 5000] {
    _id ObjectId [pk]
  }
  embed Address { street String }
  embed Unused { x String }
  view active [from: users, pipeline: `[{ $match: {} }]`] { _id ObjectId }
}
"""

final class MongoTests: XCTestCase {
    func testEmbedsAreEmbedsAndInlineOnesAreRecognised() throws {
        let m = try model(nested)
        XCTAssertEqual(m.table(id: "app.Address")?.kind, .embed)
        XCTAssertEqual(m.table(id: "app.Address")?.isInlineEmbed, false)
        XCTAssertEqual(m.table(id: "app.users.profile.links")?.isInlineEmbed, true)
        XCTAssertEqual(m.table(id: "app.users")?.isInlineEmbed, false)
    }

    // MARK: documents as rows of a card

    private func tree(_ src: String, closed: Set<String> = []) throws -> DiagramModel {
        try XCTUnwrap(DiagramModel(file: SchmKit.parse(src), source: src, nested: true, closed: closed))
    }

    func testInlineDocumentsAreRowsOfTheirCollection() throws {
        let m = try tree(nested)
        XCTAssertEqual(m.tables.map(\.id), ["app.users", "app.orgs", "app.logs", "app.Address", "app.Unused", "app.active"])
        let users = try XCTUnwrap(m.table(id: "app.users")), card = m.card(users)
        let rows = users.columns.indices.map { String(repeating: " ", count: card.depth($0)) + users.columns[$0].name }
        XCTAssertEqual(rows, ["_id", "email", "created", "expireAt", "uid", "loc", "home", "work", "profile", " bio", " links", "  url", "sessions", " token", " geo", "  lat"])
        XCTAssertEqual(card.isOpen(8), true)
        XCTAssertNil(card.isOpen(6))
        XCTAssertEqual(m.field(11, of: users), CardField(table: "app.users.profile.links", column: 0, depth: 2))
        XCTAssertEqual(m.row(of: "lat", in: "app.users.sessions.geo")?.row, 15)
        XCTAssertEqual(m.card(holding: "app.users.sessions.geo"), "app.users")
        XCTAssertEqual(m.refs.filter { $0.kind == .embedding }.map(\.to.table), ["app.Address", "app.Address", "app.Address"])
        XCTAssertEqual(m.layoutGraph.embedParents, ["app.Address": "app.users"])
    }

    func testAClosedDocumentHidesItsFields() throws {
        let m = try tree(nested, closed: ["app.users.profile", "app.users.sessions.geo"])
        let users = try XCTUnwrap(m.table(id: "app.users"))
        XCTAssertEqual(users.columns.suffix(4).map(\.name), ["profile", "sessions", "token", "geo"])
        XCTAssertEqual(m.card(users).isOpen(8), false)
        XCTAssertNil(m.row(of: "url", in: "app.users.profile.links"))
    }

    func testRelationshipsOfFieldsInDocuments() throws {
        let src = "mongodb a {\n  collection o { _id ObjectId [pk], by { user ObjectId [ref: > u] } }\n  collection u { _id ObjectId [pk] }\n  group g { o }\n}\n"
        let plain = try model(src), open = try tree(src), closed = try tree(src, closed: ["a.o.by"])
        let written = try XCTUnwrap(plain.refs.first { $0.kind == .reference }).spec
        for (m, row) in [(open, 2), (closed, 1)] {
            let r = try XCTUnwrap(m.refs.first)
            XCTAssertEqual(m.refs.count, 1)
            XCTAssertEqual(r.from.table, "a.o")
            XCTAssertEqual(r.from.columns, ["by.user"])
            XCTAssertEqual(r.from.columnIndexes, [row])
            XCTAssertEqual(r.spec, written)
            XCTAssertEqual(m.findRef("a.o.by.user"), 0)
            XCTAssertEqual(m.groups.map(\.tableIDs), [["a.o"]])
        }
        XCTAssertTrue(try XCTUnwrap(open.refs.first).from.isSame(as: try XCTUnwrap(closed.refs.first).from))
    }

    func testFilesWithoutInlineDocumentsAreUnchanged() throws {
        let src = "postgres p { table a { id int [pk] }, table b { a_id int [ref: > a.id] } }"
        let a = try model(src), b = try tree(src)
        XCTAssertEqual(a.tables, b.tables)
        XCTAssertEqual(a.refs, b.refs)
        XCTAssertEqual(a.tables.map(a.card), b.tables.map(b.card))
    }

    func testOwnerCollectionFollowsNestedEmbedsAndTakesTheFirstOfSeveral() throws {
        let m = try model(nested)
        XCTAssertEqual(m.ownerCollection(of: "app.users.profile"), "app.users")
        XCTAssertEqual(m.ownerCollection(of: "app.users.profile.links"), "app.users")
        XCTAssertEqual(m.ownerCollection(of: "app.users.sessions.geo"), "app.users")
        // Address is used by users.home, users.work and orgs.hq: the first in file order wins.
        XCTAssertEqual(m.ownerCollection(of: "app.Address"), "app.users")
        XCTAssertNil(m.ownerCollection(of: "app.Unused"))
        XCTAssertNil(m.ownerCollection(of: "app.users"))
    }

    func testEmbedUses() throws {
        let m = try model(nested)
        let uses = m.embedUses(of: "app.Address")
        XCTAssertEqual(uses.map(\.parent), ["app.users", "app.users", "app.orgs"])
        XCTAssertEqual(uses.map(\.field), ["home", "work", "hq"])
        XCTAssertEqual(uses.map(\.isArray), [false, false, false])
        XCTAssertEqual(uses.map(\.isOptional), [true, true, false])
        let sessions = try XCTUnwrap(m.embedUses(of: "app.users.sessions").first)
        XCTAssertTrue(sessions.isArray)
        XCTAssertFalse(sessions.isOptional)
        XCTAssertTrue(m.embedUses(of: "app.Unused").isEmpty)
    }

    func testEmbedsInATable() throws {
        let m = try model(nested)
        let users = try XCTUnwrap(m.table(id: "app.users"))
        XCTAssertEqual(m.embeds(in: users).map(\.embed.id), ["app.Address", "app.Address", "app.users.profile", "app.users.sessions"])
    }

    func testCardNamesAndFieldTypes() throws {
        let m = try model(nested)
        let users = m.card(try XCTUnwrap(m.table(id: "app.users")))
        XCTAssertEqual(users.badge, "Mongo")
        XCTAssertFalse(users.isEmbed)
        XCTAssertTrue(users.showsFieldFlags)
        // Named embeds show their name, inline ones `{…}`, arrays add `[]`.
        XCTAssertEqual(users.fieldTypes, ["ObjectId", "String", "Date", "Date", "String", "Object", "Address", "Address", "{…}", "{…}[]"])

        let sessions = m.card(try XCTUnwrap(m.table(id: "app.users.sessions")))
        XCTAssertTrue(sessions.isEmbed)
        XCTAssertEqual(sessions.badge, "embedded")
        XCTAssertEqual(sessions.table.name, "users.sessions")
        XCTAssertTrue(sessions.isArrayEmbed)
        XCTAssertFalse(m.card(try XCTUnwrap(m.table(id: "app.users.profile"))).isArrayEmbed)
        // A named embed's name is its own; arrays belong to the fields that hold it.
        let address = m.card(try XCTUnwrap(m.table(id: "app.Address")))
        XCTAssertEqual(address.table.name, "Address")
        XCTAssertFalse(address.isArrayEmbed)
    }

    func testArrayOfNamedEmbedShowsItsNameWithBrackets() throws {
        let m = try model(sample: "shop-mongo")
        let customers = m.card(try XCTUnwrap(m.table(id: "shop.customers")))
        XCTAssertTrue(customers.fieldTypes.contains("Address[]"))
        let orders = m.card(try XCTUnwrap(m.table(id: "shop.orders")))
        XCTAssertEqual(orders.fieldType(2), "{…}[]")
        XCTAssertEqual(m.ownerCollection(of: "shop.Address"), "shop.customers")
        XCTAssertEqual(m.ownerCollection(of: "shop.orders.items"), "shop.orders")
        XCTAssertTrue(m.card(try XCTUnwrap(m.table(id: "shop.orders.items"))).isArrayEmbed)
    }

    func testOtherEnginesKeepTheirTypesAndBadge() throws {
        let m = try model(sample: "analytics")
        let users = m.card(try XCTUnwrap(m.table(id: "main.users")))
        XCTAssertEqual(users.badge, "PG")
        XCTAssertFalse(users.showsFieldFlags)
        XCTAssertEqual(users.fieldTypes, users.table.columns.map(\.ty.text))
        // A named embed in a file with several databases.
        XCTAssertEqual(m.ownerCollection(of: "app.OrderItem"), "app.orders")
    }

    func testIndexSummaries() throws {
        let m = try model(nested)
        let ix = try XCTUnwrap(m.table(id: "app.users")).indexes
        XCTAssertEqual(ix.map(MongoText.indexTitle), ["email", "(email, created desc)", "expireAt", "uid", "loc"])
        XCTAssertEqual(MongoText.indexBadges(ix[0]), ["unique", "sparse"])
        XCTAssertEqual(MongoText.indexBadges(ix[1]), [])
        XCTAssertEqual(MongoText.indexBadges(ix[2]), ["ttl 3600"])
        XCTAssertEqual(MongoText.indexBadges(ix[3]), ["hashed"])
        XCTAssertEqual(MongoText.indexBadges(ix[4]), ["2dsphere"])
    }

    func testCollectionAndViewOptions() throws {
        let m = try model(nested)
        XCTAssertEqual(MongoText.options(of: try XCTUnwrap(m.table(id: "app.logs"))).map(\.text), ["capped", "size: 1048576", "max: 5000"])
        let view = MongoText.options(of: try XCTUnwrap(m.table(id: "app.active")))
        XCTAssertEqual(view.map(\.name), ["from", "pipeline"])
        XCTAssertEqual(view[0].value, "users")
        XCTAssertTrue(view[1].value?.contains("$match") == true)
        XCTAssertTrue(MongoText.options(of: try XCTUnwrap(m.table(id: "app.users"))).isEmpty)
    }

    func testRelationTextInPlainWords() throws {
        let m = try model(nested)
        func text(_ pred: (DiagramRef) -> Bool) throws -> RelationText {
            RelationText(try XCTUnwrap(m.refs.first(where: pred)), model: m)
        }
        let sessions = try text { $0.kind == .embedding && $0.to.table == "app.users.sessions" }
        XCTAssertEqual(sessions.kind, "array of subdocuments")
        XCTAssertEqual(sessions.from, "users.sessions")
        XCTAssertEqual(sessions.to, "users.sessions")
        XCTAssertEqual(sessions.op, "⊃")
        XCTAssertTrue(sessions.sentence.contains("an array of subdocuments in sessions"), sessions.sentence)

        let profile = try text { $0.kind == .embedding && $0.to.table == "app.users.profile" }
        XCTAssertEqual(profile.kind, "one embedded document, optional")
        XCTAssertTrue(profile.sentence.contains("one embedded document in profile"))
        XCTAssertTrue(profile.sentence.contains("may be absent"))

        let hq = try text { $0.kind == .embedding && $0.from.columns == ["hq"] }
        XCTAssertEqual(hq.kind, "one embedded document")
        XCTAssertTrue(hq.sentence.contains("(type Address)"), hq.sentence)

        let owner = try text { $0.kind == .reference }
        XCTAssertEqual(owner.kind, "optional reference")
        XCTAssertEqual(owner.from, "orgs.owner")
        XCTAssertTrue(owner.sentence.hasPrefix("Each document of orgs points to one document of users"), owner.sentence)
        XCTAssertTrue(owner.sentence.contains("may have no matching document"))
    }

    func testReferenceOutOfAnInlineEmbed() throws {
        let m = try model(sample: "shop-mongo")
        let r = try XCTUnwrap(m.refs.first { $0.kind == .reference && $0.from.table == "shop.orders.items" })
        let text = RelationText(r, model: m)
        XCTAssertEqual(text.from, "orders.items.productId")
        XCTAssertEqual(text.to, "products._id")
        XCTAssertEqual(text.kind, "reference")
        XCTAssertTrue(text.sentence.hasPrefix("Each subdocument of orders.items points to one document of products"), text.sentence)
    }

    func testNamesKeepTheDatabaseWhenThereAreSeveral() throws {
        let m = try model(sample: "analytics")
        let r = try XCTUnwrap(m.refs.first { $0.kind == .embedding })
        XCTAssertEqual(RelationText(r, model: m).from, "app.orders.items")
        XCTAssertEqual(RelationText(r, model: m).kind, "array of subdocuments")
        // Without the model nothing changes: ids as before.
        let pg = try XCTUnwrap(m.refs.first { $0.kind == .reference && $0.from.table == "main.billing.invoices" })
        XCTAssertEqual(RelationText(pg).sentence.prefix(24), "Each row of main.billing")
    }
}
