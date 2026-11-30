// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

private func descriptor(_ name: String, _ layer: Layer) -> PriorityRuleDescriptor {
    PriorityRuleDescriptor(name: name, layer: layer, evidence: "test", gentle: nil,
        hard: "移到废纸篓", undo: true, protect: false, note: "", rebuild: .cheap)
}

private func candidate(_ path: String, _ name: String, _ layer: Layer, _ ordinal: Int) -> PriorityPathCandidate {
    PriorityPathCandidate(path: path, rule: descriptor(name, layer), ordinal: ordinal)
}

@main
struct PriorityScanPlanTests {
    static func main() throws {
        testOrdersHighValueRootsByProductPriority()
        try testRejectsOutsideRootSymlinkAndOtherDevice()
        testCollapsesNestedRootsWithoutDoubleCounting()
        testTreatsAncestorsAndDescendantsAsHighPriority()
        testDoesNotCallOutsideRootCheckedOrHideInaccessibleLocations()
        print("priority scan plan ok")
    }

    static func testOrdersHighValueRootsByProductPriority() {
        let values = [
            candidate("/home/cache", "Cache", .cache, 0),
            candidate("/home/session", "Session", .sess, 1),
            candidate("/home/mobile", "Mobile", .mobile, 2),
            candidate("/home/models", "Models", .models, 3),
        ]
        let plan = PriorityScanPlanner().plan(scanRoot: "/home", rootDevice: 7,
            candidates: values) { _ in .directory(deviceID: 7) }
        require(plan.roots.map(\.rule.layer) == [.models, .mobile, .sess, .cache],
            "product priority must override rule declaration order")
        require(plan.checkedLocations == 4 && plan.configuredLocations == 4,
            "every configured path must be reported as checked")
    }

    static func testRejectsOutsideRootSymlinkAndOtherDevice() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("roomy-priority-\(UUID().uuidString)")
        let safe = root.appendingPathComponent("safe/models")
        let outside = fm.temporaryDirectory.appendingPathComponent("roomy-priority-outside-\(UUID().uuidString)")
        try fm.createDirectory(at: safe, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let redirected = root.appendingPathComponent("redirected")
        try fm.createSymbolicLink(at: redirected, withDestinationURL: outside)
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: outside) }

        var statValue = stat(); require(lstat(root.path, &statValue) == 0, "fixture root must stat")
        let device = UInt64(UInt32(bitPattern: statValue.st_dev))
        let values = [
            candidate(safe.path, "Safe", .models, 0),
            candidate(redirected.appendingPathComponent("models").path, "Redirected", .models, 1),
            candidate(outside.path, "Outside", .models, 2),
            candidate(root.appendingPathComponent("foreign").path, "Foreign", .mobile, 3),
        ]
        let plan = PriorityScanPlanner().plan(scanRoot: root.path, rootDevice: device,
            candidates: values) { path in
                if path.hasSuffix("/foreign") { return .directory(deviceID: device &+ 1) }
                var value = stat()
                guard lstat(path, &value) == 0 else { return .missing }
                let kind = value.st_mode & S_IFMT
                if kind == S_IFLNK { return .symbolicLink }
                if kind != S_IFDIR { return .other }
                return .directory(deviceID: UInt64(UInt32(bitPattern: value.st_dev)))
            }
        require(plan.roots.map(\.path) == [safe.path],
            "outside, ancestor-symlink, and foreign-device roots must be rejected")
        require(plan.checkedLocations == 3 && plan.configuredLocations == values.count,
            "only in-scope configured paths actually inspected count as checked")
    }

    static func testDoesNotCallOutsideRootCheckedOrHideInaccessibleLocations() {
        var calls: [String] = []
        let plan = PriorityScanPlanner().plan(scanRoot: "/home", rootDevice: 7,
            candidates: [
                candidate("/outside/models", "Outside", .models, 0),
                candidate("/home/private", "Private", .models, 1),
            ]) { path in
                calls.append(path)
                return path == "/home/private" ? .inaccessible : .directory(deviceID: 7)
            }
        require(!calls.contains("/outside/models"),
            "outside-root locations must not be claimed as inspected")
        require(plan.checkedLocations == 0 && plan.unresolvedLocations == 1,
            "inaccessible locations must remain unresolved, not become honest empty checks")
        require(plan.configuredLocations == 2, "configured count remains diagnostic context")
    }

    static func testCollapsesNestedRootsWithoutDoubleCounting() {
        let values = [
            candidate("/home/Library/Developer", "Developer", .mobile, 4),
            candidate("/home/Library/Developer/Xcode/DerivedData", "DerivedData", .mobile, 0),
            candidate("/home/.cache/huggingface", "Models", .models, 1),
        ]
        let plan = PriorityScanPlanner().plan(scanRoot: "/home", rootDevice: 9,
            candidates: values) { _ in .directory(deviceID: 9) }
        require(plan.roots.count == 2, "nested roots must collapse into non-overlapping display units")
        require(plan.roots.contains { $0.path == "/home/Library/Developer" },
            "the safe ancestor must own an overlapping subtree")
    }

    static func testTreatsAncestorsAndDescendantsAsHighPriority() {
        let roots = [PriorityScanRoot(id: "derived", path: "/Users/a/Library/Developer/Xcode/DerivedData",
            rule: descriptor("DerivedData", .mobile), ordinal: 0)]
        require(PriorityPathMatcher.isHighPriority(path: "/Users/a/Library", roots: roots),
            "ancestor must be prioritized so traversal reaches a deep root")
        require(PriorityPathMatcher.isHighPriority(path: roots[0].path + "/Project", roots: roots),
            "candidate descendants must remain prioritized")
        require(!PriorityPathMatcher.isHighPriority(path: "/Users/a/Movies", roots: roots),
            "unrelated sibling must remain normal priority")
    }
}
