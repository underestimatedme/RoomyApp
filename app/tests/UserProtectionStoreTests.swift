// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main
struct UserProtectionStoreTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("roomy-protection-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let target = home.appendingPathComponent("Projects/Sensitive")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let store = UserProtectionStore(url: root.appendingPathComponent("protected.json"),
            home: home.path)
        let added = try store.add(target.path)
        precondition(added == [target.path])
        let protectsChild = try store.isProtected(target.appendingPathComponent("child").path)
        precondition(protectsChild)
        let protectsParent = try store.isProtected(home.appendingPathComponent("Projects").path)
        precondition(protectsParent, "cleaning an ancestor would delete a protected child")
        var attempted = false
        do {
            try store.performIfUnprotected(home.appendingPathComponent("Projects").path) {
                attempted = true
            }
            preconditionFailure("protected ancestor must not execute cleanup")
        } catch UserProtectionError.protected { }
        precondition(!attempted)
        let protectsSibling = try store.isProtected(home.appendingPathComponent("Projects/Sensitivity").path)
        precondition(!protectsSibling)
        let duplicate = try store.add(target.path)
        precondition(duplicate == [target.path], "duplicate protection")
        do {
            _ = try store.add(root.path)
            preconditionFailure("outside home must be rejected")
        } catch UserProtectionError.invalidPath { }
        let removed = try store.remove(target.path)
        precondition(removed.isEmpty)
        let stillProtected = try store.isProtected(target.path)
        precondition(!stillProtected)
        try Data("broken".utf8).write(to: root.appendingPathComponent("protected.json"))
        do {
            _ = try store.isProtected(target.path)
            preconditionFailure("corrupt protection state must not be treated as empty")
        } catch { }
        print("user protection store ok")
    }
}
