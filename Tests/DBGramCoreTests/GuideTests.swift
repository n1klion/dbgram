import Foundation
import SchmKit
import XCTest

/// `docs/writing-schemas.md` is printed by `dbgram guide` and followed by AI agents, so its examples must be right:
/// every ```schm block parses without diagnostics, and every ```schm-invalid CODE block produces exactly CODE
/// (and the `Message: ` line under it is what `dbgram check` prints).
final class GuideTests: XCTestCase {
    struct Block {
        var info: String
        var text: String
        var line: Int
        var after: String?  // first non-empty line after the closing fence
    }

    private let guideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../docs/writing-schemas.md").standardized

    private func blocks() throws -> [Block] {
        let lines = try String(contentsOf: guideURL, encoding: .utf8).components(separatedBy: "\n")
        var result: [Block] = []
        var current: Block?
        for (i, line) in lines.enumerated() {
            if var b = current {
                if line.hasPrefix("```") {
                    b.after = lines.dropFirst(i + 1).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    result.append(b)
                    current = nil
                } else {
                    b.text += line + "\n"
                    current = b
                }
            } else if line.hasPrefix("```") {
                current = Block(info: String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces), text: "", line: i + 1, after: nil)
            }
        }
        XCTAssertNil(current, "unclosed code fence")
        return result
    }

    func testSchmBlocksAreValid() throws {
        let valid = try blocks().filter { $0.info == "schm" }
        XCTAssertGreaterThan(valid.count, 10)
        for b in valid {
            let s = SchmKit.parse(b.text)
            XCTAssertTrue(s.diagnostics.isEmpty, "docs/writing-schemas.md:\(b.line): unexpected diagnostics:\n\(s.diagnostics.map(\.description).joined(separator: "\n"))")
        }
    }

    func testInvalidBlocksProduceTheDocumentedCode() throws {
        let invalid = try blocks().filter { $0.info.hasPrefix("schm-invalid") }
        let codes = invalid.map { String($0.info.dropFirst("schm-invalid".count)).trimmingCharacters(in: .whitespaces) }
        // Every diagnostic code of the language has an example.
        let all = ["syntax", "unknown-statement", "not-supported", "duplicate", "unresolved", "ambiguous", "ref-mismatch",
                   "missing-type", "unknown-type", "unknown-setting", "invalid-value", "engine"]
        XCTAssertEqual(Set(codes), Set(all), "every diagnostic code needs one schm-invalid example")
        for (b, code) in zip(invalid, codes) {
            let s = SchmKit.parse(b.text)
            XCTAssertFalse(s.diagnostics.isEmpty, "docs/writing-schemas.md:\(b.line): no diagnostics")
            XCTAssertEqual(Set(s.diagnostics.map(\.code)), [code], "docs/writing-schemas.md:\(b.line):\n\(s.diagnostics.map(\.description).joined(separator: "\n"))")
            // `Message: `line:col: severity[code]: text``
            guard let after = b.after, after.hasPrefix("Message: `"), after.hasSuffix("`") else {
                XCTFail("docs/writing-schemas.md:\(b.line): expected a `Message: ` line after the block")
                continue
            }
            let documented = String(after.dropFirst("Message: `".count).dropLast())
            XCTAssertTrue(s.diagnostics.map(\.description).contains(documented), "docs/writing-schemas.md:\(b.line): documented message `\(documented)` not in:\n\(s.diagnostics.map(\.description).joined(separator: "\n"))")
        }
    }

    func testGuideHasNoPositionsOrStalePlaceholder() throws {
        let text = try String(contentsOf: guideURL, encoding: .utf8)
        XCTAssertFalse(text.contains("placeholder"))
        XCTAssertTrue(text.contains("dbgram check"))
    }
}
