// SPDX-License-Identifier: GPL-3.0-only
import Foundation

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [ScanEvent] = []
    func append(_ event: ScanEvent) { lock.lock(); events.append(event); lock.unlock() }
    func snapshot() -> [ScanEvent] { lock.lock(); defer { lock.unlock() }; return events }
}

@main
struct PriorityFirstUsefulTests {
    static func main() async throws {
        try await testPublishesUsefulCandidateBeforeCompletion()
        try await testCoalescesDynamicCandidateUpdates()
        try await testFlushesFirstUsefulUpdateAfterThrottleWindow()
        try await testCancellationSuppressesTrailingPublication()
        print("priority first useful ok")
    }

    private static func testPublishesUsefulCandidateBeforeCompletion() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("roomy-first-useful-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let candidateURL = root.appendingPathComponent("models")
        try fm.createDirectory(at: candidateURL, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 1_048_576)
            .write(to: candidateURL.appendingPathComponent("model.bin"))
        let descriptor = PriorityRuleDescriptor(name: "Models", layer: .models,
            evidence: "fixture", gentle: nil, hard: "仅报告", undo: false,
            protect: false, note: "", rebuild: .costly)
        let candidate = PriorityScanRoot(id: candidateURL.path, path: candidateURL.path,
            rule: descriptor, ordinal: 0)
        let log = EventLog()
        _ = try await runIndexScan(root: root, priorityPlan: [candidate],
            reader: DirectoryReader(), workerCount: 2) { log.append($0) }
        let events = log.snapshot()
        guard let useful = events.firstIndex(where: {
            FirstUsefulQualifier.evidence(from: $0) != nil
        }), let completed = events.firstIndex(where: {
            if case .completed = $0 { return true }; return false
        }) else {
            preconditionFailure("fixture must produce useful and complete events")
        }
        precondition(useful < completed,
            "the qualifying candidate must publish before final completion")
    }

    private static func testCoalescesDynamicCandidateUpdates() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(
            "roomy-priority-coalescing-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        for index in 0..<40 {
            let parent = root.appendingPathComponent("project-\(index)", isDirectory: true)
            try fm.createDirectory(at: parent.appendingPathComponent(
                "node_modules", isDirectory: true), withIntermediateDirectories: true)
        }
        let log = EventLog()
        _ = try await runIndexScan(root: root, priorityPlan: nil,
            reader: DirectoryReader(), workerCount: 2) { log.append($0) }
        let publications = log.snapshot().filter {
            if case .priority = $0 { return true }; return false
        }
        precondition(publications.count <= 5,
            "priority updates must be coalesced instead of flooding the UI; got \(publications.count)")
    }

    private static func testFlushesFirstUsefulUpdateAfterThrottleWindow() async throws {
        let descriptor = PriorityRuleDescriptor(name: "Large file", layer: .cache,
            evidence: "fixture", gentle: nil, hard: "仅报告", undo: false,
            protect: false, note: "", rebuild: .cheap)
        let root = PriorityScanRoot(id: "/fixture/large.bin", path: "/fixture/large.bin",
            rule: descriptor, ordinal: 0)
        let tracker = PriorityScanTracker(plan: PriorityScanPlan(roots: [root],
            checkedLocations: 1, configuredLocations: 1))
        let log = EventLog()
        let publication = PriorityPublicationState(interval: .milliseconds(100),
            tracker: tracker, generation: 7) { log.append(.priority($0)) }
        await publication.publish(force: true)
        _ = await tracker.activateLargeFile(root: root,
            entryID: 2,
            chargedExactBytes: 256 * 1024 * 1024, chargedSharedBytes: 0)
        await publication.publish(force: false)
        try await Task.sleep(for: .milliseconds(350))
        let evidence = log.snapshot().compactMap(FirstUsefulQualifier.evidence(from:))
        precondition(evidence.count == 1 && evidence[0].candidatePath == root.path,
            "a throttled first-useful update needs a trailing publication; got \(log.snapshot())")
    }

    private static func testCancellationSuppressesTrailingPublication() async throws {
        let descriptor = PriorityRuleDescriptor(name: "Large file", layer: .cache,
            evidence: "fixture", gentle: nil, hard: "仅报告", undo: false,
            protect: false, note: "", rebuild: .cheap)
        let root = PriorityScanRoot(id: "/fixture/cancelled.bin",
            path: "/fixture/cancelled.bin", rule: descriptor, ordinal: 0)
        let tracker = PriorityScanTracker(plan: PriorityScanPlan(roots: [root],
            checkedLocations: 1, configuredLocations: 1))
        let log = EventLog()
        let gate = PriorityPublicationGate()
        let publication = PriorityPublicationState(interval: .milliseconds(100),
            tracker: tracker, generation: 8, gate: gate) { log.append(.priority($0)) }
        await publication.publish(force: true)
        _ = await tracker.activateLargeFile(root: root, entryID: 3,
            chargedExactBytes: 512 * 1024 * 1024, chargedSharedBytes: 0)
        await publication.publish(force: false)
        gate.cancel()
        try await Task.sleep(for: .milliseconds(250))
        precondition(log.snapshot().compactMap(FirstUsefulQualifier.evidence(from:)).isEmpty,
            "a cancelled scan must not emit its pending trailing priority result")
    }
}
