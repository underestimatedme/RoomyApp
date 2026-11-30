// SPDX-License-Identifier: GPL-3.0-only
import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

private func rule(_ name: String = "Models") -> PriorityRuleDescriptor {
    PriorityRuleDescriptor(name: name, layer: .models, evidence: "test", gentle: nil,
        hard: "移到废纸篓", undo: true, protect: false, note: "", rebuild: .cheap)
}

private func root(_ id: String, _ path: String, ordinal: Int) -> PriorityScanRoot {
    PriorityScanRoot(id: id, path: path, rule: rule(id), ordinal: ordinal)
}

private func result(bytes: UInt64, directories: Int = 0, files: Int = 1,
                    shared: Bool = false) -> AggregateBatchResult {
    AggregateBatchResult(directories: (0..<directories).map {
        DiscoveredDirectory(name: "d\($0)", entryID: EntryID(100 + $0),
            identity: FileIdentity(deviceID: 1, fileID: UInt64(100 + $0)))
    }, chargedExactBytes: shared ? 0 : bytes, chargedSharedBytes: shared ? bytes : 0,
       fileCount: files, directoryCount: directories, largeFiles: [])
}

@main
struct PriorityScanTrackerTests {
    static func main() async {
        await testMonotonicLowerBoundAndPendingCompletion()
        await testIndependentRootsAndOrdering()
        await testFailurePreservesObservedBytes()
        await testLargeFileCompletesImmediately()
        await testOversizedValidationManifestCannotAuthorizeCleanup()
        testAggregatorChargesDuplicateHardLinkOnlyOnce()
        print("priority scan tracker ok")
    }

    static func testMonotonicLowerBoundAndPendingCompletion() async {
        let candidate = root("models", "/home/models", ordinal: 0)
        let tracker = PriorityScanTracker(plan: PriorityScanPlan(roots: [candidate],
            checkedLocations: 1, configuredLocations: 1))
        await tracker.activate(root: candidate, entryID: 10)
        await tracker.consume(candidateID: candidate.id,
            result: result(bytes: 40, directories: 1))
        var snapshot = await tracker.snapshot(generation: 2, sequence: 1, elapsed: 0.1)
        require(snapshot.candidates[0].state == .scanning,
            "a discovered child directory must keep the candidate scanning")
        require(snapshot.candidates[0].observedAllocatedBytes == 40,
            "observed bytes must publish as a lower bound")

        await tracker.consume(candidateID: candidate.id, result: result(bytes: 60))
        snapshot = await tracker.snapshot(generation: 2, sequence: 2, elapsed: 0.2)
        require(snapshot.candidates[0].state == .complete,
            "candidate must complete only when its pending directory count reaches zero")
        require(snapshot.candidates[0].observedAllocatedBytes == 100,
            "observed bytes must increase monotonically")
        require(snapshot.candidates[0].files == 2 && snapshot.candidates[0].directories == 2,
            "candidate counts must include its root and observed entries")
    }

    static func testIndependentRootsAndOrdering() async {
        let first = root("first", "/home/first", ordinal: 1)
        let second = root("second", "/home/second", ordinal: 0)
        let tracker = PriorityScanTracker(plan: PriorityScanPlan(roots: [first, second],
            checkedLocations: 2, configuredLocations: 2))
        await tracker.activate(root: first, entryID: 1)
        await tracker.activate(root: second, entryID: 2)
        await tracker.consume(candidateID: first.id, result: result(bytes: 900))
        await tracker.consume(candidateID: second.id, result: result(bytes: 10))
        let snapshot = await tracker.snapshot(generation: 1, sequence: 1, elapsed: 0)
        require(snapshot.candidates.map(\.id) == ["second", "first"],
            "plan ordinal must keep roots deterministic even when sizes differ")
        require(snapshot.candidates.map(\.observedAllocatedBytes) == [10, 900],
            "separate roots must never overlap their accounting")
    }

