// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit

/// The durable history representation. It deliberately contains no file entries.
struct DirectoryHistory: Equatable, Sendable {
    /// History answers which area grew; the full current scan index remains separate.
    static let maximumDepth = 4
    let volumeUUID: UUID
    let rootPath: String
    let completedAt: Date
    let totalBytes: UInt64
    let directories: [String: UInt64]
    let sourceRevision: String

    static func depth(of path: String, under root: String) -> Int? {
        if path == root { return 0 }
        let prefix = root == "/" ? "/" : root + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return path.dropFirst(prefix.count).split(separator: "/").count
    }

    func capped() -> Self {
        let kept = directories.filter {
            guard let depth = Self.depth(of: $0.key, under: rootPath) else { return false }
            return depth <= Self.maximumDepth
        }
        return Self(volumeUUID: volumeUUID, rootPath: rootPath, completedAt: completedAt,
            totalBytes: totalBytes, directories: kept, sourceRevision: sourceRevision)
    }

    static func make(from scan: CachedScan, sourceRevision: String) -> Self {
        let index = scan.index
        var paths: [EntryID: (path: String, depth: Int)] = [:]
        var sizes: [String: UInt64] = [:]
        for entry in index.entries where entry.kind == .directory {
            let path: String
            let depth: Int
            if entry.id == 0 {
                path = index.rootPath
                depth = 0
            } else {
                guard let parent = paths[entry.parentID],
                      parent.depth < maximumDepth else { continue }
                let name = index.name(for: entry.id)
                path = parent.path == "/" ? "/" + name : parent.path + "/" + name
                depth = parent.depth + 1
            }
            paths[entry.id] = (path, depth)
            sizes[path] = index.totalAllocated(of: entry.id)
        }
        return Self(volumeUUID: scan.metadata.volumeUUID, rootPath: index.rootPath,
            completedAt: scan.metadata.completedAt,
            totalBytes: index.entries.isEmpty ? 0 : index.totalAllocated(of: 0),
            directories: sizes, sourceRevision: sourceRevision)
    }
}

private struct DirectoryHistoryMetadata: Codable {
    let volumeUUID: UUID
    let rootPath: String
    let completedAt: Date
    let totalBytes: UInt64
    let sourceRevision: String
}

struct DirectoryHistorySummary {
    let volumeUUID: UUID
    let rootPath: String
    let completedAt: Date
    let totalBytes: UInt64
    let revision: String
    let sourceRevision: String
}

enum DirectoryHistoryCodec {
    static let fileExtension = "roomyhist"
    private static let magic = Data("ROOMYHIS".utf8)
    private static let schema: UInt32 = 1
    private static let headerSize = 64
    private static let maximumMetadataBytes = 1_048_576
    private static let maximumPayloadBytes = 512 * 1_048_576

    static func encode(_ history: DirectoryHistory) throws -> Data {
        try encode(metadata: DirectoryHistoryMetadata(volumeUUID: history.volumeUUID,
            rootPath: history.rootPath, completedAt: history.completedAt,
            totalBytes: history.totalBytes, sourceRevision: history.sourceRevision),
            payload: encodeDirectories(history))
    }

    /// Save-path encoder: walks the already aggregated scan index once and never builds
    /// hundreds of thousands of full directory-path strings in scanner memory.
    static func encode(scan: CachedScan, sourceRevision: String) throws -> Data {
        let index = scan.index
        var ordinal: [EntryID: UInt64] = [0: 0]
        var depths: [EntryID: Int] = [0: 0]
        var entries = Data()
        var count: UInt64 = 0
        for entry in index.entries where entry.kind == .directory && entry.id != 0 {
            guard let depth = depths[entry.parentID], depth < DirectoryHistory.maximumDepth,
                  let parent = ordinal[entry.parentID] else { continue }
            let name = Data(index.name(for: entry.id).utf8)
            guard !name.isEmpty, name.count <= 1_024 else {
                throw SnapshotError.malformed("directory name")
            }
            putVarint(parent, into: &entries)
            putVarint(UInt64(name.count), into: &entries)
            entries.append(name)
            putVarint(index.totalAllocated(of: entry.id), into: &entries)
            ordinal[entry.id] = UInt64(ordinal.count)
            depths[entry.id] = depth + 1
            count += 1
        }
        var payload = Data()
        putVarint(count, into: &payload)
        payload.append(entries)
        return try encode(metadata: DirectoryHistoryMetadata(volumeUUID: scan.metadata.volumeUUID,
            rootPath: index.rootPath, completedAt: scan.metadata.completedAt,
            totalBytes: index.entries.isEmpty ? 0 : index.totalAllocated(of: 0),
            sourceRevision: sourceRevision), payload: payload)
    }

