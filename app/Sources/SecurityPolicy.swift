import Foundation

/// The native bridge is only available to files shipped inside Roomy's web bundle.
/// Resolve symlinks before comparing so `web/link -> ../../secret` cannot escape.
func isTrustedAppURL(_ url: URL?, under webRoot: URL) -> Bool {
    guard let url, url.isFileURL else { return false }
    let root = webRoot.resolvingSymlinksInPath().standardizedFileURL.path
    let candidate = url.resolvingSymlinksInPath().standardizedFileURL.path
    return candidate == root || candidate.hasPrefix(root + "/")
}

/// JavaScript transport success alone does not prove the bridge or its guards work.
func isValidStartupProbe(_ value: Any?) -> Bool {
    struct Result: Decodable {
        let pong: Bool
        let echo: String
        let errorPathWorks: Bool
        let trashGuard: Bool
        let stateOk: Bool
        let reviewedCount: Int
        let href: String
        let title: String
        let bodyLen: Int
        let errors: [String]
    }
    guard let text = value as? String,
          let result = try? JSONDecoder().decode(Result.self, from: Data(text.utf8)) else { return false }
    return result.pong && result.echo == "probe" && result.errorPathWorks && result.trashGuard
        && result.stateOk && result.reviewedCount >= 0 && result.href == "web/index.html"
        && !result.title.isEmpty && result.bodyLen > 0 && result.errors.isEmpty
}
