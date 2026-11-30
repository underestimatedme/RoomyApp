// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main enum ReleaseAuthorServiceTests {
    static func main() throws {
        let domain = "roomy.author-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let now = Date()
        let date = ISO8601DateFormatter()
        let text = ["zh": "测试", "en": "Test"]
        let item: [String: Any] = ["id": "notice", "revision": 2, "title": text, "body": text,
                                   "startsAt": date.string(from: now.addingTimeInterval(-86400)),
                                   "endsAt": date.string(from: now.addingTimeInterval(7 * 86400))]
        let product: [String: Any] = ["id": "demo", "title": text, "body": text, "url": "https://example.org/"]
        func envelope(_ products: [[String: Any]], _ items: [[String: Any]]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["code": "OK", "data": [
                "schemaVersion": 1, "products": products, "announcements": items]])
        }
        var bytes: Data? = try envelope([product], [item])
        var calls = 0
        var fail = false
        var sentTag: String?
        let service = ReleaseAuthorService(defaults: defaults, endpoint: URL(string: "https://example.org/feed")) { _, etag in
            calls += 1
            sentTag = etag
            if fail { throw URLError(.notConnectedToInternet) }
            return (bytes, "fixture-etag")
        }
        func count(_ model: [String: Any], _ key: String) -> Int { (model[key] as? [[String: Any]])?.count ?? -1 }

        defaults.set(false, forKey: "enabled")
        let off = try service.content(["refresh": true], now: now)
        precondition(calls == 0 && count(off, "products") == 0)
        let enabled = try service.content(["enabled": true], now: now)
        precondition(calls == 1 && sentTag == nil && count(enabled, "products") == 1 && count(enabled, "announcements") == 1)
        let popupArgs: [String: Any] = ["id": "notice", "revision": 2]
        defaults.set(now.addingTimeInterval(-3600).timeIntervalSince1970, forKey: "lastPopupAt")
        precondition(!service.markShown(popupArgs, now: now))
        defaults.removeObject(forKey: "lastPopupAt")
        precondition(service.markShown(popupArgs, now: now))
        precondition(!service.markShown(popupArgs, now: now.addingTimeInterval(86401)))
        precondition(defaults.dictionary(forKey: "seen")?["notice:2"] != nil)
        let muted = try service.content(["popups": false], now: now)
        precondition(count(muted, "products") == 1 && count(muted, "announcements") == 0)
        bytes = nil // HTTP 304.
        let cached = try service.content(["refresh": true], now: now.addingTimeInterval(300))
        precondition(sentTag == "fixture-etag" && count(cached, "products") == 1)
        fail = true
        let offline = try service.content(["refresh": true], now: now.addingTimeInterval(600))
        precondition(count(offline, "products") == 1)
        let expired = try service.content(["refresh": true], now: now.addingTimeInterval(90000))
        precondition(count(expired, "products") == 0)
        fail = false
        bytes = try envelope([], [])
        let withdrawn = try service.content(["refresh": true], now: now.addingTimeInterval(90600))
        precondition(count(withdrawn, "products") == 0 && count(withdrawn, "announcements") == 0)
        print("Release author opt-out, cached feed, withdrawal, and popup limits passed")
    }
}
