// Port of schematic-core `lexer.rs`: turns source text into tokens.
// Never fails: problems become diagnostics and lexing goes on.

public enum TokenKind: Sendable, Hashable {
    case ident
    /// `"any name"`
    case quotedIdent
    /// `'text'` or `'''text'''`
    case string
    case number
    /// `` `expression` ``
    case expr
    /// `#3b82f6`
    case color
    case lBrace
    case rBrace
    case lBracket
    case rBracket
    case lParen
    case rParen
    case comma
    case colon
    case dot
    case star
    case gt
    case lt
    case minus
    case ltGt
    case eq
    /// A line break or `;`.
    case newline
    /// Something that could not be lexed (already reported).
    case error
    case eof

    public var describe: String {
        switch self {
        case .ident: "a name"
        case .quotedIdent: "a quoted name"
        case .string: "a string"
        case .number: "a number"
        case .expr: "an expression"
        case .color: "a color"
        case .lBrace: "`{`"
        case .rBrace: "`}`"
        case .lBracket: "`[`"
        case .rBracket: "`]`"
        case .lParen: "`(`"
        case .rParen: "`)`"
        case .comma: "`,`"
        case .colon: "`:`"
        case .dot: "`.`"
        case .star: "`*`"
        case .gt: "`>`"
        case .lt: "`<`"
        case .minus: "`-`"
        case .ltGt: "`<>`"
        case .eq: "`=`"
        case .newline: "the end of the line"
        case .error: "an invalid character"
        case .eof: "the end of the file"
        }
    }
}

public struct Token: Sendable, Hashable {
    public var kind: TokenKind
    public var span: Span

    public init(kind: TokenKind, span: Span) {
        self.kind = kind
        self.span = span
    }
}

public struct Lexed: Sendable {
    public var tokens: [Token]
    /// Spans of comments, kept for the formatter.
    public var comments: [Span]
    public var diagnostics: [Diagnostic]
}

public func lex(_ src: String) -> Lexed {
    lex(bytes: Array(src.utf8))
}

func lex(bytes: [UInt8]) -> Lexed {
    var lx = Lexer(src: bytes)
    lx.out.tokens.reserveCapacity(bytes.count / 4 + 1)
    lx.run()
    return lx.out
}

@inline(__always)
private func isAsciiDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }

@inline(__always)
private func isAsciiAlnum(_ b: UInt8) -> Bool {
    isAsciiDigit(b) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
}

@inline(__always)
private func isAsciiHexDigit(_ b: UInt8) -> Bool {
    isAsciiDigit(b) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
}

@inline(__always)
private func isIdentStart(_ b: UInt8) -> Bool {
    isAsciiAlnum(b) || b == UInt8(ascii: "_") || b >= 0x80
}

private struct Lexer {
    let src: [UInt8]
    var pos = 0
    var out = Lexed(tokens: [], comments: [], diagnostics: [])

    init(src: [UInt8]) {
        self.src = src
    }

    @inline(__always)
    func peek(_ ahead: Int = 0) -> UInt8 {
        let i = pos + ahead
        return i < src.count ? src[i] : 0
    }

    @inline(__always)
    mutating func push(_ kind: TokenKind, _ start: Int) {
        out.tokens.append(Token(kind: kind, span: Span(start, pos)))
    }

    mutating func error(_ start: Int, _ message: String) {
        out.diagnostics.append(.error("syntax", Span(start, pos), message))
    }

    /// Whether a `-` here starts a negative number rather than the one-to-one operator.
    func minusStartsNumber() -> Bool {
        if !isAsciiDigit(peek(1)) { return false }
        switch out.tokens.last?.kind {
        case .colon, .comma, .lParen, .lBracket, .eq: return true
        default: return false
        }
    }

