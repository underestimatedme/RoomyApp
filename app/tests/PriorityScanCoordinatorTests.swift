// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

private func descriptor(_ name: String = "Priority") -> PriorityRuleDescriptor {
    PriorityRuleDescriptor(name: name, layer: .models, evidence: "test", gentle: nil,
        hard: "移到废纸篓", undo: true, protect: false, note: "", rebuild: .cheap)
}

private final class EventStore: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [ScanEvent] = []
    func append(_ event: ScanEvent) { lock.lock(); values.append(event); lock.unlock() }
    func snapshot() -> [ScanEvent] { lock.lock(); defer { lock.unlock() }; return values }
}

private final class RecordingReader: DirectoryReading, @unchecked Sendable {
    private let base = DirectoryReader()
    private let lock = NSLock()
    private var paths: [String] = []
    private let pathsByFileID: [UInt64: String]

    init(paths: [String]) {
        var values: [UInt64: String] = [:]
        for path in paths {
            var info = stat()
            if lstat(path, &info) == 0 { values[info.st_ino] = path }
        }
        pathsByFileID = values
    }

    func read(fd: Int32, parentID: EntryID, rootDevice: UInt64,
              buffer: AttrBuffer, shouldContinue: @Sendable () -> Bool) throws -> DirectoryBatch {
        var info = stat(); _ = fstat(fd, &info)
        let path = pathsByFileID[info.st_ino] ?? ""
        if URL(fileURLWithPath: path).lastPathComponent == "ordinary" {
            Thread.sleep(forTimeInterval: 0.03)
        }
        lock.lock(); paths.append(path); lock.unlock()
        let batch = try base.read(fd: fd, parentID: parentID, rootDevice: rootDevice,
            buffer: buffer, shouldContinue: shouldContinue)
        if parentID == 0 {
            return DirectoryBatch(parentID: parentID, entries: batch.entries.sorted {
                $0.name == "ordinary" && $1.name != "ordinary"
            })
        }
        return batch
    }

    func recordedPaths() -> [String] { lock.lock(); defer { lock.unlock() }; return paths }
}

private final class VanishingReader: DirectoryReading, @unchecked Sendable {
    private let base = DirectoryReader()
    private let candidateFileID: UInt64
    private let childPath: String
    private let lock = NSLock()
    private var removed = false

    init(candidatePath: String, childPath: String) {
        var info = stat(); _ = lstat(candidatePath, &info)
        self.candidateFileID = info.st_ino; self.childPath = childPath
    }

    func read(fd: Int32, parentID: EntryID, rootDevice: UInt64,
              buffer: AttrBuffer, shouldContinue: @Sendable () -> Bool) throws -> DirectoryBatch {
        var info = stat(); _ = fstat(fd, &info)
        let batch = try base.read(fd: fd, parentID: parentID, rootDevice: rootDevice,
            buffer: buffer, shouldContinue: shouldContinue)
        lock.lock()
        let shouldRemove = info.st_ino == candidateFileID && !removed
        if shouldRemove { removed = true }
        lock.unlock()
        if shouldRemove { try? FileManager.default.removeItem(atPath: childPath) }
        return batch
    }
}

private final class BlockingReader: DirectoryReading, @unchecked Sendable {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)

    func read(fd: Int32, parentID: EntryID, rootDevice: UInt64,
              buffer: AttrBuffer, shouldContinue: @Sendable () -> Bool) throws -> DirectoryBatch {
        started.signal(); release.wait()
        return DirectoryBatch(parentID: parentID, entries: [
            DirectoryItem(name: "value.bin", kind: .file, deviceID: rootDevice,
                fileID: UInt64(fd) + 10_000, linkCount: 1, logicalSize: 4096,
                allocatedSize: 4096, modifiedAt: 0, flags: [])
        ])
    }
}

private final class ReplacingChildReader: DirectoryReading, @unchecked Sendable {
    private let base = DirectoryReader()
    private let candidateFileID: UInt64
    private let child: URL

    init(candidate: URL, child: URL) {
        var info = stat(); _ = lstat(candidate.path, &info)
        candidateFileID = info.st_ino
        self.child = child
    }

    func read(fd: Int32, parentID: EntryID, rootDevice: UInt64,
              buffer: AttrBuffer, shouldContinue: @Sendable () -> Bool) throws -> DirectoryBatch {
        var info = stat(); _ = fstat(fd, &info)
        let batch = try base.read(fd: fd, parentID: parentID, rootDevice: rootDevice,
            buffer: buffer, shouldContinue: shouldContinue)
        if info.st_ino == candidateFileID {
            try FileManager.default.removeItem(at: child)
            try Data(repeating: 9, count: 8192).write(to: child)
        }
        return batch
    }
}

private final class BlockingSiblingReader: DirectoryReading, @unchecked Sendable {
    private let base = DirectoryReader()
    private let siblingFileID: UInt64
    let release = DispatchSemaphore(value: 0)

    init(sibling: URL) {
        var info = stat(); _ = lstat(sibling.path, &info)
        siblingFileID = info.st_ino
    }

