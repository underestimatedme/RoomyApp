// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// A mounted volume as seen right now. `deviceID` is the dynamic st_dev of this
/// boot/mount; `uuid` is the stable identity that survives reboots and remounts.
struct VolumeInfo: Codable, Equatable, Sendable {
    let uuid: String
    let mountPoint: String
    let deviceID: UInt64
    var name: String? = nil
    var isInternal: Bool? = nil
    var isLocal: Bool = true
    var isReadOnly: Bool = false
}

/// Every volume decision goes through this seam so tests can model remounts,
/// disconnects and disk swaps with private temporary directories.
protocol VolumeResolving: Sendable {
    /// The volume containing `path` (not following a final symlink). The UUID is
    /// bound to the same st_dev as the path, never guessed from a mount name.
    func volume(path: String) -> VolumeInfo?
    /// The currently mounted volume with this UUID, if any.
    func mounted(uuid: String) -> VolumeInfo?
    /// The built-in data volume (where the user's home lives).
    func dataVolume() -> VolumeInfo?
    /// Measured bytes available to the user on the volume containing `path`.
    func availableBytes(path: String) -> UInt64?
}

func volumeDeviceID(_ value: dev_t) -> UInt64 { UInt64(UInt32(bitPattern: value)) }

struct SystemVolumes: VolumeResolving {
    func volume(path: String) -> VolumeInfo? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat(), fs = statfs()
        guard fstat(fd, &st) == 0, fstatfs(fd, &fs) == 0 else { return nil }
        let mount = withUnsafePointer(to: &fs.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_UUID)
        var value = [UInt8](repeating: 0, count: 20)
        guard fgetattrlist(fd, &attributes, &value, value.count, 0) == 0 else { return nil }
        let uuid = value.withUnsafeBytes { bytes -> UUID? in
            guard bytes.loadUnaligned(as: UInt32.self) == 20 else { return nil }
            return UUID(uuid: bytes.loadUnaligned(fromByteOffset: 4, as: uuid_t.self))
        }
        guard let uuid, let info = describe(mount: mount, expectedDevice: volumeDeviceID(st.st_dev), flags: fs.f_flags),
              UUID(uuidString: info.uuid) == uuid else { return nil }
        return info
    }

    func mounted(uuid: String) -> VolumeInfo? {
        // Resolve only the configured volume. Opening every mount can trigger
        // unrelated privacy prompts and block a login agent on network mounts.
        guard let identifier = UUID(uuidString: uuid) else { return nil }
        let result = ProcessRunner().run("/usr/sbin/diskutil", ["info", "-plist", identifier.uuidString], timeout: 5)
        guard result.ok,
              let info = try? PropertyListSerialization.propertyList(from: Data(result.stdout.utf8), format: nil) as? [String: Any],
              let raw = info["VolumeUUID"] as? String, UUID(uuidString: raw) == identifier,
              let mount = info["MountPoint"] as? String, mount.hasPrefix("/"),
              let live = volume(path: mount), live.mountPoint == mount, UUID(uuidString: live.uuid) == identifier else { return nil }
        return live
    }

    func dataVolume() -> VolumeInfo? {
        for path in ["/System/Volumes/Data", NSHomeDirectory(), "/"] {
            if let info = volume(path: path) { return info }
        }
        return nil
    }

    func availableBytes(path: String) -> UInt64? {
        var fs = statfs()
        guard statfs(path, &fs) == 0, fs.f_bsize > 0, fs.f_blocks > 0 else { return nil }
        let value = UInt64(fs.f_bavail).multipliedReportingOverflow(by: UInt64(fs.f_bsize))
        return value.overflow ? nil : value.partialValue
    }

    private func describe(mount: String, expectedDevice: UInt64, flags: UInt32) -> VolumeInfo? {
        var url = URL(fileURLWithPath: mount, isDirectory: true)
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey, .volumeIsInternalKey]),
              let uuid = values.volumeUUIDString, !uuid.isEmpty else { return nil }
        // Bind the UUID answer to the same device as the path: if the mount
        // point changed underneath us, refuse instead of attributing a UUID.
        var mountStat = stat()
        guard stat(mount, &mountStat) == 0, volumeDeviceID(mountStat.st_dev) == expectedDevice else { return nil }
        return VolumeInfo(uuid: uuid, mountPoint: mount, deviceID: expectedDevice, name: values.volumeName,
                          isInternal: values.volumeIsInternal, isLocal: flags & UInt32(MNT_LOCAL) != 0,
                          isReadOnly: flags & UInt32(MNT_RDONLY) != 0)
    }
}