    static func testFailurePreservesObservedBytes() async {
        let candidate = root("session", "/home/session", ordinal: 0)
        let tracker = PriorityScanTracker(plan: PriorityScanPlan(roots: [candidate],
            checkedLocations: 1, configuredLocations: 1))
        await tracker.activate(root: candidate, entryID: 3)
        await tracker.consume(candidateID: candidate.id, result: result(bytes: 512, directories: 1))
        await tracker.fail(candidateID: candidate.id, reason: "permission denied")
        await tracker.consume(candidateID: candidate.id, result: result(bytes: 256))
        let item = await tracker.snapshot(generation: 1, sequence: 1, elapsed: 0).candidates[0]
        require(item.state == .changed, "a failed descendant must make the whole candidate changed")
        require(item.observedAllocatedBytes == 768,
            "changed candidates must preserve and continue honest observed accounting")
        require(item.cleanupItem == nil, "changed candidates must never authorize cleanup")
    }

    static func testLargeFileCompletesImmediately() async {
        let file = root("large-file", "/home/Downloads/model.dmg", ordinal: 5)
        let tracker = PriorityScanTracker(plan: PriorityScanPlan(roots: [],
            checkedLocations: 1, configuredLocations: 1))
        await tracker.activateLargeFile(root: file, entryID: 44,
            chargedExactBytes: 100 * 1_024 * 1_024, chargedSharedBytes: 0)
        let item = await tracker.snapshot(generation: 1, sequence: 1, elapsed: 0).candidates[0]
        require(item.state == .complete, "a metadata-complete large file must complete immediately")
        require(item.files == 1 && item.directories == 0,
            "a large file candidate must not pretend to contain directories")
    }

    static func testOversizedValidationManifestCannotAuthorizeCleanup() async {
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent(
            "roomy-priority-validation-limit-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: url) }
        try! fm.createDirectory(at: url, withIntermediateDirectories: true)
        var value = stat(); precondition(lstat(url.path, &value) == 0)
        let entry = ScanEntry(id: 9, parentID: 0, fileID: value.st_ino,
            deviceID: UInt64(UInt32(bitPattern: value.st_dev)), nameID: 0,
            kind: .directory, logicalSize: UInt64(max(0, value.st_size)),
            allocatedSize: UInt64(value.st_blocks) * 512,
            modifiedAt: Int64(value.st_mtimespec.tv_sec), flags: [],
            physicalAllocatedSize: UInt64(value.st_blocks) * 512)
        let candidate = root("large-tree", url.path, ordinal: 0)
        let tracker = PriorityScanTracker(plan: PriorityScanPlan(roots: [candidate],
            checkedLocations: 1, configuredLocations: 1))
        await tracker.activate(root: candidate, entry: entry)
        let validation = PriorityDirectoryValidation(path: url.path, value: value)
        for _ in 0..<4_096 {
            await tracker.consume(candidateID: candidate.id,
                result: result(bytes: 0, directories: 1, files: 0),
                completedDirectory: validation)
        }
        await tracker.consume(candidateID: candidate.id,
            result: result(bytes: 0, files: 0), completedDirectory: validation)
        let item = await tracker.snapshot(generation: 1, sequence: 1,
            elapsed: 0).candidates[0]
        require(item.state == .reported,
            "an oversized candidate must disclose that it is report-only")
        require(item.cleanupItem == nil,
            "a candidate larger than the bounded identity manifest must not authorize cleanup")
    }

    static func testAggregatorChargesDuplicateHardLinkOnlyOnce() {
        let aggregator = ScanAggregator(rootPath: "/root", rootDevice: 1, rootFileID: 1)
        let first = DirectoryItem(name: "one", kind: .file, deviceID: 1, fileID: 99,
            linkCount: 2, logicalSize: 4096, allocatedSize: 4096, modifiedAt: 0, flags: [])
        let second = DirectoryItem(name: "two", kind: .file, deviceID: 1, fileID: 99,
            linkCount: 2, logicalSize: 4096, allocatedSize: 4096, modifiedAt: 0, flags: [])
        let firstResult = aggregator.consume(DirectoryBatch(parentID: 0, entries: [first]))
        let secondResult = aggregator.consume(DirectoryBatch(parentID: 0, entries: [second]))
        require(firstResult.chargedExactBytes == 4096,
            "the first hard-link name must carry the allocation")
        require(secondResult.chargedExactBytes == 0 && secondResult.chargedSharedBytes == 0,
            "the second hard-link name must carry zero charged bytes")
    }
}
