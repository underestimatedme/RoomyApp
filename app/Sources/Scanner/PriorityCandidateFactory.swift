// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct PriorityCandidateFactory: Sendable {
    func makeCompletedCandidate(
        root: PriorityScanRoot,
        entry: ScanEntry,
        observedExactBytes: UInt64,
        observedSharedBytes: UInt64,
        files: Int = 0,
        directories: Int = 0,
        expectedIdentity: CleanupIdentity? = nil
    ) -> PriorityCandidateSnapshot {
        let total = observedExactBytes &+ observedSharedBytes
        let cleanupAllowed = root.rule.undo && !root.rule.protect
        let risk: Risk
        if !cleanupAllowed {
            risk = .lock
        } else if root.rule.rebuild == .costly {
            risk = .amber
        } else {
            risk = .green
        }

        var cleanupItem: ScanItem?
        if cleanupAllowed && risk != .lock {
            let identity = expectedIdentity ?? CleanupIdentity.capture(
                path: root.path, fallback: entry)
            if identity.logicalSize != nil, identity.modifiedNanoseconds != nil {
                let estimate: ReclaimEstimate
                if observedSharedBytes == 0 {
                    estimate = .exact(observedExactBytes)
                } else if observedExactBytes == 0 {
                    estimate = .shared(upperBound: observedSharedBytes)
                } else {
                    estimate = .range(lower: observedExactBytes,
                        upper: observedExactBytes &+ observedSharedBytes)
                }
                cleanupItem = ScanItem(name: URL(fileURLWithPath: root.path).lastPathComponent,
                    path: root.path, size: total, atimeDays: nil,
                    mtimeDays: ageInDays(entry.modifiedAt), rule: root.rule.name,
                    evidence: root.rule.evidence, risk: risk, gentle: root.rule.gentle,
                    hard: root.rule.hard, undo: root.rule.undo, note: root.rule.note,
                    rebuild: root.rule.rebuild, identity: identity,
                    reclaimEstimate: estimate)
            }
        }

        return PriorityCandidateSnapshot(id: root.id, path: root.path,
            name: root.rule.name, layer: root.rule.layer, state: .complete,
            observedAllocatedBytes: total, files: files, directories: directories,
            cleanupItem: cleanupItem)
    }

    private func ageInDays(_ timestamp: Int64) -> Int? {
        guard timestamp > 0 else { return nil }
        return max(0, Int((Date().timeIntervalSince1970 - Double(timestamp)) / 86_400))
    }
}
