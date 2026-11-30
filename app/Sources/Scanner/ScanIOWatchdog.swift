// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation

/// Opt-in scanner diagnosis. Emits only a path class and stable short hash, never a raw path.
final class ScanIOWatchdog: @unchecked Sendable {
    enum Stage: String { case open, bulkRead }

    private struct Active {
        let path: String
        let stage: Stage
        let started: ContinuousClock.Instant
    }

    private let lock = NSLock()
    private var active: [Int: Active] = [:]
    private var timer: DispatchSourceTimer?

    init?() {
        guard ProcessInfo.processInfo.environment["ROOMY_SCAN_IO_TRACE"] == "1" else {
            return nil
        }
        let source = DispatchSource.makeTimerSource(queue: DispatchQueue(
            label: "app.roomy.scan-io-diagnostics", qos: .utility))
        source.schedule(deadline: .now() + 3, repeating: 3)
        source.setEventHandler { [weak self] in self?.reportSlowOperations() }
        timer = source
        source.resume()
    }

    func begin(worker: Int, path: String, stage: Stage) {
        lock.lock(); active[worker] = Active(path: path, stage: stage, started: .now); lock.unlock()
    }

    func end(worker: Int) {
        lock.lock(); active[worker] = nil; lock.unlock()
    }

    func stop() {
        lock.lock()
        active.removeAll()
        let source = timer
        timer = nil
        lock.unlock()
        source?.cancel()
    }

    private func reportSlowOperations() {
        lock.lock()
        let operations = active
        lock.unlock()
        let now = ContinuousClock.now
        for (worker, operation) in operations {
            let duration = operation.started.duration(to: now)
            guard duration >= .seconds(3) else { continue }
            let components = duration.components
            let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
            let digest = SHA256.hash(data: Data(operation.path.utf8)).prefix(6)
                .map { String(format: "%02x", $0) }.joined()
            let category = Self.category(of: operation.path)
            fputs(String(format: "scan slow %@ worker=%d category=%@ pathHash=%@ elapsed=%.1fs\n",
                operation.stage.rawValue, worker, category, digest, seconds), stderr)
        }
    }

    static func category(of path: String) -> String {
        if path.contains("/Library/CloudStorage/") { return "cloud-storage" }
        if path.contains("/Library/Mobile Documents/") { return "icloud-documents" }
        if path.contains("/Library/FileProvider/") { return "file-provider" }
        if path.contains("/Library/Containers/") { return "app-container" }
        if path.hasPrefix("/Volumes/") { return "mounted-volume" }
        return "other"
    }
}
