import AppKit
import DBGramCore
import SchmKit

/// Measures and draws one table card. Drawing assumes a y-down context.
enum TableRenderer {
    /// Width of the engine badge, with the gap before it.
    static func badgeSpace(_ card: TableCard) -> CGFloat {
        badgeSize(card).width + 8
    }

    static func badgeSize(_ card: TableCard) -> CGSize {
        let w = (card.badge as NSString).size(withAttributes: [.font: Metrics.badgeFont]).width
        return CGSize(width: ceil(w) + 12, height: 16)
    }

    /// Width of the `*` that marks a required field, with its gap.
    private static let requiredWidth: CGFloat = 9
    /// Width of one column marker (`ttl`, computed, `check`), with its gap.
    private static let markerWidth: CGFloat = 14

    private static func symbol(_ marker: ColumnMarker) -> String {
        switch marker {
        case .ttl: "clock"
        case .computed: "function"
        case .check: "checkmark.circle"
        }
    }

    /// The second line of a header: the ClickHouse engine, where a view reads from.
    private static func attributedSubtitle(_ text: String, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: Metrics.subtitleFont, .foregroundColor: color.withAlphaComponent(0.72)])
    }

    /// Embeds and views have a light wash for a header instead of a solid one.
    private static func isWashed(_ card: TableCard) -> Bool { card.isEmbed || card.isViewLike }

    static func size(of card: TableCard) -> CGSize {
        let table = card.table
        let subtitle = card.subtitle.map { attributedSubtitle($0, color: .black).size().width + Metrics.padding * 2 + badgeSpace(card) } ?? 0
        let header = max(subtitle, attributedHeader(card, color: .black).size().width + Metrics.padding * 2
            + (table.note != nil ? 22 : 0) + badgeSpace(card))
        var rowWidth: CGFloat = 0
        for (i, c) in table.columns.enumerated() {
            let name = (c.name as NSString).size(withAttributes: [.font: c.pk ? Metrics.pkColumnFont : Metrics.columnFont]).width
            let type = (card.fieldType(i) as NSString).size(withAttributes: [.font: Metrics.typeFont]).width
            rowWidth = max(rowWidth, indent(card, i) + Metrics.iconColumn + name + (c.note != nil ? 10 : 0) + CGFloat(card.markers(i).count) * markerWidth + (isRequired(c, card) ? requiredWidth : 0) + 28 + type)
        }
        let width = min(Metrics.maxWidth, max(Metrics.minWidth, header, rowWidth + Metrics.padding * 2)).rounded(.up)
        let height = Metrics.headerHeight + CGFloat(max(table.columns.count, 1)) * Metrics.rowHeight + 4
        return CGSize(width: width, height: height)
    }

    /// Fields of an embedded document stand to the right of the field that holds it.
    private static func indent(_ card: TableCard, _ i: Int) -> CGFloat { CGFloat(card.depth(i)) * Metrics.indent }

    /// The row whose document a click at this point opens or closes.
    static func disclosure(at p: CGPoint, card: TableCard) -> Int? {
        guard let row = row(at: p.y, in: card.table), row >= 0, card.isOpen(row) != nil else { return nil }
        let x = p.x - indent(card, row)
        return x >= 0 && x < Metrics.padding + Metrics.iconColumn - 2 ? row : nil
    }

    static func rowCenterY(_ index: Int) -> CGFloat {
        Metrics.headerHeight + (CGFloat(index) + 0.5) * Metrics.rowHeight
    }

    /// Row under a point in table-local coordinates; -1 for the header.
    static func row(at y: CGFloat, in table: SchmKit.Table) -> Int? {
        if y < Metrics.headerHeight { return -1 }
        let i = Int((y - Metrics.headerHeight) / Metrics.rowHeight)
        return i < table.columns.count ? i : nil
    }

    /// A text on a card that can be edited.
    enum Part: Equatable {
        case title
        case name(Int)
        case type(Int)
    }

    /// The text under a point in card coordinates, and where it is drawn.
    static func part(at p: CGPoint, card: TableCard, size: CGSize) -> (part: Part, rect: CGRect)? {
        guard let row = row(at: p.y, in: card.table) else { return nil }
        var parts: [(part: Part, rect: CGRect)] = []
        if row == -1 {
            var rect = titleRect(card, size: size)
            rect.size.width = min(rect.width, attributedHeader(card, color: .black).size().width)
            parts = [(.title, rect)]
        } else {
            let c = card.table.columns[row]
            let typeWidth = (card.fieldType(row) as NSString).size(withAttributes: [.font: Metrics.typeFont]).width
            let nameWidth = (c.name as NSString).size(withAttributes: [.font: c.pk ? Metrics.pkColumnFont : Metrics.columnFont]).width
            let type = typeRect(row, textWidth: typeWidth, size: size)
            parts = [(.name(row), nameRect(card, row, textWidth: nameWidth, before: type)), (.type(row), type)]
        }
        return parts.first { $0.rect.insetBy(dx: -4, dy: -4).contains(p) }
    }

    private static func titleRect(_ card: TableCard, size: CGSize) -> CGRect {
        // With a subtitle the title moves up and the subtitle sits under it.
        let y = card.subtitle == nil ? Metrics.headerHeight / 2 - 9 : 3.5
        let noteSpace: CGFloat = card.table.note != nil ? 22 : 0
        return CGRect(x: Metrics.padding, y: y, width: size.width - Metrics.padding * 2 - noteSpace - badgeSpace(card), height: 18)
    }

    private static func typeRect(_ i: Int, textWidth: CGFloat, size: CGSize) -> CGRect {
        let width = min(textWidth, (size.width - Metrics.padding * 2 - Metrics.iconColumn) * 0.55)
        return CGRect(x: size.width - Metrics.padding - width, y: rowCenterY(i) - 7.5, width: width, height: 15)
    }

    private static func nameRect(_ card: TableCard, _ i: Int, textWidth: CGFloat, before type: CGRect) -> CGRect {
        let c = card.table.columns[i]
        let x = Metrics.padding + Metrics.iconColumn + indent(card, i)
        let maxWidth = type.minX - x - 12 - (c.note != nil ? 10 : 0) - CGFloat(card.markers(i).count) * markerWidth - (isRequired(c, card) ? requiredWidth : 0)
        return CGRect(x: x, y: rowCenterY(i) - 8, width: max(0, min(textWidth, maxWidth)), height: 16)
    }

    static func headerTextColor(_ header: NSColor) -> NSColor {
        header.luminance > 0.62 ? NSColor(white: 0.1, alpha: 0.92) : .white
    }

    /// A required field of a MongoDB document: `not null`, not the `_id`.
    private static func isRequired(_ c: SchmKit.Column, _ card: TableCard) -> Bool {
        card.showsFieldFlags && c.notNull && !c.pk
    }

    /// The length of the `[]` at the end of a type.
    private static func arrayBrackets(_ type: String) -> Int { type.reversed().prefix { $0 == "[" || $0 == "]" }.count }

    /// The title. An inline embed shows its field path: the collection faded, the field in full, `[]` for an array.
    private static func attributedHeader(_ card: TableCard, color: NSColor) -> NSAttributedString {
        let s = NSMutableAttributedString()
        let faded: [NSAttributedString.Key: Any] = [.font: Metrics.schemaFont, .foregroundColor: color.withAlphaComponent(0.7)]
        var prefix = ""
        if card.showsDatabase { prefix += card.database + "." }
        if let schema = card.table.schema { prefix += schema + "." }
        var name = card.table.name
        if card.table.isInlineEmbed, let dot = name.lastIndex(of: ".") {
            prefix += name[...dot]
            name = String(name[name.index(after: dot)...])
        }
        if !prefix.isEmpty { s.append(NSAttributedString(string: prefix, attributes: faded)) }
        s.append(NSAttributedString(string: name, attributes: [.font: Metrics.headerFont, .foregroundColor: color]))
        if card.isArrayEmbed { s.append(NSAttributedString(string: "[]", attributes: faded)) }
        return s
    }

    /// The engine label in a small pill at the right end of the header.
    private static func drawBadge(_ card: TableCard, header: NSColor, theme: Theme, in size: CGSize) {
        // On an embed's light wash the pill is the collection's color; on a solid header it is a shade of it.
        let text = isWashed(card) ? theme.embedAccent(header) : headerTextColor(header)
        let b = badgeSize(card)
        let rect = CGRect(x: size.width - Metrics.padding - b.width, y: (Metrics.headerHeight - b.height) / 2, width: b.width, height: b.height)
        if isWashed(card) {
            header.withAlphaComponent(theme.isDark ? 0.28 : 0.16).setFill()
        } else {
            (text.luminance > 0.5 ? NSColor.white.withAlphaComponent(0.2) : NSColor.black.withAlphaComponent(0.16)).setFill()
        }
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        let label = NSAttributedString(string: card.badge, attributes: [.font: Metrics.badgeFont, .foregroundColor: text])
        let ls = label.size()
        label.draw(at: CGPoint(x: rect.midX - ls.width / 2, y: rect.midY - ls.height / 2))
    }

    static func draw(_ card: TableCard, size: CGSize, header: NSColor, theme: Theme, in ctx: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }

        let table = card.table
        let bounds = CGRect(origin: .zero, size: size)
        let cardPath = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: Metrics.cornerRadius, cornerHeight: Metrics.cornerRadius, transform: nil)

        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.setFillColor(theme.tableBody.cgColor)
        ctx.fillPath()

        ctx.addPath(cardPath)
        ctx.clip()
        if isWashed(card) {
            // An embedded document or a view: a light wash of its color, no solid header.
            ctx.setFillColor(theme.embedFill(header).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: Metrics.headerHeight))
            if card.table.kind == .materializedView {
                // A stored view: a solid rule under the header.
                ctx.setFillColor(theme.embedAccent(header).cgColor)
                ctx.fill(CGRect(x: 0, y: Metrics.headerHeight - 2.5, width: size.width, height: 2.5))
            }
        } else {
            ctx.setFillColor(header.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: Metrics.headerHeight))
            // Soft highlight at the top of the header gives it some depth.
            ctx.setFillColor(NSColor.white.withAlphaComponent(theme.isDark ? 0.06 : 0.10).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: Metrics.headerHeight / 2))
        }

        // Rows.
        let textColor = theme.text
        for (i, c) in table.columns.enumerated() {
            let top = Metrics.headerHeight + CGFloat(i) * Metrics.rowHeight
            if i > 0 {
                ctx.setFillColor(theme.divider.cgColor)
                ctx.fill(CGRect(x: Metrics.padding, y: top, width: size.width - Metrics.padding * 2, height: 1))
            }
            let mid = top + Metrics.rowHeight / 2

            for level in 0..<card.depth(i) {
                ctx.setFillColor(theme.divider.cgColor)
                ctx.fill(CGRect(x: Metrics.padding + 5.5 + CGFloat(level) * Metrics.indent, y: top, width: 1, height: Metrics.rowHeight))
            }
            let icon = CGPoint(x: Metrics.padding + 6 + indent(card, i), y: mid)
            let holdsEmbed = c.embed != nil
            if let isOpen = card.isOpen(i) {
                drawSymbol(isOpen ? "chevron.down" : "chevron.right", color: theme.embedded, center: icon, pointSize: 9)
            } else if c.pk {
                drawSymbol("key.fill", color: theme.pk, center: icon, pointSize: 9.5)
            } else if c.fk {
                drawSymbol("link", color: theme.fk, center: icon, pointSize: 9.5)
            } else if holdsEmbed {
                drawSymbol("curlybraces", color: theme.embedded, center: icon, pointSize: 9)
            }

            let type = NSMutableAttributedString(string: card.fieldType(i), attributes: [.font: Metrics.typeFont, .foregroundColor: holdsEmbed ? theme.embedded : card.enumColumns.contains(i) ? theme.enumType : theme.secondaryText])
            let brackets = arrayBrackets(type.string)
            if brackets > 0 { type.addAttribute(.foregroundColor, value: theme.array, range: NSRange(location: type.length - brackets, length: brackets)) }
            let typeRect = typeRect(i, textWidth: type.size().width, size: size)
            type.draw(with: typeRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

            var nameAttrs: [NSAttributedString.Key: Any] = [.font: c.pk ? Metrics.pkColumnFont : Metrics.columnFont, .foregroundColor: textColor]
            if !c.notNull && !c.pk { nameAttrs[.foregroundColor] = textColor.withAlphaComponent(0.82) }
            let name = NSAttributedString(string: c.name, attributes: nameAttrs)
            let nameRect = nameRect(card, i, textWidth: name.size().width, before: typeRect)
            name.draw(with: nameRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

            var after = nameRect.maxX
            if isRequired(c, card) {
                NSAttributedString(string: "*", attributes: [.font: Metrics.pkColumnFont, .foregroundColor: theme.required])
                    .draw(at: CGPoint(x: after + 2, y: mid - 7))
                after += requiredWidth
            }
            if c.note != nil {
                ctx.setFillColor(theme.accent.withAlphaComponent(0.7).cgColor)
                ctx.fillEllipse(in: CGRect(x: after + 5, y: mid - 2, width: 4, height: 4))
                after += 10
            }
            for marker in card.markers(i) {
                drawSymbol(symbol(marker), color: theme.secondaryText, center: CGPoint(x: after + 9, y: mid), pointSize: 9)
                after += markerWidth
            }
        }
        if table.columns.isEmpty {
            let empty = NSAttributedString(string: "no columns", attributes: [.font: Metrics.columnFont, .foregroundColor: theme.secondaryText])
            empty.draw(at: CGPoint(x: Metrics.padding + Metrics.iconColumn, y: Metrics.headerHeight + 5))
        }
        ctx.restoreGState()

        // Header text, note icon and engine badge.
        let titleColor = isWashed(card) ? theme.text : headerTextColor(header)
        let headerText = attributedHeader(card, color: titleColor)
        let badge = badgeSpace(card)
        let titleRect = titleRect(card, size: size)
        headerText.draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let subtitle = card.subtitle {
            attributedSubtitle(subtitle, color: titleColor)
                .draw(with: CGRect(x: Metrics.padding, y: 21, width: titleRect.width, height: 12), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        if table.note != nil {
            drawSymbol("text.bubble.fill", color: titleColor.withAlphaComponent(0.75),
                        center: CGPoint(x: size.width - Metrics.padding - badge - 6, y: Metrics.headerHeight / 2), pointSize: 11)
        }
        drawBadge(card, header: header, theme: theme, in: size)

        ctx.addPath(cardPath)
        if card.isEmbed {
            ctx.setStrokeColor(theme.embedAccent(header).withAlphaComponent(0.85).cgColor)
            ctx.setLineDash(phase: 0, lengths: Theme.embedDash)
        } else if card.isViewLike {
            // A view keeps a solid outline in its own color.
            ctx.setStrokeColor(theme.embedAccent(header).withAlphaComponent(0.9).cgColor)
        } else {
            ctx.setStrokeColor(theme.tableBorder.cgColor)
        }
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
    }

    private static var symbolCache: [String: NSImage] = [:]

    private static func drawSymbol(_ name: String, color: NSColor, center: CGPoint, pointSize: CGFloat) {
        let key = "\(name)|\(color.description)|\(pointSize)"
        let image: NSImage
        if let cached = symbolCache[key] {
            image = cached
        } else {
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
            guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
            symbolCache[key] = img
            image = img
        }
        let s = image.size
        image.draw(in: CGRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// Geometry of a relationship line between two column rows, including cardinality markers.
enum EdgeGeometry {
    struct Anchor {
        var rect: CGRect
        var rowY: CGFloat
        /// Nil: no marker (the field end of an embedding).
        var cardinality: Cardinality?
        var isOptional = false
        /// Draw an arrowhead at this end: where data flows into the table (lineage).
        var arrow = false

        /// Length of the straight piece leaving the table; optional ends need room for the circle.
        var stub: CGFloat { isOptional ? 30 : 16 }
    }

    static func path(from a: Anchor, to b: Anchor, sameTable: Bool) -> CGPath {
        sides(from: a, to: b, sameTable: sameTable).path
    }

    /// The tip and direction of an arrowhead: at the table edge, pointing into the table.
    struct Arrow { var tip: CGPoint; var direction: CGFloat }

    /// Filled triangle for an arrowhead.
    static func arrowPath(_ a: Arrow) -> CGPath {
        let p = CGMutablePath()
        let length: CGFloat = 11, half: CGFloat = 5
        p.move(to: a.tip)
        p.addLine(to: CGPoint(x: a.tip.x + a.direction * length, y: a.tip.y - half))
        p.addLine(to: CGPoint(x: a.tip.x + a.direction * length, y: a.tip.y + half))
        p.closeSubpath()
        return p
    }

    /// The line, and the arrowhead of an end that asks for one.
    static func sides(from a: Anchor, to b: Anchor, sameTable: Bool) -> (path: CGPath, arrow: Arrow?) {
        let path = CGMutablePath()
        var arrow: Arrow?

        if sameTable {
            let x = a.rect.maxX
            let p1 = CGPoint(x: x, y: a.rowY), p2 = CGPoint(x: x, y: b.rowY)
            let s1 = CGPoint(x: x + a.stub, y: p1.y), s2 = CGPoint(x: x + b.stub, y: p2.y)
            let reach: CGFloat = 46 + abs(p2.y - p1.y) * 0.15
            path.move(to: s1)
            path.addCurve(to: s2, control1: CGPoint(x: x + reach, y: p1.y), control2: CGPoint(x: x + reach, y: p2.y))
            addEnd(path, at: p1, direction: 1, a)
            addEnd(path, at: p2, direction: 1, b)
            if a.arrow { arrow = Arrow(tip: p1, direction: 1) } else if b.arrow { arrow = Arrow(tip: p2, direction: 1) }
            return (path, arrow)
        }

        // Pick sides: face each other when horizontally separated, otherwise loop around the right.
        let da: CGFloat, db: CGFloat
        if a.rect.maxX + 24 < b.rect.minX { (da, db) = (1, -1) }
        else if b.rect.maxX + 24 < a.rect.minX { (da, db) = (-1, 1) }
        else if a.rect.midX <= b.rect.midX { (da, db) = (-1, -1) }
        else { (da, db) = (1, 1) }

        let p1 = CGPoint(x: da > 0 ? a.rect.maxX : a.rect.minX, y: a.rowY)
        let p2 = CGPoint(x: db > 0 ? b.rect.maxX : b.rect.minX, y: b.rowY)
        let s1 = CGPoint(x: p1.x + da * a.stub, y: p1.y)
        let s2 = CGPoint(x: p2.x + db * b.stub, y: p2.y)
        let reach: CGFloat = da == db
            ? max(50, abs(s2.x - s1.x) + 50)
            : max(40, min(abs(s2.x - s1.x) * 0.5, 260))
        path.move(to: s1)
        path.addCurve(to: s2,
                      control1: CGPoint(x: s1.x + da * reach, y: s1.y),
                      control2: CGPoint(x: s2.x + db * reach, y: s2.y))
        addEnd(path, at: p1, direction: da, a)
        addEnd(path, at: p2, direction: db, b)
        if a.arrow { arrow = Arrow(tip: p1, direction: da) } else if b.arrow { arrow = Arrow(tip: p2, direction: db) }
        return (path, arrow)
    }

    /// The straight stub from the table edge `p` out to where the curve starts, with markers:
    /// "one" is a bar, "many" a crow's foot opening toward the table, and an optional end adds
    /// a hollow circle ("zero") further out, with the line broken around it.
    private static func addEnd(_ path: CGMutablePath, at p: CGPoint, direction d: CGFloat, _ end: Anchor) {
        func pt(_ dx: CGFloat, _ dy: CGFloat = 0) -> CGPoint { CGPoint(x: p.x + d * dx, y: p.y + dy) }
        let radius: CGFloat = 4, circleCenter: CGFloat = 20
        path.move(to: p)
        if end.isOptional {
            path.addLine(to: pt(circleCenter - radius))
            path.addEllipse(in: CGRect(x: pt(circleCenter).x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
            path.move(to: pt(circleCenter + radius))
        }
        path.addLine(to: pt(end.stub))
        switch end.cardinality {
        case .none:
            break
        case .one:
            path.move(to: pt(9, -5)); path.addLine(to: pt(9, 5))
        case .many:
            path.move(to: pt(12)); path.addLine(to: pt(0, -6))
            path.move(to: pt(12)); path.addLine(to: pt(0, 6))
        }
    }
}

/// Everything needed to draw a diagram, shared by the live canvas and the PNG exporter.
struct DiagramScene {
    var schema: DiagramModel
    var style: SceneStyle
    var sizes: [String: CGSize]
    var positions: [String: CGPoint]

    init(schema: DiagramModel, positions: [String: CGPoint]) {
        self.schema = schema
        style = SceneStyle(model: schema)
        sizes = Dictionary(schema.tables.map { ($0.id, TableRenderer.size(of: schema.card($0))) }, uniquingKeysWith: { a, _ in a })
        self.positions = positions
    }

    /// A scene showing part of a bigger one, with the colors and measurements of the whole.
    init(schema: DiagramModel, style: SceneStyle, sizes: [String: CGSize], positions: [String: CGPoint]) {
        self.schema = schema
        self.style = style
        self.sizes = sizes.filter { schema.table(id: $0.key) != nil }
        self.positions = positions.filter { schema.table(id: $0.key) != nil }
    }

    func rect(_ id: String) -> CGRect {
        CGRect(origin: positions[id] ?? .zero, size: sizes[id] ?? .zero)
    }

    func anchors(_ ref: DiagramRef) -> (EdgeGeometry.Anchor, EdgeGeometry.Anchor)? {
        guard schema.table(id: ref.from.table) != nil, schema.table(id: ref.to.table) != nil else { return nil }
        func anchor(_ e: RefEnd, marker: Cardinality?) -> EdgeGeometry.Anchor {
            let r = rect(e.table)
            // A composite key leaves from the middle of its rows.
            let y = e.columnIndexes.first.map { first in
                r.minY + (TableRenderer.rowCenterY(first) + TableRenderer.rowCenterY(e.columnIndexes.last ?? first)) / 2
            } ?? (r.minY + Metrics.headerHeight / 2)
            return .init(rect: r, rowY: y, cardinality: marker, isOptional: e.isOptional && ref.kind == .reference)
        }
        // Lineage: no cardinality, an arrowhead where the data arrives.
        if ref.kind == .lineage {
            var from = anchor(ref.from, marker: nil), to = anchor(ref.to, marker: nil)
            from.arrow = false
            to.arrow = true
            return (from, to)
        }
        // An embedding starts at its field with no marker and ends at the embed: a crow's foot for an array, a bar for one.
        if ref.kind == .embedding { return (anchor(ref.from, marker: nil), anchor(ref.to, marker: ref.to.cardinality)) }
        return (anchor(ref.from, marker: ref.from.cardinality), anchor(ref.to, marker: ref.to.cardinality))
    }

    /// The color of a relationship line: its own, else the embedded document's accent, else the theme's.
    func edgeColor(_ ref: DiagramRef, theme: Theme) -> NSColor {
        theme.edgeColor(for: ref, embedHeader: style.headerColors[ref.to.table])
    }

    /// Embedding lines are dashed like embed borders, lineage is dotted, lines between databases have their own dash.
    func edgeDash(_ ref: DiagramRef) -> [CGFloat] {
        switch ref.kind {
        case .embedding: Theme.embedDash
        case .lineage: Theme.lineageDash
        case .reference: ref.crossDatabase ? Theme.crossDatabaseDash : []
        }
    }

    func edgePath(_ ref: DiagramRef) -> CGPath? {
        edgeShape(ref)?.path
    }

    /// The line of a relationship and, for lineage, the filled arrowhead at the end where data arrives.
    func edgeShape(_ ref: DiagramRef) -> (path: CGPath, arrow: CGPath?)? {
        guard let (a, b) = anchors(ref) else { return nil }
        let s = EdgeGeometry.sides(from: a, to: b, sameTable: ref.from.table == ref.to.table)
        return (s.path, s.arrow.map(EdgeGeometry.arrowPath))
    }

    func groupFrame(_ g: DiagramGroup) -> CGRect? {
        let rects = g.tableIDs.filter { positions[$0] != nil }.map(rect)
        guard !rects.isEmpty else { return nil }
        let u = rects.reduce(CGRect.null) { $0.union($1) }
        let pad = SchemaLayout.groupPadding
        return CGRect(x: u.minX - pad, y: u.minY - pad - SchemaLayout.groupTitleHeight,
                      width: u.width + pad * 2, height: u.height + pad * 2 + SchemaLayout.groupTitleHeight)
    }

    var contentBounds: CGRect {
        var r = schema.tables.map { rect($0.id) }.reduce(CGRect.null) { $0.union($1) }
        for g in schema.groups { if let f = groupFrame(g) { r = r.union(f) } }
        return r.isNull ? .zero : r
    }
}
