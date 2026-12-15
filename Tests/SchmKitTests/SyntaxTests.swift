import XCTest
@testable import SchmKit

final class SyntaxTests: XCTestCase {
    private func clean(_ src: String, file: StaticString = #filePath, line: UInt = #line) -> SyntaxTree {
        let t = parseSyntax(src)
        XCTAssertTrue(t.diagnostics.isEmpty, "unexpected diagnostics: \(t.diagnostics)", file: file, line: line)
        return t
    }

    private func names(_ segs: [Segment]) -> [String] {
        segs.map { s in
            switch s.kind {
            case .name(let text, _): text
            case .star: "*"
            case .columns(let c): "(" + c.map(\.name).joined(separator: ",") + ")"
            }
        }
    }

    func testTableWithColumns() throws {
        let t = clean("table users [color: #fff] {\n  id bigserial [pk]\n  email varchar(255) [unique, not null]\n}")
        XCTAssertEqual(t.stmts.count, 1)
        let s = t.stmts[0]
        XCTAssertTrue(s.terms[0].isKeyword("TABLE"))
        XCTAssertEqual(s.terms[1].asName, "users")
        let settings = try XCTUnwrap(s.settings)
        XCTAssertEqual(settings.items[0].key, "color")
        let body = try XCTUnwrap(s.body)
        XCTAssertEqual(body.stmts.count, 2)
        let email = body.stmts[1]
        guard case .call(_, let args) = email.terms[1].kind else { return XCTFail() }
        XCTAssertEqual(args.count, 1)
        let keys = try XCTUnwrap(email.settings).items.map(\.key)
        XCTAssertEqual(keys, ["unique", "not null"])
    }

    func testStatementSpansCoverTheirText() throws {
        let src = "table t {\n  a int\n}\nref: a.b > c.d"
        let t = clean(src)
        XCTAssertEqual(t.stmts[0].span.text(src), "table t {\n  a int\n}")
        XCTAssertEqual(try XCTUnwrap(t.stmts[0].body).stmts[0].span.text(src), "a int")
        XCTAssertEqual(t.stmts[1].span.text(src), "ref: a.b > c.d")
    }

    func testPathsStarsAndComposites() {
        let t = clean("ref: main.t.(a, b) > \"other db\".u.*")
        let terms = t.stmts[0].terms
        XCTAssertEqual(terms.count, 5)
        guard case .path(let left) = terms[2].kind else { return XCTFail() }
        XCTAssertEqual(names(left), ["main", "t", "(a,b)"])
        XCTAssertEqual(terms[3].kind, .op(.gt))
        guard case .path(let right) = terms[4].kind else { return XCTFail() }
        XCTAssertEqual(names(right), ["other db", "u", "*"])
    }

    func testNestedTypeCallsAndArrays() {
        let t = clean("a Map(String, Array(Nullable(UInt64)))\nb int[][] [not null]\nc Enum8('x' = 1, 'y' = -2)")
        guard case .call(_, let args) = t.stmts[0].terms[1].kind else { return XCTFail() }
        XCTAssertEqual(args.count, 2)
        guard case .call = args[1][0].kind else { return XCTFail() }
        XCTAssertEqual(t.stmts[1].terms.count, 4)
        XCTAssertEqual(t.stmts[1].terms[2].kind, .arraySuffix)
        guard case .call(_, let args2) = t.stmts[2].terms[1].kind else { return XCTFail() }
        XCTAssertEqual(args2[1].count, 3)
        XCTAssertEqual(args2[1][2].kind, .num("-2"))
    }

    func testMultiWordTypes() {
        let t = clean("created_at timestamp with time zone [not null]")
        XCTAssertEqual(t.stmts[0].terms.count, 5)
    }

    func testSettingsSpanLinesAndValues() throws {
        let t = clean("x int [\n  default: `now()`,\n  note: '''\n    multi\n    line\n  ''',\n  ref: > users.id\n]")
        let items = try XCTUnwrap(t.stmts[0].settings).items
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(try XCTUnwrap(items[0].value)[0].kind, .expr("now()"))
        XCTAssertEqual(try XCTUnwrap(items[1].value)[0].kind, .str("multi\nline"))
        let r = try XCTUnwrap(items[2].value)
        XCTAssertEqual(r[0].kind, .op(.gt))
        guard case .path(let p) = r[1].kind else { return XCTFail() }
        XCTAssertEqual(p.count, 2)
    }

    func testCommasSeparateStatementsInBodies() throws {
        let t = clean("enum s { a, b, c [note: 'x'] }\ngroup g { m.a, m.b }")
        XCTAssertEqual(try XCTUnwrap(t.stmts[0].body).stmts.count, 3)
        XCTAssertEqual(try XCTUnwrap(t.stmts[1].body).stmts.count, 2)
    }

    func testBodyOnTheNextLine() {
        let t = clean("table t\n{\n  a int\n}")
        XCTAssertNotNil(t.stmts[0].body)
    }

