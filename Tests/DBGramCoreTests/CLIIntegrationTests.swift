import ImageIO
import XCTest

/// Runs the built `DBGram` executable, as scripts and agents do.
final class CLIIntegrationTests: XCTestCase {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let fixtures = repo.appendingPathComponent("Tests/SchmKitTests/Fixtures")
    var shop: String { Self.repo.appendingPathComponent("samples/shop-postgres.schm").path }

    func executable() throws -> URL {
        let url = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("DBGram")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: url.path), "DBGram executable not built next to the tests")
        return url
    }

    struct Result { var out: String; var err: String; var status: Int32 }

    func run(_ args: [String], stdin: String? = nil) throws -> Result {
        let p = Process()
        p.executableURL = try executable()
        p.arguments = args
        p.currentDirectoryURL = Self.repo
        let o = Pipe(), e = Pipe(), i = Pipe()
        p.standardOutput = o
        p.standardError = e
        p.standardInput = i
        try p.run()
        if let stdin { i.fileHandleForWriting.write(Data(stdin.utf8)) }
        try i.fileHandleForWriting.close()
        // Read before waiting: a full pipe would block the child.
        let out = o.fileHandleForReading.readDataToEndOfFile(), err = e.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Result(out: String(decoding: out, as: UTF8.self), err: String(decoding: err, as: UTF8.self), status: p.terminationStatus)
    }

    func broken(_ name: String) -> String { Self.fixtures.appendingPathComponent("broken/\(name).schm").path }

    func pngSize(_ url: URL) throws -> (Int, Int) {
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        return (props[kCGImagePropertyPixelWidth] as? Int ?? 0, props[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    func testCheck() throws {
        let ok = try run(["check", shop])
        XCTAssertEqual(ok.status, 0)
        XCTAssertEqual(ok.out, "")

        let bad = try run(["check", broken("ambiguous-table")])
        XCTAssertEqual(bad.status, 1)
        XCTAssertTrue(bad.out.hasPrefix("\(broken("ambiguous-table")):10:21: error[ambiguous]: "), bad.out)
        XCTAssertEqual(bad.out.split(separator: "\n").count, 2)
    }

    func testCheckJSONAndStrict() throws {
        let r = try run(["check", "--json", shop, broken("ambiguous-table")])
        XCTAssertEqual(r.status, 1)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [[String: Any]])
        XCTAssertEqual(json.count, 2)
        XCTAssertEqual(json[1]["file"] as? String, broken("ambiguous-table"))
        XCTAssertEqual((json[1]["diagnostics"] as? [[String: Any]])?.count, 2)

        let warn = Self.fixtures.appendingPathComponent("broken/embed-cycle.schm").path
        let loose = try run(["check", warn]), strict = try run(["check", "--strict", warn])
        XCTAssertEqual(loose.status, 0, loose.out)
        XCTAssertEqual(strict.status, 1)
    }

    func testCheckStdinAndUnreadable() throws {
        XCTAssertEqual(try run(["check", "-"], stdin: "postgres d { table t { id int } }").status, 0)
        let bad = try run(["check", "-"], stdin: "table (")
        XCTAssertEqual(bad.status, 1)
        XCTAssertTrue(bad.out.hasPrefix("-:1:"), bad.out)
        let missing = try run(["check", "/nonexistent/x.schm"])
        XCTAssertEqual(missing.status, 2)
        XCTAssertTrue(missing.err.contains("/nonexistent/x.schm: no such file"), missing.err)
    }

    func testRender() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dbgram-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let one = dir.appendingPathComponent("one.png"), two = dir.appendingPathComponent("two.png")
        XCTAssertEqual(try run(["render", shop, one.path, "--scale", "1"]).status, 0)
        XCTAssertEqual(try run(["render", shop, two.path, "--scale", "2", "--dark", "--style", "compact"]).status, 0)
        XCTAssertGreaterThan(try Data(contentsOf: one).count, 1000)
        // The compact layout differs, so only check each file is a PNG of a sensible size; same layout is compared below.
        let (w1, h1) = try pngSize(one)
        XCTAssertGreaterThan(w1, 100)
        XCTAssertGreaterThan(h1, 100)

        let same = dir.appendingPathComponent("same.png"), double = dir.appendingPathComponent("double.png")
        XCTAssertEqual(try run(["render", shop, same.path, "--scale", "1", "--group", "orders"]).status, 0)
        XCTAssertEqual(try run(["render", shop, double.path, "--scale", "2", "--group", "orders"]).status, 0)
        let a = try pngSize(same), b = try pngSize(double)
        XCTAssertEqual(Double(b.0), Double(a.0) * 2, accuracy: 2)
        XCTAssertEqual(Double(b.1), Double(a.1) * 2, accuracy: 2)
        XCTAssertLessThan(a.0, w1, "a group is smaller than the whole diagram")
    }

    func testRenderBadNamesAndArguments() throws {
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("never-\(UUID().uuidString).png").path
        let typo = try run(["render", shop, png, "--group", "ordrs"])
        XCTAssertEqual(typo.status, 1)
        XCTAssertTrue(typo.err.contains("did you mean 'orders'?"), typo.err)
        XCTAssertFalse(FileManager.default.fileExists(atPath: png))
        XCTAssertEqual(try run(["render", shop, png, "--style", "wide"]).status, 2)
        XCTAssertEqual(try run(["render", shop]).status, 2)
        XCTAssertEqual(try run(["render", shop, png, "--diagram", "a", "--group", "b"]).status, 2)
    }

    func testLegacyRenderSpelling() throws {
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: png) }
        XCTAssertEqual(try run(["--render", shop, png.path, "--scale", "1", "--style", "leftRight"]).status, 0)
        XCTAssertGreaterThan(try Data(contentsOf: png).count, 1000)
    }

    func testOpenValidatesBeforeOpening() throws {
        let typo = try run(["open", shop, "--table", "ordrs"])
        XCTAssertEqual(typo.status, 1)
        XCTAssertTrue(typo.err.contains("did you mean 'shop.orders'?"), typo.err)
        XCTAssertTrue(typo.err.contains("valid tables:"), typo.err)
        XCTAssertEqual(try run(["open", shop, "--group", "x", "--diagram", "y"]).status, 2)
        XCTAssertEqual(try run(["open", "/nonexistent/x.schm"]).status, 1)
        XCTAssertEqual(try run(["open"]).status, 2)
    }

    func testGuideHelpVersion() throws {
        let guide = try run(["guide"])
        XCTAssertEqual(guide.status, 0)
        XCTAssertEqual(guide.out, try String(contentsOf: Self.repo.appendingPathComponent("docs/writing-schemas.md"), encoding: .utf8))
        let path = try run(["guide", "--path"])
        XCTAssertEqual(path.status, 0)
        XCTAssertTrue(path.out.hasSuffix("docs/writing-schemas.md\n"), path.out)

        for cmd in ["help", "--help", "-h"] {
            let h = try run([cmd])
            XCTAssertEqual(h.status, 0)
            for word in ["dbgram open", "dbgram check", "dbgram render", "dbgram guide", ".schm"] { XCTAssertTrue(h.out.contains(word), "\(cmd): \(word)") }
        }
        let v = try run(["--version"])
        XCTAssertEqual(v.status, 0)
        XCTAssertTrue(v.out.hasPrefix("dbgram "), v.out)
    }

    func testBadArgumentsExitWith2() throws {
        for args in [["check"], ["check", "--bogus", "f"], ["guide", "extra"], ["guide", "--nope"], ["render", "a", "b", "--scale", "0"]] {
            let r = try run(args)
            XCTAssertEqual(r.status, 2, "\(args)")
            XCTAssertTrue(r.err.hasPrefix("dbgram: "), r.err)
        }
    }
}
