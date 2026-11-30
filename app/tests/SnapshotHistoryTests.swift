// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit

private func fixture(_ volume: UUID, _ event: UInt64) -> CachedScan {
    var index = ScanIndex(rootPath: "/history-test")
    _ = index.append(parentID: 0, fileID: 1, deviceID: 1, name: "", kind: .directory,
        logicalSize: 0, allocatedSize: 0, modifiedAt: 0, flags: [])
    _ = index.append(parentID: 0, fileID: 2, deviceID: 1, name: "file", kind: .file,
        logicalSize: event, allocatedSize: event, modifiedAt: 0, flags: [])
    index.finalizeAggregates()
    return CachedScan(index: index, metadata: SnapshotMetadata(volumeUUID: volume,
        rootDeviceID: 1, filesystem: "apfs", osVersion: "test", permissionScope: "user",
        lastEventID: event, completedAt: Date(timeIntervalSince1970: Double(event))))
}

@main
struct SnapshotHistoryTests {
    static func main() throws {
        if CommandLine.arguments.contains("--benchmark") {
            let root = NSHomeDirectory()
            let uuid = UUID(uuidString: try URL(fileURLWithPath: root)
                .resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString!)!
            let directory = URL(fileURLWithPath: root)
                .appendingPathComponent("Library/Application Support/Roomy")
            var fs = SnapshotFileSystem.live
            var bytes = 0
            fs.historySummary = { url in
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let size = try handle.seekToEnd()
                try handle.seek(toOffset: 0)
                return try SnapshotHistorySummary.read(fileSize: size) { count in
                    bytes += count
                    return try handle.read(upToCount: count) ?? Data()
                }
            }
            let start = Date()
            let history = SnapshotStore(directory: directory, fileSystem: fs)
                .listHistory(for: uuid, rootPath: root)
            print("history entries=\(history.count) bytes_read=\(bytes) elapsed_ms=\(Date().timeIntervalSince(start) * 1000)")
            return
        }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("roomy-history-\(UUID())")
        defer { try? fm.removeItem(at: directory) }
        let volume = UUID(), root = "/history-test"
        let store = SnapshotStore(directory: directory)
        for event in 1...3 { try store.save(fixture(volume, UInt64(event)), for: volume, rootPath: root) }
        var reads: [URL] = []
        var fs = SnapshotFileSystem.live
        let read = fs.read
        fs.read = { url in reads.append(url); return try read(url) }
        let observed = SnapshotStore(directory: directory, fileSystem: fs)
        let history = observed.listHistory(for: volume, rootPath: root)
        precondition(history.count == 3 && history[0].totalBytes == 3)
        precondition(reads.isEmpty, "listing must never read full snapshot payloads")
        let pair = observed.loadGrowthPair(newerID: history[0].id, olderID: history[1].id,
            newerRevision: history[0].revision, olderRevision: history[1].revision,
            for: volume, rootPath: root)
        precondition(pair?.current.completedAt == Date(timeIntervalSince1970: 3) && pair?.previous.completedAt == Date(timeIntervalSince1970: 2))
        precondition(reads.count == 2, "comparison must read only the selected two snapshots")
        precondition(observed.loadGrowthPair(newerID: "../outside", olderID: history[1].id,
            newerRevision: nil, olderRevision: nil, for: volume, rootPath: root) == nil)
        precondition(observed.loadGrowthPair(newerID: history[1].id, olderID: "current",
            newerRevision: nil, olderRevision: nil, for: volume, rootPath: root) == nil)
        try store.save(fixture(volume, 4), for: volume, rootPath: root)
        precondition(observed.loadGrowthPair(newerID: "current", olderID: history[1].id,
            newerRevision: history[0].revision, olderRevision: history[1].revision,
            for: volume, rootPath: root) == nil, "a stale current choice must not silently compare another scan")

        // A legacy schema-2 snapshot has no summary total. It still lists instantly,
        // with an unknown total rather than a made-up zero or a full decode fallback.
        let encoded = try SnapshotCodec.encode(index: fixture(volume, 5).index, metadata: fixture(volume, 5).metadata)
        let metadataSize = encoded.withUnsafeBytes { Int(UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self))) }
        var fields = try PropertyListSerialization.propertyList(from: encoded.subdata(in: 64..<64 + metadataSize), format: nil) as! [String: Any]
        fields.removeValue(forKey: "historyTotalBytes")
        let metadata = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
        let index = encoded.subdata(in: 64 + metadataSize..<encoded.count)
        var legacy = Data(encoded.prefix(16))
        for count in [metadata.count, index.count] {
            var number = UInt64(count).littleEndian
            withUnsafeBytes(of: &number) { legacy.append(contentsOf: $0) }
        }
        legacy.append(contentsOf: SHA256.hash(data: metadata + index))
        legacy.append(metadata); legacy.append(index)
        var offset = 0
        let summary = try SnapshotHistorySummary.read(fileSize: UInt64(legacy.count)) { count in
            defer { offset += count }
            return legacy.subdata(in: offset..<offset + count)
        }
        precondition(summary.totalBytes == nil && summary.rootPath == root)
        precondition(offset == 64 + metadata.count + 4 + root.utf8.count,
            "legacy listing must stop before names and entries")
        let legacyDecoded = try SnapshotCodec.decode(legacy)
        precondition(legacyDecoded.metadata.lastEventID == 5)
        try legacy.write(to: store.snapshotURL(for: volume, rootPath: root))
        precondition(store.listHistory(for: volume, rootPath: root).first?.totalBytes == nil)
        // Listing validates bounds/scope; full corruption checks belong to comparison.
        var damaged = legacy; damaged[damaged.count - 1] ^= 0xff
        try damaged.write(to: store.snapshotURL(for: volume, rootPath: root))
        precondition(store.loadGrowthPair(newerID: "current", olderID: history[1].id,
            newerRevision: nil, olderRevision: nil, for: volume, rootPath: root) == nil)
        try Data("broken".utf8).write(to: store.snapshotURL(for: volume, rootPath: root))
        precondition(!store.listHistory(for: volume, rootPath: root).contains { $0.isCurrent })
        try store.save(fixture(volume, 6), for: volume, rootPath: root)
        try store.save(fixture(UUID(), 7), for: volume, rootPath: "/wrong-volume")
        precondition(store.listHistory(for: volume, rootPath: "/wrong-volume").isEmpty)
        try store.save(fixture(volume, 7), for: volume, rootPath: "/wrong-root")
        precondition(store.listHistory(for: volume, rootPath: "/wrong-root").isEmpty)

        // Block a snapshot write while it holds the expensive I/O gate. Browsing
        // must finish before the write is allowed to continue (no timing guess).
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let saved = DispatchSemaphore(value: 0), listed = DispatchSemaphore(value: 0)
        var blockedFS = SnapshotFileSystem.live
        let write = blockedFS.write
        var blockedOnce = false
        blockedFS.write = { data, url in
            if !blockedOnce { blockedOnce = true; entered.signal(); release.wait() }
            try write(data, url)
        }
        let blockedStore = SnapshotStore(directory: directory, fileSystem: blockedFS)
        DispatchQueue.global().async {
            try! blockedStore.save(fixture(volume, 8), for: volume, rootPath: root)
            saved.signal()
        }
        precondition(entered.wait(timeout: .now() + 5) == .success)
        DispatchQueue.global().async {
            precondition(!store.listHistory(for: volume, rootPath: root).isEmpty)
            listed.signal()
        }
        let listResult = listed.wait(timeout: .now() + 2)
        release.signal()
        precondition(saved.wait(timeout: .now() + 5) == .success)
        precondition(listResult == .success, "history browsing must not queue behind snapshot encoding/writing")
        let sidecarFailureFolder = directory.appendingPathComponent("sidecar-publish-failure")
        var sidecarFailureFS = SnapshotFileSystem.live
        let liveReplace = sidecarFailureFS.replace
        sidecarFailureFS.replace = { source, destination in
            if destination.pathExtension == "roomyhist" { throw SnapshotError.malformed("injected companion publish failure") }
            try liveReplace(source, destination)
        }
        let sidecarFailureStore = SnapshotStore(directory: sidecarFailureFolder,
            fileSystem: sidecarFailureFS)
        try sidecarFailureStore.save(fixture(volume, 1), for: volume, rootPath: root)
        guard case .hit(let retainedCurrent) = sidecarFailureStore.load(for: volume, rootPath: root) else {
            preconditionFailure("companion publish failure cannot invalidate the full current index")
        }
        precondition(retainedCurrent.metadata.lastEventID == 1)
        let recoveredStore = SnapshotStore(directory: sidecarFailureFolder)
        try recoveredStore.save(fixture(volume, 2), for: volume, rootPath: root)
        precondition(recoveredStore.historyURLs(for: volume, rootPath: root).first?.pathExtension == "roomyidx",
            "missing companion must archive the full predecessor")
        let migrationFolder = directory.appendingPathComponent("migration-case")
        let migration = SnapshotStore(directory: migrationFolder)
        try migration.save(fixture(volume, 1), for: volume, rootPath: root)
        let companion = migration.snapshotURL(for: volume, rootPath: root)
            .deletingPathExtension().appendingPathExtension("roomyhist")
        try fm.removeItem(at: companion)
        try migration.save(fixture(volume, 2), for: volume, rootPath: root)
        let oldArchive = migration.historyURLs(for: volume, rootPath: root).first!
        precondition(oldArchive.pathExtension == "roomyidx")
        let oldGrowth = migration.loadGrowthPair(newerID: "current", olderID: oldArchive.lastPathComponent,
            newerRevision: nil, olderRevision: nil, for: volume, rootPath: root)
        precondition(oldGrowth?.previous.completedAt == Date(timeIntervalSince1970: 1))
        try migration.save(fixture(volume, 3), for: volume, rootPath: root)
        let mixed = migration.listHistory(for: volume, rootPath: root)
        precondition(mixed.count == 3 && mixed[1].id.hasSuffix(".roomyhist") && mixed[2].id.hasSuffix(".roomyidx"))
        let mixedPair = migration.loadGrowthPair(newerID: mixed[1].id, olderID: mixed[2].id,
            newerRevision: mixed[1].revision, olderRevision: mixed[2].revision,
            for: volume, rootPath: root)
        precondition(mixedPair?.current.totalBytes == 2 && mixedPair?.previous.totalBytes == 1)
        let cancelled = migration.compactLegacyHistory(for: volume, rootPath: root,
            shouldContinue: { false })
        precondition(cancelled.cancelled && cancelled.converted == 0 && fm.fileExists(atPath: oldArchive.path))
        var brokenFS = SnapshotFileSystem.live
        brokenFS.replace = { _, _ in throw SnapshotError.malformed("injected publish failure") }
        let brokenMigration = SnapshotStore(directory: migrationFolder, fileSystem: brokenFS)
        let failedConversion = brokenMigration.compactLegacyHistory(for: volume, rootPath: root)
        precondition(failedConversion.failed == 1 && fm.fileExists(atPath: oldArchive.path))
        let conversion = migration.compactLegacyHistory(for: volume, rootPath: root)
        precondition(conversion.converted == 1 && conversion.failed == 0)
        precondition(!fm.fileExists(atPath: oldArchive.path))
        let newArchive = oldArchive.deletingPathExtension().appendingPathExtension("roomyhist")
        precondition(newArchive.pathExtension == "roomyhist")
        let newGrowth = migration.loadGrowthPair(newerID: "current", olderID: newArchive.lastPathComponent,
            newerRevision: nil, olderRevision: nil, for: volume, rootPath: root)
        precondition(newGrowth?.previous.directories == oldGrowth?.previous.directories)
        precondition(newGrowth?.previous.totalBytes == oldGrowth?.previous.totalBytes)
        precondition(migration.listHistory(for: volume, rootPath: root).count == 3)

        // The first scan after an upgrade also caps an existing deep companion
        // before archiving it, instead of perpetuating the old retention depth.
        let upgradeFolder = directory.appendingPathComponent("deep-companion-upgrade")
        let upgrade = SnapshotStore(directory: upgradeFolder)
        try upgrade.save(fixture(volume, 10), for: volume, rootPath: root)
        let oldCurrent = upgrade.snapshotURL(for: volume, rootPath: root)
        let oldRevision = SnapshotHistorySummary.revision(of: try Data(contentsOf: oldCurrent))!
        var oldDirectories: [String: UInt64] = [root: 10]
        var nested = root
        for level in 1...6 {
            nested += "/level\(level)"
            oldDirectories[nested] = 10
        }
        let deepCompanion = DirectoryHistory(volumeUUID: volume, rootPath: root,
            completedAt: Date(timeIntervalSince1970: 10), totalBytes: 10,
            directories: oldDirectories, sourceRevision: oldRevision)
        let companionURL = oldCurrent.deletingPathExtension().appendingPathExtension("roomyhist")
        try DirectoryHistoryCodec.encode(deepCompanion).write(to: companionURL)
        try upgrade.save(fixture(volume, 11), for: volume, rootPath: root)
        let archived = upgrade.historyURLs(for: volume, rootPath: root).first!
        let archivedBrief = try DirectoryHistoryCodec.decode(Data(contentsOf: archived))
        precondition(archived.pathExtension == "roomyhist")
        precondition(archivedBrief.sourceRevision == oldRevision)
        precondition(archivedBrief.directories.count == 5)
        precondition(archivedBrief.directories["/history-test/level1/level2/level3/level4"] == 10)
        print("snapshot history ok")
    }
}
