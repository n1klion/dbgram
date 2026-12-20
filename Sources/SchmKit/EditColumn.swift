// Edits of one column that keep its name and type: required, the note, its place among the others.

extension References {
    // ---- settings --------------------------------------------------------------------------------------------

    /// Writes or removes `not null`.
    func setRequired(_ isRequired: Bool, _ t: Int, _ c: Int) throws(EditError) -> EditResult {
        let column = schema.tables[t].columns[c]
        try checkNotFixed(t, c)
        if column.notNull == isRequired { return unchanged }
        guard let stmt = statement(column.span) else { throw conflict }
        let old = stmt.settings?.items.filter { ["not_null", "required", "null"].contains(normKey($0.key)) } ?? []
        var edits: [TextEdit] = []
        if isRequired, let first = old.first {
            edits = [TextEdit(span: first.span, text: "not null")] + cuts(Set(old.dropFirst().map(\.span)))
        } else if isRequired {
            edits = [setting("not null", of: stmt, after: column.nameSpan)]
        } else {
            edits = cuts(Set(old.map(\.span)))
        }
        let after = splice(edits)
        try checkDiagnostics(after.schema)
        guard Contents(after.schema) == Contents(schema), after.schema.tables[t].columns[c].notNull == isRequired else { throw conflict }
        return result(edits, after)
    }

    /// Writes or removes the note of a table, or of one of its columns.
    func setNote(_ note: String?, _ t: Int, _ c: Int?) throws(EditError) -> EditResult {
        let table = schema.tables[t]
        let note = note.map { $0.trimmingSpaces() }.flatMap { $0.isEmpty ? nil : $0 }
        if note == (c.map { table.columns[$0].note } ?? table.note) { return unchanged }
        if c == nil, table.owner != nil { throw EditError("The note of an inline document is the note of its field.") }
        guard let stmt = statement(c.map { table.columns[$0].span } ?? table.span) else { throw conflict }

        // A note is a setting, or a `note:` line in the body of a table, which wins.
        var old = stmt.settings?.items.filter { normKey($0.key) == "note" }.map { (span: $0.span, value: $0.value ?? []) } ?? []
        if c == nil {
            for s in stmt.body?.stmts ?? [] {
                if let (key, value) = asProperty(s), normKey(key) == "note" { old.append((s.span, value)) }
            }
        }
        let edits: [TextEdit]
        if let note {
            let text = quotedString(note)
            if let last = old.last, let first = last.value.first, let end = last.value.last {
                edits = [TextEdit(span: first.span.to(end.span), text: text)]
            } else {
                edits = [setting("note: \(text)", of: stmt, after: c.map { table.columns[$0].nameSpan } ?? table.nameSpan)]
            }
        } else {
            edits = cuts(Set(old.map(\.span)))
        }
        let after = splice(edits)
        try checkDiagnostics(after.schema)
        let written = c.map { after.schema.tables[t].columns[$0].note } ?? after.schema.tables[t].note
        guard Contents(after.schema) == Contents(schema), written == note else { throw conflict }
        return result(edits, after)
    }

    private func setting(_ text: String, of stmt: Stmt, after name: Span) -> TextEdit {
        if let last = stmt.settings?.items.last {
            return TextEdit(span: Span(start: last.span.end, end: last.span.end), text: ", " + text)
        }
        if let empty = stmt.settings { return TextEdit(span: empty.span, text: "[\(text)]") }
        let end = stmt.terms.last?.span.end ?? name.end
        return TextEdit(span: Span(start: end, end: end), text: " [\(text)]")
    }

    private func quotedString(_ text: String) -> String {
        "'" + text.replacingBytes([(0x5C, "\\\\"), (0x27, "\\'"), (0x0A, "\\n"), (0x0D, "\\r"), (0x09, "\\t")]) + "'"
    }

    // ---- order -----------------------------------------------------------------------------------------------

    /// Moves a column in front of another one of its table, or to the end.
    func move(_ c: Int, of t: Int, before target: Int?) throws(EditError) -> EditResult {
        let table = schema.tables[t]
        try checkNotFixed(t, c)
        if let target, schema.isFixed(table.columns[target], in: table) {
            throw EditError("`_id` is always the first field of a collection.")
        }
        let to = target ?? table.columns.count
        if to == c || to == c + 1 { return unchanged }
        var order = Array(table.columns.indices)
        order.remove(at: c)
        order.insert(c, at: to > c ? to - 1 : to)

        let attempts = [movedLines(table, c, before: target), movedTexts(table, order)].compactMap { $0 }
        for edits in attempts {
            let after = splice(edits)
            guard !after.schema.hasSyntaxErrors, let new = after.schema.table(table.id) else { continue }
            var expected = Contents(schema)
            let old = Contents.text(table)
            let names = order.map { table.columns[$0].name }
            expected.tables = expected.tables.map { $0 == old ? "\(table.id) (\(names.joined(separator: ", ")))" : $0 }.sorted()
            guard Contents(after.schema) == expected, zip(order, new.columns).allSatisfy({ isSame(table.columns[$0], $1) }) else { continue }
            try checkDiagnostics(after.schema)
            var r = result(edits, after)
            // Inline documents follow their fields to other indexes, but keep their names.
            r.renamedTables = [:]
            return r
        }
        throw conflict
    }

    private func isSame(_ a: Column, _ b: Column) -> Bool {
        a.name == b.name && a.ty.text == b.ty.text && a.pk == b.pk && a.notNull == b.notNull && a.note == b.note
    }

    /// The whole lines of a column, with its comments. Nil when columns share lines.
    private func movedLines(_ table: Table, _ c: Int, before target: Int?) -> [TextEdit]? {
        guard let from = lines(table.columns[c].span), let last = table.columns.last,
            let at = target.map({ lines(table.columns[$0].span)?.lowerBound }) ?? lines(last.span)?.upperBound
        else { return nil }
        let text = String(decoding: source[from], as: UTF8.self)
        return [TextEdit(span: Span(from.lowerBound, from.upperBound), text: ""), TextEdit(span: Span(at, at), text: text)]
    }

    /// The lines of a statement that has them for itself, with the comment lines right above it.
    private func lines(_ span: Span) -> Range<Int>? {
        guard isFirstOnLine(span), let end = lineEnd(Int(span.end), skippingComma: true), end < source.count else { return nil }
        var start = lineStart(Int(span.start))
        while start > 0 {
            let previous = lineStart(start - 1), text = skipBlanks(previous)
            guard source[text...].starts(with: [UInt8(ascii: "/"), UInt8(ascii: "/")]) else { break }
            start = previous
        }
        return start..<end + 1
    }

    /// The columns written in each other's places, for columns on one line.
    private func movedTexts(_ table: Table, _ order: [Int]) -> [TextEdit] {
        order.enumerated().filter { $0.offset != $0.element }.map { place, c in
            TextEdit(span: table.columns[place].span, text: String(decoding: source[table.columns[c].span.range], as: UTF8.self))
        }
    }
}
