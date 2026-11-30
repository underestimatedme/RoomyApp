// SPDX-License-Identifier: GPL-3.0-only
import Foundation

private func makeCached(volume: UUID, eventID: UInt64, fileName: String,
                        rootPath: String = "/") -> CachedScan {
    var index = ScanIndex(rootPath: rootPath)
    _ = index.append(parentID: 0, fileID: 1, deviceID: 2, name: "",
        kind: .directory, logicalSize: 0, allocatedSize: 0, modifiedAt: 1, flags: [])
    _ = index.append(parentID: 0, fileID: eventID + 10, deviceID: 2, name: fileName,
        kind: .file, logicalSize: 10, allocatedSize: 4096, modifiedAt: 2, flags: [])
    index.finalizeAggregates()
    return CachedScan(index: index, metadata: SnapshotMetadata(
        volumeUUID: volume, rootDeviceID: 2, filesystem: "apfs", osVersion: "26.0",
        permissionScope: "user", lastEventID: eventID,
        completedAt: Date(timeIntervalSince1970: Double(eventID))))
}

@main
struct SnapshotStoreTests {
    static func main() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("roomy-store-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: directory) }
        let volume = UUID()
        let original = makeCached(volume: volume, eventID: 1, fileName: "old.bin")
        let replacement = makeCached(volume: volume, eventID: 2, fileName: "new.bin")

        let store = SnapshotStore(directory: directory)
        try store.save(original, for: volume)
        guard case .hit(let firstLoad) = store.load(for: volume) else {
            preconditionFailure("saved snapshot should load")
        }
        precondition(firstLoad == original)

        let secondRoot = makeCached(volume: volume, eventID: 3, fileName: "second.bin")
        try store.save(original, for: volume, rootPath: "/Users/one")
        try store.save(secondRoot, for: volume, rootPath: "/Users/two")
        guard case .hit(let firstRoot) = store.load(for: volume, rootPath: "/Users/one"),
              case .hit(let secondRootLoad) = store.load(for: volume, rootPath: "/Users/two") else {
            preconditionFailure("roots on one volume need independent snapshots")
        }
        precondition(firstRoot == original && secondRootLoad == secondRoot)

        let historyDirectory = directory.appendingPathComponent("history-case")
        let historyStore = SnapshotStore(directory: historyDirectory, historyLimit: 12)
        let historyRoot = "/Users/history"
        let historyOriginal = makeCached(volume: volume, eventID: 1,
            fileName: "old.bin", rootPath: historyRoot)
        let historyReplacement = makeCached(volume: volume, eventID: 2,
            fileName: "new.bin", rootPath: historyRoot)
        try historyStore.save(historyOriginal, for: volume, rootPath: historyRoot)
        precondition(historyStore.listHistory(for: volume, rootPath: historyRoot).count == 1)
        try historyStore.save(historyReplacement, for: volume, rootPath: historyRoot)
        precondition(previousHistoryEvent(historyStore, volume, historyRoot) == 1)
        let third = makeCached(volume: volume, eventID: 3, fileName: "third.bin",
            rootPath: historyRoot)
        try historyStore.save(third, for: volume, rootPath: historyRoot)
        precondition(previousHistoryEvent(historyStore, volume, historyRoot) == 2)
        precondition(historyStore.listHistory(for: volume, rootPath: "/Users/other").isEmpty,
            "history must be isolated by scan root")

        for eventID in 4...18 {
            try historyStore.save(makeCached(volume: volume, eventID: UInt64(eventID),
                fileName: "\(eventID).bin", rootPath: historyRoot),
                for: volume, rootPath: historyRoot)
        }
        precondition(historyStore.historyURLs(for: volume, rootPath: historyRoot).count == 12)
        precondition(historyStore.historyURLs(for: volume, rootPath: historyRoot).allSatisfy { $0.pathExtension == "roomyhist" },
            "new commits must retain compact directory history only")
        precondition(previousHistoryEvent(historyStore, volume, historyRoot) == 17)
        let choices = historyStore.listHistory(for: volume, rootPath: historyRoot)
        precondition(choices.count == 13 && choices[0].id == "current")
        precondition(choices[0].totalBytes == 4096)
        precondition(choices[1].scannedAt == "1970-01-01T00:00:17Z")
        precondition(historyStore.loadGrowthPair(newerID: choices[1].id, olderID: choices[2].id,
            newerRevision: choices[1].revision, olderRevision: choices[2].revision,
            for: volume, rootPath: historyRoot)?.previous.completedAt == Date(timeIntervalSince1970: 16))
        precondition(historyStore.listHistory(for: volume,
            rootPath: "/Users/other").isEmpty)

        let newestHistory = historyStore.historyURLs(for: volume, rootPath: historyRoot).first!
        try Data("broken".utf8).write(to: newestHistory)
        let fallback = previousHistoryEvent(historyStore, volume, historyRoot)
        precondition(fallback == 16,
            "a corrupt newest history item should fall back to the next valid version")

        let rollbackDirectory = directory.appendingPathComponent("clock-rollback-case")
        let rollbackStore = SnapshotStore(directory: rollbackDirectory)
        let lateClock = makeCached(volume: volume, eventID: 200, fileName: "first.bin",
            rootPath: historyRoot)
        let earlyClock = makeCached(volume: volume, eventID: 100, fileName: "second.bin",
            rootPath: historyRoot)
        let finalClock = makeCached(volume: volume, eventID: 300, fileName: "third.bin",
            rootPath: historyRoot)
        try rollbackStore.save(lateClock, for: volume, rootPath: historyRoot)
        try rollbackStore.save(earlyClock, for: volume, rootPath: historyRoot)
        try rollbackStore.save(finalClock, for: volume, rootPath: historyRoot)
        precondition(previousHistoryEvent(rollbackStore, volume, historyRoot) == 100,
            "history order must follow commits, not wall-clock timestamps")

        let cancellationDirectory = directory.appendingPathComponent("cancel-case")
        let cancellationRoot = "/Users/cancel"
        let cancellationOriginal = makeCached(volume: volume, eventID: 1,
            fileName: "old.bin", rootPath: cancellationRoot)
        let cancellationReplacement = makeCached(volume: volume, eventID: 2,
            fileName: "new.bin", rootPath: cancellationRoot)
        let flag = SnapshotCommitFlag()
        var cancellationFS = SnapshotFileSystem.live
        let liveCopy = cancellationFS.copy
        cancellationFS.copy = { source, destination in
            try liveCopy(source, destination)
            flag.cancel()
        }
        let cancellationStore = SnapshotStore(directory: cancellationDirectory,
            fileSystem: cancellationFS)
        try cancellationStore.save(cancellationOriginal, for: volume,
            rootPath: cancellationRoot)
        do {
            try cancellationStore.save(cancellationReplacement, for: volume,
                rootPath: cancellationRoot, shouldCommit: { flag.isActive })
            preconditionFailure("cancellation during the final copy must stop the commit")
        } catch is CancellationError {
            // Expected.
        }
        guard case .hit(let cancellationLoad) = cancellationStore.load(
            for: volume, rootPath: cancellationRoot) else {
            preconditionFailure("cancelled replacement must preserve the current snapshot")
        }
        precondition(cancellationLoad == cancellationOriginal)
        precondition(cancellationStore.listHistory(for: volume,
            rootPath: cancellationRoot).count == 1)

        var failingFS = SnapshotFileSystem.live
        failingFS.replace = { _, _ in throw SnapshotStoreTestError.injected }
        let failingStore = SnapshotStore(directory: directory, fileSystem: failingFS)
        do {
            try failingStore.save(replacement, for: volume)
            preconditionFailure("injected pre-rename failure should escape")
        } catch SnapshotStoreTestError.injected {
            // Expected.
        }
        guard case .hit(let afterFailure) = store.load(for: volume) else {
            preconditionFailure("old snapshot should survive failed replacement")
        }
        precondition(afterFailure == original)

        var corruptingFS = SnapshotFileSystem.live
        let liveWrite = corruptingFS.write
        corruptingFS.write = { data, url in
            var changed = data
            changed[changed.count - 1] ^= 0xff
            try liveWrite(changed, url)
        }
        let corruptingStore = SnapshotStore(directory: directory, fileSystem: corruptingFS)
        do {
            try corruptingStore.save(replacement, for: volume)
            preconditionFailure("a damaged temporary snapshot must not be committed")
        } catch SnapshotError.checksumMismatch {
            // Expected: byte-for-byte verification protects the current snapshot.
        }
        guard case .hit(let afterDamagedWrite) = store.load(for: volume) else {
            preconditionFailure("a damaged temporary snapshot must preserve the current snapshot")
        }
        precondition(afterDamagedWrite == original)

        try Data("broken".utf8).write(to: store.snapshotURL(for: volume))
        guard case .miss(.corrupt) = store.load(for: volume) else {
            preconditionFailure("corrupt snapshot should be a cache miss")
        }
        let quarantined = try fm.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("scan-index-\(volume.uuidString.lowercased()).corrupt-") }
        precondition(quarantined.count == 1, "corrupt snapshot should be quarantined")
        precondition(!fm.fileExists(atPath: store.snapshotURL(for: volume).path))
        print("snapshot store ok")
    }
}

private enum SnapshotStoreTestError: Error {
    case injected
}

private final class SnapshotCommitFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true

    var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return active
    }

    func cancel() {
        lock.lock(); active = false; lock.unlock()
    }
}

private func previousHistoryEvent(_ store: SnapshotStore, _ volume: UUID, _ root: String) -> UInt64? {
    let choices = store.listHistory(for: volume, rootPath: root)
    guard let current = choices.first else { return nil }
    for older in choices.dropFirst() {
        if let pair = store.loadGrowthPair(newerID: current.id, olderID: older.id,
            newerRevision: current.revision, olderRevision: older.revision,
            for: volume, rootPath: root) {
            return UInt64(pair.previous.completedAt.timeIntervalSince1970)
        }
    }
    return nil
}
