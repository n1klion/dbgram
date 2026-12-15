// Port of schematic-core `syntax.rs`: the generic syntax tree.
// It knows no keywords: every statement is `terms [settings] {body}`.
// Lowering (`lower.rs`) gives the statements their meaning.

public struct SyntaxTree: Equatable, Sendable {
    public var stmts: [Stmt]
    public var comments: [Span]
    public var diagnostics: [Diagnostic]
}

public struct Stmt: Equatable, Sendable {
    public var terms: [Term]
    public var settings: Settings?
    public var body: Body?
    public var span: Span
}

public struct Body: Equatable, Sendable {
    public var stmts: [Stmt]
    /// From `{` to `}` inclusive.
    public var span: Span
}

public struct Settings: Equatable, Sendable {
    public var items: [Setting]
    public var span: Span
}

public struct Setting: Equatable, Sendable {
    /// The key words joined by single spaces, as written: `not null`, `default`, `on delete`.
    public var key: String
    public var keySpan: Span
    /// The terms after `:`, if any.
    public var value: [Term]?
    public var span: Span
}

public enum Op: Equatable, Sendable {
    case gt
    case lt
    case minus
    case ltGt
    case eq

    public var asString: String {
        switch self {
        case .gt: ">"
        case .lt: "<"
        case .minus: "-"
        case .ltGt: "<>"
        case .eq: "="
        }
    }
}

public struct Term: Equatable, Sendable {
    public var kind: TermKind
    public var span: Span
}

public enum TermKind: Equatable, Sendable {
    /// `name`, `"quoted"`, `a.b.c`, `db.*`, `t.(x, y)`.
    case path([Segment])
    /// A path directly followed by `(...)`: `varchar(255)`, `Nullable(String)`.
    case call(name: [Segment], args: [[Term]])
    /// `(a, b desc)` not attached to a name.
    case tuple([[Term]])
    /// The unquoted value.
    case str(String)
    case num(String)
    /// The text between the backticks.
    case expr(String)
    case color(String)
    case op(Op)
    case colon
    /// `[]` after a type.
    case arraySuffix
}

public struct Segment: Equatable, Sendable {
    public var kind: SegmentKind
    public var span: Span

    public var name: String? {
        if case .name(let text, _) = kind { return text }
        return nil
    }
}

/// A column name inside `t.(a, b)`.
public struct ColumnName: Equatable, Sendable {
    public var name: String
    public var span: Span
}

public enum SegmentKind: Equatable, Sendable {
    case name(text: String, quoted: Bool)
    case star
    /// `(a, b)` at the end of a path: several columns.
    case columns([ColumnName])
}

extension Term {
    /// The single name of a one-segment path.
    public var asName: String? {
        if case .path(let segs) = kind, segs.count == 1 { return segs[0].name }
        return nil
    }

    /// The name, for keyword comparisons; quoted names never count as keywords.
    public var asKeyword: String? {
        if case .path(let segs) = kind, segs.count == 1, case .name(let text, false) = segs[0].kind {
            return text
        }
        return nil
    }

    public func isKeyword(_ kw: String) -> Bool {
        guard let k = asKeyword else { return false }
        return asciiCaseInsensitiveEqual(k, kw)
    }
}

private func asciiCaseInsensitiveEqual(_ a: String, _ b: String) -> Bool {
    var ai = a.utf8.makeIterator()
    var bi = b.utf8.makeIterator()
    func lower(_ c: UInt8) -> UInt8 { c >= 0x41 && c <= 0x5A ? c + 32 : c }
    while true {
        switch (ai.next(), bi.next()) {
        case (nil, nil): return true
        case (let x?, let y?): if lower(x) != lower(y) { return false }
        default: return false
        }
    }
}

public func parseSyntax(_ src: String) -> SyntaxTree {
    let bytes = Array(src.utf8)
    let lexed = lex(bytes: bytes)
    var p = Parser(src: bytes, toks: lexed.tokens, diags: lexed.diagnostics)
    let stmts = p.stmts(inBody: false)
    return SyntaxTree(stmts: stmts, comments: lexed.comments, diagnostics: p.diags)
}

/// Where a list of terms stops.
private enum Ctx {
    /// A statement: stops at a line break, `,`, `[`, `{`, `}`.
    case stmt
    /// Inside `[...]` or `(...)`: line breaks are skipped, stops at `,` and the closing bracket.
    case inner
}

private struct Parser {
    let src: [UInt8]
    let toks: [Token]
    var pos = 0
    var diags: [Diagnostic]

    init(src: [UInt8], toks: [Token], diags: [Diagnostic]) {
        self.src = src
        self.toks = toks
        self.diags = diags
    }

