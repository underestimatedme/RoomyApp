// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

struct ProtectedCleanupItem: Codable, Equatable {
    let id: String
    let title: String
    let path: String?
}

/// The native execution boundary re-reads this store; a stale page cannot bypass it.
final class CleanupProtectionStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()

    init(url: URL) { self.url = url }

    func all() throws -> [ProtectedCleanupItem] {
        lock.lock(); defer { lock.unlock() }
        return try load()
    }

    func set(_ candidate: CleanupCandidate, protected: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        var records = try load().filter { $0.id != candidate.entry.id }
        if protected {
            records.append(ProtectedCleanupItem(id: candidate.entry.id, title: candidate.entry.title, path: candidate.targetPath))
        }
        try JSONEncoder().encode(records).write(to: url, options: .atomic)
    }

    func remove(id: String) throws {
        lock.lock(); defer { lock.unlock() }
        let records = try load().filter { $0.id != id }
        try JSONEncoder().encode(records).write(to: url, options: .atomic)
    }

    func blocks(path: String) throws -> Bool {
        let (_, paths) = try snapshot()
        return paths.overlaps(path)
    }

    func apply(to list: CleanupList) throws -> CleanupList {
        let (ids, paths) = try snapshot()
        var result = list
        result.candidates = list.candidates.map { candidate in
            guard ids.contains(candidate.entry.id) || paths.overlaps(candidate.targetPath ?? candidate.entry.path) else { return candidate }
            var protected = candidate.locked("你加了保护")
            protected.entry.userProtected = true
            return protected
        }
        return result
    }

    // The map and the cleanup settings each own their editable list. Combine them only for enforcement.
    private func snapshot() throws -> (Set<String>, ProtectedPaths) {
        lock.lock(); defer { lock.unlock() }
        let records = try load()
        let mapURL = url.deletingLastPathComponent().appendingPathComponent("protected-paths.json")
        let mapPaths: [String] = try readArray(from: mapURL)
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        guard mapPaths.allSatisfy({ MaintenanceFileSnapshot.isAbsoluteLexicalPath($0) && $0.hasPrefix(home + "/") }) else {
            throw failure(CocoaError(.fileReadCorruptFile))
        }
        return (Set(records.map(\.id)), ProtectedPaths(records.compactMap(\.path) + mapPaths))
    }

    private struct ProtectedPaths {
        // Index both directions: cleaning a parent would also remove its protected child.
        var leaves = Set<String>()
        var ancestors = Set<String>()
        var leafIDs = Set<FileIdentity>()
        var ancestorIDs = Set<FileIdentity>()

        init(_ paths: [String]) {
            for path in paths {
                var current = URL(fileURLWithPath: path).standardizedFileURL
                leaves.insert(current.path)
                if let id = Self.identity(current.path) { leafIDs.insert(id) }
                while ancestors.insert(current.path).inserted {
                    if let id = Self.identity(current.path) { ancestorIDs.insert(id) }
                    if current.path == "/" { break }
                    current.deleteLastPathComponent()
                }
            }
        }

        func overlaps(_ path: String?) -> Bool {
            guard !leaves.isEmpty, let path, path.hasPrefix("/") else { return false }
            var current = URL(fileURLWithPath: path).standardizedFileURL
            if ancestors.contains(current.path) { return true }
            if let id = Self.identity(current.path), ancestorIDs.contains(id) { return true }
            while true {
                if leaves.contains(current.path) { return true }
                if let id = Self.identity(current.path), leafIDs.contains(id) { return true }
                if current.path == "/" { return false }
                current.deleteLastPathComponent()
            }
        }

        // stat follows aliases for protection, including parent directory links and case aliases on APFS.
        private static func identity(_ path: String) -> FileIdentity? {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            return FileIdentity(deviceID: UInt64(UInt32(bitPattern: info.st_dev)), fileID: info.st_ino)
        }
    }

    private func load() throws -> [ProtectedCleanupItem] {
        try readArray(from: url)
    }

    private func readArray<Element: Decodable>(from file: URL) throws -> [Element] {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let code = errno
            if code == ENOENT { return [] }
            throw failure(NSError(domain: NSPOSIXErrorDomain, code: Int(code)))
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw failure(CocoaError(.fileReadCorruptFile))
        }
        do {
            let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
            return try JSONDecoder().decode([Element].self, from: data)
        } catch { throw failure(error) }
    }

    private func failure(_ error: Error) -> NSError {
        NSError(domain: "RoomyProtection", code: 1, userInfo: [NSLocalizedDescriptionKey:
            "保护清单无法读取，已暂停清理以免误删：\(error.localizedDescription)"])
    }
}