/// Small advisory lock that waits briefly instead of failing at once, so a
/// concurrent background run serializes rather than loses an update.
final class WaitingFileLock {
    private let descriptor: Int32
    private init(_ descriptor: Int32) { self.descriptor = descriptor }
    deinit { flock(descriptor, LOCK_UN); close(descriptor) }

    static func acquire(path: String, timeout: TimeInterval = 10, wait: Bool = true) throws -> WaitingFileLock {
        let url = URL(fileURLWithPath: path)
        guard let parent = try PrivateJSONFile.openDirectory(url.deletingLastPathComponent()) else {
            throw storeError("锁目录不存在")
        }
        defer { close(parent) }
        // Concurrent O_CREAT of the same new name can transiently fail with ENOENT
        // on APFS although the parent is valid; retry that case only.
        var fd: Int32 = -1
        for _ in 0..<50 {
            fd = openat(parent, url.lastPathComponent, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
            if fd >= 0 || errno != ENOENT { break }
            usleep(2_000)
        }
        guard fd >= 0 else { throw storeError("无法安全打开锁文件：\(String(cString: strerror(errno)))") }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), st.st_nlink == 1, st.st_mode & 0o022 == 0 else {
            close(fd); throw storeError("锁文件类型或所有者异常")
        }
        let deadline = Date().addingTimeInterval(timeout)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard wait, Date() < deadline else { close(fd); throw storeError("另一个 Roomy 进程正在更新同一记录，稍后重试", code: 2) }
            usleep(50_000)
        }
        return WaitingFileLock(fd)
    }
}

func storeError(_ message: String, code: Int = 1) -> NSError {
    NSError(domain: "RoomyStore", code: code, userInfo: [NSLocalizedDescriptionKey: message])
}

/// Private JSON records: owner-only directory, no symlinks, atomic replacement
/// with fsync of the file and the directory.
enum PrivateJSONFile {
    // Walk with directory descriptors so an intermediate symlink cannot redirect
    // a read, lock, or write. Missing parents are created only for explicit writes.
    static func openDirectory(_ directory: URL, create: Bool = false) throws -> Int32? {
        let parts = directory.path.split(separator: "/")
        guard directory.path.hasPrefix("/"), !parts.isEmpty,
              parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.utf8.contains(0) }) else { throw storeError("记录目录无效") }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw storeError("无法打开根目录") }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        for part in parts {
            let name = String(part)
            var child = openat(fd, name, flags)
            if child < 0 && errno == ENOENT {
                if !create { close(fd); return nil }
                guard mkdirat(fd, name, 0o700) == 0 || errno == EEXIST else {
                    close(fd); throw storeError("无法创建记录目录")
                }
                child = openat(fd, name, flags)
            }
            close(fd)
            guard child >= 0 else { throw storeError("记录目录包含链接或不可读取") }
            fd = child
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else {
            close(fd); throw storeError("记录目录的所有者或权限异常")
        }
        return fd
    }

    private static func checkName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0) else {
            throw storeError("记录文件名无效")
        }
    }

    /// Returns nil when the file does not exist. Never creates anything.
    static func read(directory: URL, name: String, limit: Int = 16 * 1024 * 1024) throws -> Data? {
        try checkName(name)
        guard let dir = try openDirectory(directory) else { return nil }
        defer { close(dir) }
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw storeError("记录文件不可读取：\(name)")
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), st.st_nlink == 1,
              st.st_mode & 0o022 == 0, st.st_size >= 0, st.st_size <= limit else { throw storeError("记录文件类型、所有者或大小异常：\(name)") }
        var data = Data(count: Int(st.st_size))
        let count = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, Int(st.st_size)) }
        guard count == Int(st.st_size) else { throw storeError("记录文件读取不完整：\(name)") }
        return data
    }

    static func prepare(directory: URL) throws {
        guard let fd = try openDirectory(directory, create: true) else { throw storeError("记录目录无法创建") }
        close(fd)
    }

    static func write(_ data: Data, directory: URL, name: String) throws {
        try checkName(name)
        guard let dir = try openDirectory(directory) else { throw storeError("记录目录不存在") }
        defer { close(dir) }
        let temporary = "." + name + "-" + UUID().uuidString
        let fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw storeError("无法创建记录临时文件") }
        var renamed = false
        defer { close(fd); if !renamed { unlinkat(dir, temporary, 0) } }
        let written = data.withUnsafeBytes { buffer -> Bool in
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if n <= 0 { if n < 0 && errno == EINTR { continue }; return false }
                offset += n
            }
            return true
        }
        guard written || data.isEmpty, fsync(fd) == 0 else { throw storeError("记录未能完整写入") }
        guard renameat(dir, temporary, dir, name) == 0 else { throw storeError("记录未能替换保存") }
        renamed = true
        guard fsync(dir) == 0 else { throw storeError("记录目录未能持久保存") }
    }
}
