// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main
struct ProbeVerificationTests {
    static func main() throws {
        let good: [String: Any] = ["pong": true, "echo": "probe", "errorPathWorks": true,
            "trashGuard": true, "stateOk": true, "reviewedCount": 0,
            "href": "web/index.html", "title": "Roomy 腾地儿", "bodyLen": 1,
            "hasCache": false, "errors": []]
        func encoded(_ value: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        }
        func expect(_ condition: Bool, _ message: String) {
            if !condition { fputs("FAIL: \(message)\n", stderr); exit(1) }
        }
        expect(isValidStartupProbe(try encoded(good)), "fresh-install success accepted")
        for flag in ["pong", "errorPathWorks", "trashGuard", "stateOk"] {
            var failed = good; failed[flag] = false
            expect(!isValidStartupProbe(try encoded(failed)), "failed \(flag) rejected")
            failed[flag] = 1
            expect(!isValidStartupProbe(try encoded(failed)), "numeric \(flag) rejected")
        }
        for (key, value) in [("echo", "wrong" as Any), ("reviewedCount", -1),
                             ("bodyLen", 0), ("href", "other/index.html"),
                             ("title", ""), ("errors", ["page failed"])] {
            var failed = good; failed[key] = value
            expect(!isValidStartupProbe(try encoded(failed)), "invalid \(key) rejected")
        }
        for key in good.keys where key != "hasCache" {
            var failed = good; failed.removeValue(forKey: key)
            expect(!isValidStartupProbe(try encoded(failed)), "missing \(key) rejected")
        }
        for invalid: Any? in [nil, 42, "PROBE-ERR native failed", "{", "null", "[]"] {
            expect(!isValidStartupProbe(invalid), "non-result rejected")
        }
        print("startup probe verification ok")
    }
}
