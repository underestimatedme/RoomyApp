// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum PriorityCandidateState: String, Codable, Sendable {
    case scanning
    case complete
    case reported
    case changed
}

struct PriorityCandidateSnapshot: Codable, Equatable, Sendable {
    let id: String
    let path: String
    let name: String
    let layer: Layer
    let state: PriorityCandidateState
    let observedAllocatedBytes: UInt64
    let files: Int
    let directories: Int
    let cleanupItem: ScanItem?
}

struct PriorityScanSnapshot: Codable, Equatable, Sendable {
    let generation: ScanGeneration
    let sequence: UInt64
    let elapsedSeconds: Double
    let checkedRoots: Int
    let plannedRoots: Int
    let unresolvedRoots: Int
    let candidates: [PriorityCandidateSnapshot]

    init(generation: ScanGeneration, sequence: UInt64, elapsedSeconds: Double,
         checkedRoots: Int, plannedRoots: Int, unresolvedRoots: Int = 0,
         candidates: [PriorityCandidateSnapshot]) {
        self.generation = generation; self.sequence = sequence
        self.elapsedSeconds = elapsedSeconds; self.checkedRoots = checkedRoots
        self.plannedRoots = plannedRoots; self.unresolvedRoots = unresolvedRoots
        self.candidates = candidates
    }

    func remapped(generation: ScanGeneration, sequence: UInt64) -> PriorityScanSnapshot {
        PriorityScanSnapshot(generation: generation, sequence: sequence,
            elapsedSeconds: elapsedSeconds, checkedRoots: checkedRoots,
            plannedRoots: plannedRoots, unresolvedRoots: unresolvedRoots,
            candidates: candidates)
    }
}
