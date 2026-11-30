// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import CryptoKit

// SnapshotStore instances are created by both the scanner and the bridge. The gate makes a
// current/previous pair a single in-process transaction across those instances.
private let snapshotIOGate = NSLock()
// Only publication/capture use this gate. History browsing never waits for encoding,
// checksum validation or aggregate reconstruction under snapshotIOGate.
private let snapshotCommitGate = NSLock()

enum SnapshotMissReason: Equatable {
    case notFound
    case incompatible
    case corrupt
}

enum SnapshotLoadResult: Equatable {
    case hit(CachedScan)
    case miss(SnapshotMissReason)
}

struct ScanHistoryEntry: Codable, Equatable, Sendable {
    let id: String
    let scannedAt: String
    let totalBytes: UInt64?
    let isCurrent: Bool
    let revision: String
}

struct HistoryConversionProgress: Codable, Sendable {
    let completed: Int
    let total: Int
    let converted: Int
    let failed: Int
    let bytesBefore: UInt64
    let bytesAfter: UInt64
    let cancelled: Bool
}

struct SnapshotFileSystem {
    var createDirectory: (URL) throws -> Void
    var read: (URL) throws -> Data
    var write: (Data, URL) throws -> Void
    var synchronize: (URL) throws -> Void
    var exists: (URL) -> Bool
    var replace: (URL, URL) throws -> Void
    var copy: (URL, URL) throws -> Void
    var move: (URL, URL) throws -> Void
    var remove: (URL) throws -> Void
    var contents: (URL) throws -> [URL]
    var historySummary: (URL) throws -> SnapshotHistorySummary = SnapshotHistorySummary.read
    var compactHistorySummary: (URL) throws -> DirectoryHistorySummary = DirectoryHistoryCodec.readSummary