    @inline(__always)
    var kind: TokenKind { toks[pos].kind }

    @inline(__always)
    func kind(at ahead: Int) -> TokenKind {
        let i = pos + ahead
        return i < toks.count ? toks[i].kind : .eof
    }

    @inline(__always)
    var span: Span { toks[pos].span }

    func prevEnd() -> Span {
        let end = pos == 0 ? 0 : toks[pos - 1].span.end
        return Span(start: end, end: end)
    }

    mutating func bump() -> Token {
        let t = toks[pos]
        if t.kind != .eof { pos += 1 }
        return t
    }

    func text(_ span: Span) -> String {
        String(decoding: src[span.range], as: UTF8.self)
    }

    mutating func error(_ span: Span, _ message: String) {
        diags.append(.error("syntax", span, message))
    }

    mutating func unexpected(_ what: String) {
        let t = toks[pos]
        // The lexer already reported invalid characters.
        if t.kind != .error {
            error(t.span, "expected \(what), found \(t.kind.describe)")
        }
    }

    mutating func skipNewlines() {
        while kind == .newline { pos += 1 }
    }

    /// Skips to the end of the current statement without consuming `}`; nested brackets are skipped whole.
    mutating func recover() {
        var depth = 0
        while true {
            switch kind {
            case .eof:
                return
            case .newline, .comma, .rBrace:
                if depth == 0 { return }
            case .lBracket, .lParen:
                depth += 1
            case .rBracket, .rParen:
                depth = max(0, depth - 1)
            case .lBrace:
                if depth == 0 {
                    // Skip a whole stray body so its contents don't become statements of the parent.
                    _ = body()
                    continue
                }
            default:
                break
            }
            pos += 1
        }
    }

    mutating func stmts(inBody: Bool) -> [Stmt] {
        var out: [Stmt] = []
        loop: while true {
            switch kind {
            case .newline, .comma:
                pos += 1
            case .eof:
                break loop
            case .rBrace where inBody:
                break loop
            case .rBrace:
                error(span, "unexpected `}` without a matching `{`")
                pos += 1
            default:
                let before = pos
                if let stmt = stmt() {
                    out.append(stmt)
                }
                if pos == before {
                    // No progress: drop the token so we never loop forever.
                    unexpected("a statement")
                    pos += 1
                }
            }
        }
        return out
    }

    mutating func stmt() -> Stmt? {
        let start = span
        let terms = self.terms(.stmt)
        let settings: Settings? = kind == .lBracket ? self.settings() : nil
        // A body may start on the next line: `table users\n{`.
        var look = 0
        while kind(at: look) == .newline { look += 1 }
        var body: Body?
        if kind(at: look) == .lBrace && (!terms.isEmpty || settings != nil) {
            pos += look
            body = self.body()
        }
        if terms.isEmpty && settings == nil && body == nil {
            return nil
        }
        let end = prevEnd()
        if body == nil {
            switch kind {
            case .newline, .comma, .rBrace, .eof:
                break
            default:
                unexpected("the end of the statement")
                recover()
            }
        }
        return Stmt(terms: terms, settings: settings, body: body, span: start.to(end))
    }

    mutating func body() -> Body {
        let open = bump().span
        let stmts = self.stmts(inBody: true)
        let span: Span
        if kind == .rBrace {
            span = open.to(bump().span)
        } else {
            error(open, "unclosed `{`")
            span = open.to(prevEnd())
        }
        return Body(stmts: stmts, span: span)
    }

    mutating func settings() -> Settings {
        let open = bump().span
        var items: [Setting] = []
        while true {
            skipNewlines()
            switch kind {
            case .rBracket:
                let close = bump().span
                return Settings(items: items, span: open.to(close))
            case .lBrace, .rBrace, .eof:
                error(open, "unclosed `[`")
                return Settings(items: items, span: open.to(prevEnd()))
            case .comma:
                error(span, "empty setting")
                pos += 1
                continue
            default:
                break
            }
            if let s = setting() {
                items.append(s)
            } else {
                skipSetting()
            }
            skipNewlines()
            switch kind {
            case .comma:
                pos += 1
            case .rBracket, .lBrace, .rBrace, .eof:
                break
            default:
                unexpected("`,` or `]`")
                skipSetting()
            }
        }
    }

    mutating func skipSetting() {
        var depth = 0
        while true {
            switch kind {
            case .eof, .lBrace, .rBrace:
                return
            case .comma, .rBracket:
                if depth == 0 { return }
                if kind == .rBracket { depth = max(0, depth - 1) }
            case .lParen, .lBracket:
                depth += 1
            case .rParen:
                depth = max(0, depth - 1)
            default:
                break
            }
            pos += 1
        }
    }

