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

    func testARefToAnotherDatabaseIsLeftOut() throws {
        let out = try XCTUnwrap(js("postgres p { table t { id int [pk] } }\nmongodb m { collection a { _id ObjectId [pk], t_id Int [ref: > p.t] } }"))
        XCTAssertTrue(out.contains("t_id: Number,"), out)
    }
}