    private static func encode(metadata fields: DirectoryHistoryMetadata,
                               payload: Data) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let metadata = try encoder.encode(fields)
        guard metadata.count <= maximumMetadataBytes, payload.count <= maximumPayloadBytes else {
            throw SnapshotError.malformed("history size")
        }
        var hasher = SHA256()
        hasher.update(data: metadata); hasher.update(data: payload)
        var data = Data(capacity: headerSize + metadata.count + payload.count)
        data.append(magic)
        append(UInt32(schema), to: &data)
        append(UInt32(0), to: &data)
        append(UInt64(metadata.count), to: &data)
        append(UInt64(payload.count), to: &data)
        data.append(contentsOf: hasher.finalize())
        data.append(metadata); data.append(payload)
        return data
    }

    static func decode(_ data: Data) throws -> DirectoryHistory {
        let (metadataSize, payloadSize, checksum) = try header(data.prefix(headerSize),
            fileSize: UInt64(data.count))
        let metadataData = data.subdata(in: headerSize..<(headerSize + metadataSize))
        let payloadData = data.subdata(in: (headerSize + metadataSize)..<(headerSize + metadataSize + payloadSize))
        var hasher = SHA256()
        hasher.update(data: metadataData); hasher.update(data: payloadData)
        guard Data(hasher.finalize()) == checksum else { throw SnapshotError.checksumMismatch }
        let meta = try PropertyListDecoder().decode(DirectoryHistoryMetadata.self, from: metadataData)
        let normalizedRoot = URL(fileURLWithPath: meta.rootPath).standardizedFileURL.path
        guard normalizedRoot == meta.rootPath, meta.sourceRevision.count == 64 else {
            throw SnapshotError.malformed("history metadata")
        }
        return DirectoryHistory(volumeUUID: meta.volumeUUID, rootPath: meta.rootPath,
            completedAt: meta.completedAt, totalBytes: meta.totalBytes,
            directories: try decodeDirectories(payloadData, rootPath: meta.rootPath,
                totalBytes: meta.totalBytes), sourceRevision: meta.sourceRevision)
    }

    // Parent-first path dictionary: parent ordinal, basename length, basename, bytes.
    // A directory name is stored once regardless of the depth of its full path.
    private static func encodeDirectories(_ history: DirectoryHistory) throws -> Data {
        let paths = history.directories.keys.filter { $0 != history.rootPath }.sorted()
        var ordinals: [String: UInt64] = [history.rootPath: 0]
        ordinals.reserveCapacity(paths.count + 1)
        var data = Data()
        putVarint(UInt64(paths.count), into: &data)
        for (index, path) in paths.enumerated() {
            guard let slash = path.lastIndex(of: "/") else { throw SnapshotError.malformed("directory path") }
            let parent = slash == path.startIndex ? "/" : String(path[..<slash])
            let name = String(path[path.index(after: slash)...])
            let bytes = Data(name.utf8)
            guard let ordinal = ordinals[parent], !bytes.isEmpty,
                  !name.contains("/"), bytes.count <= 1_024,
                  let size = history.directories[path] else {
                throw SnapshotError.malformed("directory parent")
            }
            putVarint(ordinal, into: &data)
            putVarint(UInt64(bytes.count), into: &data)
            data.append(bytes)
            putVarint(size, into: &data)
            ordinals[path] = UInt64(index + 1)
        }
        return data
    }

    private static func decodeDirectories(_ payload: Data, rootPath: String,
                                          totalBytes: UInt64) throws -> [String: UInt64] {
        var cursor = 0
        let count = try takeVarint(payload, cursor: &cursor)
        guard count <= UInt64(payload.count / 3), count <= 10_000_000 else {
            throw SnapshotError.malformed("directory count")
        }
        var paths = [rootPath]
        paths.reserveCapacity(Int(count) + 1)
        var sizes: [String: UInt64] = [rootPath: totalBytes]
        sizes.reserveCapacity(Int(count) + 1)
        for _ in 0..<Int(count) {
            let parentID = try takeVarint(payload, cursor: &cursor)
            let length = try takeVarint(payload, cursor: &cursor)
            guard parentID < UInt64(paths.count), length > 0, length <= 1_024,
                  length <= UInt64(payload.count - cursor) else {
                throw SnapshotError.malformed("directory entry")
            }
            let end = cursor + Int(length)
            guard let name = String(data: payload.subdata(in: cursor..<end), encoding: .utf8),
                  !name.contains("/"), name != ".", name != ".." else {
                throw SnapshotError.malformed("directory name")
            }
            cursor = end
            let bytes = try takeVarint(payload, cursor: &cursor)
            let parent = paths[Int(parentID)]
            let path = parent == "/" ? "/" + name : parent + "/" + name
            guard sizes.updateValue(bytes, forKey: path) == nil else {
                throw SnapshotError.malformed("duplicate directory")
            }
            paths.append(path)
        }
        guard cursor == payload.count else { throw SnapshotError.malformed("trailing directories") }
        return sizes
    }

    private static func putVarint(_ value: UInt64, into data: inout Data) {
        var number = value
        while number >= 128 {
            data.append(UInt8(number & 127) | 128)
            number >>= 7
        }
        data.append(UInt8(number))
    }

    private static func takeVarint(_ data: Data, cursor: inout Int) throws -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard cursor < data.count else { throw SnapshotError.truncated }
            let byte = data[cursor]; cursor += 1
            if shift == 63 && byte > 1 { throw SnapshotError.malformed("varint overflow") }
            value |= UInt64(byte & 127) << shift
            if byte & 128 == 0 { return value }
        }
        throw SnapshotError.malformed("varint overflow")
    }

    static func readSummary(at url: URL) throws -> DirectoryHistorySummary {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let prefix = try readExactly(headerSize, from: handle)
        let (metadataSize, _, checksum) = try header(prefix, fileSize: size)
        let meta = try PropertyListDecoder().decode(DirectoryHistoryMetadata.self,
            from: readExactly(metadataSize, from: handle))
        return DirectoryHistorySummary(volumeUUID: meta.volumeUUID, rootPath: meta.rootPath,
            completedAt: meta.completedAt, totalBytes: meta.totalBytes,
            revision: checksum.map { String(format: "%02x", $0) }.joined(),
            sourceRevision: meta.sourceRevision)
    }

    static func revision(of data: Data) -> String? {
        guard data.count >= headerSize else { return nil }
        return data[32..<64].map { String(format: "%02x", $0) }.joined()
    }

    private static func header(_ prefix: Data, fileSize: UInt64) throws -> (Int, Int, Data) {
        guard prefix.count == headerSize else { throw SnapshotError.truncated }
        guard prefix.prefix(8) == magic else { throw SnapshotError.badMagic }
        func integer<T: FixedWidthInteger>(_ offset: Int, _: T.Type) -> T {
            prefix.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
        }
        let version = integer(8, UInt32.self)
        guard version == schema else { throw SnapshotError.unsupportedSchema(version) }
        let meta = integer(16, UInt64.self), payload = integer(24, UInt64.self)
        guard fileSize >= UInt64(headerSize), meta <= UInt64(maximumMetadataBytes),
              payload <= UInt64(maximumPayloadBytes), meta <= fileSize - UInt64(headerSize),
              payload == fileSize - UInt64(headerSize) - meta else { throw SnapshotError.truncated }
        return (Int(meta), Int(payload), prefix.subdata(in: 32..<64))
    }

    private static func readExactly(_ count: Int, from handle: FileHandle) throws -> Data {
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw SnapshotError.truncated }
        return data
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
