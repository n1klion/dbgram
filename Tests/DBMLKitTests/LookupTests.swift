import Testing
@testable import DBMLKit

@Test func findsTablesGroupsAndRefsByName() {
    let s = DBML.parse("""
    Table shop.orders as O {
      id int [pk]
      customer_id int [ref: > Customers.id]
    }
    Table Customers { id int [pk] }
    TableGroup Sales { shop.orders }
    """)
    #expect(s.findTable("shop.orders")?.id == "shop.orders")
    #expect(s.findTable("O")?.id == "shop.orders")
    #expect(s.findTable("customers")?.id == "Customers")
    #expect(s.findTable("nope") == nil)
    #expect(s.findGroup("sales")?.name == "Sales")
    #expect(s.findRef("shop.orders.customer_id") == 0)
    #expect(s.findRef("customers.id") == 0)
    #expect(s.findRef("Customers.missing") == nil)
    #expect(s.findRef("orders") == nil)
}
