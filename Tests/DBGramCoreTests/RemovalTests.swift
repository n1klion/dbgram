import DBGramCore
import SchmKit
import XCTest

final class RemovalTests: XCTestCase {
    private let schema = SchmKit.parse("""
    mongodb m {
      collection users { _id ObjectId [pk] }
      collection orders {
        _id ObjectId [pk]
        user_id ObjectId [ref: > users]
        title object { en String, es String }
      }
      collection empty { }
    }
    """)

    func testCountsTheFieldsAndRelationshipsThatGo() {
        let loss = schema.removalLoss(of: ["m.orders"])
        XCTAssertEqual(loss.fields, 4)
        XCTAssertEqual(loss.refs, 1)
        XCTAssertFalse(loss.isNothing)
    }

    func testAnIDAloneIsNothingToLoseUnlessSomethingPointsAtIt() {
        XCTAssertTrue(schema.removalLoss(of: ["m.empty"]).isNothing)
        let users = schema.removalLoss(of: ["m.users", "m.empty"])
        XCTAssertEqual(users.fields, 0)
        XCTAssertEqual(users.refs, 1)
        XCTAssertFalse(users.isNothing)
    }
}