    mutating func run() {
        let n = src.count
        while pos < n {
            let start = pos
            let b = src[pos]
            switch b {
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"):
                pos += 1
            case UInt8(ascii: "\n"), UInt8(ascii: ";"):
                pos += 1
                push(.newline, start)
            case UInt8(ascii: "/") where peek(1) == UInt8(ascii: "/"):
                while pos < n && src[pos] != UInt8(ascii: "\n") { pos += 1 }
                out.comments.append(Span(start, pos))
            case UInt8(ascii: "/") where peek(1) == UInt8(ascii: "*"):
                pos += 2
                while true {
                    if pos >= n {
                        error(start, "unclosed `/*` comment")
                        break
                    }
                    if src[pos] == UInt8(ascii: "*") && peek(1) == UInt8(ascii: "/") {
                        pos += 2
                        break
                    }
                    pos += 1
                }
                out.comments.append(Span(start, pos))
            case UInt8(ascii: "'"):
                string(start)
            case UInt8(ascii: "\""):
                delimited(start, UInt8(ascii: "\""), .quotedIdent, false, "unclosed quoted name")
            case UInt8(ascii: "`"):
                delimited(start, UInt8(ascii: "`"), .expr, true, "unclosed `` ` `` expression")
            case UInt8(ascii: "#"):
                pos += 1
                while isAsciiAlnum(peek()) { pos += 1 }
                let len = pos - (start + 1)
                var allHex = true
                if len == 3 || len == 4 || len == 6 || len == 8 {
                    for i in (start + 1)..<pos where !isAsciiHexDigit(src[i]) {
                        allHex = false
                        break
                    }
                } else {
                    allHex = false
                }
                if allHex {
                    push(.color, start)
                } else {
                    error(start, "a color is `#` followed by 3, 4, 6 or 8 hex digits")
                    push(.error, start)
                }
            case UInt8(ascii: "-") where minusStartsNumber():
                pos += 1
                word(start)
            case UInt8(ascii: "{"): single(.lBrace)
            case UInt8(ascii: "}"): single(.rBrace)
            case UInt8(ascii: "["): single(.lBracket)
            case UInt8(ascii: "]"): single(.rBracket)
            case UInt8(ascii: "("): single(.lParen)
            case UInt8(ascii: ")"): single(.rParen)
            case UInt8(ascii: ","): single(.comma)
            case UInt8(ascii: ":"): single(.colon)
            case UInt8(ascii: "."): single(.dot)
            case UInt8(ascii: "*"): single(.star)
            case UInt8(ascii: ">"): single(.gt)
            case UInt8(ascii: "="): single(.eq)
            case UInt8(ascii: "-"): single(.minus)
            case UInt8(ascii: "<") where peek(1) == UInt8(ascii: ">"):
                pos += 2
                push(.ltGt, start)
            case UInt8(ascii: "<"): single(.lt)
            case _ where isIdentStart(b):
                word(start)
            default:
                // Skip one whole UTF-8 character (ASCII here, since bytes >= 0x80 are identifiers).
                pos += 1
                error(start, "unexpected character `\(escapeDefault(b))`")
                push(.error, start)
            }
        }
        out.tokens.append(Token(kind: .eof, span: Span(n, n)))
    }

    @inline(__always)
    mutating func single(_ kind: TokenKind) {
        let start = pos
        pos += 1
        push(kind, start)
    }

    /// An identifier or a number (`2fa` is an identifier, `-3.5` a number).
    mutating func word(_ start: Int) {
        while isIdentStart(peek()) { pos += 1 }
        let digitsStart = src[start] == UInt8(ascii: "-") ? start + 1 : start
        var allDigits = true
        var i = digitsStart
        while i < pos {
            if !isAsciiDigit(src[i]) {
                allDigits = false
                break
            }
            i += 1
        }
        if allDigits && peek() == UInt8(ascii: ".") && isAsciiDigit(peek(1)) {
            pos += 1
            while isAsciiDigit(peek()) { pos += 1 }
        }
        var isNumber = pos > digitsStart && isAsciiDigit(src[digitsStart])
        if isNumber {
            i = digitsStart
            while i < pos {
                let c = src[i]
                if !(isAsciiDigit(c) || c == UInt8(ascii: ".")) {
                    isNumber = false
                    break
                }
                i += 1
            }
        }
        push(isNumber ? .number : .ident, start)
    }

    mutating func string(_ start: Int) {
        if peek(1) == UInt8(ascii: "'") && peek(2) == UInt8(ascii: "'") {
            pos += 3
            while true {
                if pos >= src.count {
                    error(start, "unclosed `'''` string")
                    break
                }
                let c = src[pos]
                if c == UInt8(ascii: "\\") {
                    pos += 2
                } else if c == UInt8(ascii: "'") && peek(1) == UInt8(ascii: "'") && peek(2) == UInt8(ascii: "'") {
                    pos += 3
                    break
                } else {
                    pos += 1
                }
            }
            pos = min(pos, src.count)
            push(.string, start)
        } else {
            delimited(start, UInt8(ascii: "'"), .string, false, "unclosed string")
        }
    }

    mutating func delimited(_ start: Int, _ close: UInt8, _ kind: TokenKind, _ multiline: Bool, _ message: String) {
        pos += 1
        let n = src.count
        while true {
            if pos >= n {
                error(start, message)
                break
            }
            let b = src[pos]
            if b == UInt8(ascii: "\n") && !multiline {
                error(start, message)
                break
            } else if b == UInt8(ascii: "\\") && close != UInt8(ascii: "`") {
                pos = min(pos + 2, n)
            } else if b == close {
                pos += 1
                break
            } else {
                pos += 1
            }
        }
        push(kind, start)
    }
}

/// Rust's `char::escape_default` for an ASCII byte.
private func escapeDefault(_ b: UInt8) -> String {
    switch b {
    case UInt8(ascii: "\t"): return "\\t"
    case UInt8(ascii: "\r"): return "\\r"
    case UInt8(ascii: "\n"): return "\\n"
    case UInt8(ascii: "'"): return "\\'"
    case UInt8(ascii: "\""): return "\\\""
    case UInt8(ascii: "\\"): return "\\\\"
    case 0x20...0x7E: return String(UnicodeScalar(b))
    default: return "\\u{" + String(b, radix: 16) + "}"
    }
}

