// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct DiscoveredDirectory: Equatable, Sendable {
    let name: String
    let entryID: EntryID
    let identity: FileIdentity
    let entry: ScanEntry?

    init(name: String, entryID: EntryID, identity: FileIdentity,
         entry: ScanEntry? = nil) {
        self.name = name
        self.entryID = entryID
        self.identity = identity
        self.entry = entry
    }
}

struct LargeFileObservation: Equatable, Sendable {
    let name: String
    let entryID: EntryID
    let logicalSize: UInt64
    let chargedExactBytes: UInt64
    let chargedSharedBytes: UInt64
    let entry: ScanEntry
}

struct AggregateBatchResult: Equatable, Sendable {
    let directories: [DiscoveredDirectory]
    let chargedExactBytes: UInt64
    let chargedSharedBytes: UInt64
    let fileCount: Int
    let directoryCount: Int
    let largeFiles: [LargeFileObservation]
}

/// The coordinator gives this object exclusive access; it deliberately has no internal locks.
final class ScanAggregator {
    let rootPath: String
    let rootDevice: UInt64

    private var index: ScanIndex
    private var seenHardLinks: Set<FileIdentity> = []
    private(set) var fileCount = 0
    private(set) var directoryCount = 1
    private(set) var allocatedBytes: UInt64 = 0

    init(rootPath: String, rootDevice: UInt64, rootFileID: UInt64) {
        self.rootPath = rootPath
        self.rootDevice = rootDevice
        var newIndex = ScanIndex(rootPath: rootPath)
        newIndex.append(
            parentID: 0,
            fileID: rootFileID,
            deviceID: rootDevice,
            name: "",
            kind: .directory,
            logicalSize: 0,
            allocatedSize: 0,
            modifiedAt: 0,
            flags: []
        )
        index = newIndex
    }

    func consume(_ batch: DirectoryBatch) -> AggregateBatchResult {
        var directories: [DiscoveredDirectory] = []
        var largeFiles: [LargeFileObservation] = []
        var chargedExactBytes: UInt64 = 0
        var chargedSharedBytes: UInt64 = 0
        var batchFileCount = 0
        directories.reserveCapacity(batch.entries.count / 4)

        for item in batch.entries {
            var chargedBytes = item.allocatedSize
            if item.kind == .file && item.linkCount > 1 {
                let identity = FileIdentity(deviceID: item.deviceID, fileID: item.fileID)
                if !seenHardLinks.insert(identity).inserted {
                    chargedBytes = 0
                }
            }

            let entryID = index.append(
                parentID: batch.parentID,
                fileID: item.fileID,
                deviceID: item.deviceID,
                name: item.name,
                kind: item.kind,
                logicalSize: item.logicalSize,
                allocatedSize: chargedBytes,
                modifiedAt: item.modifiedAt,
                flags: item.flags,
                physicalAllocatedSize: item.allocatedSize
            )
            let scanEntry = ScanEntry(id: entryID, parentID: batch.parentID,
                fileID: item.fileID, deviceID: item.deviceID, nameID: 0,
                kind: item.kind, logicalSize: item.logicalSize,
                allocatedSize: chargedBytes, modifiedAt: item.modifiedAt,
                flags: item.flags, physicalAllocatedSize: item.allocatedSize)
            if item.kind == .file {
                fileCount += 1
                batchFileCount += 1
                allocatedBytes &+= chargedBytes
                let shared = item.flags.contains(.mayShareContent)
                if shared { chargedSharedBytes &+= chargedBytes }
                else { chargedExactBytes &+= chargedBytes }
                let isLarge = item.logicalSize >= Self.largeFileThreshold
                    || item.allocatedSize >= Self.largeFileThreshold
                if isLarge && (item.linkCount <= 1 || chargedBytes > 0) {
                    largeFiles.append(LargeFileObservation(name: item.name,
                        entryID: entryID, logicalSize: item.logicalSize,
                        chargedExactBytes: shared ? 0 : chargedBytes,
                        chargedSharedBytes: shared ? chargedBytes : 0,
                        entry: scanEntry))
                }
            } else if item.kind == .directory {
                directoryCount += 1
                directories.append(DiscoveredDirectory(
                    name: item.name,
                    entryID: entryID,
                    identity: FileIdentity(deviceID: item.deviceID, fileID: item.fileID),
                    entry: scanEntry
                ))
            }
        }
        return AggregateBatchResult(directories: directories,
            chargedExactBytes: chargedExactBytes,
            chargedSharedBytes: chargedSharedBytes,
            fileCount: batchFileCount,
            directoryCount: directories.count,
            largeFiles: largeFiles)
    }

    func finalizedIndex() -> ScanIndex {
        var result = index
        result.finalizeAggregates()
        return result
    }

    private static let largeFileThreshold: UInt64 = 100 * 1_024 * 1_024
}
