import Darwin
import Foundation

struct StoreIdentity: Codable, Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let mode: UInt16
    let size: Int64
    let seconds: Int64
    let nanos: Int64
    static func read(_ path: String) -> Self? {
        var value = stat()
        guard lstat(path, &value) == 0 else { return nil }
        return .init(device: value.st_dev, inode: value.st_ino, mode: value.st_mode,
                     size: value.st_size, seconds: Int64(value.st_mtimespec.tv_sec), nanos: Int64(value.st_mtimespec.tv_nsec))
    }
    var regular: Bool { mode & UInt16(S_IFMT) == UInt16(S_IFREG) }
    var directory: Bool { mode & UInt16(S_IFMT) == UInt16(S_IFDIR) }
}
struct StoreParent: Codable, Sendable {
    let path: String
    let device: Int32
    let inode: UInt64
    static func capture(root: String, path: String) throws -> [Self] {
        guard path.hasPrefix(root + "/") else { throw StoreFailure.outsideScope }
        var current = root
        var parents: [Self] = []
        let relative = String(path.dropFirst(root.count + 1)).split(separator: "/")
        for component in [Optional<String>.none] + relative.dropLast().map({ Optional(String($0)) }) {
            if let component { current += "/" + component }
            guard let identity = StoreIdentity.read(current), identity.directory else { throw StoreFailure.changed }
            parents.append(.init(path: current, device: identity.device, inode: identity.inode))
        }
        return parents
    }
    var unchanged: Bool {
        guard let value = StoreIdentity.read(path) else { return false }
        return value.directory && value.device == device && value.inode == inode
    }
}
enum StoreFailure: Error, LocalizedError {
    case outsideScope, changed, incomplete, cancelled, destinationExists
    var errorDescription: String? {
        switch self {
        case .outsideScope: return "请先选择并授权目录。 / Select a folder first."
        case .changed: return "文件或父目录已变化，请重新扫描。 / The item changed. Scan again."
        case .incomplete: return "部分内容无法读取，不能视为完整统计。 / Some contents could not be measured."
        case .cancelled: return "扫描已取消。 / Scan cancelled."
        case .destinationExists: return "原位置已有同名内容，未覆盖。 / The original location is occupied."
        }
    }
}
struct StoreFile: Identifiable, Sendable {
    let path: String
    let bytes: UInt64
    let identity: StoreIdentity
    let parents: [StoreParent]
    let isDirectory: Bool
    let canTrash: Bool
    var id: String { path }
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
}
struct StoreScan: Sendable {
    let root: String
    let rootIdentity: StoreIdentity
    let bytes: UInt64
    let fileCount: Int
    let folderCount: Int
    let unreadable: Int
    let linksSkipped: Int
    let files: [StoreFile]
    let folders: [StoreFile]
    let categories: [String: UInt64]
}

/// A native, bounded walk of the explicitly selected directory. No tools, shell, or implicit home scan.
enum StoreScanner {
    static let maximumEntries = 2_000_000
    static func scan(root: URL, progress: @Sendable (Int) -> Void = { _ in }) throws -> StoreScan {
        guard root.path != "/", let rootIdentity = StoreIdentity.read(root.path), rootIdentity.directory else { throw StoreFailure.outsideScope }
        var unreadable = 0, links = 0, fileCount = 0, folderCount = 0, visited = 0
        var seen = Set<String>(), total: UInt64 = 0, categories: [String: UInt64] = [:]
        var directories: [String: UInt64] = [:], files: [StoreFile] = []
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [], errorHandler: { _, _ in unreadable += 1; return true }) else { throw StoreFailure.incomplete }
        while let url = enumerator.nextObject() as? URL {
            if Task.isCancelled { throw StoreFailure.cancelled }
            visited += 1
            if visited > maximumEntries { throw StoreFailure.incomplete }
            if visited % 500 == 0 { progress(visited) }
            var info = stat()
            guard lstat(url.path, &info) == 0, let identity = StoreIdentity.read(url.path) else { unreadable += 1; continue }
            guard info.st_dev == rootIdentity.device else { enumerator.skipDescendants(); unreadable += 1; continue }
            // Foundation already skips link targets. Calling skipDescendants on a link can skip the next folder.
            if info.st_mode & S_IFMT == S_IFLNK { links += 1; continue }
            if identity.directory { folderCount += 1; directories[url.path, default: 0] += 0; continue }
            guard identity.regular else { continue }
            fileCount += 1
            guard seen.insert("\(info.st_dev):\(info.st_ino)").inserted else { continue }
            let bytes = UInt64(max(0, info.st_blocks)) * 512
            total += bytes
            categories[category(url.pathExtension), default: 0] += bytes
            var parent = url.deletingLastPathComponent()
            while parent.path != root.path && parent.path.hasPrefix(root.path + "/") {
                directories[parent.path, default: 0] += bytes
                parent.deleteLastPathComponent()
            }
            guard let parents = try? StoreParent.capture(root: root.path, path: url.path) else { unreadable += 1; continue }
            let protected = url.pathComponents.contains { component in
                ["app", "framework", "bundle", "photoslibrary", "musiclibrary"].contains((component as NSString).pathExtension.lowercased())
            }
            files.append(.init(path: url.path, bytes: bytes, identity: identity, parents: parents, isDirectory: false, canTrash: !protected))
            if files.count > 2048 { files = Array(files.sorted { $0.bytes > $1.bytes }.prefix(1024)) }
        }
        guard let current = StoreIdentity.read(root.path), current.device == rootIdentity.device, current.inode == rootIdentity.inode else { throw StoreFailure.changed }
        let folders = directories.sorted { $0.value > $1.value }.prefix(300).compactMap { path, bytes -> StoreFile? in
            guard let identity = StoreIdentity.read(path), let parents = try? StoreParent.capture(root: root.path, path: path) else { return nil }
            return .init(path: path, bytes: bytes, identity: identity, parents: parents, isDirectory: true, canTrash: false)
        }
        return .init(root: root.path, rootIdentity: rootIdentity, bytes: total, fileCount: fileCount, folderCount: folderCount,
                     unreadable: unreadable, linksSkipped: links, files: Array(files.sorted { $0.bytes > $1.bytes }.prefix(1000)),
                     folders: folders, categories: categories)
    }
    static func category(_ ext: String) -> String {
        switch ext.lowercased() {
        case "png", "jpg", "jpeg", "heic", "gif", "tiff", "raw": return "images"
        case "mov", "mp4", "mkv", "avi", "m4v": return "video"
        case "mp3", "wav", "flac", "m4a", "aac": return "audio"
        case "zip", "gz", "tar", "7z", "dmg", "iso": return "archives"
        case "swift", "go", "js", "ts", "py", "rs", "o", "a": return "development"
        case "pdf", "doc", "docx", "txt", "md", "xlsx", "pptx", "pages": return "documents"
        default: return "other"
        }
    }
    static func validate(_ file: StoreFile, root: String) throws {
        guard file.canTrash, !file.isDirectory, file.path.hasPrefix(root + "/"),
              StoreIdentity.read(file.path) == file.identity, file.identity.regular,
              file.parents.allSatisfy(\.unchanged) else { throw StoreFailure.changed }
    }
}
