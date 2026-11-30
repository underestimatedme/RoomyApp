// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Downloads only the configured public text feed. An ephemeral session sends no cookies, credentials or local state.
private final class AuthorDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private var data = Data()
    private var response: HTTPURLResponse?
    private var error: Error?
    private static let byteLimit = 128 * 1024

    static func fetch(_ url: URL, etag: String?) throws -> (Data?, String?) {
        guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
            throw URLError(.badURL)
        }
        let delegate = AuthorDownload()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 8
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        session.dataTask(with: request).resume()
        guard delegate.done.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
        if let error = delegate.error { throw error }
        guard let response = delegate.response else { throw URLError(.badServerResponse) }
        if response.statusCode == 304 { return (nil, etag) }
        guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
        return (delegate.data, response.value(forHTTPHeaderField: "ETag"))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response as? HTTPURLResponse
        completionHandler(response.expectedContentLength > Int64(Self.byteLimit) ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= Self.byteLimit - self.data.count else { dataTask.cancel(); return }
        self.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        self.error = error
        done.signal()
    }
}

private struct AuthorFeed: Codable {
    struct Text: Codable { let zh: String; let en: String }
    struct Product: Codable { let id: String; let title: Text; let body: Text; let url: String }
    struct Announcement: Codable {
        let id: String
        let revision: Int
        let title: Text
        let body: Text
        let startsAt: String
        let endsAt: String
        let buttonTitle: Text?
        let url: String?

        var key: String { "\(id):\(revision)" }
        func isCurrent(_ now: Date) -> Bool {
            let formatter = ISO8601DateFormatter()
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let start = formatter.date(from: startsAt) ?? fractional.date(from: startsAt),
                  let end = formatter.date(from: endsAt) ?? fractional.date(from: endsAt) else { return false }
            return start <= now && now < end
        }
    }
    let schemaVersion: Int
    let products: [Product]
    let announcements: [Announcement]

    private static func validLink(_ value: String) -> Bool {
        guard let url = URL(string: value), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, value.utf8.count <= 2048 else { return false }
        return !value.unicodeScalars.contains { $0.value <= 32 || $0.value == 127 }
    }

    func validate() throws {
        guard schemaVersion == 1, products.count <= 12, announcements.count <= 12,
              products.allSatisfy({ Self.validLink($0.url) }),
              announcements.allSatisfy({ !$0.id.isEmpty && $0.id.count <= 80 && $0.revision > 0 && ($0.url.map(Self.validLink) ?? true) })
        else { throw URLError(.cannotParseResponse) }
    }
}

final class ReleaseAuthorService {
    private struct Envelope: Decodable { let code: String; let data: AuthorFeed }
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let endpoint: URL?
    private let download: (URL, String?) throws -> (Data?, String?)
    private var feed: AuthorFeed?
    private var etag: String?
    private var lastSuccess = Date.distantPast
    private var lastAttempt = Date.distantPast

    init(defaults: UserDefaults = UserDefaults(suiteName: RoomyLocalization.domain + ".author-content")!,
         endpoint: URL? = (Bundle.main.object(forInfoDictionaryKey: "RoomyAuthorFeedURL") as? String).flatMap(URL.init(string:)),
         download: @escaping (URL, String?) throws -> (Data?, String?) = { try AuthorDownload.fetch($0, etag: $1) }) {
        self.defaults = defaults
        self.endpoint = endpoint
        self.download = download
    }

    private var enabled: Bool { defaults.object(forKey: "enabled") as? Bool ?? true }
    private var popups: Bool { defaults.object(forKey: "popups") as? Bool ?? true }

    func content(_ args: [String: Any], now: Date = Date()) throws -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        if let value = args["enabled"] as? Bool { defaults.set(value, forKey: "enabled") }
        if let value = args["popups"] as? Bool { defaults.set(value, forKey: "popups") }
        if !enabled {
            feed = nil
            etag = nil
            lastAttempt = .distantPast
        } else if let endpoint, (args["refresh"] as? Bool == true || args["enabled"] as? Bool == true),
                  now.timeIntervalSince(lastAttempt) >= 60 {
            lastAttempt = now
            do {
                let (data, tag) = try download(endpoint, etag)
                if let data {
                    let envelope = try JSONDecoder().decode(Envelope.self, from: data)
                    guard envelope.code == "OK" else { throw URLError(.badServerResponse) }
                    try envelope.data.validate()
                    feed = envelope.data
                }
                etag = tag
                lastSuccess = now
            } catch {
                // Keep the most recent successful feed visible within its 24-hour offline window.
            }
        }
        let live = enabled && now.timeIntervalSince(lastSuccess) < 86400 ? feed : nil
        let products = live?.products ?? []
        let announcements = popups ? (live?.announcements ?? []).filter { $0.isCurrent(now) && !seen($0, now: now) } : []
        struct Model: Encodable {
            let enabled: Bool
            let popups: Bool
            let products: [AuthorFeed.Product]
            let announcements: [AuthorFeed.Announcement]
        }
        let model = Model(enabled: enabled, popups: enabled && popups, products: products, announcements: announcements)
        let data = try JSONEncoder().encode(model)
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        return value
    }

    private func seen(_ item: AuthorFeed.Announcement, now: Date) -> Bool {
        if let previous = defaults.object(forKey: "lastPopupAt") as? NSNumber,
           now.timeIntervalSince1970 - previous.doubleValue < 86400 { return true }
        return defaults.dictionary(forKey: "seen")?[item.key] != nil
    }

    func markShown(_ args: [String: Any], now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard enabled, popups, now.timeIntervalSince(lastSuccess) < 86400,
              let id = args["id"] as? String, let revision = args["revision"] as? Int,
              let item = feed?.announcements.first(where: { $0.id == id && $0.revision == revision }),
              item.isCurrent(now), !seen(item, now: now) else { return false }
        var shown = defaults.dictionary(forKey: "seen") as? [String: Double] ?? [:]
        if shown.count >= 512, let oldest = shown.min(by: { $0.value < $1.value })?.key { shown.removeValue(forKey: oldest) }
        shown[item.key] = now.timeIntervalSince1970
        defaults.set(shown, forKey: "seen")
        defaults.set(now.timeIntervalSince1970, forKey: "lastPopupAt")
        return true
    }
}
