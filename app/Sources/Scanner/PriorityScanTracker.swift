// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

struct PriorityDirectoryValidation: Equatable, Sendable {
    let path: String
    let deviceID: UInt64
    let fileID: UInt64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64

    init(path: String, value: stat) {
        self.path = path
        deviceID = UInt64(UInt32(bitPattern: value.st_dev))
        fileID = value.st_ino
        modifiedSeconds = Int64(value.st_mtimespec.tv_sec)
        modifiedNanoseconds = Int64(value.st_mtimespec.tv_nsec)
    }

    func matchesCurrentPath() -> Bool {
        var value = stat()
        guard lstat(path, &value) == 0 else { return false }
        return deviceID == UInt64(UInt32(bitPattern: value.st_dev)) &&
            fileID == value.st_ino &&
            modifiedSeconds == Int64(value.st_mtimespec.tv_sec) &&
            modifiedNanoseconds == Int64(value.st_mtimespec.tv_nsec)
    }
}

actor PriorityScanTracker {
    private final class DirectoryValidations {
        // Large trees remain useful scan results, but are not authorized for cleanup.
        // Bounding this manifest keeps the normal full scan linear and within budget.
        private static let maximumRetainedDirectories = 4_096
        var values: [PriorityDirectoryValidation] = []
        private(set) var overflowed = false

        func append(_ value: PriorityDirectoryValidation) {
            guard !overflowed else { return }
            guard values.count < Self.maximumRetainedDirectories else {
                values.removeAll(keepingCapacity: false)
                overflowed = true
                return
            }
            values.append(value)
        }
    }

    private struct Candidate {
        let root: PriorityScanRoot
        let entryID: EntryID
        let entry: ScanEntry?
        let initialIdentity: CleanupIdentity?
        var pendingDirectories: Int
        var exactBytes: UInt64
        var sharedBytes: UInt64
        var files: Int
        var directories: Int
        var failedReason: String?
        var isSingleFile: Bool
        var cleanupItem: ScanItem?
        let completedDirectories: DirectoryValidations

        var state: PriorityCandidateState {
            if failedReason != nil { return .changed }
            guard pendingDirectories == 0 else { return .scanning }
            if !root.rule.undo || root.rule.protect || completedDirectories.overflowed {
                return .reported
            }
            return .complete
        }

        var snapshot: PriorityCandidateSnapshot {
            return PriorityCandidateSnapshot(id: root.id, path: root.path,
                name: root.rule.name, layer: root.rule.layer, state: state,
                observedAllocatedBytes: exactBytes &+ sharedBytes,
                files: files, directories: directories,
                cleanupItem: state == .complete ? cleanupItem : nil)
        }
    }

    private let checkedRoots: Int
    private let plannedRoots: Int
    private let unresolvedRoots: Int
    private var candidates: [String: Candidate] = [:]

    init(plan: PriorityScanPlan) {
        checkedRoots = plan.checkedLocations
        plannedRoots = plan.roots.count
        unresolvedRoots = plan.unresolvedLocations
    }

    @discardableResult
    func activate(root: PriorityScanRoot, entryID: EntryID) -> Bool {
        guard candidates[root.id] == nil else { return false }
        candidates[root.id] = Candidate(root: root, entryID: entryID,
            entry: nil, initialIdentity: nil,
            pendingDirectories: 1, exactBytes: 0, sharedBytes: 0,
            files: 0, directories: 1, failedReason: nil,
            isSingleFile: false, cleanupItem: nil,
            completedDirectories: DirectoryValidations())
        return true
    }

    @discardableResult
    func activate(root: PriorityScanRoot, entry: ScanEntry) -> Bool {
        guard candidates[root.id] == nil else { return false }
        let identity = CleanupIdentity.capture(path: root.path, fallback: entry)
        candidates[root.id] = Candidate(root: root, entryID: entry.id,
            entry: entry, initialIdentity: identity,
            pendingDirectories: 1, exactBytes: 0, sharedBytes: 0,
            files: 0, directories: 1, failedReason: nil,
            isSingleFile: false, cleanupItem: nil,
            completedDirectories: DirectoryValidations())
        return true
    }

    @discardableResult
    func activateLargeFile(
        root: PriorityScanRoot,
        entryID: EntryID,
        chargedExactBytes: UInt64,
        chargedSharedBytes: UInt64
    ) -> Bool {
        guard candidates[root.id] == nil else { return false }
        candidates[root.id] = Candidate(root: root, entryID: entryID,
            entry: nil, initialIdentity: nil,
            pendingDirectories: 0, exactBytes: chargedExactBytes,
            sharedBytes: chargedSharedBytes, files: 1, directories: 0,
            failedReason: nil, isSingleFile: true, cleanupItem: nil,
            completedDirectories: DirectoryValidations())
        return true
    }

    @discardableResult
    func activateLargeFile(
        root: PriorityScanRoot,
        entry: ScanEntry,
        chargedExactBytes: UInt64,
        chargedSharedBytes: UInt64
    ) -> Bool {
        guard candidates[root.id] == nil else { return false }
        let identity = CleanupIdentity.capture(path: root.path, fallback: entry)
        let identityChanged = identity.logicalSize == nil || identity.modifiedNanoseconds == nil
        let completed = PriorityCandidateFactory().makeCompletedCandidate(root: root,
            entry: entry, observedExactBytes: chargedExactBytes,
            observedSharedBytes: chargedSharedBytes, files: 1, directories: 0,
            expectedIdentity: identityChanged ? nil : identity)
        candidates[root.id] = Candidate(root: root, entryID: entry.id,
            entry: entry, initialIdentity: identity,
            pendingDirectories: 0, exactBytes: chargedExactBytes,
            sharedBytes: chargedSharedBytes, files: 1, directories: 0,
            failedReason: identityChanged ? "identityChanged" : nil,
            isSingleFile: true, cleanupItem: identityChanged ? nil : completed.cleanupItem,
            completedDirectories: DirectoryValidations())
        return true
    }

    @discardableResult
    func consume(candidateID: String, result: AggregateBatchResult,
                 completedDirectory: PriorityDirectoryValidation? = nil) -> Bool {
        guard var candidate = candidates[candidateID], !candidate.isSingleFile else { return false }
        let wasTerminal = candidate.state != .scanning
        if let completedDirectory, candidate.root.rule.undo, !candidate.root.rule.protect {
            candidate.completedDirectories.append(completedDirectory)
        }
        candidate.exactBytes &+= result.chargedExactBytes
        candidate.sharedBytes &+= result.chargedSharedBytes
        candidate.files += result.fileCount
        candidate.directories += result.directoryCount
        candidate.pendingDirectories += result.directoryCount - 1
        precondition(candidate.pendingDirectories >= 0,
            "priority candidate pending directory count underflow")
        if candidate.state == .complete, candidate.cleanupItem == nil,
           candidate.root.rule.undo, !candidate.root.rule.protect,
           let entry = candidate.entry, let initialIdentity = candidate.initialIdentity {
            let live = CleanupIdentity.capture(path: candidate.root.path, fallback: entry)
            let validations = candidate.completedDirectories
            let descendantsUnchanged = !validations.overflowed &&
                validations.values.allSatisfy {
                    !Task.isCancelled && $0.matchesCurrentPath()
                }
            if live != initialIdentity || (!validations.overflowed && !descendantsUnchanged) {
                candidate.failedReason = "identityChanged"
            } else if descendantsUnchanged {
                candidate.cleanupItem = PriorityCandidateFactory().makeCompletedCandidate(
                    root: candidate.root, entry: entry,
                    observedExactBytes: candidate.exactBytes,
                    observedSharedBytes: candidate.sharedBytes,
                    files: candidate.files, directories: candidate.directories,
                    expectedIdentity: initialIdentity).cleanupItem
            }
        }
        candidates[candidateID] = candidate
        return !wasTerminal && candidate.state != .scanning
    }

    @discardableResult
    func fail(candidateID: String, reason: String) -> Bool {
        guard var candidate = candidates[candidateID] else { return false }
        let changed = candidate.failedReason == nil
        if candidate.failedReason == nil { candidate.failedReason = reason }
        candidates[candidateID] = candidate
        return changed
    }

    func snapshot(
        generation: ScanGeneration,
        sequence: UInt64,
        elapsed: Double
    ) -> PriorityScanSnapshot {
        let values = candidates.values.sorted { lhs, rhs in
            if lhs.root.ordinal != rhs.root.ordinal {
                return lhs.root.ordinal < rhs.root.ordinal
            }
            let leftBytes = lhs.exactBytes &+ lhs.sharedBytes
            let rightBytes = rhs.exactBytes &+ rhs.sharedBytes
            if leftBytes != rightBytes { return leftBytes > rightBytes }
            return lhs.root.id < rhs.root.id
        }.map(\.snapshot)
        return PriorityScanSnapshot(generation: generation, sequence: sequence,
            elapsedSeconds: elapsed, checkedRoots: checkedRoots,
            plannedRoots: plannedRoots, unresolvedRoots: unresolvedRoots,
            candidates: values)
    }
}
