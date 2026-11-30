// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A listing is not a snapshot integrity check. Read only the header, metadata and root;
/// the selected snapshots still undergo full checksum/topology validation for comparison.
struct SnapshotHistorySummary {
    let volumeUUID: UUID
    let rootPath: String
    let scannedAt: Date
    let totalBytes: UInt64?
    let revision: String

    private struct Metadata: Decodable {
        let volumeUUID: UUID
        let completedAt: Date
        let historyTotalBytes: UInt64?
    }

    static func revision(of data: Data) -> String? {
        guard data.count >= SnapshotFormat.headerSize else { return nil }
        return data[32..<64].map { String(format: "%02x", $0) }.joined()
    }

    static func read(at url: URL) throws -> Self {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        return try read(fileSize: size) { count in
            let data = try handle.read(upToCount: count) ?? Data()
            guard data.count == count else { throw SnapshotError.truncated }
            return data
        }
    }

    // Sequential bounded reads also make the no-full-snapshot-I/O contract testable.
    static func read(fileSize: UInt64, next: (Int) throws -> Data) throws -> Self {
        let header = try next(SnapshotFormat.headerSize)
        guard header.count == SnapshotFormat.headerSize else { throw SnapshotError.truncated }
        guard header.prefix(8) == SnapshotFormat.magic else { throw SnapshotError.badMagic }
        func integer<T: FixedWidthInteger>(_ data: Data, _ offset: Int, _: T.Type) -> T {
            data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
        }
        let schema = integer(header, 8, UInt32.self)
        guard schema == SnapshotFormat.schema else { throw SnapshotError.unsupportedSchema(schema) }
        let metadataSize = integer(header, 16, UInt64.self)
        let indexSize = integer(header, 24, UInt64.self)
        guard fileSize >= 64, metadataSize <= fileSize - 64,
              indexSize == fileSize - 64 - metadataSize,
              metadataSize <= 16 * 1_024 * 1_024, indexSize >= 4 else {
            throw SnapshotError.truncated
        }
        let metadata = try PropertyListDecoder().decode(Metadata.self, from: next(Int(metadataSize)))
        let rootLengthData = try next(4)
        guard rootLengthData.count == 4 else { throw SnapshotError.truncated }
        let rootLength = integer(rootLengthData, 0, UInt32.self)
        guard rootLength <= 1_024 * 1_024, UInt64(rootLength) <= indexSize - 4,
              let root = String(data: try next(Int(rootLength)), encoding: .utf8) else {
            throw SnapshotError.malformed("root path")
        }
        return Self(volumeUUID: metadata.volumeUUID, rootPath: root,
            scannedAt: metadata.completedAt, totalBytes: metadata.historyTotalBytes,
            revision: revision(of: header)!)
    }
}
