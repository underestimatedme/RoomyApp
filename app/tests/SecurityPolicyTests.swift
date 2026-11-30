// SPDX-License-Identifier: GPL-3.0-only
import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

@main
struct SecurityPolicyTests {
    static func main() {
        let root = URL(fileURLWithPath: "/Applications/Roomy.app/Contents/Resources/web", isDirectory: true)
        expect(isTrustedAppURL(URL(fileURLWithPath: "/Applications/Roomy.app/Contents/Resources/web/index.html"), under: root), "bundled index should be trusted")
        expect(isTrustedAppURL(URL(fileURLWithPath: "/Applications/Roomy.app/Contents/Resources/web/roomy-core.js"), under: root), "bundled script should be trusted")
        expect(!isTrustedAppURL(URL(fileURLWithPath: "/Applications/Roomy.app/Contents/Resources/secret.txt"), under: root), "file outside web root should be rejected")
        expect(!isTrustedAppURL(URL(string: "https://example.com")!, under: root), "remote page should be rejected")
        expect(!isTrustedAppURL(URL(string: "javascript:alert(1)")!, under: root), "javascript navigation should be rejected")
        print("security policy ok")
    }
}
