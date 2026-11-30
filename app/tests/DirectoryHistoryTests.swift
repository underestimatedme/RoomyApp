// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main
struct DirectoryHistoryTests {
    static func main() throws {
        var index = ScanIndex(rootPath: "/Users/example")
        _ = index.append(parentID: 0, fileID: 1, deviceID: 1, name: "", kind: .directory,
            logicalSize: 0, allocatedSize: 0, modifiedAt: 0, flags: [])
        let docs = index.append(parentID: 0, fileID: 2, deviceID: 1, name: "Documents", kind: .directory,
            logicalSize: 0, allocatedSize: 0, modifiedAt: 0, flags: [])
        for n in 0..<1000 {
            _ = index.append(parentID: docs, fileID: UInt64(n+3), deviceID: 1,
                name: "file-\(n)", kind: .file, logicalSize: 1000, allocatedSize: 4096,
                modifiedAt: 0, flags: [])
        }
        index.finalizeAggregates()
        let volume = UUID()
        let scan = CachedScan(index: index, metadata: SnapshotMetadata(volumeUUID: volume,
            rootDeviceID: 1, filesystem: "apfs", osVersion: "test", permissionScope: "user",
            lastEventID: 1, completedAt: Date(timeIntervalSince1970: 10)))
        let full = try SnapshotCodec.encode(index: scan.index, metadata: scan.metadata)
        let revision = SnapshotHistorySummary.revision(of: full)!
        let brief = DirectoryHistory.make(from: scan, sourceRevision: revision)
        let encoded = try DirectoryHistoryCodec.encode(brief)
        let streamed = try DirectoryHistoryCodec.encode(scan: scan, sourceRevision: revision)
        precondition(try! DirectoryHistoryCodec.decode(streamed) == brief)
        precondition(encoded.count < full.count / 10, "file entries must not be retained in history")
        let decoded = try DirectoryHistoryCodec.decode(encoded)
        precondition(decoded == brief)
        precondition(brief.directories["/Users/example/Documents"] == 4_096_000)
        precondition(brief.directories.count == 2)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("roomy-brief-\(UUID()).roomyhist")
        defer { try? FileManager.default.removeItem(at: url) }
        try encoded.write(to: url)
        let summary = try DirectoryHistoryCodec.readSummary(at: url)
        precondition(summary.volumeUUID == volume && summary.totalBytes == 4_096_000)
        precondition(summary.revision == DirectoryHistoryCodec.revision(of: encoded))
        precondition(summary.sourceRevision == revision)
        let comparison = SnapshotGrowthAnalyzer.compare(current: brief, previous: brief)
        precondition(comparison.totalDeltaBytes == 0 && comparison.increases.isEmpty)
        var corrupt = encoded; corrupt[corrupt.count - 1] ^= 0xff
        do {
            _ = try DirectoryHistoryCodec.decode(corrupt)
            preconditionFailure("changed payload must fail checksum")
        } catch SnapshotError.checksumMismatch { }
        var truncated = encoded; truncated.removeLast()
        do {
            _ = try DirectoryHistoryCodec.decode(truncated)
            preconditionFailure("truncated record must fail")
        } catch SnapshotError.truncated { }

        var deepIndex = ScanIndex(rootPath: "/Users/example")
        _ = deepIndex.append(parentID: 0, fileID: 100, deviceID: 1, name: "",
            kind: .directory, logicalSize: 0, allocatedSize: 0, modifiedAt: 0, flags: [])
        var parent: EntryID = 0
        for level in 1...6 {
            parent = deepIndex.append(parentID: parent, fileID: UInt64(100 + level),
                deviceID: 1, name: "level\(level)", kind: .directory,
                logicalSize: 0, allocatedSize: 0, modifiedAt: 0, flags: [])
        }
        _ = deepIndex.append(parentID: parent, fileID: 200, deviceID: 1,
            name: "payload", kind: .file, logicalSize: 8192, allocatedSize: 8192,
            modifiedAt: 0, flags: [])
        deepIndex.finalizeAggregates()
        let deepScan = CachedScan(index: deepIndex, metadata: scan.metadata)
        let capped = DirectoryHistory.make(from: deepScan, sourceRevision: revision)
        let retained = "/Users/example/level1/level2/level3/level4"
        let omitted = retained + "/level5"
        precondition(capped.directories.count == 5)
        precondition(capped.directories[retained] == 8192,
            "retained parent must include bytes from deeper files")
        precondition(capped.directories[omitted] == nil)
        let direct = try DirectoryHistoryCodec.decode(
            DirectoryHistoryCodec.encode(scan: deepScan, sourceRevision: revision))
        precondition(direct == capped)
        let legacy = DirectoryHistory(volumeUUID: volume, rootPath: capped.rootPath,
            completedAt: capped.completedAt, totalBytes: capped.totalBytes,
            directories: capped.directories.merging([omitted: 8192, omitted + "/level6": 8192]) { old, _ in old },
            sourceRevision: revision)
        let comparisonWithLegacy = SnapshotGrowthAnalyzer.compare(current: capped, previous: legacy)
        precondition(comparisonWithLegacy.increases.isEmpty && comparisonWithLegacy.decreases.isEmpty,
            "old deep paths must not appear removed after changing retention depth")
        print("directory history ok")
    }
}