    static var live: SnapshotFileSystem {
        let manager = FileManager.default
        return SnapshotFileSystem(
            createDirectory: { url in
                try manager.createDirectory(at: url, withIntermediateDirectories: true)
            },
            read: { url in try Data(contentsOf: url, options: .mappedIfSafe) },
            write: { data, url in try data.write(to: url) },
            synchronize: { url in
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.synchronize()
            },
            exists: { manager.fileExists(atPath: $0.path) },
            replace: { source, destination in
                guard Darwin.rename(source.path, destination.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            },
            copy: { source, destination in try manager.copyItem(at: source, to: destination) },
            move: { source, destination in try manager.moveItem(at: source, to: destination) },
            remove: { url in try manager.removeItem(at: url) },
            contents: { url in
                try manager.contentsOfDirectory(at: url,
                    includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            }
        )
    }
}

struct SnapshotStore {
    let directory: URL
    private var fileSystem: SnapshotFileSystem
    private let historyLimit: Int

    init(directory: URL, fileSystem: SnapshotFileSystem = .live, historyLimit: Int = 12) {
        self.directory = directory
        self.fileSystem = fileSystem
        self.historyLimit = max(1, historyLimit)
    }

    func snapshotURL(for volumeUUID: UUID) -> URL {
        directory.appendingPathComponent("scan-index-\(volumeUUID.uuidString.lowercased()).roomyidx")
    }

    func snapshotURL(for volumeUUID: UUID, rootPath: String) -> URL {
        let normalized = URL(fileURLWithPath: rootPath).standardizedFileURL.path
        let digest = SHA256.hash(data: Data(normalized.utf8)).prefix(8)
            .map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(
            "scan-index-\(volumeUUID.uuidString.lowercased())-\(digest).roomyidx"
        )
    }

    func save(_ cachedScan: CachedScan, for volumeUUID: UUID) throws {
        try save(cachedScan, to: snapshotURL(for: volumeUUID), shouldCommit: { true })
    }

    func save(
        _ cachedScan: CachedScan,
        for volumeUUID: UUID,
        rootPath: String,
        shouldCommit: @Sendable () -> Bool = { true }
    ) throws {
        try save(cachedScan, to: snapshotURL(for: volumeUUID, rootPath: rootPath),
            shouldCommit: shouldCommit)
    }

    private func save(
        _ cachedScan: CachedScan,
        to destination: URL,
        shouldCommit: @Sendable () -> Bool
    ) throws {
        snapshotIOGate.lock()
        defer { snapshotIOGate.unlock() }
        try fileSystem.createDirectory(directory)
        let temporary = directory.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        let previous = directory.appendingPathComponent(".\(destination.lastPathComponent).previous")
        let companion = destination.deletingPathExtension().appendingPathExtension(DirectoryHistoryCodec.fileExtension)
        let temporaryCompanion = directory.appendingPathComponent(".\(companion.lastPathComponent).\(UUID().uuidString).tmp")
        let previousCompanion = directory.appendingPathComponent(".\(companion.lastPathComponent).previous")
        defer {
            try? fileSystem.remove(temporary)
            try? fileSystem.remove(temporaryCompanion)
            try? fileSystem.remove(previousCompanion)
        }

        let encoded = try SnapshotCodec.encode(index: cachedScan.index, metadata: cachedScan.metadata)
        let compact = try DirectoryHistoryCodec.encode(scan: cachedScan,
            sourceRevision: SnapshotHistorySummary.revision(of: encoded)!)
        try fileSystem.write(encoded, temporary)
        try fileSystem.synchronize(temporary)
        guard try fileSystem.read(temporary) == encoded else {
            throw SnapshotError.checksumMismatch
        }
        try fileSystem.write(compact, temporaryCompanion)
        try fileSystem.synchronize(temporaryCompanion)
        guard try fileSystem.read(temporaryCompanion) == compact else {
            throw SnapshotError.checksumMismatch
        }

        if fileSystem.exists(previous) { try fileSystem.remove(previous) }
        if fileSystem.exists(destination) { try fileSystem.copy(destination, previous) }
        // The companion is optional. A missing, stale or corrupt companion falls back to
        // preserving the full predecessor; it must never replace unrelated history.
        var canArchiveCompact = false
        if fileSystem.exists(previous), fileSystem.exists(companion),
           let full = try? fileSystem.historySummary(destination),
           let brief = try? DirectoryHistoryCodec.decode(fileSystem.read(companion)),
           brief.sourceRevision == full.revision,
           brief.volumeUUID == full.volumeUUID,
           brief.rootPath == full.rootPath,
           brief.completedAt == full.scannedAt {
            do {
                let capped = brief.capped()
                if capped == brief {
                    try fileSystem.copy(companion, previousCompanion)
                } else {
                    let migrated = try DirectoryHistoryCodec.encode(capped)
                    try fileSystem.write(migrated, previousCompanion)
                    try fileSystem.synchronize(previousCompanion)
                    guard try DirectoryHistoryCodec.decode(fileSystem.read(previousCompanion)) == capped else {
                        throw SnapshotError.checksumMismatch
                    }
                }
                canArchiveCompact = true
            } catch { try? fileSystem.remove(previousCompanion) }
        }
        guard shouldCommit() else { throw CancellationError() }

        snapshotCommitGate.lock()
        defer { snapshotCommitGate.unlock() }
        guard shouldCommit() else { throw CancellationError() }
        do {
            try fileSystem.replace(temporary, destination)
            // The temporary file was verified above; rename preserves those exact bytes.
            if fileSystem.exists(previous) {
                do {
                    try archivePrevious(previous, compactPrevious: canArchiveCompact ? previousCompanion : nil,
                        currentURL: destination)
                } catch { try? fileSystem.remove(previous) }
            }
            // If this publish fails, the full current remains valid. A stale companion
            // cannot be used on the next save because its source revision will differ.
            try? fileSystem.replace(temporaryCompanion, companion)
        } catch {
            if fileSystem.exists(previous) {
                try? fileSystem.replace(previous, destination)
            }
            throw error
        }
    }

    func load(for volumeUUID: UUID) -> SnapshotLoadResult {
        snapshotIOGate.lock(); defer { snapshotIOGate.unlock() }
        return load(at: snapshotURL(for: volumeUUID), volumeUUID: volumeUUID)
    }

    func load(for volumeUUID: UUID, rootPath: String) -> SnapshotLoadResult {
        snapshotIOGate.lock(); defer { snapshotIOGate.unlock() }
        return load(at: snapshotURL(for: volumeUUID, rootPath: rootPath), volumeUUID: volumeUUID)
    }

    func historyURLs(for volumeUUID: UUID, rootPath: String) -> [URL] {
        snapshotIOGate.lock(); defer { snapshotIOGate.unlock() }
        return historyURLsUnlocked(for: volumeUUID, rootPath: rootPath)
    }

    func listHistory(for volumeUUID: UUID, rootPath: String) -> [ScanHistoryEntry] {
        snapshotCommitGate.lock(); defer { snapshotCommitGate.unlock() }
        var entries: [ScanHistoryEntry] = []
        let currentURL = snapshotURL(for: volumeUUID, rootPath: rootPath)
        let normalizedRoot = URL(fileURLWithPath: rootPath).standardizedFileURL.path
        for url in [currentURL] + historyURLsUnlocked(for: volumeUUID, rootPath: rootPath) {
            let current = url == currentURL
            if url.pathExtension == DirectoryHistoryCodec.fileExtension {
                guard let summary = try? fileSystem.compactHistorySummary(url),
                      summary.volumeUUID == volumeUUID,
                      URL(fileURLWithPath: summary.rootPath).standardizedFileURL.path == normalizedRoot else { continue }
                entries.append(ScanHistoryEntry(id: url.lastPathComponent,
                    scannedAt: ISO8601DateFormatter().string(from: summary.completedAt),
                    totalBytes: summary.totalBytes, isCurrent: false, revision: summary.revision))
            } else {
                guard let summary = try? fileSystem.historySummary(url),
                      summary.volumeUUID == volumeUUID,
                      URL(fileURLWithPath: summary.rootPath).standardizedFileURL.path == normalizedRoot else { continue }
                entries.append(ScanHistoryEntry(id: current ? "current" : url.lastPathComponent,
                    scannedAt: ISO8601DateFormatter().string(from: summary.scannedAt),
                    totalBytes: summary.totalBytes, isCurrent: current, revision: summary.revision))
            }
        }
        return entries
    }

    /// Called only by the user's explicit "compress old history" action. Every new record
    /// is checksummed and decoded before publication; an interrupted conversion leaves the
    /// original archive in place (or, in the narrow post-rename window, a valid compact copy).
    func compactLegacyHistory(for volumeUUID: UUID, rootPath: String,
                              shouldContinue: () -> Bool = { true },
                              onProgress: (HistoryConversionProgress) -> Void = { _ in }) -> HistoryConversionProgress {
        let folder = historyDirectory(for: snapshotURL(for: volumeUUID, rootPath: rootPath))
        let originals = ((try? fileSystem.contents(folder)) ?? [])
            .filter { $0.pathExtension == "roomyidx" }.sorted(by: historyComesBefore)
        let normalizedRoot = URL(fileURLWithPath: rootPath).standardizedFileURL.path
        var converted = 0, failed = 0, before: UInt64 = 0, after: UInt64 = 0, completed = 0
        func progress(_ cancelled: Bool) -> HistoryConversionProgress {
            HistoryConversionProgress(completed: completed, total: originals.count,
                converted: converted, failed: failed, bytesBefore: before,
                bytesAfter: after, cancelled: cancelled)
        }
        for original in originals {
            guard shouldContinue() else { break }
            defer { completed += 1; onProgress(progress(false)) }
            let destination = original.deletingPathExtension()
                .appendingPathExtension(DirectoryHistoryCodec.fileExtension)
            let temporary = folder.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
            defer { try? fileSystem.remove(temporary) }
            do {
                let fullData = try fileSystem.read(original)
                let scan = try SnapshotCodec.decode(fullData)
                guard scan.metadata.volumeUUID == volumeUUID,
                      URL(fileURLWithPath: scan.index.rootPath).standardizedFileURL.path == normalizedRoot,
                      let revision = SnapshotHistorySummary.revision(of: fullData) else {
                    failed += 1; continue
                }
                let brief = DirectoryHistory.make(from: scan, sourceRevision: revision)
                let compact = try DirectoryHistoryCodec.encode(brief)
                try fileSystem.write(compact, temporary)
                try fileSystem.synchronize(temporary)
                guard try DirectoryHistoryCodec.decode(fileSystem.read(temporary)) == brief else {
                    failed += 1; continue
                }
                guard shouldContinue() else { break }
                snapshotCommitGate.lock()
                defer { snapshotCommitGate.unlock() }
                guard fileSystem.exists(original),
                      (try? fileSystem.historySummary(original))?.revision == revision else {
                    failed += 1; continue
                }
                if fileSystem.exists(destination) {
                    guard (try? DirectoryHistoryCodec.decode(fileSystem.read(destination))) == brief else {
                        failed += 1; continue
                    }
                } else {
                    try fileSystem.replace(temporary, destination)
                }
                try fileSystem.remove(original)
                converted += 1
                before &+= UInt64(fullData.count)
                after &+= UInt64(compact.count)
            } catch { failed += 1 }
        }
        let result = progress(!shouldContinue())
        onProgress(result)
        return result
    }

    func loadGrowthPair(newerID: String, olderID: String,
                        newerRevision: String?, olderRevision: String?,
                        for volumeUUID: UUID, rootPath: String) -> (current: DirectoryHistory, previous: DirectoryHistory)? {
        let captured: ((URL, Data), (URL, Data))? = {
            snapshotCommitGate.lock(); defer { snapshotCommitGate.unlock() }
            let urls = [snapshotURL(for: volumeUUID, rootPath: rootPath)] +
                historyURLsUnlocked(for: volumeUUID, rootPath: rootPath)
            func position(_ id: String) -> Int? {
                if id == "current" { return 0 }
                return urls.indices.dropFirst().first { urls[$0].lastPathComponent == id }
            }
            guard let newer = position(newerID), let older = position(olderID), newer < older else { return nil }
            func capture(_ index: Int) -> (URL, Data, String)? {
                let url = urls[index]
                if index == 0,
                   let full = try? fileSystem.historySummary(url) {
                    let companion = url.deletingPathExtension()
                        .appendingPathExtension(DirectoryHistoryCodec.fileExtension)
                    if let data = try? fileSystem.read(companion),
                       let brief = try? DirectoryHistoryCodec.decode(data),
                       brief.sourceRevision == full.revision,
                       brief.volumeUUID == full.volumeUUID,
                       brief.rootPath == full.rootPath {
                        return (companion, data, full.revision)
                    }
                }
                guard let data = try? fileSystem.read(url) else { return nil }
                let revision = url.pathExtension == DirectoryHistoryCodec.fileExtension
                    ? DirectoryHistoryCodec.revision(of: data) : SnapshotHistorySummary.revision(of: data)
                guard let revision else { return nil }
                return (url, data, revision)
            }
            guard let a = capture(newer), let b = capture(older),
                  newerRevision == nil || a.2 == newerRevision,
                  olderRevision == nil || b.2 == olderRevision else { return nil }
            return ((a.0, a.1), (b.0, b.1))
        }()
        guard let (a, b) = captured,
              let newer = validGrowthScan(data: a.1, url: a.0, volumeUUID: volumeUUID, rootPath: rootPath),
              let older = validGrowthScan(data: b.1, url: b.0, volumeUUID: volumeUUID, rootPath: rootPath) else { return nil }
        return (newer, older)
    }

    private func validGrowthScan(data: Data, url: URL, volumeUUID: UUID,
                                 rootPath: String) -> DirectoryHistory? {
        let record: DirectoryHistory
        if url.pathExtension == DirectoryHistoryCodec.fileExtension {
            guard let decoded = try? DirectoryHistoryCodec.decode(data) else { return nil }
            record = decoded
        } else {
            guard let cached = validHistoryScan(data: data, volumeUUID: volumeUUID,
                rootPath: rootPath), let revision = SnapshotHistorySummary.revision(of: data) else { return nil }
            record = DirectoryHistory.make(from: cached, sourceRevision: revision)
        }
        guard record.volumeUUID == volumeUUID,
              URL(fileURLWithPath: record.rootPath).standardizedFileURL.path ==
                URL(fileURLWithPath: rootPath).standardizedFileURL.path else { return nil }
        if url == snapshotURL(for: volumeUUID, rootPath: rootPath) {
            cacheCurrentHistory(record, sourceURL: url)
        }
        return record
    }

    private func cacheCurrentHistory(_ record: DirectoryHistory, sourceURL: URL) {
        let companion = sourceURL.deletingPathExtension()
            .appendingPathExtension(DirectoryHistoryCodec.fileExtension)
        let temporary = directory.appendingPathComponent(".\(companion.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? fileSystem.remove(temporary) }
        guard let encoded = try? DirectoryHistoryCodec.encode(record) else { return }
        do {
            try fileSystem.write(encoded, temporary)
            try fileSystem.synchronize(temporary)
            guard try DirectoryHistoryCodec.decode(fileSystem.read(temporary)) == record else { return }
            snapshotCommitGate.lock(); defer { snapshotCommitGate.unlock() }
            guard (try? fileSystem.historySummary(sourceURL))?.revision == record.sourceRevision else { return }
            try fileSystem.replace(temporary, companion)
        } catch { return }
    }

    private func validHistoryScan(data: Data, volumeUUID: UUID, rootPath: String) -> CachedScan? {
        guard let scan = try? SnapshotCodec.decode(data),
              scan.metadata.volumeUUID == volumeUUID,
              URL(fileURLWithPath: scan.index.rootPath).standardizedFileURL.path ==
                URL(fileURLWithPath: rootPath).standardizedFileURL.path else { return nil }
        return scan
    }

    private func historyURLsUnlocked(for volumeUUID: UUID, rootPath: String) -> [URL] {
        let current = snapshotURL(for: volumeUUID, rootPath: rootPath)
        let folder = historyDirectory(for: current)
        guard let urls = try? fileSystem.contents(folder) else { return [] }
        let candidates = urls.filter { $0.pathExtension == "roomyidx" ||
            $0.pathExtension == DirectoryHistoryCodec.fileExtension }
        var byCommit: [String: URL] = [:]
        for url in candidates {
            let stem = url.deletingPathExtension().lastPathComponent
            if let existing = byCommit[stem] {
                if url.pathExtension == DirectoryHistoryCodec.fileExtension,
                   (try? DirectoryHistoryCodec.decode(fileSystem.read(url))) != nil {
                    byCommit[stem] = url
                } else if existing.pathExtension == DirectoryHistoryCodec.fileExtension,
                          (try? DirectoryHistoryCodec.decode(fileSystem.read(existing))) == nil {
                    byCommit[stem] = url
                }
            } else {
                byCommit[stem] = url
            }
        }
        return byCommit.values.sorted(by: historyComesBefore)
    }

    private func load(at url: URL, volumeUUID: UUID) -> SnapshotLoadResult {
        guard fileSystem.exists(url) else { return .miss(.notFound) }
        do {
            return .hit(try SnapshotCodec.decode(fileSystem.read(url)))
        } catch SnapshotError.unsupportedSchema {
            return .miss(.incompatible)
        } catch {
            quarantine(url, volumeUUID: volumeUUID)
            return .miss(.corrupt)
        }
    }

    private func quarantine(_ url: URL, volumeUUID: UUID) {
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1_000))
        let quarantined = directory.appendingPathComponent(
            "scan-index-\(volumeUUID.uuidString.lowercased()).corrupt-\(timestamp)"
        )
        try? fileSystem.move(url, quarantined)
    }

    private func historyDirectory(for currentURL: URL) -> URL {
        directory.appendingPathComponent("history", isDirectory: true)
            .appendingPathComponent(currentURL.deletingPathExtension().lastPathComponent,
                isDirectory: true)
    }

    private func archivePrevious(_ previousURL: URL, compactPrevious: URL?,
                                 currentURL: URL) throws {
        // History loads validate checksums and skip corrupt archives. The previous current
        // snapshot was already validated when it was written, so another full decode is wasteful.
        let folder = historyDirectory(for: currentURL)
        try fileSystem.createDirectory(folder)
        let existing = (try? fileSystem.contents(folder))?.filter {
            $0.pathExtension == "roomyidx" || $0.pathExtension == DirectoryHistoryCodec.fileExtension
        } ?? []
        let sequence = existing.compactMap(historySequence).max().map {
            $0 == UInt64.max ? UInt64.max : $0 + 1
        } ?? 1
        let stem = String(format: "commit-%020llu-%@", sequence,
            UUID().uuidString.lowercased())
        if let compactPrevious {
            do {
                try fileSystem.move(compactPrevious, folder.appendingPathComponent(stem + ".roomyhist"))
                try? fileSystem.remove(previousURL)
            } catch {
                try fileSystem.move(previousURL, folder.appendingPathComponent(stem + ".roomyidx"))
            }
        } else {
            try fileSystem.move(previousURL, folder.appendingPathComponent(stem + ".roomyidx"))
        }
        let urls = (try? fileSystem.contents(folder))?.filter {
            $0.pathExtension == "roomyidx" || $0.pathExtension == DirectoryHistoryCodec.fileExtension
        }
            .sorted(by: historyComesBefore) ?? []
        for stale in urls.dropFirst(historyLimit) { try? fileSystem.remove(stale) }
    }

    private func historySequence(_ url: URL) -> UInt64? {
        let components = url.deletingPathExtension().lastPathComponent.split(separator: "-",
            maxSplits: 2, omittingEmptySubsequences: true)
        guard components.count == 3, components[0] == "commit" else { return nil }
        return UInt64(components[1])
    }

    private func historyComesBefore(_ lhs: URL, _ rhs: URL) -> Bool {
        switch (historySequence(lhs), historySequence(rhs)) {
        case let (left?, right?):
            return left == right ? lhs.lastPathComponent > rhs.lastPathComponent : left > right
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return lhs.lastPathComponent > rhs.lastPathComponent
        }
    }
}
