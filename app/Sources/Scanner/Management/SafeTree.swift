// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Darwin
import Foundation

/// One filesystem object inside a tree, captured through directory descriptors
/// without following symlinks. `path` is relative to the tree root ("" = root).
struct TreeEntry: Codable, Equatable, Sendable {
    let path: String
    /// "d" directory, "f" regular file, "l" symlink, "o" anything else.
    let type: String
    let size: UInt64
    let allocated: UInt64
    let mode: UInt16
    let inode: UInt64
    let links: UInt64
    let mtime: Int64
    let mtimeNanos: Int64
    let ctime: Int64
    let ctimeNanos: Int64
    var link: String? = nil
    var sha256: String? = nil

    /// Same object, same content-affecting metadata (hash is compared separately).
    func sameObject(_ other: TreeEntry) -> Bool {
        path == other.path && type == other.type && size == other.size && inode == other.inode && mode == other.mode
            && mtime == other.mtime && mtimeNanos == other.mtimeNanos && ctime == other.ctime && ctimeNanos == other.ctimeNanos
            && link == other.link
    }
    /// Same shape and content for a copy on another volume (inode/ctime differ by design).
    func sameCopy(_ other: TreeEntry) -> Bool {
        path == other.path && type == other.type && link == other.link && (type != "f" || size == other.size)
            && (type == "l" || mode == other.mode)
    }
}

struct TreeError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum SafeTree {
    static func entry(_ st: stat, path: String, link: String? = nil) -> TreeEntry {
        let type: String
        switch st.st_mode & S_IFMT {
        case S_IFDIR: type = "d"
        case S_IFREG: type = "f"
        case S_IFLNK: type = "l"
        default: type = "o"
        }
        return TreeEntry(path: path, type: type, size: UInt64(max(0, st.st_size)), allocated: UInt64(max(0, st.st_blocks)) * 512,
                         mode: UInt16(st.st_mode & 0o7777), inode: st.st_ino, links: UInt64(st.st_nlink),
                         mtime: Int64(st.st_mtimespec.tv_sec), mtimeNanos: Int64(st.st_mtimespec.tv_nsec),
                         ctime: Int64(st.st_ctimespec.tv_sec), ctimeNanos: Int64(st.st_ctimespec.tv_nsec), link: link)
    }

    /// Exact byte names from a directory descriptor. Names that do not survive a
    /// UTF-8 round trip are rejected instead of silently mangled.
    static func names(_ fd: Int32) throws -> [String] {
        let copy = dup(fd)
        guard copy >= 0, let dir = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            throw TreeError(message: "无法读取目录")
        }
        defer { closedir(dir) }
        rewinddir(dir)
        var result: [String] = []
        errno = 0
        while let raw = readdir(dir) {
            let bytes = withUnsafeBytes(of: &raw.pointee.d_name) { buffer in
                Array(buffer.prefix(Int(raw.pointee.d_namlen)).map { UInt8($0) })
            }
            guard let name = String(bytes: bytes, encoding: .utf8), Array(name.utf8) == bytes else {
                throw TreeError(message: "目录中有无法安全表示的文件名")
            }
            if name != ".", name != ".." { result.append(name) }
            errno = 0
        }
        guard errno == 0 else { throw TreeError(message: "目录读取中断") }
        return result.sorted()
    }

    /// Walk `name` inside `parent`. Directories are opened with O_NOFOLLOW and
    /// checked against the stat taken just before opening.
    @discardableResult
    static func scan(parent: Int32, name: String, limit: Int = 500_000, deadline: Date? = nil, collect: Bool = true,
                     visit: ((TreeEntry, _ parent: Int32, _ name: String) throws -> Void)? = nil) throws -> [TreeEntry] {
        var out: [TreeEntry] = [], count = 0
        func add(_ item: TreeEntry, _ parent: Int32, _ name: String) throws {
            count += 1
            if collect { out.append(item) }
            try visit?(item, parent, name)
        }
        func walk(_ parent: Int32, _ name: String, _ relative: String) throws {
            if let deadline, Date() > deadline { throw TreeError(message: "读取超时") }
            guard count < limit else { throw TreeError(message: "文件数量超过上限") }
            var st = stat()
            guard fstatat(parent, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw TreeError(message: errno == ENOENT ? "内容在读取时消失" : "无法读取：\(relative.isEmpty ? name : relative)")
            }
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { throw TreeError(message: "无法打开目录：\(relative.isEmpty ? name : relative)") }
                defer { close(fd) }
                var opened = stat()
                guard fstat(fd, &opened) == 0, opened.st_ino == st.st_ino, opened.st_dev == st.st_dev else {
                    throw TreeError(message: "目录在读取时被替换")
                }
                try add(entry(opened, path: relative), parent, name)
                for child in try names(fd) {
                    try walk(fd, child, relative.isEmpty ? child : relative + "/" + child)
                }
            case S_IFLNK:
                var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
                let count = readlinkat(parent, name, &buffer, Int(PATH_MAX))
                guard count >= 0 else { throw TreeError(message: "无法读取链接：\(relative)") }
                let target = String(decoding: buffer.prefix(count).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                try add(entry(st, path: relative, link: target), parent, name)
            default:
                try add(entry(st, path: relative), parent, name)
            }
        }
        try walk(parent, name, "")
        return out
    }

    /// Open a directory path without following any symlink component.
    static func openDirectory(_ path: String) -> Int32? {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        for component in path.split(separator: "/") {
            let next = openat(fd, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            guard next >= 0 else { return nil }
            fd = next
        }
        return fd
    }

    static func sha256(fd: Int32, uncached: Bool = false) throws -> String {
        if uncached { _ = fcntl(fd, F_NOCACHE, 1) }
        guard lseek(fd, 0, SEEK_SET) == 0 else { throw TreeError(message: "无法定位文件") }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0 { if errno == EINTR { continue }; throw TreeError(message: "读取文件失败") }
            if n == 0 { break }
            buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(n))) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Allocated bytes of a path; hard links counted once. Missing = 0 (known);
    /// any unreadable part or timeout = unknown (nil bytes, with the reason).
    static func measure(path: String, timeout: TimeInterval = 120) -> MeasuredSize {
        var st = stat()
        if lstat(path, &st) != 0 { return errno == ENOENT ? MeasuredSize(bytes: 0) : MeasuredSize(bytes: nil, error: "无法读取") }
        let parentPath = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        guard let parent = openDirectory(parentPath) else { return MeasuredSize(bytes: nil, error: "上级目录无法安全打开") }
        defer { close(parent) }
        var seen = Set<UInt64>(), total: UInt64 = 0
        do {
            try scan(parent: parent, name: name, limit: 20_000_000, deadline: Date().addingTimeInterval(timeout), collect: false) { item, _, _ in
                if item.type != "d", item.links > 1, !seen.insert(item.inode).inserted { return }
                total &+= item.allocated
            }
            return MeasuredSize(bytes: total)
        } catch {
            return MeasuredSize(bytes: nil, error: error.localizedDescription)
        }
    }
}

/// A size that may be unknown. `bytes == nil` means the read failed — never zero.
struct MeasuredSize: Codable, Equatable, Sendable {
    var bytes: UInt64?
    var error: String? = nil
}
