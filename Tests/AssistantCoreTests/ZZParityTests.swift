@testable import AssistantCore
import XCTest

final class ZZParityTests: XCTestCase {
    func testParity() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("corpus.json")
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[Any]])
        func check(_ kind: DatabaseKind) -> QueryCheck {
            func table(_ name: String, _ columns: String...) -> DatabaseOutline.Table {
                .init(schema: kind == .postgres ? "public" : "", name: name, columns: columns.map { .init(name: $0, type: $0.hasSuffix("_values") ? "jsonb" : "text") })
            }
            return QueryCheck(kind: kind, hidden: HiddenColumns(), outline: DatabaseOutline(kind: kind, version: "1", tables: [
                table("users", "id", "email", "password_hash", "api_token"), table("orders", "id", "number", "status", "invoice_id", "amount", "created_at", "customer_id"),
                table("invoices", "id", "number", "status", "due_date", "total", "customer_name"), table("audit_log", "id", "old_values", "new_values", "changed_at", "record_id"),
                table("settings", "id", "name", "value"), table("history", "id", "record_id", "field", "old_value", "new_value", "changed_at"),
                table("payments", "id", "invoice_id", "amount", "paid_at"), table("customers", "id", "name", "city")]))
        }
        var wrong = 0
        let checks = Dictionary(uniqueKeysWithValues: DatabaseKind.allCases.map { ($0.rawValue, check($0)) })
        for entry in list {
            let kind = entry[0] as! String, sql = entry[1] as! String, wanted = entry[2] as! Bool, values = entry[3] as! [String]
            var passed = false, found: [String] = [], reason = ""
            do { let result = try checks[kind]!.pass(sql); passed = true; found = result.values.sorted() } catch { reason = error.localizedDescription }
            if passed != wanted || (passed && found != values) {
                wrong += 1
                if wrong <= 60 { print("PARITY \(kind) swift=\(passed) \(found) python=\(wanted) \(values) \(reason) | \(sql.debugDescription)") }
            }
        }
        print("PARITY wrong \(wrong) of \(list.count)")
        XCTAssertEqual(wrong, 0)
    }
}
