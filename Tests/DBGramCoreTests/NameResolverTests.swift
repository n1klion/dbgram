import SchmKit
import XCTest

@testable import DBGramCore

final class NameResolverTests: XCTestCase {
    static let source = """
    postgres a {
      table users { id int [pk] }
      table orders { id int [pk]
        user_id int }
      table billing.invoices { id int [pk]
        order_id int }
    }
    postgres b {
      table users { id int [pk] }
    }
    ref: a.orders.user_id > a.users.id
    ref: a.billing.invoices.order_id > a.orders.id
    group sales { a.orders, a.billing.invoices }
    group People { a.users, b.users }
    diagram "Checkout" { a.orders, a.users }
    """

    var resolver: NameResolver {
        let s = SchmKit.parse(Self.source)
        XCTAssertTrue(s.diagnostics.isEmpty, s.diagnostics.map(\.description).joined(separator: "\n"))
        return NameResolver(file: s)
    }

    func testTables() {
        let r = resolver
        XCTAssertEqual(r.table("a.orders"), .found("a.orders"))
        XCTAssertEqual(r.table("orders"), .found("a.orders"))
        XCTAssertEqual(r.table("ORDERS"), .found("a.orders"))
        XCTAssertEqual(r.table("billing.invoices"), .found("a.billing.invoices"))
        XCTAssertEqual(r.table("invoices"), .found("a.billing.invoices"))
        XCTAssertEqual(r.table("users"), .ambiguous(["a.users", "b.users"]))
        XCTAssertEqual(r.table("b.users"), .found("b.users"))
    }

    func testTableTypos() {
        let r = resolver
        XCTAssertEqual(r.table("ordrs"), .notFound(suggestion: "a.orders"))
        XCTAssertEqual(r.table("a.invoces"), .notFound(suggestion: "a.billing.invoices"))
        XCTAssertEqual(r.table("zzzzzz"), .notFound(suggestion: nil))
        XCTAssertEqual(r.table(""), .notFound(suggestion: nil))
    }

    func testDiagramsAndGroups() {
        let r = resolver
        XCTAssertEqual(r.diagram("Checkout"), .found("Checkout"))
        XCTAssertEqual(r.diagram("checkout"), .found("Checkout"))
        XCTAssertEqual(r.diagram("Checkot"), .notFound(suggestion: "Checkout"))
        XCTAssertEqual(r.group("people"), .found("People"))
        XCTAssertEqual(r.group("sale"), .notFound(suggestion: "sales"))
        XCTAssertEqual(r.group("nothing like it"), .notFound(suggestion: nil))
    }

    func testRefs() {
        let r = resolver
        XCTAssertEqual(r.ref("a.orders.user_id"), .found("a.orders.user_id"))
        XCTAssertEqual(r.ref("orders.user_id"), .found("a.orders.user_id"))
        XCTAssertEqual(r.ref("orders.USER_ID"), .found("a.orders.user_id"))
        // The referenced end works too.
        XCTAssertEqual(r.ref("users.id"), .ambiguous(["a.users.id", "b.users.id"]))
        XCTAssertEqual(r.ref("a.users.id"), .found("a.users.id"))
        XCTAssertEqual(r.ref("invoices.order_id"), .found("a.billing.invoices.order_id"))
        XCTAssertEqual(r.ref("orders.user_idd"), .notFound(suggestion: "a.orders.user_id"))
        XCTAssertEqual(r.ref("zzz"), .notFound(suggestion: nil))
        // A column without a relationship isn't a match.
        if case .notFound = r.ref("a.orders.nothing") {} else { XCTFail() }
    }

    func testResolveCanonicalNames() throws {
        let n = try resolver.resolve(table: "orders", diagram: "checkout", ref: "orders.user_id", path: "f.schm")
        XCTAssertEqual(n, .init(table: "a.orders", diagram: "Checkout", group: nil, ref: "a.orders.user_id"))
        XCTAssertEqual(n.view, .diagram("Checkout"))
        XCTAssertEqual(try resolver.resolve(group: "sales", path: "f").view, .group("sales"))
        XCTAssertEqual(try resolver.resolve(path: "f").view, .main)
    }

    func testResolveFailureMessages() {
        func fail(_ body: () throws -> Any) -> CLIError { do { _ = try body(); XCTFail("no error"); return CLIError("") } catch { return error as! CLIError } }
        let typo = fail { try self.resolver.resolve(table: "ordrs", path: "f.schm") }
        XCTAssertEqual(typo.status, 1)
        XCTAssertTrue(typo.message.hasPrefix("f.schm: no table 'ordrs'; did you mean 'a.orders'?"), typo.message)
        XCTAssertTrue(typo.message.contains("valid tables: a.users, a.orders, a.billing.invoices, b.users"), typo.message)

        let amb = fail { try self.resolver.resolve(table: "users", path: "f.schm") }
        XCTAssertEqual(amb.message, "f.schm: table 'users' is ambiguous: it matches a.users, b.users; write the full name")

        XCTAssertTrue(fail { try self.resolver.resolve(diagram: "Nope", path: "f") }.message.contains("valid diagrams: Checkout"))
        XCTAssertTrue(fail { try self.resolver.resolve(group: "Nope", path: "f") }.message.contains("valid groups: sales, People"))
        XCTAssertTrue(fail { try self.resolver.resolve(ref: "orders", path: "f") }.message.contains("DB.TABLE.COLUMN"))
    }

    func testTableMustBeInTheChosenView() {
        XCTAssertThrowsError(try resolver.resolve(table: "a.billing.invoices", diagram: "Checkout", path: "f")) {
            XCTAssertEqual(($0 as? CLIError)?.message, "f: table 'a.billing.invoices' is not in diagram 'Checkout'")
        }
        XCTAssertThrowsError(try resolver.resolve(table: "a.users", group: "sales", path: "f")) {
            XCTAssertEqual(($0 as? CLIError)?.message, "f: table 'a.users' is not in group 'sales'")
        }
        XCTAssertThrowsError(try resolver.resolve(group: "sales", ref: "a.orders.user_id", path: "f")) {
            XCTAssertEqual(($0 as? CLIError)?.message, "f: relationship 'a.orders.user_id' is not inside group 'sales'")
        }
        XCTAssertNoThrow(try resolver.resolve(table: "orders", group: "sales", path: "f"))
    }

    func testEmptyFileHasNoNames() {
        let r = NameResolver(file: SchmKit.parse(""))
        XCTAssertTrue(r.failure(.group, "x", r.group("x"), path: "f").message.contains("the file has no groups"))
    }
}
