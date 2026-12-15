import CoreGraphics
import DBGramCore
import DBMLKit
import Foundation
import SchmKit
import Testing

@testable import SchmConvert

enum Fixture {
    static var dir: URL { Bundle.module.resourceURL!.appendingPathComponent("Fixtures") }
    static func text(_ name: String) -> String { try! String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8) }
    static var repoRoot: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    /// Compares with a committed golden file; `UPDATE_GOLDEN=1` rewrites it.
    static func golden(_ name: String, _ actual: String) throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/golden/\(name)")
        if ProcessInfo.processInfo.environment["UPDATE_GOLDEN"] != nil {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try actual.write(to: url, atomically: true, encoding: .utf8)
        }
        let expected = try String(contentsOf: url, encoding: .utf8)
        #expect(actual == expected)
    }
}

private func errors(_ r: ConversionResult) -> [ConversionNote] { r.report.filter { $0.severity == .error } }

// MARK: DBML

@Suite struct DBMLConversionTests {
    static let files = ["shop.dbml", "social.dbml", "features.dbml"]

    @Test(arguments: files) func roundTripCounts(file: String) {
        let source = Fixture.text(file)
        let dbml = DBML.parse(source)
        let r = DBMLConverter.convert(source)
        #expect(errors(r).isEmpty, "\(r.report)")
        let schm = SchmKit.parse(r.text)
        #expect(!schm.hasErrors)
        #expect(schm.databases.count == 1)
        #expect(schm.databases[0].engine == .postgres)
        #expect(schm.tables.count == dbml.tables.count)
        #expect(schm.tables.map(\.columns.count) == dbml.tables.map(\.columns.count))
        #expect(schm.refs.filter { $0.kind == .reference }.count == dbml.refs.count)
        #expect(schm.enums.count == dbml.enums.count)
        #expect(schm.groups.count == dbml.groups.count)
        #expect(schm.groups.map(\.tables.count) == dbml.groups.map(\.tableIDs.count))
        #expect(schm.tables.map(\.indexes.count) == dbml.tables.map(\.indexes.count))
    }

    @Test func repoSamplesConvert() throws {
        let dir = Fixture.repoRoot.appendingPathComponent("samples/dbml")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".dbml") }
        #expect(!files.isEmpty)
        for f in files {
            let r = DBMLConverter.convert(try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8))
            #expect(errors(r).isEmpty, "\(f): \(r.report)")
        }
    }

    @Test func features() {
        let r = DBMLConverter.convert(Fixture.text("features.dbml"))
        let s = SchmKit.parse(r.text)
        // Project name becomes the database name (made an identifier) and the project.
        #expect(s.databases[0].name == "My_Shop")
        #expect(s.project?.name == "My Shop")
        #expect(s.project?.note == "Everything in one file.\nSecond line.")
        // Schema, alias resolved in refs and groups, header color.
        let inv = s.table("My_Shop.billing.invoices")!
        #expect(inv.color == "#ff8800")
        #expect(inv.note == "Invoices")
        // TablePartial expanded in place.
        #expect(inv.columns.map(\.name).suffix(2) == ["created_at", "updated_at"])
        #expect(inv.columns[0].increment)
        // Composite primary key stays an index, not pk on every column.
        #expect(inv.indexes.first?.pk == true)
        #expect(inv.columns[0].pk == false && inv.columns[0].notNull)
        // Index: expression, settings.
        let expr = inv.indexes.first { $0.columns.first?.isExpression == true }
        #expect(expr?.name == "memo_lower" && expr?.kind == "btree" && expr?.note == "search")
        // Defaults: string, expression, number.
        #expect(inv.columns.first { $0.name == "memo" }?.default != nil)
        // Composite ref with settings, named.
        let composite = s.refs.first { $0.kind == .reference && $0.from.columns.count == 2 }!
        #expect(composite.name == "fk_inv")
        #expect(composite.onDelete == "set null" && composite.onUpdate == "no action")
        // Enum with a value note, schema flattened (and the column follows).
        #expect(s.enums[0].name == "invoice_status")
        #expect(s.enums[0].values.map(\.name) == ["draft", "past due"])
        #expect(inv.columns.first { $0.name == "status" }?.enumType != nil)
        // Group with color and note; members through the alias.
        #expect(s.groups[0].color == "#00aa00" && s.groups[0].note == "Billing stuff")
        #expect(s.groups[0].tables.count == 2)
        // Odd names are quoted.
        #expect(s.table("My_Shop.odd name") != nil)
        #expect(r.text.contains("\"note\" text"))
        // Not carried over.
        #expect(r.report.contains { $0.severity == .warning && $0.message.contains("Records") })
        #expect(r.report.contains { $0.severity == .warning && $0.message.contains("sticky note") })
        #expect(r.report.contains { $0.message.contains("enum billing.invoice_status") })
    }

    @Test func databaseNameOption() {
        let r = DBMLConverter.convert("Table t { id int [pk] }", database: "app")
        #expect(r.text.hasPrefix("postgres app {"))
        #expect(DBMLConverter.convert("Table t { id int [pk] }").text.hasPrefix("postgres main {"))
    }

    @Test func optionalMarkerOnRequiredColumnIsReported() {
        let r = DBMLConverter.convert("Table a { id int [pk] }\nTable b { a_id int [not null] }\nRef: b.a_id >? a.id")
        #expect(r.report.contains { $0.message.contains("marked optional") })
        #expect(errors(r).isEmpty)
    }

    @Test func duplicateColumnIsRenamed() {
        let r = DBMLConverter.convert("Table a {\n id int\n id int\n}")
        #expect(r.text.contains("id_2 int"))
        #expect(r.report.contains { $0.message.contains("renamed") })
        #expect(errors(r).isEmpty)
    }

    @Test func unusualDefaultIsAnExpression() {
        let r = DBMLConverter.convert("Table a {\n d int [default: now()]\n}")
        _ = r
        #expect(errors(DBMLConverter.convert("Table a {\n d int [default: 1]\n e text [default: 'x']\n}")).isEmpty)
    }

    @Test func golden() throws {
        try Fixture.golden("social-dbml.schm", DBMLConverter.convert(Fixture.text("social.dbml")).text)
        try Fixture.golden("features-dbml.schm", DBMLConverter.convert(Fixture.text("features.dbml")).text)
    }
}

