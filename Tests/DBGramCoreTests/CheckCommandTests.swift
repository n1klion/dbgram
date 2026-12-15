import XCTest

@testable import DBGramCore
import SchmKit

/// `dbgram check` against the output of the Rust CLI stored with SchmKit's fixtures.
final class CheckCommandTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("SchmKitTests/Fixtures")

    func files(_ folder: String) -> [String] {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: Self.fixtures.appendingPathComponent(folder).path)) ?? []
        return all.filter { $0.hasSuffix(".schm") }.sorted()
    }

    func read(_ folder: String, _ name: String) throws -> String {
        String(decoding: try Data(contentsOf: Self.fixtures.appendingPathComponent("\(folder)/\(name)")), as: UTF8.self)
    }

    func testJSONMatchesGoldenByteForByte() throws {
        var count = 0
        for folder in ["schematic", "docs", "broken"] {
            for name in files(folder) {
                let source = try read(folder, name)
                let golden = try String(contentsOf: Self.fixtures.appendingPathComponent("golden/\(folder)/\(name.dropLast(5)).check.json"), encoding: .utf8)
                let out = CheckCommand.run(CheckArguments(files: [name], json: true, strict: false), read: { _ in source })
                XCTAssertEqual(out.stdout, golden, "\(folder)/\(name)")
                count += 1
            }
        }
        XCTAssertGreaterThan(count, 40)
    }

    func testTextIsOneLinePerDiagnosticAndNothingElse() throws {
        for name in files("broken") {
            let source = try read("broken", name)
            let schema = SchmKit.parse(source)
            let out = CheckCommand.run(CheckArguments(files: ["x/\(name)"], json: false, strict: false), read: { _ in source })
            let expected = schema.diagnostics.map { "x/\(name):\($0.line):\($0.col): \($0.severity.rawValue)[\($0.code)]: \($0.message)\n" }.joined()
            XCTAssertEqual(out.stdout, expected, name)
            XCTAssertEqual(out.stderr, "")
        }
    }

    func testExitCodes() throws {
        let clean = "postgres d { table t { id int } }"
        let broken = "table ("
        func run(_ src: String, strict: Bool = false) -> Int32 {
            CheckCommand.run(CheckArguments(files: ["f"], json: false, strict: strict), read: { _ in src }).status
        }
        XCTAssertEqual(run(clean), 0)
        XCTAssertEqual(run(broken), 1)
        XCTAssertEqual(run(broken, strict: true), 1)
        // A schema that only warns: 0, but 1 with --strict.
        let warnSource = try warningSource()
        XCTAssertEqual(run(warnSource), 0)
        XCTAssertEqual(run(warnSource, strict: true), 1)
    }

    /// Finds a fixture whose only diagnostics are warnings.
    private func warningSource() throws -> String {
        for folder in ["schematic", "docs", "broken"] {
            for name in files(folder) {
                let source = try read(folder, name)
                let d = SchmKit.parse(source).diagnostics
                if !d.isEmpty, d.allSatisfy({ $0.severity == .warning }) { return source }
            }
        }
        XCTFail("no fixture with only warnings")
        return ""
    }

    func testSeveralFilesAndUnreadable() throws {
        let sources = ["ok.schm": "postgres d { table t { id int } }", "bad.schm": "table ("]
        let both = CheckCommand.run(CheckArguments(files: ["ok.schm", "bad.schm"], json: true, strict: false), read: { sources[$0]! })
        XCTAssertEqual(both.status, 1)
        let parsed = try JSONSerialization.jsonObject(with: Data(both.stdout.utf8)) as? [[String: Any]]
        XCTAssertEqual(parsed?.map { $0["file"] as? String }, ["ok.schm", "bad.schm"])
        XCTAssertEqual((parsed?[0]["diagnostics"] as? [Any])?.count, 0)

        let missing = CheckCommand.run(CheckArguments(files: ["ok.schm", "nope.schm"], json: false, strict: false),
                                       read: { if let s = sources[$0] { return s } else { throw CLIError("no such file", status: 2) } })
        XCTAssertEqual(missing.status, 2)
        XCTAssertEqual(missing.stderr, "dbgram: nope.schm: no such file\n")
    }

    func testJSONEscapingAndEmpty() {
        XCTAssertEqual(CheckCommand.quote("a\"b\\c\n\t\u{01}é/"), "\"a\\\"b\\\\c\\n\\t\\u0001é/\"")
        XCTAssertEqual(CheckCommand.json([]), "[]")
    }
}
