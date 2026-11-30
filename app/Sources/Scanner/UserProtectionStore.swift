// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

enum UserProtectionError: Error {
    case invalidPath
    case protected
}

private let userProtectionGate = NSLock()

struct UserProtectionStore {
    let url: URL
    let home: String

    func list() throws -> [String] {
        userProtectionGate.lock(); defer { userProtectionGate.unlock() }
        return try readUnlocked()
    }

    func add(_ path: String) throws -> [String] {
        let normalized = try validated(path)
        var info = stat()
        guard lstat(normalized, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else {
            throw UserProtectionError.invalidPath
        }
        userProtectionGate.lock(); defer { userProtectionGate.unlock() }
        var paths = try readUnlocked()
        if !paths.contains(normalized) { paths.append(normalized) }
        paths.sort()
        try writeUnlocked(paths)
        return paths
    }

    func remove(_ path: String) throws -> [String] {
        let normalized = try validated(path)
        userProtectionGate.lock(); defer { userProtectionGate.unlock() }
        let paths = try readUnlocked().filter { $0 != normalized }
        try writeUnlocked(paths)
        return paths
    }

    func isProtected(_ path: String) throws -> Bool {
        let target = URL(fileURLWithPath: path).standardizedFileURL.path
        let paths = try list()
        return matches(target, paths: paths)
    }

    func performIfUnprotected<T>(_ path: String, _ body: () throws -> T) throws -> T {
        let target = URL(fileURLWithPath: path).standardizedFileURL.path
        userProtectionGate.lock(); defer { userProtectionGate.unlock() }
        guard !matches(target, paths: try readUnlocked()) else {
            throw UserProtectionError.protected
        }
        return try body()
    }

    private func matches(_ target: String, paths: [String]) -> Bool {
        if paths.contains(where: {
            target == $0 || target.hasPrefix($0 + "/") || $0.hasPrefix(target + "/")
        }) {
            return true
        }
        // Detect case aliases and other paths that resolve to the same protected inode.
        // The cleanup validator separately rejects symlink ancestors.
        var ancestors: [String] = []
        var cursor = URL(fileURLWithPath: target)
        while cursor.path != "/" {
            ancestors.append(cursor.path)
            cursor.deleteLastPathComponent()
        }
        for protected in paths {
            var protectedInfo = stat()
            guard lstat(protected, &protectedInfo) == 0 else { continue }
            for ancestor in ancestors {
                var actual = stat()
                if lstat(ancestor, &actual) == 0 && actual.st_dev == protectedInfo.st_dev &&
                    actual.st_ino == protectedInfo.st_ino { return true }
            }
        }
        return false
    }

    private func validated(_ path: String) throws -> String {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        let root = URL(fileURLWithPath: home).standardizedFileURL.path
        guard normalized.hasPrefix(root + "/") else { throw UserProtectionError.invalidPath }
        return normalized
    }

    private func readUnlocked() throws -> [String] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let paths = try JSONDecoder().decode([String].self, from: Data(contentsOf: url))
        let root = URL(fileURLWithPath: home).standardizedFileURL.path
        guard paths.allSatisfy({ $0.hasPrefix(root + "/") }) else {
            throw UserProtectionError.invalidPath
        }
        return paths
    }

    private func writeUnlocked(_ paths: [String]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try JSONEncoder().encode(paths).write(to: url, options: .atomic)
    }
}