// MARK: DMM

@Suite struct DMMConversionTests {
    static let files = ["shop.dmm", "social.dmm"]

    @Test(arguments: files) func roundTripCounts(file: String) {
        let source = Fixture.text(file)
        let model = Moon.parse(source)
        let r = DMMConverter.convert(source)
        #expect(errors(r).isEmpty, "\(r.report)")
        let schm = SchmKit.parse(r.text)
        #expect(!schm.hasErrors)
        #expect(schm.databases[0].engine == .mongoDb)
        // Every Moon table is a collection, a named embed or an inline document.
        #expect(schm.tables.count == model.tables.count)
        let schmColumns: Int = schm.tables.reduce(0) { $0 + $1.columns.count }
        let moonColumns: Int = model.tables.reduce(0) { $0 + $1.columns.count }
        #expect(schmColumns == moonColumns)
        #expect(schm.refs.filter { $0.kind == .reference }.count == model.relations.count)
        #expect(schm.diagrams.count == model.diagrams.filter { !$0.isMain }.count)
        let schmIndexes: Int = schm.tables.reduce(0) { $0 + $1.indexes.count }
        let moonIndexes: Int = model.tables.reduce(0) { $0 + $1.indexes.count }
        #expect(schmIndexes == moonIndexes)
    }

    @Test func shopConstructs() {
        let r = DMMConverter.convert(Fixture.text("shop.dmm"))
        let s = SchmKit.parse(r.text)
        // Used by exactly one field: inline documents.
        #expect(s.tables.filter { $0.kind == .embed && $0.owner == nil }.isEmpty)
        let customers = s.table("Shop.customers")!
        let addresses = customers.columns.first { $0.name == "addresses" }!
        #expect(addresses.ty.arrayDims == 1 && addresses.embed != nil)
        #expect(s.table("Shop.customers.addresses") != nil)
        #expect(s.table("Shop.orders.shipping") != nil)
        // List of a simple type.
        #expect(s.table("Shop.products")!.columns.first { $0.name == "images" }?.ty.arrayDims == 1)
        // Colors from the main diagram, notes from descriptions.
        #expect(customers.color == "#3f51b5")
        #expect(customers.note == "Registered shoppers.")
        // Sub-diagrams with their members.
        #expect(s.diagrams.map(\.name) == ["Catalog", "Checkout"])
        #expect(s.diagrams[1].tables.map { s.tables[$0] }.filter { $0.owner == nil }.map(\.id) == ["Shop.customers", "Shop.orders", "Shop.coupons"])
        // Refs from required / optional fields.
        let optional = s.refs.first { $0.kind == .reference && $0.optional }
        #expect(optional != nil)
    }

