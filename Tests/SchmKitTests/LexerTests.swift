import XCTest
@testable import SchmKit

final class LexerTests: XCTestCase {
    private func kinds(_ src: String) -> [TokenKind] {
        lex(src).tokens.map(\.kind)
    }

    private func texts(_ src: String) -> [String] {
        lex(src).tokens.filter { $0.kind != .eof }.map { $0.span.text(src) }
    }

    func testColumnLine() {
        let src = "id varchar(255) [pk, default: -1]"
        XCTAssertEqual(
            kinds(src),
            [.ident, .ident, .lParen, .number, .rParen, .lBracket, .ident, .comma, .ident, .colon, .number, .rBracket, .eof]
        )
        XCTAssertEqual(texts(src)[10], "-1")
    }

    func testMinusIsAnOperatorBetweenNames() {
        XCTAssertEqual(kinds("a.id - b.id"), [.ident, .dot, .ident, .minus, .ident, .dot, .ident, .eof])
        XCTAssertEqual(kinds("a.id -1"), [.ident, .dot, .ident, .minus, .number, .eof])
    }

    func testOperators() {
        XCTAssertEqual(kinds("> < <> - = * ."), [.gt, .lt, .ltGt, .minus, .eq, .star, .dot, .eof])
    }

    func testNumbersAndIdentifiers() {
        XCTAssertEqual(kinds("42 3.14 2fa_enabled _id ünïcode"), [.number, .number, .ident, .ident, .ident, .eof])
        XCTAssertEqual(texts("t.1x a.b"), ["t", ".", "1x", "a", ".", "b"])
    }

    func testStringsQuotesAndExpressions() {
        let src = "'it\\'s' \"order items\" `now()` '''multi\nline''' #3b82f6"
        XCTAssertEqual(kinds(src), [.string, .quotedIdent, .expr, .string, .color, .eof])
        XCTAssertTrue(lex(src).diagnostics.isEmpty)
    }

    func testCommentsAreSkippedAndKept() {
        let src = "a // one\n/* two\n */ b"
        let lexed = lex(src)
        XCTAssertEqual(lexed.tokens.map(\.kind), [.ident, .newline, .ident, .eof])
        XCTAssertEqual(lexed.comments.count, 2)
        XCTAssertEqual(lexed.comments[0].text(src), "// one")
    }

    func testSemicolonIsALineBreak() {
        XCTAssertEqual(kinds("a; b"), [.ident, .newline, .ident, .eof])
    }

    func testErrorsDoNotStopLexing() {
        let lexed = lex("a 'open\nb #zz ? c")
        XCTAssertEqual(lexed.tokens.map(\.kind), [.ident, .string, .newline, .ident, .error, .error, .ident, .eof])
        XCTAssertEqual(lexed.diagnostics.count, 3)
        XCTAssertTrue(lexed.diagnostics.allSatisfy { $0.code == "syntax" })
    }

    func testUnclosedBlockCommentAndTripleString() {
        XCTAssertEqual(lex("/* never").diagnostics.count, 1)
        XCTAssertEqual(lex("'''never").diagnostics.count, 1)
    }

    func testUnquoteSingleAndEscapes() {
        XCTAssertEqual(unquote("'it\\'s\\n'"), "it's\n")
        XCTAssertEqual(unquote("\"a \\\"b\\\"\""), "a \"b\"")
        XCTAssertEqual(unquote("''"), "")
    }

    func testUnquoteTripleDedents() {
        let raw = "'''\n    SELECT *\n      FROM t\n    '''"
        XCTAssertEqual(unquote(raw), "SELECT *\n  FROM t")
        XCTAssertEqual(unquote("'''one line'''"), "one line")
    }

    // MARK: Extra

    func testSpansAreByteOffsets() {
        let toks = lex("ünïcode x").tokens
        XCTAssertEqual(toks[0].span, Span(0, 9))
        XCTAssertEqual(toks[1].span.start, 10)
        XCTAssertEqual(toks[1].span.text("ünïcode x"), "x")
        XCTAssertEqual(toks[2].kind, .eof)
        XCTAssertEqual(toks[2].span, Span(10 + 1, 10 + 1))
    }

    func testErrorMessagesMatchRust() {
        XCTAssertEqual(lex("?").diagnostics[0].message, "unexpected character `?`")
        XCTAssertEqual(lex("\\").diagnostics[0].message, "unexpected character `\\\\`")
        XCTAssertEqual(lex("\u{1}").diagnostics[0].message, "unexpected character `\\u{1}`")
        XCTAssertEqual(lex("#zz").diagnostics[0].message, "a color is `#` followed by 3, 4, 6 or 8 hex digits")
        XCTAssertEqual(lex("\"x").diagnostics[0].message, "unclosed quoted name")
        XCTAssertEqual(lex("`x").diagnostics[0].message, "unclosed `` ` `` expression")
        XCTAssertEqual(lex("'x").diagnostics[0].message, "unclosed string")
        XCTAssertEqual(lex("'''x").diagnostics[0].message, "unclosed `'''` string")
        XCTAssertEqual(lex("/* x").diagnostics[0].message, "unclosed `/*` comment")
    }

    func testUnquoteNonAsciiAndCrlf() {
        XCTAssertEqual(unquote("'ünï\\ñ'"), "ünïñ")
        XCTAssertEqual(unquote("'''\r\n  a\r\n   b\r\n  '''"), "a\n b")
        XCTAssertEqual(unquote("'a\\"), "a\\")
    }
}
