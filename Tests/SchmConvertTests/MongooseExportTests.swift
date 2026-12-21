import SchmKit
import XCTest

@testable import SchmConvert

final class MongooseExportTests: XCTestCase {
    private func js(_ source: String, _ collections: Set<String>? = nil) -> String? { MongooseExport.text(SchmKit.parse(source), collections: collections) }

    func testRefsAndRequired() {
        let out = js("""
        mongodb app {
          collection users { _id ObjectId [pk], email String [not null, unique], name String }
          collection orders [note: 'One checkout'] {
            _id ObjectId [pk]
            user_id ObjectId [not null, ref: > users]
            coupon_id ObjectId [ref: > users]
            viewer_ids ObjectId[] [ref: <> users]
            items object[] [not null] {
              user ObjectId [ref: > users]
              type String
            }
            'odd name' Int [default: 1]
            tags String[] [not null]
            extra Object
            indexes { (user_id, coupon_id desc) [unique], coupon_id [ttl: 60] }
          }
        }
        """.replacingOccurrences(of: "'odd name'", with: "\"odd name\""))
        XCTAssertEqual(out, """
        import { Schema } from 'mongoose';

        export const usersSchema = new Schema({
          email: { type: String, required: true, unique: true },
          name: String,
        }, { collection: 'users' });

        // One checkout
        export const ordersSchema = new Schema({
          user_id: { type: Schema.Types.ObjectId, ref: 'users', required: true },
          coupon_id: { type: Schema.Types.ObjectId, ref: 'users' },
          viewer_ids: [{ type: Schema.Types.ObjectId, ref: 'users' }],
          items: { type: [new Schema({
            user: { type: Schema.Types.ObjectId, ref: 'users' },
            type: { type: String },
          }, { _id: false })], required: true },
          'odd name': { type: Number, default: 1 },
          tags: { type: [String], required: true },
          extra: Schema.Types.Mixed,
        }, { collection: 'orders' });
        ordersSchema.index({ user_id: 1, coupon_id: -1 }, { unique: true });
        ordersSchema.index({ coupon_id: 1 }, { expireAfterSeconds: 60 });

        """)
        XCTAssertEqual(out?.contains("required: false"), false)
    }

    func testEmbedsComeBeforeTheCollectionsThatUseThem() throws {
        let source = "mongodb m { collection a { _id ObjectId [pk], home Address }, collection b { _id String [pk], x Int }, embed Address { city String, next Address } }"
        let all = try XCTUnwrap(js(source))
        XCTAssertLessThan(try XCTUnwrap(all.range(of: "const addressSchema")).lowerBound, try XCTUnwrap(all.range(of: "const aSchema")).lowerBound)
        XCTAssertTrue(all.contains("home: addressSchema,"))
        XCTAssertTrue(all.contains("next: Schema.Types.Mixed,"))
        XCTAssertTrue(all.contains("_id: { type: String, required: true },"))
        let one = try XCTUnwrap(js(source, ["m.a"]))
        XCTAssertFalse(one.contains("bSchema"))
        XCTAssertNil(js("postgres p { table t { id int [pk] } }"))
    }

    func testACollectionWithOnlyAnIDIsLeftOutButStillReferenced() throws {
        let source = "mongodb m { collection users { _id ObjectId [pk] }, collection orders { _id ObjectId [pk], user_id ObjectId [ref: > users] } }"
        let out = try XCTUnwrap(js(source))
        XCTAssertFalse(out.contains("usersSchema"), out)
        XCTAssertTrue(out.contains("user_id: { type: Schema.Types.ObjectId, ref: 'users' },"), out)
        XCTAssertNil(js(source, ["m.users"]))
        XCTAssertTrue(MongooseExport.isExisting(SchmKit.parse(source).tables[0]))
        XCTAssertFalse(MongooseExport.isExisting(SchmKit.parse(source).tables[1]))
    }

    func testMarkdownHasAHeadingAndACodeBlockPerSchema() throws {
        let source = "mongodb m { collection users { _id ObjectId [pk] }, collection orders { _id ObjectId [pk], user_id ObjectId [ref: > users], home Address }, embed Address { city String } }"
        let out = try XCTUnwrap(MongooseExport.markdown(SchmKit.parse(source)))
        XCTAssertEqual(out, """
        ## Address

        ```js
        export const addressSchema = new Schema({
          city: String,
        }, { _id: false });
        ```

        ## orders

        ```js
        export const ordersSchema = new Schema({
          user_id: { type: Schema.Types.ObjectId, ref: 'users' },
          home: addressSchema,
        }, { collection: 'orders' });
        ```

        """)
        XCTAssertNil(MongooseExport.markdown(SchmKit.parse(source), collections: ["m.users"]))
    }

    func testCollectionsToPickAreGroupedLikeTheDiagram() {
        let schema = SchmKit.parse("""
        mongodb m {
          collection users { _id ObjectId [pk] }
          collection orders { _id ObjectId [pk], n Int }
          collection carts { _id ObjectId [pk], n Int }
          collection logs { _id ObjectId [pk], n Int }
        }
        postgres p { table t { id int [pk] } }
        group fresh { m.carts, m.users }
        group changed { m.orders, m.carts }
        """)
        let sections = MongooseExport.sections(schema)
        XCTAssertEqual(sections.map(\.title), ["fresh", "changed", "m"])
        XCTAssertEqual(sections.map(\.collections), [["m.carts"], ["m.orders"], ["m.logs"]])
        XCTAssertEqual(MongooseExport.existing(schema), ["m.users"])
    }

    func testARefToAnotherDatabaseIsLeftOut() throws {
        let out = try XCTUnwrap(js("postgres p { table t { id int [pk] } }\nmongodb m { collection a { _id ObjectId [pk], t_id Int [ref: > p.t] } }"))
        XCTAssertTrue(out.contains("t_id: Number,"), out)
    }
}
