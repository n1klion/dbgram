import Foundation
import XCTest

@testable import SchmKit

/// Access to `Fixtures/`, a copy of schematic's examples and docs plus a corpus of broken inputs, with the
/// output of the Rust CLI for each file in `Fixtures/golden`. Regenerate with `scripts/sync-schematic.sh`.
enum Fixtures {
    static let root = Bundle.module.resourceURL!.appendingPathComponent("Fixtures")

    /// Fixture folders that hold `.schm` files and have goldens.
    static let folders = ["schematic", "docs", "broken"]

    static func names(_ folder: String) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? []
        return files.filter { $0.hasSuffix(".schm") }.sorted()
    }

    static func source(_ folder: String, _ name: String) throws -> String {
        // Not `String(contentsOf:)` with line-ending normalization: CRLF fixtures must reach the parser as is.
        try String(decoding: Data(contentsOf: root.appendingPathComponent(folder).appendingPathComponent(name)), as: UTF8.self)
    }

    static func golden(_ folder: String, _ name: String, _ kind: String) throws -> Any {
        let base = String(name.dropLast(".schm".count))
        let url = root.appendingPathComponent("golden/\(folder)/\(base).\(kind).json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    }
}

/// Path of the first difference between two JSON values, or nil when they are equal.
func firstJSONDifference(_ a: Any, _ b: Any, path: String = "$") -> String? {
    switch (a, b) {
    case let (a as [String: Any], b as [String: Any]):
        for key in Set(a.keys).union(b.keys).sorted() {
            guard let x = a[key] else { return "\(path).\(key) (missing in ours)" }
            guard let y = b[key] else { return "\(path).\(key) (missing in golden)" }
            if let d = firstJSONDifference(x, y, path: "\(path).\(key)") { return d }
        }
        return nil
    case let (a as [Any], b as [Any]):
        for i in 0..<min(a.count, b.count) {
            if let d = firstJSONDifference(a[i], b[i], path: "\(path)[\(i)]") { return d }
        }
        return a.count == b.count ? nil : "\(path) (length \(a.count) vs golden \(b.count))"
    default:
        return (a as? NSObject) == (b as? NSObject) ? nil : "\(path): \(a) vs golden \(b)"
    }
}

/// What `schematic check FILE --json` prints for one file, built from our diagnostics.
/// The Rust CLI emits `[{file, diagnostics}]`; the sync script runs it inside the fixture folder so `file` is the file name.
func checkOutput(file: String, _ schema: Schema) throws -> Any {
    let diags = try JSONSerialization.jsonObject(with: JSONEncoder().encode(schema.diagnostics))
    return [["file": file, "diagnostics": diags] as [String: Any]]
}

func modelJSON(_ schema: Schema) throws -> Any {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(schema))
}

final class ConformanceTests: XCTestCase {
    func testFixturesArePresent() {
        XCTAssertEqual(Fixtures.names("schematic").count, 3)
        XCTAssertGreaterThanOrEqual(Fixtures.names("docs").count, 8)
        XCTAssertGreaterThanOrEqual(Fixtures.names("broken").count, 30)
    }

    func testModelMatchesGolden() throws {
        for folder in Fixtures.folders {
            for name in Fixtures.names(folder) {
                let schema = parse(try Fixtures.source(folder, name))
                let diff = firstJSONDifference(try modelJSON(schema), try Fixtures.golden(folder, name, "model"))
                XCTAssertNil(diff, "model of \(folder)/\(name) differs at \(diff ?? "")")
            }
        }
    }

    func testCheckMatchesGolden() throws {
        for folder in Fixtures.folders {
            for name in Fixtures.names(folder) {
                let schema = parse(try Fixtures.source(folder, name))
                let diff = firstJSONDifference(
                    try checkOutput(file: name, schema), try Fixtures.golden(folder, name, "check"))
                XCTAssertNil(diff, "check output of \(folder)/\(name) differs at \(diff ?? "")")
            }
        }
    }

    func testDocBlocksHaveNoDiagnostics() throws {
        for name in Fixtures.names("docs") {
            let schema = parse(try Fixtures.source("docs", name))
            XCTAssertTrue(schema.diagnostics.isEmpty, "docs/\(name):\n\(renderDiags(schema))")
        }
    }

    func testExamplesHaveNoDiagnostics() throws {
        for name in Fixtures.names("schematic") {
            let schema = parse(try Fixtures.source("schematic", name))
            XCTAssertTrue(schema.diagnostics.isEmpty, "schematic/\(name):\n\(renderDiags(schema))")
        }
    }

    func testBrokenCorpusCoversEveryCode() throws {
        var seen = Set<String>()
        for name in Fixtures.names("broken") {
            seen.formUnion(codesOf(parse(try Fixtures.source("broken", name))))
        }
        let all: Set<String> = [
            "syntax", "unknown-statement", "not-supported", "duplicate", "unresolved", "ambiguous", "ref-mismatch",
            "missing-type", "unknown-type", "unknown-setting", "invalid-value", "engine",
        ]
        XCTAssertEqual(all.subtracting(seen), [], "codes without a broken fixture")
    }

    func testComparatorReportsPath() {
        let a: [String: Any] = ["tables": [["name": "a"], ["name": "b"]]]
        let b: [String: Any] = ["tables": [["name": "a"], ["name": "c"]]]
        XCTAssertEqual(firstJSONDifference(a, b), "$.tables[1].name: b vs golden c")
        XCTAssertNil(firstJSONDifference(a, a))
    }
}