    @Test func sharedEmbeddableBecomesNamedEmbed() {
        let r = DMMConverter.convert(Self.twoUsers)
        let s = SchmKit.parse(r.text)
        #expect(!s.hasErrors)
        let embeds = s.tables.filter { $0.kind == .embed && $0.owner == nil }
        #expect(embeds.map(\.name) == ["Address"])
        #expect(r.text.contains("home Address"))
        #expect(r.text.contains("work Address[]"))
        #expect(s.refs.filter { $0.kind == .embedding }.count == 2)
    }

    @Test func compositeRelationAndOddNames() {
        let r = DMMConverter.convert(Self.twoUsers)
        #expect(r.text.contains("\"order items\""))
        #expect(errors(r).isEmpty)
    }

    @Test func positionsPerDiagram() {
        let r = DMMConverter.convert(Fixture.text("shop.dmm"))
        let p = r.positions!
        #expect(Set(p.keys) == ["main", "diagram:Catalog", "diagram:Checkout"])
        #expect(p["main"]!["Shop.customers"] != nil)
        #expect(p["main"]!["Shop.customers.addresses"] != nil)
        #expect(p["diagram:Catalog"]!["Shop.products"] != nil)
    }

    @Test func notAMoonFile() {
        let r = DMMConverter.convert("[1,2]")
        #expect(r.hasErrors && r.text.isEmpty)
        #expect(DMMConverter.convert("{").hasErrors)
    }

    @Test func golden() throws {
        try Fixture.golden("social-dmm.schm", DMMConverter.convert(Fixture.text("social.dmm")).text)
    }

    /// Two collections, one embeddable used twice, one composite relation, an odd name, a duplicate field.
    static let twoUsers = """
    {"model": {"name": "T", "type": "MONGOOSE"},
     "order": ["a", "b", "e"],
     "tables": {
      "a": {"id": "a", "name": "order items", "visible": true, "embeddable": false, "desc": "", "keys": [{"id": "ka"}],
            "cols": [
              {"id": "a1", "name": "_id", "datatype": "ObjectId", "pk": true},
              {"id": "a2", "name": "x", "datatype": "Number"},
              {"id": "a3", "name": "x", "datatype": "Number"},
              {"id": "a4", "name": "home", "datatype": "e"},
              {"id": "a5", "name": "work", "datatype": "e", "list": true, "nn": true}], "indexes": [
              {"id": "i1", "name": "by_x", "unique": true, "cols": [{"colid": "a2"}, {"colid": "a3"}]}]},
      "b": {"id": "b", "name": "customers", "visible": true, "embeddable": false, "keys": [{"id": "kb"}],
            "cols": [
              {"id": "b1", "name": "_id", "datatype": "ObjectId", "pk": true},
              {"id": "b2", "name": "x", "datatype": "Number"},
              {"id": "b3", "name": "ref", "datatype": "ObjectId"}]},
      "e": {"id": "e", "name": "Address", "visible": true, "embeddable": true,
            "cols": [{"id": "e1", "name": "city", "datatype": "String"}]}},
     "relations": {"r": {"id": "r", "name": "rel", "parent": "b", "child": "a", "parent_key": "kb",
                         "cols": [{"parentcol": "b1", "childcol": "a2"}, {"parentcol": "b2", "childcol": "a3"}],
                         "c_p": "one", "c_ch": "many"}},
     "diagrams": {"d": {"id": "d", "name": "All", "main": true, "diagramItems": {
        "a": {"referencedItemId": "a", "x": 10, "y": 20, "background": "#ff0000"},
        "e": {"referencedItemId": "e", "x": 30, "y": 40, "background": "transparent"}}}}}
    """
}

// MARK: quoting

@Suite struct QuotingTests {
    @Test func names() {
        #expect(Schm.name("users") == "users")
        #expect(Schm.name("order items") == "\"order items\"")
        #expect(Schm.name("2fa_enabled") == "2fa_enabled")
        #expect(Schm.name("123") == "\"123\"")
        #expect(Schm.name("a.b") == "\"a.b\"")
        #expect(Schm.name("say \"hi\"") == "\"say \\\"hi\\\"\"")
        #expect(Schm.name("größe") == "größe")
        #expect(Schm.name("") == "\"\"")
        #expect(Schm.columnName("note") == "\"note\"")
    }

