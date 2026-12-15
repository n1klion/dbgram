import XCTest

@testable import SchmKit

/// Helpers shared by the resolve and check tests.
extension XCTestCase {
    func cleanParse(_ src: String, file: StaticString = #filePath, line: UInt = #line) -> Schema {
        let s = parse(src)
        XCTAssertTrue(s.diagnostics.isEmpty, "unexpected diagnostics:\n\(renderDiags(s))", file: file, line: line)
        return s
    }

    func renderDiags(_ s: Schema) -> String {
        s.diagnostics.map(\.description).joined(separator: "\n")
    }

    func codesOf(_ s: Schema) -> [String] { s.diagnostics.map(\.code) }

    func tableOf(_ s: Schema, _ id: String, file: StaticString = #filePath, line: UInt = #line) -> Table {
        guard let t = s.table(id) else {
            XCTFail("no table \(id)", file: file, line: line)
            return s.tables[0]
        }
        return t
    }

    func colOf(_ t: Table, _ name: String, file: StaticString = #filePath, line: UInt = #line) -> Column {
        guard let i = t.column(name) else {
            XCTFail("no column \(name) in \(t.id)", file: file, line: line)
            return t.columns[0]
        }
        return t.columns[i]
    }

    func refBetween(_ s: Schema, _ from: String, _ to: String, file: StaticString = #filePath, line: UInt = #line) -> Ref {
        guard let r = s.refs.first(where: { s.tables[$0.from.table].id == from && s.tables[$0.to.table].id == to }) else {
            XCTFail("no ref \(from) -> \(to)", file: file, line: line)
            return s.refs[0]
        }
        return r
    }

    /// Source of a vendored schematic example (`Fixtures/schematic`), see `scripts/sync-schematic.sh`.
    func exampleSource(_ name: String) throws -> String {
        try Fixtures.source("schematic", name)
    }
}
