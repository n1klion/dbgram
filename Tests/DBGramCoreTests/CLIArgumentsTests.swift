import XCTest

@testable import DBGramCore

final class CLIArgumentsTests: XCTestCase {
    private func error(_ body: () throws -> Any) -> CLIError? {
        do { _ = try body(); return nil } catch { return error as? CLIError }
    }

    // MARK: options

    func testOptionsSplitPositionalFlagsAndValues() throws {
        let o = try CLIOptions.parse(["a", "--x", "1", "--y=2", "-", "--f", "b"], valued: ["--x", "--y"], flagged: ["--f"])
        XCTAssertEqual(o.positional, ["a", "-", "b"])
        XCTAssertEqual(o["--x"], "1")
        XCTAssertEqual(o["--y"], "2")
        XCTAssertTrue(o.has("--f"))
    }

    func testDoubleDashEndsOptions() throws {
        let o = try CLIOptions.parse(["--", "--weird.schm"], flagged: ["--f"])
        XCTAssertEqual(o.positional, ["--weird.schm"])
    }

    func testFlagWithValueIsAnError() {
        XCTAssertEqual(error { try CLIArguments.parseCheck(["a", "--json=1"]) }?.message, "option `--json` doesn't take a value")
    }

    // MARK: open

    func testOpenParsesEverything() throws {
        let a = try CLIArguments.parseOpen(["f.schm", "--table", "shop.orders", "--diagram", "D", "--ref", "orders.id"])
        XCTAssertEqual(a, OpenArguments(files: ["f.schm"], table: "shop.orders", diagram: "D", group: nil, ref: "orders.id"))
        XCTAssertTrue(a.focusesSomething)
        let g = try CLIArguments.parseOpen(["f.schm", "--group", "G"])
        XCTAssertEqual(g.group, "G")
    }

    func testOpenSeveralFilesWithoutFocus() throws {
        let a = try CLIArguments.parseOpen(["a.schm", "b.schm"])
        XCTAssertEqual(a.files, ["a.schm", "b.schm"])
        XCTAssertFalse(a.focusesSomething)
    }

    func testOpenErrors() {
        XCTAssertEqual(error { try CLIArguments.parseOpen([]) }, CLIError("open: expected a FILE"))
        XCTAssertEqual(error { try CLIArguments.parseOpen(["f", "--nope"]) }, CLIError("unknown option `--nope`"))
        XCTAssertEqual(error { try CLIArguments.parseOpen(["f", "--table"]) }, CLIError("option `--table` needs a value"))
        XCTAssertEqual(error { try CLIArguments.parseOpen(["f", "--diagram", "a", "--group", "b"]) }?.status, 2)
        XCTAssertTrue(error { try CLIArguments.parseOpen(["f", "--diagram", "a", "--group", "b"]) }!.message.contains("can't be used together"))
        XCTAssertTrue(error { try CLIArguments.parseOpen(["a", "b", "--table", "t"]) }!.message.contains("single file"))
    }

    // MARK: check

    func testCheckParses() throws {
        XCTAssertEqual(try CLIArguments.parseCheck(["a", "b", "--json", "--strict"]), CheckArguments(files: ["a", "b"], json: true, strict: true))
        XCTAssertEqual(try CLIArguments.parseCheck(["a"]), CheckArguments(files: ["a"], json: false, strict: false))
    }

    func testCheckErrors() {
        XCTAssertEqual(error { try CLIArguments.parseCheck([]) }, CLIError("check: expected at least one FILE"))
        XCTAssertEqual(error { try CLIArguments.parseCheck(["--json"]) }, CLIError("check: expected at least one FILE"))
        XCTAssertEqual(error { try CLIArguments.parseCheck(["a", "--fix"]) }, CLIError("unknown option `--fix`"))
    }

    // MARK: render

    func testRenderDefaultsAndOptions() throws {
        let d = try CLIArguments.parseRender(["a.schm", "o.png"])
        XCTAssertEqual(d, RenderArguments(input: "a.schm", output: "o.png", diagram: nil, group: nil, style: .leftRight, dark: false, scale: 2))
        let r = try CLIArguments.parseRender(["a.schm", "o.png", "--dark", "--scale", "1.5", "--style", "pipeline", "--group", "G"])
        XCTAssertEqual(r.style, .pipeline)
        XCTAssertEqual(r.scale, 1.5)
        XCTAssertTrue(r.dark)
        XCTAssertEqual(r.group, "G")
        XCTAssertEqual(try CLIArguments.parseRender(["a", "b", "--diagram", "D"]).diagram, "D")
    }

