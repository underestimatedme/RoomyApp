// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main
struct BenchmarkMetricsTests {
    static func main() throws {
        let valid = ScanBenchmarkResult(machineModel: "Mac", osVersion: "macOS",
            filesystem: "apfs", rootIdentifier: "fixture", fileCount: 10,
            directoryCount: 2, cachedDisplaySeconds: 1.000,
            firstUsefulSeconds: 3.0, firstUsefulCandidatePath: "/fixture/models",
            firstUsefulObservedBytes: 4096, firstUsefulState: .scanning,
            fullScanSeconds: 20.0,
            cancellationSeconds: 0.100, cpuUserSeconds: 1,
            cpuSystemSeconds: 1, peakRSSBytes: 1024, peakOpenFiles: 8,
            unexplainedRatio: 0)
        try valid.validate()
        precondition(valid.passesHardBudgets)

        var missing = valid
        missing.machineModel = ""
        do { try missing.validate(); preconditionFailure("machine model is required") }
        catch is BenchmarkValidationError {}
        missing = valid; missing.fileCount = 0
        do { try missing.validate(); preconditionFailure("file scale is required") }
        catch is BenchmarkValidationError {}

        var slow = valid
        slow.fullScanSeconds = 20.001
        precondition(!slow.passesHardBudgets)
        slow = valid; slow.cancellationSeconds = 0.101
        precondition(!slow.passesHardBudgets)
        slow = valid; slow.firstUsefulSeconds = 3.001
        precondition(!slow.passesHardBudgets, "3.001 seconds must fail the hard first-useful gate")

        let synthetic = ScanEvent.partial(PartialScanSnapshot(generation: 1,
            sequence: 1, rootPath: "/fixture", files: 1, directories: 1,
            allocatedBytes: 999))
        precondition(FirstUsefulQualifier.evidence(from: synthetic) == nil,
            "global synthetic partial bytes must never satisfy first useful")
        let priority = PriorityScanSnapshot(generation: 1, sequence: 1,
            elapsedSeconds: 0.5, checkedRoots: 3, plannedRoots: 1,
            candidates: [PriorityCandidateSnapshot(id: "models", path: "/fixture/models",
                name: "Models", layer: .models, state: .scanning,
                observedAllocatedBytes: 100, files: 1, directories: 1, cleanupItem: nil)])
        precondition(FirstUsefulQualifier.evidence(from: .priority(priority))?.observedBytes == 100)
        let empty = PriorityScanSnapshot(generation: 1, sequence: 2,
            elapsedSeconds: 0.6, checkedRoots: 12, plannedRoots: 0, candidates: [])
        precondition(FirstUsefulQualifier.evidence(from: .priority(empty))?.state == .complete,
            "an honestly completed empty check must satisfy first useful")
        let emptyDirectory = PriorityScanSnapshot(generation: 1, sequence: 3,
            elapsedSeconds: 0.7, checkedRoots: 1, plannedRoots: 1,
            candidates: [PriorityCandidateSnapshot(id: "empty", path: "/fixture/empty",
                name: "Empty", layer: .cache, state: .complete,
                observedAllocatedBytes: 0, files: 0, directories: 1, cleanupItem: nil)])
        precondition(FirstUsefulQualifier.evidence(from: .priority(emptyDirectory))?.candidatePath
            == "/fixture/empty", "a verified empty directory must be a truthful result")
        let reported = PriorityScanSnapshot(generation: 1, sequence: 4,
            elapsedSeconds: 0.8, checkedRoots: 1, plannedRoots: 1,
            candidates: [PriorityCandidateSnapshot(id: "report", path: "/fixture/report",
                name: "Report only", layer: .models, state: .reported,
                observedAllocatedBytes: 0, files: 0, directories: 1, cleanupItem: nil)])
        precondition(FirstUsefulQualifier.evidence(from: .priority(reported))?.state == .reported,
            "a completed report-only check must be useful without claiming cleanup validation")

        precondition(RenderedPriorityBudget.accepts(elapsedSeconds: 3,
            observedBytes: 1, state: "scanning", visibility: "visible"))
        precondition(RenderedPriorityBudget.accepts(elapsedSeconds: 0.1,
            observedBytes: 0, state: "complete", visibility: "visible"))
        precondition(RenderedPriorityBudget.accepts(elapsedSeconds: 0.1,
            observedBytes: 0, state: "reported", visibility: "visible"))
        precondition(!RenderedPriorityBudget.accepts(elapsedSeconds: 3.001,
            observedBytes: 1, state: "scanning", visibility: "visible"),
            "foreground render results beyond three seconds must fail")
        precondition(!RenderedPriorityBudget.accepts(elapsedSeconds: 0.1,
            observedBytes: 1, state: "scanning", visibility: "hidden"),
            "hidden render results must not pass the foreground gate")
        precondition(!RenderedPriorityBudget.accepts(elapsedSeconds: 0.1,
            observedBytes: 0, state: "scanning", visibility: "visible"),
            "a render without nonzero or completed evidence must fail")

        let roundTrip = try JSONDecoder().decode(ScanBenchmarkResult.self,
            from: JSONEncoder().encode(valid))
        precondition(roundTrip == valid)
        print("benchmark metrics ok")
    }
}