    func read(fd: Int32, parentID: EntryID, rootDevice: UInt64,
              buffer: AttrBuffer, shouldContinue: @Sendable () -> Bool) throws -> DirectoryBatch {
        var info = stat(); _ = fstat(fd, &info)
        if info.st_ino == siblingFileID {
            while release.wait(timeout: .now() + 0.01) == .timedOut {
                if !shouldContinue() { throw BulkError.cancelled }
            }
        }
        return try base.read(fd: fd, parentID: parentID, rootDevice: rootDevice,
            buffer: buffer, shouldContinue: shouldContinue)
    }
}

@main
struct PriorityScanCoordinatorTests {
    static func main() async throws {
        try await testPublishesUsefulCandidateBeforeCompletionAndPrioritizesAncestor()
        try await testFailurePublishesChangedCandidate()
        try await testChildReplacementCannotAuthorizeCandidate()
        try await testCompletedGrandchildReplacementCannotAuthorizeCandidate()
        try await testReplacementSuppressesLatePriorityEvents()
        try await testEmptyExistingCandidatePublishesHonestCompletion()
        print("priority scan coordinator ok")
    }

    static func testChildReplacementCannotAuthorizeCandidate() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(
            "roomy-priority-child-replacement-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let candidateURL = root.appendingPathComponent("candidate")
        let child = candidateURL.appendingPathComponent("value.bin")
        try fm.createDirectory(at: candidateURL, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 4096).write(to: child)
        let candidate = PriorityScanRoot(id: candidateURL.path, path: candidateURL.path,
            rule: descriptor(), ordinal: 0)
        let events = EventStore()
        _ = try await runIndexScan(root: root, priorityPlan: [candidate],
            reader: ReplacingChildReader(candidate: candidateURL, child: child),
            workerCount: 2, onEvent: { events.append($0) })
        let snapshots = events.snapshot().compactMap { event -> PriorityCandidateSnapshot? in
            guard case .priority(let snapshot) = event else { return nil }
            return snapshot.candidates.first { $0.id == candidate.id }
        }
        require(snapshots.last?.state == .changed,
            "a candidate whose child changed during traversal must be marked changed")
        require(snapshots.last?.cleanupItem == nil,
            "changed candidate contents must never receive cleanup authorization")
    }

    static func testCompletedGrandchildReplacementCannotAuthorizeCandidate() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(
            "roomy-priority-late-grandchild-replacement-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let candidateURL = root.appendingPathComponent("candidate")
        let container = candidateURL.appendingPathComponent("container")
        let child = container.appendingPathComponent("child")
        let sibling = candidateURL.appendingPathComponent("sibling")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1_048_576)
            .write(to: child.appendingPathComponent("value.bin"))
        let candidate = PriorityScanRoot(id: candidateURL.path, path: candidateURL.path,
            rule: descriptor(), ordinal: 0)
        let reader = BlockingSiblingReader(sibling: sibling)
        let events = EventStore()
        let scan = Task {
            try await runIndexScan(root: root, priorityPlan: [candidate], reader: reader,
                workerCount: 2) { event in
                    events.append(event)
                }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        var grandchildCompleted = false
        while ContinuousClock.now < deadline, !grandchildCompleted {
            grandchildCompleted = events.snapshot().contains { event in
                guard case .priority(let snapshot) = event else { return false }
                return snapshot.candidates.contains {
                    $0.id == candidate.id && $0.observedAllocatedBytes > 0
                }
            }
            if !grandchildCompleted { try await Task.sleep(for: .milliseconds(5)) }
        }
        guard grandchildCompleted else {
            reader.release.signal(); scan.cancel()
            preconditionFailure("grandchild must finish while its sibling remains blocked")
        }
        let oldChild = container.appendingPathComponent("child-old")
        try fm.moveItem(at: child, to: oldChild)
        try fm.createDirectory(at: child, withIntermediateDirectories: false)
        reader.release.signal()
        _ = try await scan.value

        let final = events.snapshot().compactMap { event -> PriorityCandidateSnapshot? in
            guard case .priority(let snapshot) = event else { return nil }
            return snapshot.candidates.first { $0.id == candidate.id }
        }.last
        precondition(final?.state == .changed,
            "a completed grandchild replaced before candidate completion must mark it changed")
        precondition(final?.cleanupItem == nil,
            "a candidate with a late descendant replacement must never be authorized")
    }

    static func testReplacementSuppressesLatePriorityEvents() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("roomy-priority-cancel-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let candidate = PriorityScanRoot(id: root.path, path: root.path,
            rule: descriptor(), ordinal: 0)
        let reader = BlockingReader()
        let events = EventStore()
        let coordinator = ScanCoordinator(reader: reader, workerCount: 2)
        let first = coordinator.start(root: root, priorityPlan: [candidate]) { events.append($0) }
        require(reader.started.wait(timeout: .now() + 1) == .success,
            "first generation must start")
        let second = coordinator.start(root: root, priorityPlan: [candidate]) { events.append($0) }
        require(reader.started.wait(timeout: .now() + 1) == .success,
            "replacement generation must start")
        reader.release.signal(); reader.release.signal()

        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            let values = events.snapshot()
            let cancelled = values.contains {
                if case .cancelled(first.generation) = $0 { return true }; return false
            }
            let completed = values.contains {
                if case .completed(let value) = $0 { return value.generation == second.generation }
                return false
            }
            if cancelled && completed { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let values = events.snapshot()
        guard let cancellationIndex = values.firstIndex(where: {
            if case .cancelled(first.generation) = $0 { return true }; return false
        }) else {
            require(false, "displaced generation must terminate as cancelled")
            return
        }
        let late = values.suffix(from: values.index(after: cancellationIndex)).contains {
            if case .priority(let snapshot) = $0 { return snapshot.generation == first.generation }
            return false
        }
        require(!late, "cancelled generations must not publish late priority snapshots")
    }

