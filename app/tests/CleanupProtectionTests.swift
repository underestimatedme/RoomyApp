// SPDX-License-Identifier: GPL-3.0-only
import Foundation

private final class ProtectionCommandSpy: CommandRunning {
    var calls = 0
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> CommandResult {
        calls += 1
        return CommandResult(status: 1, stdout: "", stderr: "test spy", timedOut: false)
    }
}

@main struct CleanupProtectionTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("roomy-protection-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let url = root.appendingPathComponent("protected.json")
        func candidate(_ path: String) -> CleanupCandidate {
            let item = ScanItem.trashTarget(path: path, name: "cache", size: 100, rule: "test", evidence: "sample", risk: .green)
            return CleanupCandidate(source: "rule", key: path, title: "sample", size: 100, evidence: "sample", risk: .green, action: .trash(item: item))
        }
        let store = CleanupProtectionStore(url: url)
        let child = candidate("/projects/App/cache")
        try store.set(child, protected: true)
        let reopened = CleanupProtectionStore(url: url)
        let records = try reopened.all()
        precondition(records.count == 1)
        let parentBlocked = try reopened.blocks(path: "/projects/App")
        let childBlocked = try reopened.blocks(path: "/projects/App/cache/part")
        let neighborBlocked = try reopened.blocks(path: "/projects/Application/cache")
        precondition(parentBlocked && childBlocked && !neighborBlocked)
        let tool = CleanupCandidate(source: "ollama", key: "Qwen:7b", title: "Qwen", size: 100, evidence: "sample", risk: .amber, action: .ollamaRemove(model: "Qwen:7b"))
        try reopened.set(tool, protected: true)
        let list = try reopened.apply(to: CleanupList(candidates: [child, candidate("/projects/App"), tool]))
        precondition(list.entries.allSatisfy { !$0.selectable && !$0.defaultChecked && $0.userProtected == true })
        precondition(list.entries.allSatisfy { $0.tier == .locked && $0.lockReason == "你加了保护" },
            "user-protected items are listed as locked with the protection reason")
        precondition(list.candidates.allSatisfy { $0.action == nil }, "locked candidates carry no action")
        var executed = false
        var env = CleanupEnvironment()
        let commands = ProtectionCommandSpy(); env.runner = commands
        env.trash = { _ in executed = true; return nil }
        env.diskFree = { 0 }
        let result = CleanupRunner.run(ids: [child.entry.id, tool.entry.id], list: list, env: env, progress: { _ in })
        precondition(!executed && commands.calls == 0 && result.outcomes.allSatisfy { !$0.ok })
        // Cached entries have a path but no action/targetPath. Overlap protections still apply.
        let cachedEntry = candidate("/projects/App").entry
        let cached = CleanupCandidate(entry: cachedEntry, action: nil)
        let protectedCache = try reopened.apply(to: CleanupList(candidates: [cached]))
        precondition(protectedCache.entries[0].userProtected == true)
        // The map retains control of its own list, while every cleanup consumer honors it.
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let fixture = home.appendingPathComponent(".roomy-protection-test-" + UUID().uuidString)
        let folder = fixture.appendingPathComponent("Project")
        let keep = folder.appendingPathComponent("Keep")
        let part = keep.appendingPathComponent("part")
        let sibling = fixture.appendingPathComponent("Project2")
        let alias = fixture.appendingPathComponent("Alias")
        let hardLink = fixture.appendingPathComponent("hard-link")
        try fm.createDirectory(at: keep, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fixture) }
        try Data("test".utf8).write(to: part)
        try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
        try fm.linkItem(at: part, to: hardLink)
        let mapURL = root.appendingPathComponent("protected-paths.json")
        let mapData = try JSONEncoder().encode([keep.path, part.path])
        try mapData.write(to: mapURL, options: .atomic)
        let archive = ArchiveEnvironment.standard(home: home.path, state: root)
        var blockedPaths = [folder.path, keep.path, part.path, hardLink.path,
                            alias.path, alias.appendingPathComponent("Keep/new").path]
        let caseAlias = fixture.appendingPathComponent("pRoJeCt/kEeP")
        if fm.fileExists(atPath: caseAlias.path) {
            blockedPaths += [caseAlias.path, caseAlias.appendingPathComponent("new").path]
        }
        for path in blockedPaths {
            let blocked = try reopened.blocks(path: path)
            let archiveBlocked = try archive.isProtected(path)
            precondition(blocked && archiveBlocked, "all execution paths must honor map protection: " + path)
        }
        let siblingBlocked = try reopened.blocks(path: sibling.path)
        precondition(!siblingBlocked, "a path with a common prefix is not an ancestor")
        let mapList = try reopened.apply(to: CleanupList(candidates: [
            CleanupCandidate(entry: candidate(alias.path).entry, action: nil), candidate(sibling.path), tool
        ]))
        precondition(mapList.entries[0].userProtected == true && mapList.entries[1].userProtected != true)
        precondition(mapList.entries[2].userProtected == true, "existing candidate-ID protection still applies")
        let selectableMapRecords = try reopened.all()
        precondition(Set(selectableMapRecords.map(\.id)) == Set([tool.entry.id, child.entry.id]),
                     "candidate settings must only list records that their remove action owns")
        func checkUnreadableMap() {
            do { _ = try reopened.blocks(path: sibling.path); preconditionFailure("unreadable map must stop execution") } catch {}
            do { _ = try reopened.apply(to: CleanupList(candidates: [])); preconditionFailure("invalid map must stop previews") } catch {}
        }
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: mapURL.path)
        checkUnreadableMap()
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mapURL.path)
        for malformed in ["{", "[\"relative\"]", "[\"/outside/current/home\"]"] {
            try Data(malformed.utf8).write(to: mapURL, options: .atomic)
            checkUnreadableMap()
        }
        try fm.removeItem(at: mapURL)
        try fm.createSymbolicLink(at: mapURL, withDestinationURL: root.appendingPathComponent("missing"))
        checkUnreadableMap()
        try fm.removeItem(at: mapURL)
        let mapRemoved = try reopened.blocks(path: keep.path)
        precondition(!mapRemoved)
        // Atomic write failure cannot erase existing protections or silently enable cleanup.
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        do { try reopened.remove(id: tool.entry.id); preconditionFailure("write must fail") } catch { }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let afterFailedWrite = try reopened.apply(to: CleanupList(candidates: [tool]))
        precondition(afterFailedWrite.entries[0].userProtected == true)
        try reopened.remove(id: child.entry.id)
        let unblocked = try reopened.blocks(path: "/projects/App")
        precondition(!unblocked)
        try Data("corrupted".utf8).write(to: url)
        do { _ = try reopened.apply(to: CleanupList(candidates: [child])); preconditionFailure("corrupt protections must block execution") }
        catch { }
        print("CleanupProtectionTests passed")
    }
}
