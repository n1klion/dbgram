import AppKit

/// Development aids driven by environment variables; inert in normal use.
/// `scripts/screenshots.sh` uses them to regenerate the README images.
enum DebugHooks {
    /// DBGRAM_SCREENSHOT=out.png renders the whole window to a PNG a few seconds after opening, then quits.
    /// Optional: DBGRAM_APPEARANCE=light|dark, DBGRAM_SELECT_TABLE=db.name,
    /// DBGRAM_SELECT_REF=table.column (a relationship by one of its columns) or from>to (two table ids, for lineage), DBGRAM_SELECT_ENUM=db.name, DBGRAM_VIEW=diagram or group name (`main`: all tables; the last view of a file is remembered otherwise), DBGRAM_SIZE=WxH (window size, default 1440x860), DBGRAM_SHOW_ISSUES=1, DBGRAM_EDIT=1 (editing on), DBGRAM_EXPORT=1 (the export sheet, which is then what is rendered).
    static func screenshotIfRequested(_ model: DocumentModel) {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["DBGRAM_SCREENSHOT"] else { return }
        if env["DBGRAM_APPEARANCE"] == "light" { NSApp.appearance = NSAppearance(named: .aqua) }
        if env["DBGRAM_APPEARANCE"] == "dark" { NSApp.appearance = NSAppearance(named: .darkAqua) }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            let size = env["DBGRAM_SIZE"].map { $0.split(separator: "x").compactMap { Double($0) } }.flatMap { $0.count == 2 ? NSSize(width: $0[0], height: $0[1]) : nil }
            model.canvas?.window?.setContentSize(size ?? NSSize(width: 1440, height: 860))
            if let g = env["DBGRAM_VIEW"] ?? env["DBGRAM_VIEW_GROUP"] { if g == "main" { model.selectView(.main) } else { model.selectView(named: g) } }
            if env["DBGRAM_EDIT"] != nil { model.isEditing = true }
            if let t = env["DBGRAM_SELECT_TABLE"] { model.select(t, focus: false) }
            if let r = env["DBGRAM_SELECT_REF"] {
                if let gt = r.firstIndex(of: ">") {
                    let a = String(r[..<gt]), b = String(r[r.index(after: gt)...])
                    if let i = model.schema.refs.firstIndex(where: { $0.from.table == a && $0.to.table == b }) { model.selectRef(i, reveal: false) }
                } else if let dot = r.lastIndex(of: ".") {
                    let table = String(r[..<dot]), column = String(r[r.index(after: dot)...])
                    if let i = model.schema.refs.firstIndex(where: { $0.from.table == table && $0.from.columns.contains(column) }) {
                        model.selectRef(i, reveal: false)
                    }
                }
            }
            if let e = env["DBGRAM_SELECT_ENUM"] { model.selectEnum(e) }
            if env["DBGRAM_EXPORT"] != nil { model.isExportingSchemas = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { model.canvas?.zoomToFit(animated: false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if let window = model.canvas?.window, let image = render(window.attachedSheet ?? window) {
                try? ImageExporter.writePNG(image, to: URL(fileURLWithPath: out))
            }
            model.isExportingSchemas = false
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    /// Renders the window's own layer tree (no screen-recording permission needed).
    /// Blur materials come out flat, which is fine for documentation.
    private static func render(_ window: NSWindow) -> CGImage? {
        guard let frameView = window.contentView?.superview, let layer = frameView.layer else { return nil }
        let scale = window.backingScaleFactor, size = frameView.bounds.size
        guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        layer.render(in: ctx)
        return ctx.makeImage()
    }
}
