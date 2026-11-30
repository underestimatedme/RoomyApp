import Darwin
import Foundation

private final class MetricsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var peakFDs = 0
    func sampleFDs() {
        let count = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
        lock.lock(); peakFDs = max(peakFDs, count); lock.unlock()
    }
    func peakOpenFiles() -> Int {
        lock.lock(); defer { lock.unlock() }
        return max(1, peakFDs)
    }
}

private final class FirstUsefulBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (ContinuousClock.Instant, FirstUsefulEvidence)?

    func observe(_ event: ScanEvent) {
        guard let evidence = FirstUsefulQualifier.evidence(from: event) else { return }
        lock.lock()
        if value == nil { value = (.now, evidence) }
        lock.unlock()
    }

    func result() -> (ContinuousClock.Instant, FirstUsefulEvidence)? {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}

private final class CancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: ContinuousClock.Instant?
    private var active = false
    func signal() { lock.lock(); instant = instant ?? .now; lock.unlock() }
    func value() -> ContinuousClock.Instant? { lock.lock(); defer { lock.unlock() }; return instant }
    func markActive() { lock.lock(); active = true; lock.unlock() }
    func isActive() -> Bool { lock.lock(); defer { lock.unlock() }; return active }
}

private struct CancellationProbeReader: DirectoryReading {
    let state: CancellationBox
    func read(fd: Int32, parentID: EntryID, rootDevice: UInt64, buffer: AttrBuffer,
              shouldContinue: @Sendable () -> Bool) throws -> DirectoryBatch {
        state.markActive()
        while shouldContinue() { usleep(1_000) }
        throw BulkError.cancelled
    }
}

private func seconds(_ duration: Duration) -> Double {
    let c = duration.components
    return Double(c.seconds) + Double(c.attoseconds) / 1e18
}

private func machineModel() -> String {
    var size = 0
    guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0 else { return "unknown" }
    var data = [CChar](repeating: 0, count: size)
    guard sysctlbyname("hw.model", &data, &size, nil, 0) == 0 else { return "unknown" }
    return String(cString: data)
}

private func filesystem(_ path: String) -> String {
    var value = statfs()
    guard statfs(path, &value) == 0 else { return "unknown" }
    return withUnsafePointer(to: &value.f_fstypename) {
        $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) }
    }
}

private func usage() -> rusage { var value = rusage(); getrusage(RUSAGE_SELF, &value); return value }
private func timevalSeconds(_ value: timeval) -> Double {
    Double(value.tv_sec) + Double(value.tv_usec) / 1_000_000
}

private func cachedDisplayLatency(root: URL) -> Double? {
    guard root.standardizedFileURL.path == URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path else {
        return nil
    }
    let url = FileManager.default.urls(for: .applicationSupportDirectory,
        in: .userDomainMask)[0].appendingPathComponent("Roomy/last-scan.json")
    let start = ContinuousClock.now
    guard let data = try? Data(contentsOf: url),
          (try? JSONDecoder().decode(ScanReport.self, from: data)) != nil else { return nil }
    return seconds(start.duration(to: .now))
}

private func cancellationLatency(root: URL) async -> Double {
    let done = CancellationBox()
    let coordinator = ScanCoordinator(reader: CancellationProbeReader(state: done), workerCount: 2)
    let handle = coordinator.start(root: root, priorityRoots: []) { event in
        if case .cancelled = event { done.signal() }
    }
    let activityDeadline = ContinuousClock.now.advanced(by: .seconds(2))
    while ContinuousClock.now < activityDeadline, !done.isActive(), done.value() == nil {
        try? await Task.sleep(for: .milliseconds(1))
    }
    let start = ContinuousClock.now
    handle.cancel()
    let deadline = start.advanced(by: .seconds(2))
    while ContinuousClock.now < deadline, done.value() == nil {
        try? await Task.sleep(for: .milliseconds(1))
    }
    return seconds(start.duration(to: done.value() ?? .now))
}

@main
struct ScanBenchmark {
    static func main() async throws {
        let args = CommandLine.arguments
        guard let rootPosition = args.firstIndex(of: "--root"), rootPosition + 1 < args.count,
              let outputPosition = args.firstIndex(of: "--output"), outputPosition + 1 < args.count else {
            throw NSError(domain: "benchmark", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "usage: --root PATH --output FILE"])
        }
        let root = URL(fileURLWithPath: args[rootPosition + 1]).standardizedFileURL
        let output = URL(fileURLWithPath: args[outputPosition + 1])
        let before = usage()
        let metrics = MetricsBox()
        let firstUsefulBox = FirstUsefulBox()
        let started = ContinuousClock.now
        let sampler = Task {
            while !Task.isCancelled {
                metrics.sampleFDs()
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        let completion = try await runIndexScan(root: root, priorityPlan: nil,
            workerCount: 8) { firstUsefulBox.observe($0) }
        let traversed = ContinuousClock.now
        let report = buildUnifiedReport(index: completion.index,
            diagnostics: completion.diagnostics, generation: completion.generation,
            sequence: 1, complete: true)
        let ended = ContinuousClock.now
        fputs(String(format: "phase traversal=%.3f report=%.3f\n",
            seconds(started.duration(to: traversed)),
            seconds(traversed.duration(to: ended))), stderr)
        sampler.cancel(); _ = await sampler.result
        metrics.sampleFDs()
        let after = usage()
        _ = report
        guard let (firstUsefulAt, firstUsefulEvidence) = firstUsefulBox.result() else {
            throw NSError(domain: "benchmark", code: 3,
                userInfo: [NSLocalizedDescriptionKey:
                    "scan completed without a qualifying priority result"])
        }
        let firstUseful = seconds(started.duration(to: firstUsefulAt))
        let result = ScanBenchmarkResult(machineModel: machineModel(),
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            filesystem: filesystem(root.path), rootIdentifier: root.path,
            fileCount: completion.index.entries.filter { $0.kind == .file }.count,
            directoryCount: completion.index.entries.filter { $0.kind == .directory }.count,
            cachedDisplaySeconds: cachedDisplayLatency(root: root), firstUsefulSeconds: firstUseful,
            firstUsefulCandidatePath: firstUsefulEvidence.candidatePath,
            firstUsefulObservedBytes: firstUsefulEvidence.observedBytes,
            firstUsefulState: firstUsefulEvidence.state,
            fullScanSeconds: seconds(started.duration(to: ended)),
            cancellationSeconds: await cancellationLatency(root: root),
            cpuUserSeconds: max(0, timevalSeconds(after.ru_utime) - timevalSeconds(before.ru_utime)),
            cpuSystemSeconds: max(0, timevalSeconds(after.ru_stime) - timevalSeconds(before.ru_stime)),
            peakRSSBytes: UInt64(max(1, after.ru_maxrss)), peakOpenFiles: metrics.peakOpenFiles(),
            unexplainedRatio: {
                let usage = volumeUsage(for: root)
                guard usage.used > 0 else { return 0 }
                let visible = min(completion.index.totalAllocated(of: 0), usage.used)
                return Double(usage.used - visible) / Double(usage.used)
            }())
        try result.validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(result).write(to: output, options: .atomic)
        print(output.path)
    }
}
