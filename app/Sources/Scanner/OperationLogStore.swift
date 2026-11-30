// SPDX-License-Identifier: GPL-3.0-only
import Foundation

private let operationLogGate = NSLock()

struct OperationLogStore {
    let url: URL

    func append(_ entry: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: entry)
        operationLogGate.lock(); defer { operationLogGate.unlock() }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            _ = FileManager.default.createFile(atPath: url.path, contents: nil,
                attributes: [.posixPermissions: 0o600])
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        handle.write(data + Data([0x0A]))
    }

    func recent(limit: Int = 100) throws -> [[String: Any]] {
        operationLogGate.lock(); defer { operationLogGate.unlock() }
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let end = handle.seekToEndOfFile()
        let start = end > 1_048_576 ? end - 1_048_576 : 0
        handle.seek(toFileOffset: start)
        let data = handle.readDataToEndOfFile()
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if start > 0 && !lines.isEmpty { lines.removeFirst() }
        return lines.suffix(max(0, min(200, limit))).reversed().compactMap {
            try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]
        }
    }
}
