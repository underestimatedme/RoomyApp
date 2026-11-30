// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

private func descriptor(undo: Bool = true, protect: Bool = false,
                        rebuild: Rebuild = .cheap) -> PriorityRuleDescriptor {
    PriorityRuleDescriptor(name: "可重建缓存", layer: .cache, evidence: "确定性规则",
        gentle: nil, hard: "移到废纸篓", undo: undo, protect: protect,
        note: "", rebuild: rebuild)
}

private func entry(path: String, id: EntryID = 9) -> ScanEntry {
    var value = stat(); require(lstat(path, &value) == 0, "fixture must stat")
    return ScanEntry(id: id, parentID: 0, fileID: value.st_ino,
        deviceID: UInt64(UInt32(bitPattern: value.st_dev)), nameID: 0,
        kind: (value.st_mode & S_IFMT) == S_IFDIR ? .directory : .file,
        logicalSize: UInt64(max(0, value.st_size)),
        allocatedSize: UInt64(value.st_blocks) * 512,
        modifiedAt: Int64(value.st_mtimespec.tv_sec), flags: [],
        physicalAllocatedSize: UInt64(value.st_blocks) * 512)
}

@main
struct PriorityCandidateFactoryTests {
    static func main() throws {
        try testCompletedRebuildableCandidateIsAuthorizedWithHonestEstimate()
        try testUnsafeCandidatesAreRejected()
        try testAncestorSymlinkSwapStillFailsLiveValidation()
        print("priority candidate factory ok")
    }

    static func testCompletedRebuildableCandidateIsAuthorizedWithHonestEstimate() throws {
        let fm = FileManager.default
        let path = fm.temporaryDirectory.appendingPathComponent("roomy-factory-\(UUID().uuidString)")
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: path) }
        let root = PriorityScanRoot(id: path.path, path: path.path,
            rule: descriptor(), ordinal: 0)
        let snapshot = PriorityCandidateFactory().makeCompletedCandidate(root: root,
            entry: entry(path: path.path), observedExactBytes: 40,
            observedSharedBytes: 60, files: 2, directories: 1)
        require(snapshot.state == .complete && snapshot.observedAllocatedBytes == 100,
            "completed candidate must preserve the observed total")
        guard let item = snapshot.cleanupItem else {
            require(false, "a completed rebuildable rule root must carry a cleanup item")
            return
        }
        require(item.risk == .green && item.undo,
            "rebuildable deterministic roots must use the report builder cleanup semantics")
        require(item.reclaimEstimate == .range(lower: 40, upper: 100),
            "shared bytes must remain possible rather than guaranteed reclaim")
        require(CleanupAuthorization(report: nil, priorityItems: [item]).item(for: path.path) != nil,
            "a complete active priority item with full identity must be authorized")
    }

    static func testUnsafeCandidatesAreRejected() throws {
        let fm = FileManager.default
        let path = fm.temporaryDirectory.appendingPathComponent("roomy-factory-unsafe-\(UUID().uuidString)")
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: path) }
        for rule in [descriptor(undo: false), descriptor(protect: true)] {
            let root = PriorityScanRoot(id: UUID().uuidString, path: path.path,
                rule: rule, ordinal: 0)
            let snapshot = PriorityCandidateFactory().makeCompletedCandidate(root: root,
                entry: entry(path: path.path), observedExactBytes: 10,
                observedSharedBytes: 0, files: 0, directories: 1)
            require(snapshot.cleanupItem == nil,
                "protected and non-undoable candidates must remain view-only")
        }

        let incomplete = ScanItem(name: "incomplete", path: path.path, size: 10,
            atimeDays: nil, mtimeDays: nil, rule: "test", evidence: "test",
            risk: .green, gentle: nil, hard: "移到废纸篓", undo: true,
            note: "", rebuild: .cheap,
            identity: CleanupIdentity(deviceID: 1, fileID: 2, kind: .directory,
                allocatedSize: 10, modifiedAt: 1))
        require(CleanupAuthorization(report: nil, priorityItems: [incomplete])
            .item(for: path.path) == nil,
            "priority candidates with incomplete identity must be rejected")
        require(CleanupAuthorization(report: nil, priorityItems: []).item(for: path.path) == nil,
            "scanning, changed, cached, or wrong-generation candidates provide no authorized item")
    }

    static func testAncestorSymlinkSwapStillFailsLiveValidation() throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".roomy-factory-swap-\(UUID().uuidString)")
        let ancestor = base.appendingPathComponent("ancestor")
        let candidateURL = ancestor.appendingPathComponent("candidate")
        let moved = base.appendingPathComponent("moved")
        try fm.createDirectory(at: candidateURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let root = PriorityScanRoot(id: candidateURL.path, path: candidateURL.path,
            rule: descriptor(), ordinal: 0)
        let snapshot = PriorityCandidateFactory().makeCompletedCandidate(root: root,
            entry: entry(path: candidateURL.path), observedExactBytes: 10,
            observedSharedBytes: 0, files: 0, directories: 1)
        guard let item = snapshot.cleanupItem else {
            require(false, "fixture must first produce an authorized item"); return
        }
        try fm.moveItem(at: ancestor, to: moved)
        try fm.createSymbolicLink(at: ancestor, withDestinationURL: moved)
        switch CleanupValidator().validate(path: candidateURL.path,
            expected: item, home: NSHomeDirectory()) {
        case .blocked: break
        case .changed: break
        case .allowed:
            require(false, "an ancestor symlink swap must never pass live validation")
        }
    }
}
