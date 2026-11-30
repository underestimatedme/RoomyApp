// SPDX-License-Identifier: GPL-3.0-only
import Foundation

private func makeIndex(_ directories: [(path: String, bytes: UInt64)]) -> ScanIndex {
    var index = ScanIndex(rootPath: "/Users/test")
    _ = index.append(parentID: 0, fileID: 1, deviceID: 1, name: "",
        kind: .directory, logicalSize: 0, allocatedSize: 0, modifiedAt: 0, flags: [])
    var ids: [String: EntryID] = ["/Users/test": 0]
    for item in directories.sorted(by: { $0.path.split(separator: "/").count < $1.path.split(separator: "/").count }) {
        let parent = URL(fileURLWithPath: item.path).deletingLastPathComponent().path
        let id = index.append(parentID: ids[parent]!, fileID: UInt64(ids.count + 1), deviceID: 1,
            name: URL(fileURLWithPath: item.path).lastPathComponent, kind: .directory,
            logicalSize: item.bytes, allocatedSize: item.bytes, modifiedAt: 0, flags: [])
        ids[item.path] = id
    }
    index.finalizeAggregates()
    return index
}

private func cached(_ index: ScanIndex, at seconds: TimeInterval) -> CachedScan {
    CachedScan(index: index, metadata: SnapshotMetadata(volumeUUID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        rootDeviceID: 1, filesystem: "apfs", osVersion: "test", permissionScope: "user",
        lastEventID: UInt64(seconds), completedAt: Date(timeIntervalSince1970: seconds)))
}

@main
struct SnapshotGrowthTests {
    static func main() {
        let previous = cached(makeIndex([
            ("/Users/test/Growing", 100),
            ("/Users/test/Shrinking", 500),
            ("/Users/test/Removed", 80),
            ("/Users/test/Stable", 20),
        ]), at: 100)
        let current = cached(makeIndex([
            ("/Users/test/Growing", 400),
            ("/Users/test/Shrinking", 200),
            ("/Users/test/Added", 120),
            ("/Users/test/Stable", 20),
        ]), at: 200)

        let result = SnapshotGrowthAnalyzer.compare(current: current, previous: previous, limit: 10)
        precondition(result.previousScannedAt == "1970-01-01T00:01:40Z")
        precondition(result.currentScannedAt == "1970-01-01T00:03:20Z")
        precondition(result.totalDeltaBytes == 40)
        precondition(result.increases.map(\.path) == ["/Users/test/Growing", "/Users/test/Added"])
        precondition(result.increases.map(\.deltaBytes) == [300, 120])
        precondition(result.increases.map(\.kind) == [.changed, .added])
        precondition(result.decreases.map(\.path) == ["/Users/test/Shrinking", "/Users/test/Removed"])
        precondition(result.decreases.map(\.deltaBytes) == [-300, -80])
        precondition(result.decreases.map(\.kind) == [.changed, .removed])
        precondition(!result.increases.contains { $0.path == "/Users/test" }, "root must not rank")
        precondition(!result.increases.contains { $0.path.hasSuffix("Stable") }, "zero changes must not rank")

        let limited = SnapshotGrowthAnalyzer.compare(current: current, previous: previous, limit: 1)
        precondition(limited.increases.count == 1 && limited.decreases.count == 1)

        let hugeOld = cached(makeIndex([("/Users/test/Huge", UInt64.max)]), at: 1)
        let hugeNew = cached(makeIndex([("/Users/test/Huge", 0)]), at: 2)
        precondition(SnapshotGrowthAnalyzer.compare(current: hugeOld, previous: hugeNew).increases[0].deltaBytes == Int64.max)
        precondition(SnapshotGrowthAnalyzer.compare(current: hugeNew, previous: hugeOld).decreases[0].deltaBytes == Int64.min)
        print("snapshot growth ok")
    }
}