    func testStyleSpellings() {
        for s in ["left-right", "leftRight", "left_to_right", "LEFT-RIGHT"] { XCTAssertEqual(LayoutStyle(cliName: s), .leftRight, s) }
        XCTAssertEqual(LayoutStyle(cliName: "pipeline"), .pipeline)
        XCTAssertEqual(LayoutStyle(cliName: "compact"), .compact)
        XCTAssertNil(LayoutStyle(cliName: "wide"))
    }

    func testRenderErrors() {
        XCTAssertEqual(error { try CLIArguments.parseRender(["a"]) }, CLIError("render: expected FILE and OUT.png"))
        XCTAssertEqual(error { try CLIArguments.parseRender(["a", "b", "c"]) }?.status, 2)
        XCTAssertEqual(error { try CLIArguments.parseRender(["a", "b", "--style", "wide"]) },
                       CLIError("unknown style `wide`; expected left-right, pipeline, compact"))
        XCTAssertEqual(error { try CLIArguments.parseRender(["a", "b", "--scale"]) }, CLIError("option `--scale` needs a value"))
        for bad in ["0", "-1", "abc", "nan"] {
            XCTAssertNotNil(error { try CLIArguments.parseRender(["a", "b", "--scale", bad]) }, bad)
        }
        XCTAssertNotNil(error { try CLIArguments.parseRender(["a", "b", "--diagram", "x", "--group", "y"]) })
        XCTAssertEqual(error { try CLIArguments.parseRender(["a", "b", "--png"]) }, CLIError("unknown option `--png`"))
    }

    // MARK: guide

    func testGuide() throws {
        XCTAssertEqual(try CLIArguments.parseGuide([]), GuideArguments(path: false))
        XCTAssertEqual(try CLIArguments.parseGuide(["--path"]), GuideArguments(path: true))
        XCTAssertEqual(error { try CLIArguments.parseGuide(["x"]) }?.status, 2)
        XCTAssertEqual(error { try CLIArguments.parseGuide(["--what"]) }, CLIError("unknown option `--what`"))
    }

    // MARK: links

    func testOpenRequestLinkRoundTrip() throws {
        let r = OpenRequest(file: URL(fileURLWithPath: "/tmp/my schema.schm"), diagram: "Check out", group: "g", table: "shop.orders", ref: "shop.orders.id")
        XCTAssertEqual(OpenRequest(url: r.url), r)
        let url = try XCTUnwrap(URL(string: "dbgram://open?path=/tmp/a.schm&diagram=Events&table=&ref="))
        XCTAssertEqual(OpenRequest(url: url), OpenRequest(file: URL(fileURLWithPath: "/tmp/a.schm"), diagram: "Events"))
        XCTAssertNil(OpenRequest(url: URL(string: "dbgram://open?diagram=x")!))
        XCTAssertNil(OpenRequest(url: URL(string: "https://open?path=/a")!))
        XCTAssertFalse(OpenRequest(file: r.file).focusesSomething)
    }

    func testGuideLocatorFindsDocsFromBuildFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("guide-\(UUID().uuidString)")
        let bin = root.appendingPathComponent(".build/debug")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let exe = bin.appendingPathComponent("DBGram")
        XCTAssertNil(GuideLocator.locate(executable: exe, currentDirectory: bin))
        let guide = root.appendingPathComponent("docs/writing-schemas.md")
        try "x".write(to: guide, atomically: true, encoding: .utf8)
        XCTAssertEqual(GuideLocator.locate(executable: exe, currentDirectory: bin)?.resolvingSymlinksInPath(), guide.resolvingSymlinksInPath())
        // The app bundle wins.
        let res = root.appendingPathComponent("D.app/Contents/Resources")
        try FileManager.default.createDirectory(at: res, withIntermediateDirectories: true)
        try "y".write(to: res.appendingPathComponent("writing-schemas.md"), atomically: true, encoding: .utf8)
        let found = GuideLocator.locate(executable: root.appendingPathComponent("D.app/Contents/MacOS/DBGram"), currentDirectory: bin)
        XCTAssertEqual(found?.lastPathComponent, "writing-schemas.md")
        XCTAssertTrue(found?.path.contains("D.app/Contents/Resources") == true)
    }
}
