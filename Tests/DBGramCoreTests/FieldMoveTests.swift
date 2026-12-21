import SchmKit
import XCTest

@testable import DBGramCore

final class FieldMoveTests: XCTestCase {
    private let src = "mongodb m { collection a { _id ObjectId [pk], x Int, o { p Int, q { r Int } }, y Int } }"
    private let heights = [CGFloat](repeating: 10, count: 7)

    private func move(_ row: Int, closed: Set<String> = []) throws -> FieldMove? {
        let m = try XCTUnwrap(DiagramModel(file: SchmKit.parse(src), source: src, nested: true, closed: closed)), a = try XCTUnwrap(m.table(id: "m.a"))
        return m.fieldMove(ofRow: row, in: a)
    }

    func testAnObjectMovesWithItsFields() throws {
        // _id, x, o, p, q, r, y
        XCTAssertNil(try move(0))
        let o = try XCTUnwrap(move(2))
        XCTAssertEqual(o.blocks, [1..<2, 2..<6, 6..<7])
        XCTAssertEqual(o.limits(heights: heights), -10...10)
        XCTAssertEqual([-10, -6, -4, 0, 4, 6, 10].map { o.place(movedBy: $0, heights: heights) }, [0, 0, 1, 1, 1, 2, 2])
        XCTAssertEqual([0, 1, 2].map(o.next(at:)), ["x", "y", nil])
        XCTAssertEqual((0..<7).map { o.offset(ofRow: $0, at: 0, movedBy: -8, heights: heights) }, [0, 40, -8, -8, -8, -8, 0])
        XCTAssertEqual((0..<7).map { o.offset(ofRow: $0, at: 2, movedBy: 8, heights: heights) }, [0, 0, 8, 8, 8, 8, -40])
    }

    func testAFieldPassesAnOpenObjectAsAWhole() throws {
        let x = try XCTUnwrap(move(1))
        XCTAssertEqual(x.limits(heights: heights), 0...50)
        XCTAssertEqual([0, 15, 25, 41, 46].map { x.place(movedBy: $0, heights: heights) }, [0, 0, 1, 1, 2])
        XCTAssertEqual((0..<7).map { x.offset(ofRow: $0, at: 1, movedBy: 25, heights: heights) }, [0, 25, -10, -10, -10, -10, 0])
        XCTAssertEqual(try move(1, closed: ["m.a.o"])?.blocks, [1..<2, 2..<3, 3..<4])
    }

    func testFieldsOfAnObjectStayInIt() throws {
        let q = try XCTUnwrap(move(4))
        XCTAssertEqual(q.blocks, [3..<4, 4..<6])
        XCTAssertEqual(q.limits(heights: heights), -10...0)
        XCTAssertEqual(q.next(at: 0), "p")
        XCTAssertEqual(try move(5)?.limits(heights: heights), 0...0)
    }
}
