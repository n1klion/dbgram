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

    static func size(of card: TableCard) -> CGSize {
        let table = card.table
        let header = attributedHeader(card, color: .black).size().width + Metrics.padding * 2
            + (table.note != nil ? 22 : 0) + badgeSpace(card)
        var rowWidth: CGFloat = 0
        for (i, c) in table.columns.enumerated() {
            let name = (c.name as NSString).size(withAttributes: [.font: c.pk ? Metrics.pkColumnFont : Metrics.columnFont]).width
            let type = (card.fieldType(i) as NSString).size(withAttributes: [.font: Metrics.typeFont]).width
            rowWidth = max(rowWidth, Metrics.iconColumn + name + (c.note != nil ? 10 : 0) + (isRequired(c, card) ? requiredWidth : 0) + 28 + type)
        }
        let width = min(Metrics.maxWidth, max(Metrics.minWidth, header, rowWidth + Metrics.padding * 2)).rounded(.up)
        let height = Metrics.headerHeight + CGFloat(max(table.columns.count, 1)) * Metrics.rowHeight + 4
        return CGSize(width: width, height: height)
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

    static func headerTextColor(_ header: NSColor) -> NSColor {
        header.luminance > 0.62 ? NSColor(white: 0.1, alpha: 0.92) : .white
    }

    /// A required field of a MongoDB document: `not null`, not the `_id`.
    private static func isRequired(_ c: SchmKit.Column, _ card: TableCard) -> Bool {
        card.showsFieldFlags && c.notNull && !c.pk
    }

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
        let text = card.isEmbed ? theme.embedAccent(header) : headerTextColor(header)
        let b = badgeSize(card)
        let rect = CGRect(x: size.width - Metrics.padding - b.width, y: (Metrics.headerHeight - b.height) / 2, width: b.width, height: b.height)
        if card.isEmbed {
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
        if card.isEmbed {
            // An embedded document: a light wash of its collection's color, no solid header.
            ctx.setFillColor(theme.embedFill(header).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: Metrics.headerHeight))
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

            let icon = CGPoint(x: Metrics.padding + 6, y: mid)
            let holdsEmbed = c.embed != nil
            if c.pk {
                drawSymbol("key.fill", color: theme.pk, center: icon, pointSize: 9.5)
            } else if c.fk {
                drawSymbol("link", color: theme.fk, center: icon, pointSize: 9.5)
            } else if holdsEmbed {
                drawSymbol(c.ty.arrayDims > 0 ? "square.stack.3d.up.fill" : "curlybraces", color: theme.embedded, center: icon, pointSize: 9)
            } else if card.showsFieldFlags && c.ty.arrayDims > 0 {
                drawSymbol("square.stack.3d.up", color: theme.secondaryText, center: icon, pointSize: 9)
            }

            let type = NSAttributedString(string: card.fieldType(i), attributes: [.font: Metrics.typeFont, .foregroundColor: holdsEmbed ? theme.embedded : theme.secondaryText])
            let typeWidth = min(type.size().width, (size.width - Metrics.padding * 2 - Metrics.iconColumn) * 0.55)
            let typeRect = CGRect(x: size.width - Metrics.padding - typeWidth, y: mid - 7.5, width: typeWidth, height: 15)
            type.draw(with: typeRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

            var nameAttrs: [NSAttributedString.Key: Any] = [.font: c.pk ? Metrics.pkColumnFont : Metrics.columnFont, .foregroundColor: textColor]
            if !c.notNull && !c.pk { nameAttrs[.foregroundColor] = textColor.withAlphaComponent(0.82) }
            let name = NSAttributedString(string: c.name, attributes: nameAttrs)
            let nameX = Metrics.padding + Metrics.iconColumn
            let required = isRequired(c, card)
            let maxName = typeRect.minX - nameX - 12 - (c.note != nil ? 10 : 0) - (required ? requiredWidth : 0)
            let nameWidth = max(0, min(name.size().width, maxName))
            name.draw(with: CGRect(x: nameX, y: mid - 8, width: nameWidth, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

            var after = nameX + nameWidth
            if required {
                NSAttributedString(string: "*", attributes: [.font: Metrics.pkColumnFont, .foregroundColor: theme.required])
                    .draw(at: CGPoint(x: after + 2, y: mid - 7))
                after += requiredWidth
            }
            if c.note != nil {
                ctx.setFillColor(theme.accent.withAlphaComponent(0.7).cgColor)
                ctx.fillEllipse(in: CGRect(x: after + 5, y: mid - 2, width: 4, height: 4))
            }
        }
        if table.columns.isEmpty {
            let empty = NSAttributedString(string: "no columns", attributes: [.font: Metrics.columnFont, .foregroundColor: theme.secondaryText])
            empty.draw(at: CGPoint(x: Metrics.padding + Metrics.iconColumn, y: Metrics.headerHeight + 5))
        }
        ctx.restoreGState()

        // Header text, note icon and engine badge.
        let titleColor = card.isEmbed ? theme.text : headerTextColor(header)
        let headerText = attributedHeader(card, color: titleColor)
        let badge = badgeSpace(card)
        let noteSpace: CGFloat = table.note != nil ? 22 : 0
        headerText.draw(with: CGRect(x: Metrics.padding, y: Metrics.headerHeight / 2 - 9, width: size.width - Metrics.padding * 2 - noteSpace - badge, height: 18),
                        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if table.note != nil {
            drawSymbol("text.bubble.fill", color: titleColor.withAlphaComponent(0.75),
                        center: CGPoint(x: size.width - Metrics.padding - badge - 6, y: Metrics.headerHeight / 2), pointSize: 11)
        }
        drawBadge(card, header: header, theme: theme, in: size)

        ctx.addPath(cardPath)
        if card.isEmbed {
            ctx.setStrokeColor(theme.embedAccent(header).withAlphaComponent(0.85).cgColor)
            ctx.setLineDash(phase: 0, lengths: Theme.embedDash)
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

        /// Length of the straight piece leaving the table; optional ends need room for the circle.
        var stub: CGFloat { isOptional ? 30 : 16 }
    }

    static func path(from a: Anchor, to b: Anchor, sameTable: Bool) -> CGPath {
        let path = CGMutablePath()

        if sameTable {
            let x = a.rect.maxX
            let p1 = CGPoint(x: x, y: a.rowY), p2 = CGPoint(x: x, y: b.rowY)
            let s1 = CGPoint(x: x + a.stub, y: p1.y), s2 = CGPoint(x: x + b.stub, y: p2.y)
            let reach: CGFloat = 46 + abs(p2.y - p1.y) * 0.15
            path.move(to: s1)
            path.addCurve(to: s2, control1: CGPoint(x: x + reach, y: p1.y), control2: CGPoint(x: x + reach, y: p2.y))
            addEnd(path, at: p1, direction: 1, a)
            addEnd(path, at: p2, direction: 1, b)
            return path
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
        return path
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
            let y = e.columnIndexes.first.map { r.minY + TableRenderer.rowCenterY($0) } ?? (r.minY + Metrics.headerHeight / 2)
            return .init(rect: r, rowY: y, cardinality: marker, isOptional: e.isOptional && ref.kind == .reference)
        }
        // An embedding starts at its field with no marker and ends at the embed: a crow's foot for an array, a bar for one.
        if ref.kind == .embedding { return (anchor(ref.from, marker: nil), anchor(ref.to, marker: ref.to.cardinality)) }
        return (anchor(ref.from, marker: ref.from.cardinality), anchor(ref.to, marker: ref.to.cardinality))
    }

    /// The color of a relationship line: its own, else the embedded document's accent, else the theme's.
    func edgeColor(_ ref: DiagramRef, theme: Theme) -> NSColor {
        theme.edgeColor(for: ref, embedHeader: style.headerColors[ref.to.table])
    }

    /// Embedding lines are dashed like embed borders; lines between databases have their own dash.
    func edgeDash(_ ref: DiagramRef) -> [CGFloat] {
        ref.kind == .embedding ? Theme.embedDash : ref.crossDatabase ? Theme.crossDatabaseDash : []
    }

    func edgePath(_ ref: DiagramRef) -> CGPath? {
        guard let (a, b) = anchors(ref) else { return nil }
        return EdgeGeometry.path(from: a, to: b, sameTable: ref.from.table == ref.to.table)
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