/// The value of a `'...'`, `'''...'''` or `"..."` token, without quotes and with escapes applied.
/// Multi-line strings lose their common indentation and the line breaks right after `'''` and before the closing `'''`.
public func unquote(_ raw: String) -> String {
    unquote(bytes: Array(raw.utf8)[...])
}

func unquote(bytes raw: ArraySlice<UInt8>) -> String {
    let q = UInt8(ascii: "'")
    var body = raw
    var triple = false
    if raw.count >= 3 && raw[raw.startIndex] == q && raw[raw.startIndex + 1] == q && raw[raw.startIndex + 2] == q {
        body = raw.dropFirst(3)
        if body.count >= 3 && body.suffix(3).allSatisfy({ $0 == q }) { body = body.dropLast(3) }
        triple = true
    } else if let first = raw.first {
        // The opening quote is one character (1 to 4 bytes).
        let width = first < 0x80 ? 1 : first >= 0xF0 ? 4 : first >= 0xE0 ? 3 : 2
        let quoteBytes = raw.prefix(width)
        body = raw.dropFirst(min(width, raw.count))
        if body.count >= quoteBytes.count && body.suffix(quoteBytes.count).elementsEqual(quoteBytes) {
            body = body.dropLast(quoteBytes.count)
        }
    }
    let text = unescape(body)
    return triple ? dedent(text) : String(decoding: text, as: UTF8.self)
}

private func unescape(_ s: ArraySlice<UInt8>) -> [UInt8] {
    let bs = UInt8(ascii: "\\")
    guard s.contains(bs) else { return Array(s) }
    var out: [UInt8] = []
    out.reserveCapacity(s.count)
    var i = s.startIndex
    while i < s.endIndex {
        let c = s[i]
        i += 1
        if c != bs {
            out.append(c)
            continue
        }
        if i >= s.endIndex {
            out.append(bs)
            break
        }
        let next = s[i]
        i += 1
        switch next {
        case UInt8(ascii: "n"): out.append(0x0A)
        case UInt8(ascii: "t"): out.append(0x09)
        default: out.append(next) // multi-byte characters keep their continuation bytes in order
        }
    }
    return out
}

private func isWhitespace(_ s: Unicode.Scalar) -> Bool { s.properties.isWhitespace }

/// Number of bytes of leading Unicode whitespace (Rust's `trim_start`).
private func leadingWhitespace(_ line: ArraySlice<UInt8>) -> Int {
    var n = 0
    var i = line.startIndex
    while i < line.endIndex {
        let b = line[i]
        if b < 0x80 {
            guard isWhitespace(Unicode.Scalar(b)) else { break }
            n += 1
            i += 1
        } else {
            let width = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : 2
            let end = min(i + width, line.endIndex)
            let scalars = String(decoding: line[i..<end], as: UTF8.self).unicodeScalars
            guard let sc = scalars.first, scalars.count == 1, isWhitespace(sc) else { break }
            n += end - i
            i = end
        }
    }
    return n
}

private func isBlank(_ line: ArraySlice<UInt8>) -> Bool {
    leadingWhitespace(line) == line.count
}

/// Rust's `str::lines`: split at `\n`, drop a `\r` right before it, no empty last line.
private func splitLines(_ s: [UInt8]) -> [ArraySlice<UInt8>] {
    var lines: [ArraySlice<UInt8>] = []
    var start = 0
    for i in 0..<s.count where s[i] == 0x0A {
        var end = i
        if end > start && s[end - 1] == 0x0D { end -= 1 }
        lines.append(s[start..<end])
        start = i + 1
    }
    if start < s.count { lines.append(s[start...]) }
    return lines
}

private func dedent(_ text: [UInt8]) -> String {
    var s = text[...]
    if s.starts(with: [0x0D, 0x0A]) {
        s = s.dropFirst(2)
    } else if s.first == 0x0A {
        s = s.dropFirst(1)
    }
    let lines = splitLines(Array(s))
    var indent = Int.max
    for l in lines where !isBlank(l) {
        indent = min(indent, leadingWhitespace(l))
    }
    if indent == Int.max { indent = 0 }
    var out: [ArraySlice<UInt8>] = lines.map { l in
        l.count >= indent ? l.dropFirst(indent) : l.dropFirst(leadingWhitespace(l))
    }
    while let last = out.last, isBlank(last) { out.removeLast() }
    var bytes: [UInt8] = []
    for (i, l) in out.enumerated() {
        if i > 0 { bytes.append(0x0A) }
        bytes.append(contentsOf: l)
    }
    return String(decoding: bytes, as: UTF8.self)
}