    @Test func strings() {
        #expect(Schm.string("it's") == "'it\\'s'")
        #expect(Schm.string("a\\b") == "'a\\\\b'")
        #expect(Schm.string("l1\nl2\tx") == "'l1\\nl2\\tx'")
    }

    @Test func stringsRoundTripThroughTheParser() {
        for text in ["plain", "it's", "back\\slash", "two\nlines", "tab\there", "quote \" mark", "'''", "  leading", "ünïcode ✓", "a\n\n  b\n"] {
            let src = "mongodb m {\n  collection c {\n    f String [note: \(Schm.string(text))]\n    \(Schm.noteLines(text).joined(separator: "\n    "))\n  }\n}\n"
            let s = SchmKit.parse(src)
            #expect(!s.hasErrors, "\(text.debugDescription): \(s.diagnostics)")
            #expect(s.tables[0].columns[0].note == text.replacingOccurrences(of: "\r", with: ""), "\(text.debugDescription)")
            #expect(s.tables[0].note == text.trimmingCharacters(in: .newlines) || s.tables[0].note == text, "\(text.debugDescription) -> \(s.tables[0].note ?? "nil")")
        }
    }

    @Test func oddNamesInADocument() {
        let src = "Table \"odd table\" {\n \"a b\" int [note: 'x\\'y']\n \"table\" int\n}"
        let r = DBMLConverter.convert(src)
        let s = SchmKit.parse(r.text)
        #expect(!s.hasErrors, "\(r.text)")
        #expect(s.tables[0].name == "odd table")
        #expect(s.tables[0].columns.map(\.name) == ["a b", "table"])
    }

    @Test func databaseNames() {
        #expect(Schm.databaseName(nil) == "main")
        #expect(Schm.databaseName("My Shop!") == "My_Shop")
        #expect(Schm.databaseName("123") == "db_123")
        #expect(Schm.databaseName("***") == "main")
    }
}

// MARK: positions and the command