    mutating func setting() -> Setting? {
        if kind != .ident {
            unexpected("a setting name")
            return nil
        }
        let first = span
        var words: [String] = []
        // The words of a key stay on one line: `not null`, `on delete`.
        while kind == .ident {
            let s = bump().span
            words.append(text(s))
        }
        let keySpan = first.to(toks[pos - 1].span)
        let key = words.joined(separator: " ")
        if kind != .colon {
            return Setting(key: key, keySpan: keySpan, value: nil, span: keySpan)
        }
        pos += 1
        let value = terms(.inner)
        if value.isEmpty {
            unexpected("a value")
        }
        let span = keySpan.to(prevEnd())
        return Setting(key: key, keySpan: keySpan, value: value, span: span)
    }

    mutating func terms(_ ctx: Ctx) -> [Term] {
        var out: [Term] = []
        loop: while true {
            if ctx == .inner { skipNewlines() }
            let span = self.span
            let kind: TermKind
            switch self.kind {
            case .ident, .quotedIdent, .star:
                let (segs, span) = path()
                if self.kind == .lParen {
                    let (args, argsSpan) = group()
                    out.append(Term(kind: .call(name: segs, args: args), span: span.to(argsSpan)))
                } else {
                    out.append(Term(kind: .path(segs), span: span))
                }
                continue loop
            case .lParen:
                let (items, span) = group()
                out.append(Term(kind: .tuple(items), span: span))
                continue loop
            case .lBracket where self.kind(at: 1) == .rBracket:
                pos += 2
                out.append(Term(kind: .arraySuffix, span: span.to(prevEnd())))
                continue loop
            case .string:
                kind = .str(unquote(bytes: src[span.range]))
            case .number:
                kind = .num(text(span))
            case .expr:
                var inner = src[span.range]
                if inner.first == UInt8(ascii: "`") { inner = inner.dropFirst() }
                if inner.last == UInt8(ascii: "`") { inner = inner.dropLast() }
                kind = .expr(String(decoding: inner, as: UTF8.self))
            case .color:
                kind = .color(text(span))
            case .gt: kind = .op(.gt)
            case .lt: kind = .op(.lt)
            case .minus: kind = .op(.minus)
            case .ltGt: kind = .op(.ltGt)
            case .eq: kind = .op(.eq)
            case .colon: kind = .colon
            case .dot:
                error(span, "unexpected `.`")
                pos += 1
                continue loop
            case .error:
                pos += 1
                continue loop
            default:
                break loop
            }
            pos += 1
            out.append(Term(kind: kind, span: span))
        }
        return out
    }

    /// `a.b."c".*` or `t.(x, y)`; the current token is a name or `*`.
    mutating func path() -> ([Segment], Span) {
        var segs = [segment()]
        loop: while kind == .dot {
            let dot = bump().span
            switch kind {
            case .ident, .quotedIdent, .star:
                segs.append(segment())
            case .lParen:
                let open = span
                let (items, span) = group()
                var cols: [ColumnName] = []
                for item in items {
                    if item.count == 1, let name = item[0].asName {
                        cols.append(ColumnName(name: name, span: item[0].span))
                    } else {
                        let s = item.first?.span ?? open
                        error(s, "expected a column name")
                    }
                }
                segs.append(Segment(kind: .columns(cols), span: span))
                break loop
            default:
                error(dot, "expected a name after `.`")
                break loop
            }
        }
        let span = segs[0].span.to(segs[segs.count - 1].span)
        return (segs, span)
    }

    mutating func segment() -> Segment {
        let t = bump()
        let kind: SegmentKind
        switch t.kind {
        case .star: kind = .star
        case .quotedIdent: kind = .name(text: unquote(bytes: src[t.span.range]), quoted: true)
        default: kind = .name(text: text(t.span), quoted: false)
        }
        return Segment(kind: kind, span: t.span)
    }

    /// `( terms, terms, ... )`; the current token is `(`.
    mutating func group() -> ([[Term]], Span) {
        let open = bump().span
        var items: [[Term]] = []
        while true {
            skipNewlines()
            switch kind {
            case .rParen:
                let close = bump().span
                return (items, open.to(close))
            case .eof, .lBrace, .rBrace, .rBracket:
                error(open, "unclosed `(`")
                return (items, open.to(prevEnd()))
            default:
                break
            }
            let before = pos
            let item = terms(.inner)
            if !item.isEmpty { items.append(item) }
            skipNewlines()
            switch kind {
            case .comma:
                pos += 1
            case .rParen, .eof, .lBrace, .rBrace, .rBracket:
                break
            default:
                unexpected("`,` or `)`")
                if pos == before || kind == .lBracket {
                    pos += 1
                }
            }
        }
    }
}
