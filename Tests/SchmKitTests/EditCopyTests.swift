import XCTest

@testable import SchmKit

final class EditCopyTests: XCTestCase {
    private func apply(_ edit: SchemaEdit, _ src: String, styles: [Engine: NameStyle] = [:], file: StaticString = #filePath, line: UInt = #line) -> EditResult? {
        do {
            let r = try applyEdit(edit, to: src, nameStyles: styles)
            XCTAssertEqual(renderDiags(parse(r.source)), "", file: file, line: line)
            return r
        } catch {
            XCTFail("\(error)", file: file, line: line)
            return nil
        }
    }

    private func expectRefused(_ edit: SchemaEdit, in src: String, _ part: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try applyEdit(edit, to: src), file: file, line: line) { error in
            let message = (error as? EditError)?.message ?? ""
            XCTAssertTrue(message.contains(part), "`\(message)` does not mention `\(part)`", file: file, line: line)
        }
    }

    private let app = """
        mongodb app {
          collection users {
            _id ObjectId [pk]
            name String
          }

          collection orders {
            _id ObjectId [pk]
            user_id ObjectId [not null, ref: > users, note: 'who ordered']
            shipping {
              city String [default: 'Kyiv']
              geo {
                lat Double
              }
            }
            lines object[] {
              sku String
            }
            address Address
          }

          collection carts {
            _id ObjectId [pk]
            total Double
          }

          embed Address { city String, zip String }
        }

        mongodb logs {
          collection users {
            _id ObjectId [pk]
          }

          collection events {
            _id ObjectId [pk]
          }
        }

        postgres main {
          table users {
            id bigint [pk]
          }
        }

        group g { app.orders, app.carts }

        """

    private func clip(_ table: String, _ column: String, file: StaticString = #filePath, line: UInt = #line) -> SchemaClip {
        guard let clip = copyField(column, of: table, in: app) else {
            XCTFail("`\(table).\(column)` was not copied", file: file, line: line)
            return SchemaClip(kind: .field, engine: .mongoDb, database: "", items: [])
        }
        return clip
    }

    // ---- fields ---------------------------------------------------------------------------------------------

    func testACopiedFieldKeepsItsTypeAndSettings() throws {
        let r = try XCTUnwrap(apply(.pasteField(clip("app.orders", "user_id"), into: "app.carts", after: nil), app))
        XCTAssertTrue(r.source.contains("""
                total Double
                user_id ObjectId [not null, ref: > users, note: 'who ordered']
              }
            """))
        XCTAssertEqual(r.pasted, ["user_id"])
        let after = parse(r.source)
        XCTAssertEqual(after.refs.count, parse(app).refs.count + 1)
    }

    func testAFieldWithATakenNameGetsCopy() throws {
        let first = try XCTUnwrap(apply(.pasteField(clip("app.orders", "user_id"), into: "app.orders", after: nil), app))
        XCTAssertEqual(first.pasted, ["user_id_copy"])
        let second = try XCTUnwrap(apply(.pasteField(clip("app.orders", "user_id"), into: "app.orders", after: nil), first.source))
        XCTAssertEqual(second.pasted, ["user_id_copy2"])
        XCTAssertNotNil(parse(second.source).table("app.orders")?.column("user_id_copy2"))
    }

    func testTheCopySuffixFollowsTheNameStyle() throws {
        let r = try XCTUnwrap(apply(.pasteField(clip("app.carts", "total"), into: "app.carts", after: nil), app, styles: [.mongoDb: .camelCase]))
        XCTAssertEqual(r.pasted, ["totalCopy"])
    }

    func testACopiedObjectTakesItsFieldsAlong() throws {
        let r = try XCTUnwrap(apply(.pasteField(clip("app.orders", "shipping"), into: "app.carts", after: "_id"), app))
        XCTAssertTrue(r.source.contains("""
              collection carts {
                _id ObjectId [pk]
                shipping {
                  city String [default: 'Kyiv']
                  geo {
                    lat Double
                  }
                }
                total Double
              }
            """), r.source)
        let after = parse(r.source)
        XCTAssertEqual(after.table("app.carts.shipping.geo")?.columns.map(\.name), ["lat"])
    }

    func testAnArrayOfObjectsStaysAnArray() throws {
        let r = try XCTUnwrap(apply(.pasteField(clip("app.orders", "lines"), into: "app.carts", after: nil), app))
        let column = try XCTUnwrap(parse(r.source).table("app.carts")?.columns.last)
        XCTAssertEqual(column.name, "lines")
        XCTAssertEqual(column.ty.arrayDims, 1)
        XCTAssertEqual(parse(r.source).table("app.carts.lines")?.columns.map(\.name), ["sku"])
    }

    func testAFieldGoesIntoAnObject() throws {
        let r = try XCTUnwrap(apply(.pasteField(clip("app.carts", "total"), into: "app.orders.shipping.geo", after: nil), app))
        XCTAssertTrue(r.source.contains("""
                  geo {
                    lat Double
                    total Double
                  }
            """), r.source)
    }

    func testAFieldGoesIntoAOneLineBody() throws {
        let r = try XCTUnwrap(apply(.pasteField(clip("app.carts", "total"), into: "app.Address", after: nil), app))
        XCTAssertEqual(parse(r.source).table("app.Address")?.columns.map(\.name), ["city", "zip", "total"])
        let middle = try XCTUnwrap(apply(.pasteField(clip("app.carts", "total"), into: "app.Address", after: "city"), app))
        XCTAssertEqual(parse(middle.source).table("app.Address")?.columns.map(\.name), ["city", "total", "zip"])
    }

    func testAFieldOfANamedEmbedKeepsItsType() throws {
        let r = try XCTUnwrap(apply(.pasteField(clip("app.orders", "address"), into: "app.carts", after: nil), app))
        XCTAssertEqual(parse(r.source).table("app.carts")?.columns.last?.ty.name, "Address")
    }

    func testAFieldInAnotherDatabaseKeepsWhatItPointsAt() throws {
        let r = try XCTUnwrap(apply(.pasteField(clip("app.orders", "user_id"), into: "logs.events", after: nil), app))
        XCTAssertTrue(r.source.contains("user_id ObjectId [not null, ref: > app.users, note: 'who ordered']"), r.source)
        let after = parse(r.source)
        let ref = try XCTUnwrap(after.refs.first { after.tables[$0.from.table].id == "logs.events" })
        XCTAssertEqual(after.tables[ref.to.table].id, "app.users")
    }

    func testAFieldOfANamedEmbedNeedsItInTheOtherDatabase() {
        expectRefused(.pasteField(clip("app.orders", "address"), into: "logs.events", after: nil), in: app, "Address")
    }

    func testAFieldCantGoToAnotherEngine() {
        expectRefused(.pasteField(clip("app.carts", "total"), into: "main.users", after: nil), in: app, "MongoDB")
    }

    func testTheIdIsNotCopied() {
        XCTAssertNil(copyField("_id", of: "app.orders", in: app))
    }

    // ---- tables ---------------------------------------------------------------------------------------------

    func testACopiedTableGetsCopy() throws {
        let clip = try XCTUnwrap(copyTables(["app.orders"], in: app))
        let first = try XCTUnwrap(apply(.pasteTables(clip, into: "app"), app))
        XCTAssertEqual(first.pasted, ["app.orders_copy"])
        let second = try XCTUnwrap(apply(.pasteTables(clip, into: "app"), first.source))
        XCTAssertEqual(second.pasted, ["app.orders_copy2"])
        let after = parse(second.source)
        let copy = try XCTUnwrap(after.table("app.orders_copy2"))
        XCTAssertEqual(copy.columns.map(\.name), ["_id", "user_id", "shipping", "lines", "address"])
        XCTAssertEqual(after.table("app.orders_copy2.shipping.geo")?.columns.map(\.name), ["lat"])
        XCTAssertTrue(after.refs.contains { after.tables[$0.from.table].id == "app.orders_copy2" && after.tables[$0.to.table].id == "app.users" })
        XCTAssertEqual(after.groups.first?.tables.map { after.tables[$0] }.filter { $0.kind != .embed }.map(\.id), ["app.orders", "app.carts"])
    }

    func testSeveralTablesArePastedTogether() throws {
        let clip = try XCTUnwrap(copyTables(["app.users", "app.carts"], in: app))
        XCTAssertEqual(clip.items.map(\.name), ["users", "carts"])
        let r = try XCTUnwrap(apply(.pasteTables(clip, into: "app"), app))
        XCTAssertEqual(r.pasted, ["app.users_copy", "app.carts_copy"])
    }

    func testATableInAnotherDatabaseKeepsItsName() throws {
        let clip = try XCTUnwrap(copyTables(["app.carts"], in: app))
        let r = try XCTUnwrap(apply(.pasteTables(clip, into: "logs"), app))
        XCTAssertEqual(r.pasted, ["logs.carts"])
    }

    func testATableInAnotherDatabaseKeepsWhatItPointsAt() throws {
        let clip = try XCTUnwrap(copyTables(["app.carts", "app.orders"], in: app))
        let embed = try XCTUnwrap(copyTables(["app.Address"], in: app))
        let withEmbed = try XCTUnwrap(apply(.pasteTables(embed, into: "logs"), app))
        let r = try XCTUnwrap(apply(.pasteTables(clip, into: "logs"), withEmbed.source))
        XCTAssertTrue(r.source.contains("user_id ObjectId [not null, ref: > app.users, note: 'who ordered']"), r.source)
    }

    func testATableCantGoToAnotherEngine() throws {
        let clip = try XCTUnwrap(copyTables(["app.carts"], in: app))
        expectRefused(.pasteTables(clip, into: "main"), in: app, "MongoDB")
    }

    func testAClipSurvivesTheClipboard() throws {
        let clip = try XCTUnwrap(copyTables(["app.orders"], in: app))
        let back = try JSONDecoder().decode(SchemaClip.self, from: JSONEncoder().encode(clip))
        XCTAssertEqual(back, clip)
        XCTAssertNotNil(apply(.pasteTables(back, into: "app"), app))
    }

    func testTheClipIsPlainSchmText() throws {
        let clip = try XCTUnwrap(copyTables(["app.carts"], in: app))
        XCTAssertEqual(clip.text, """
            collection carts {
              _id ObjectId [pk]
              total Double
            }
            """)
    }
}