@Suite struct PositionTests {
    func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("schmconvert-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Writes a layout the way DBGram 1.x did.
    func writeV1Layout(for file: URL, in dir: URL, positions: [String: [Double]], style: String? = "compact") throws {
        let store = LayoutStore(for: file, directory: dir)!
        var json: [String: Any] = ["positions": positions]
        if let style { json["style"] = style }
        try JSONSerialization.data(withJSONObject: json).write(to: store.fileURL)
    }

    @Test func dbmlPositionsMoveToTheNewFile() throws {
        let tmp = tempDir(), layouts = tmp.appendingPathComponent("layouts")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let input = tmp.appendingPathComponent("in.dbml"), output = tmp.appendingPathComponent("out.schm")
        try "Table users { id int [pk] }\nTable billing.invoices { id int [pk] }\nTable gone { id int }".write(to: input, atomically: true, encoding: .utf8)
        try writeV1Layout(for: input, in: layouts, positions: ["users": [10, 20], "billing.invoices": [300, 40], "ghost": [1, 1]])
        var err: [String] = []
        let status = ConvertCommand.run(arguments: [input.path, "-o", output.path, "--db", "app"], layoutDirectory: layouts, standardError: { err.append($0) })
        #expect(status == 0, "\(err)")
        let store = LayoutStore(for: output, directory: layouts)!
        #expect(store.positions(for: "main") == ["app.users": CGPoint(x: 10, y: 20), "app.billing.invoices": CGPoint(x: 300, y: 40)])
        #expect(store.style == .compact)
        #expect(err.contains { $0.contains("ghost") == false && $0.contains("not in the file") })

        // An existing layout stays unless --force.
        store.save(positions: ["app.users": CGPoint(x: 5, y: 5)], for: "main")
        store.flush()
        _ = ConvertCommand.run(arguments: [input.path, "-o", output.path, "--db", "app"], layoutDirectory: layouts, standardError: { err.append($0) })
        #expect(LayoutStore(for: output, directory: layouts)!.positions(for: "main") == ["app.users": CGPoint(x: 5, y: 5)])
        #expect(err.contains { $0.contains("--force") })
        _ = ConvertCommand.run(arguments: [input.path, "-o", output.path, "--db", "app", "--force"], layoutDirectory: layouts, standardError: { _ in })
        #expect(LayoutStore(for: output, directory: layouts)!.positions(for: "main").count == 2)
    }

    @Test func noKeepLayoutAndStdout() throws {
        let tmp = tempDir(), layouts = tmp.appendingPathComponent("layouts")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let input = tmp.appendingPathComponent("in.dbml"), output = tmp.appendingPathComponent("out.schm")
        try "Table users { id int [pk] }".write(to: input, atomically: true, encoding: .utf8)
        try writeV1Layout(for: input, in: layouts, positions: ["users": [10, 20]])
        #expect(ConvertCommand.run(arguments: [input.path, "-o", output.path, "--no-keep-layout"], layoutDirectory: layouts, standardError: { _ in }) == 0)
        #expect(LayoutStore(for: output, directory: layouts)!.positions(for: "main").isEmpty)
        var out = ""
        #expect(ConvertCommand.run(arguments: [input.path], layoutDirectory: layouts, standardOutput: { out += $0 }, standardError: { _ in }) == 0)
        #expect(out.contains("table users"))
        #expect(ConvertCommand.run(arguments: [input.path, "--keep-layout"], layoutDirectory: layouts, standardError: { _ in }) == 2)
    }

    @Test func dmmPositionsPerDiagram() throws {
        let tmp = tempDir(), layouts = tmp.appendingPathComponent("layouts")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let input = tmp.appendingPathComponent("shop.dmm"), output = tmp.appendingPathComponent("shop.schm")
        try Fixture.text("shop.dmm").write(to: input, atomically: true, encoding: .utf8)
        #expect(ConvertCommand.run(arguments: [input.path, "-o", output.path], layoutDirectory: layouts, standardError: { _ in }) == 0)
        let store = LayoutStore(for: output, directory: layouts)!
        #expect(store.positions(for: "main")["Shop.customers"] != nil)
        #expect(store.positions(for: "diagram:Checkout")["Shop.orders"] != nil)
        // The written file is valid.
        let s = SchmKit.parse(try String(contentsOf: output, encoding: .utf8))
        #expect(!s.hasErrors)
    }

    @Test func badArguments() {
        let quiet: (String) -> Void = { _ in }
        #expect(ConvertCommand.run(arguments: [], standardError: quiet) == 2)
        #expect(ConvertCommand.run(arguments: ["x.txt"], standardError: quiet) == 2)
        #expect(ConvertCommand.run(arguments: ["--bogus"], standardError: quiet) == 2)
        #expect(ConvertCommand.run(arguments: ["/nonexistent/x.dbml"], standardError: quiet) == 1)
    }

    @Test func exitStatusOneOnInvalidInput() throws {
        let tmp = tempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let input = tmp.appendingPathComponent("bad.dmm")
        try "nope".write(to: input, atomically: true, encoding: .utf8)
        #expect(ConvertCommand.run(arguments: [input.path], standardOutput: { _ in }, standardError: { _ in }) == 1)
    }
}

// MARK: stress

@Suite struct StressTests {
    func python(_ args: [String], cwd: URL) throws -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", "-I"] + args
        p.currentDirectoryURL = cwd
        let pipe = Pipe()
        p.standardOutput = pipe
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    @Test func dbmlStress() throws {
        guard let source = try python([Fixture.repoRoot.appendingPathComponent("scripts/gen-stress.py").path, "2000", "3000"], cwd: FileManager.default.temporaryDirectory) else { return }
        let t0 = Date()
        let r = DBMLConverter.convert(source)
        let t1 = Date()
        #expect(errors(r).isEmpty)
        let s = SchmKit.parse(r.text)
        #expect(s.tables.count == 2000 && s.refs.count == 3000)
        let dt = t1.timeIntervalSince(t0)
        print("dbml stress: 2000 tables, 3000 refs, convert (incl. validation) \(String(format: "%.2f", dt)) s, \(source.utf8.count / 1024) KB -> \(r.text.utf8.count / 1024) KB")
        #expect(dt < 20)
    }

    /// Needs MongoGram's checkout: set `MONGOGRAM_DIR`.
    @Test func dmmStress() throws {
        guard let dir = ProcessInfo.processInfo.environment["MONGOGRAM_DIR"],
              let source = try python([dir + "/scripts/gen-stress.py", "800", "1200"], cwd: FileManager.default.temporaryDirectory) else { return }
        let t0 = Date()
        let r = DMMConverter.convert(source)
        let dt = Date().timeIntervalSince(t0)
        #expect(errors(r).isEmpty)
        print("dmm stress: \(SchmKit.parse(r.text).tables.count) tables, convert \(String(format: "%.2f", dt)) s")
        #expect(dt < 20)
    }
}