    static func testPublishesUsefulCandidateBeforeCompletionAndPrioritizesAncestor() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("roomy-priority-events-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let ordinary = root.appendingPathComponent("ordinary")
        let ancestor = root.appendingPathComponent("priority")
        let candidateURL = ancestor.appendingPathComponent("deep")
        try fm.createDirectory(at: ordinary, withIntermediateDirectories: true)
        try fm.createDirectory(at: candidateURL, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 2 * 1_024 * 1_024)
            .write(to: candidateURL.appendingPathComponent("model.bin"))

        let candidate = PriorityScanRoot(id: candidateURL.path, path: candidateURL.path,
            rule: descriptor(), ordinal: 0)
        let events = EventStore()
        let reader = RecordingReader(paths: [root.path, ordinary.path,
            ancestor.path, candidateURL.path])
        _ = try await runIndexScan(root: root, priorityPlan: [candidate],
            reader: reader, workerCount: 2, onEvent: { events.append($0) })

        let values = events.snapshot()
        let usefulIndex = values.firstIndex {
            if case .priority(let snapshot) = $0 {
                return snapshot.candidates.contains { $0.observedAllocatedBytes > 0 }
            }
            return false
        }
        let completedIndex = values.firstIndex { if case .completed = $0 { return true }; return false }
        require(usefulIndex != nil && completedIndex != nil && usefulIndex! < completedIndex!,
            "a nonzero priority candidate must arrive before the full scan completes")
        let completedCandidate = values.compactMap { event -> PriorityCandidateSnapshot? in
            guard case .priority(let snapshot) = event else { return nil }
            return snapshot.candidates.first {
                $0.id == candidate.id && $0.state == .complete
            }
        }.last
        require(completedCandidate?.cleanupItem != nil,
            "a completed rebuildable candidate must carry generation-scoped cleanup authorization")
        let sequences = values.compactMap { event -> UInt64? in
            if case .priority(let snapshot) = event { return snapshot.sequence }
            return nil
        }
        require(zip(sequences, sequences.dropFirst()).allSatisfy { $0.0 < $0.1 },
            "priority event sequences must be strictly monotonic")

        let order = reader.recordedPaths()
        guard let ancestorIndex = order.firstIndex(of: ancestor.path),
              let ordinaryIndex = order.firstIndex(of: ordinary.path) else {
            require(false, "both priority and ordinary fixture paths must be scanned")
            return
        }
        require(ancestorIndex < ordinaryIndex,
            "the ancestor of a deep candidate must be consumed before an unrelated sibling")
    }

    static func testFailurePublishesChangedCandidate() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("roomy-priority-failure-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let candidateURL = root.appendingPathComponent("candidate")
        let child = candidateURL.appendingPathComponent("vanish")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        try Data(repeating: 2, count: 4096).write(to: candidateURL.appendingPathComponent("seen.bin"))
        let candidate = PriorityScanRoot(id: candidateURL.path, path: candidateURL.path,
            rule: descriptor(), ordinal: 0)
        let events = EventStore()
        _ = try await runIndexScan(root: root, priorityPlan: [candidate],
            reader: VanishingReader(candidatePath: candidateURL.path, childPath: child.path),
            workerCount: 2, onEvent: { events.append($0) })
        let changed = events.snapshot().contains {
            if case .priority(let snapshot) = $0 {
                return snapshot.candidates.contains { $0.id == candidate.id && $0.state == .changed }
            }
            return false
        }
        require(changed, "a failed descendant must publish changed instead of complete")
    }

    static func testEmptyExistingCandidatePublishesHonestCompletion() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("roomy-priority-empty-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let candidateURL = root.appendingPathComponent("empty")
        try fm.createDirectory(at: candidateURL, withIntermediateDirectories: true)
        let candidate = PriorityScanRoot(id: candidateURL.path, path: candidateURL.path,
            rule: descriptor(), ordinal: 0)
        let events = EventStore()
        _ = try await runIndexScan(root: root, priorityPlan: [candidate],
            reader: DirectoryReader(), workerCount: 2, onEvent: { events.append($0) })
        let empty = events.snapshot().contains {
            if case .priority(let snapshot) = $0 {
                return snapshot.candidates.contains {
                    $0.id == candidate.id && $0.state == .complete &&
                    $0.observedAllocatedBytes == 0
                }
            }
            return false
        }
        require(empty, "an existing empty candidate must complete without fabricated bytes")
    }
}
