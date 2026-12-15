// Port of schematic-core `lib.rs`: the public entry point.

/// Parses a `.schm` file into a model. Never fails: problems are listed in `Schema.diagnostics`,
/// sorted by position, and everything that could be read is in the model.
public func parse(_ src: String) -> Schema {
    let tree = parseSyntax(src)
    var l = Lowerer(src, tree.diagnostics)
    l.file(tree.stmts)
    // TODO(#10): resolve() and check::run()
    // Rust calls `l.resolve()` here (names -> refs, group/diagram members, fk flags, enum types, lineage),
    // and `check::run(&schema, &mut diags)` after taking the schema and diagnostics out of the lowerer.
    var schema = l.schema
    var diags = l.diags
    finishDiagnostics(src, &diags)
    schema.diagnostics = diags
    return schema
}
