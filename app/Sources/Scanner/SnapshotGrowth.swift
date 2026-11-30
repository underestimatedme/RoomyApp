// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum ScanGrowthKind: String, Codable, Equatable, Sendable {
    case added
    case removed
    case changed
}

struct ScanGrowthChange: Codable, Equatable, Sendable {
    let path: String
    let name: String
    let beforeBytes: UInt64
    let afterBytes: UInt64
    let deltaBytes: Int64
    let kind: ScanGrowthKind
}

struct ScanGrowthComparison: Codable, Equatable, Sendable {
    let previousScannedAt: String
    let currentScannedAt: String
    let previousTotalBytes: UInt64
    let currentTotalBytes: UInt64
    let totalDeltaBytes: Int64
    let increases: [ScanGrowthChange]
    let decreases: [ScanGrowthChange]
}

enum SnapshotGrowthAnalyzer {
    static func compare(current: CachedScan, previous: CachedScan,
                        limit: Int = 20) -> ScanGrowthComparison {
        compare(current: DirectoryHistory.make(from: current, sourceRevision: String(repeating: "0", count: 64)),
                previous: DirectoryHistory.make(from: previous, sourceRevision: String(repeating: "0", count: 64)),
                limit: limit)
    }

    static func compare(current: DirectoryHistory, previous: DirectoryHistory,
                        limit: Int = 20) -> ScanGrowthComparison {
        // Old compact records may include every directory. Compare the same
        // retained levels on both sides so deeper legacy paths are not shown
        // as deleted when a new, shallower record is created.
        let oldDirectories = previous.capped().directories
        let newDirectories = current.capped().directories
        let paths = Set(oldDirectories.keys).union(newDirectories.keys)
        let rootPath = current.rootPath
        var increases: [ScanGrowthChange] = []
        var decreases: [ScanGrowthChange] = []

        for path in paths where path != rootPath {
            let before = oldDirectories[path] ?? 0
            let after = newDirectories[path] ?? 0
            let delta = signedDifference(after: after, before: before)
            guard delta != 0 else { continue }
            let kind: ScanGrowthKind = oldDirectories[path] == nil ? .added
                : newDirectories[path] == nil ? .removed : .changed
            let change = ScanGrowthChange(path: path,
                name: URL(fileURLWithPath: path).lastPathComponent,
                beforeBytes: before, afterBytes: after, deltaBytes: delta, kind: kind)
            if delta > 0 { increases.append(change) } else { decreases.append(change) }
        }

        let order: (ScanGrowthChange, ScanGrowthChange) -> Bool = { lhs, rhs in
            let left = magnitude(lhs.deltaBytes)
            let right = magnitude(rhs.deltaBytes)
            return left == right ? lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
                : left > right
        }
        increases.sort(by: order)
        decreases.sort(by: order)
        let count = max(0, limit)
        return ScanGrowthComparison(
            previousScannedAt: timestamp(previous.completedAt),
            currentScannedAt: timestamp(current.completedAt),
            previousTotalBytes: previous.totalBytes,
            currentTotalBytes: current.totalBytes,
            totalDeltaBytes: signedDifference(after: current.totalBytes,
                before: previous.totalBytes),
            increases: Array(increases.prefix(count)),
            decreases: Array(decreases.prefix(count))
        )
    }

    private static func signedDifference(after: UInt64, before: UInt64) -> Int64 {
        if after >= before {
            return Int64(min(after - before, UInt64(Int64.max)))
        }
        let amount = before - after
        let minimumMagnitude = UInt64(Int64.max) + 1
        if amount >= minimumMagnitude { return Int64.min }
        return -Int64(amount)
    }

    private static func magnitude(_ value: Int64) -> UInt64 {
        value == Int64.min ? UInt64(Int64.max) + 1 : UInt64(abs(value))
    }

    private static func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}
