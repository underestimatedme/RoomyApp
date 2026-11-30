// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main
struct OperationLogStoreTests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "roomy-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OperationLogStore(url: root.appendingPathComponent("nested/operations.jsonl"))
        let empty = try store.recent()
        precondition(empty.isEmpty)
        try store.append(["at": "first", "ok": true, "path": "/tmp/one"])
        try store.append(["at": "second", "ok": false, "path": "/tmp/two"])
        let latest = try store.recent(limit: 1)
        precondition(latest.count == 1 && latest[0]["at"] as? String == "second")
        let all = try store.recent()
        precondition(all.count == 2)
        print("operation log store ok")
    }
}