    func testTuplesInIndexBodies() throws {
        let t = clean("indexes {\n  (a, b desc) [unique]\n  `lower(email)`\n}")
        let body = try XCTUnwrap(t.stmts[0].body)
        guard case .tuple(let items) = body.stmts[0].terms[0].kind else { return XCTFail() }
        XCTAssertEqual(items[1].count, 2)
        guard case .expr = body.stmts[1].terms[0].kind else { return XCTFail() }
    }

    func testNestedBodies() throws {
        let t = clean("mongodb app {\n collection o {\n  shipping {\n   geo { lat double, lng double }\n  }\n }\n}")
        let coll = try XCTUnwrap(t.stmts[0].body).stmts[0]
        let shipping = try XCTUnwrap(coll.body).stmts[0]
        let geo = try XCTUnwrap(shipping.body).stmts[0]
        XCTAssertEqual(try XCTUnwrap(geo.body).stmts.count, 2)
    }

    func testRecoversFromABrokenLine() throws {
        let t = parseSyntax("table t {\n  a int [pk\n  b int\n}\ntable u {\n  c int ] junk\n  d int\n}")
        XCTAssertFalse(t.diagnostics.isEmpty)
        // Both tables still exist.
        XCTAssertEqual(t.stmts.count, 2)
        let u = try XCTUnwrap(t.stmts[1].body)
        XCTAssertTrue(u.stmts.contains { $0.terms.first?.asName == "d" })
    }

    func testStrayClosingBraceAndUnclosedBody() throws {
        let t = parseSyntax("}\ntable t {\n  a int\n")
        XCTAssertEqual(t.diagnostics.count, 2)
        XCTAssertEqual(t.stmts.count, 1)
        XCTAssertEqual(try XCTUnwrap(t.stmts[0].body).stmts.count, 1)
    }

    func testJunkAfterSettingsIsReported() {
        let t = parseSyntax("a int [pk] extra stuff\nb int")
        XCTAssertEqual(t.diagnostics.count, 1)
        XCTAssertEqual(t.stmts.count, 2)
    }

    func testEmptyInputAndOnlyComments() {
        XCTAssertTrue(clean("").stmts.isEmpty)
        XCTAssertTrue(clean("// nothing\n/* here */").stmts.isEmpty)
    }

    // MARK: Extra

    func testDiagnosticMessages() {
        XCTAssertEqual(parseSyntax("a [pk").diagnostics.map(\.message), ["unclosed `[`"])
        XCTAssertEqual(parseSyntax("a (b").diagnostics.map(\.message), ["unclosed `(`"])
        XCTAssertEqual(parseSyntax("t {").diagnostics.map(\.message), ["unclosed `{`"])
        XCTAssertEqual(parseSyntax("}").diagnostics.map(\.message), ["unexpected `}` without a matching `{`"])
        XCTAssertEqual(parseSyntax("a.").diagnostics.map(\.message), ["expected a name after `.`"])
        XCTAssertEqual(parseSyntax("a [pk] x").diagnostics.map(\.message), ["expected the end of the statement, found a name"])
    }

    func testNonAsciiSpansAndNames() throws {
        let src = "table ünï { é int }"
        let t = clean(src)
        XCTAssertEqual(t.stmts[0].terms[1].asName, "ünï")
        XCTAssertEqual(t.stmts[0].terms[1].span, Span(6, 11))
        XCTAssertEqual(try XCTUnwrap(t.stmts[0].body).stmts[0].span.text(src), "é int")
    }

    func testOpAsString() {
        XCTAssertEqual([Op.gt, .lt, .minus, .ltGt, .eq].map(\.asString), [">", "<", "-", "<>", "="])
    }

    func testQuotedNamesAreNotKeywords() {
        let t = clean("\"table\" t")
        XCTAssertNil(t.stmts[0].terms[0].asKeyword)
        XCTAssertEqual(t.stmts[0].terms[0].asName, "table")
        XCTAssertFalse(t.stmts[0].terms[0].isKeyword("table"))
    }

    func testLineIndexWithNonAscii() {
        let idx = LineIndex("ünï\nx é y")
        XCTAssertEqual(idx.lineCol(0).line, 1)
        XCTAssertEqual(idx.lineCol(0).col, 1)
        XCTAssertEqual(idx.lineCol(3).col, 3) // before the `ï`
        let l = idx.lineCol(7) // start of line 2 is byte 6 ("ünï" = 5 bytes + \n)
        XCTAssertEqual(l.line, 2)
        XCTAssertEqual(l.col, 2)
        XCTAssertEqual(idx.lineCol(11).col, 5) // after `é` (2 bytes)
    }

    func testFinishDiagnosticsSortsByPosition() {
        var diags: [Diagnostic] = [
            .error("b", Span(6, 7), "later"),
            .warning("a", Span(0, 1), "first"),
            .error("c", Span(6, 7), "same position, kept after"),
        ]
        finishDiagnostics("ab\ncdef", &diags)
        XCTAssertEqual(diags.map(\.code), ["a", "b", "c"])
        XCTAssertEqual(diags[0].line, 1)
        XCTAssertEqual(diags[1].line, 2)
        XCTAssertEqual(diags[1].col, 4)
        XCTAssertEqual(diags[0].description, "1:1: warning[a]: first")
    }
}
