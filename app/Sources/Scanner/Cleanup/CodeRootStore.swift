// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// `deviceID` is the st_dev observed when saved (it can change after a reboot or
/// remount). `volumeUUID` is the stable volume identity; together with the
/// directory inode it identifies the selection across remounts. Records without
/// a UUID (older versions) are only accepted while st_dev and inode match exactly.
struct SavedCodeRoot: Codable, Equatable {
    let path: String
    let deviceID: UInt64
    let fileID: UInt64
    var volumeUUID: String? = nil

    static func mountedUUID(_ fd: Int32) -> UUID? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_UUID)
        // getattrlist returns a UInt32 length followed by the volume UUID.
        var buffer = [UInt8](repeating: 0, count: 20)
        guard fgetattrlist(fd, &attributes, &buffer, buffer.count, 0) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw in
            guard raw.loadUnaligned(as: UInt32.self) == 20 else { return nil }
            return UUID(uuid: raw.loadUnaligned(fromByteOffset: 4, as: uuid_t.self))
        }
    }

    func matches(directory fd: Int32) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_ino == fileID else { return false }
        if let volumeUUID {
            guard let expected = UUID(uuidString: volumeUUID) else { return false }
            return Self.mountedUUID(fd) == expected
        }
        return UInt64(UInt32(bitPattern: info.st_dev)) == deviceID
    }
}

struct CodeRootStatus: Codable {
    let path: String
    let state: String
    let reason: String
    /// "volume" (UUID + inode) or "legacy" (st_dev + inode, this mount only).
    var identity: String? = nil
    /// The st_dev to use for this boot when the root is available.
    var currentDeviceID: UInt64? = nil
}

/// Explicit user selections retain their exact boundary and are reloaded for
/// each scan. A path alone cannot authorize a replacement directory after mount
/// changes, nor grant a cleanup action for anything inside it.
final class CodeRootStore: @unchecked Sendable {
    static let shared = CodeRootStore(url: URL(fileURLWithPath: HOME + "/Library/Application Support/Roomy/code-roots.json"))
    /// chosen：用户在首次启动的选择面板里确认过。确认过以后扫描范围只认 roots（可以是空的），不再并入自动发现的位置
    private struct Document: Codable { let version: Int; let roots: [SavedCodeRoot]; var chosen: Bool? = nil }
    private let url: URL
    private let home: String
    private let volumes: VolumeResolving
    private let lock = NSLock()

    init(url: URL, home: String = HOME, volumes: VolumeResolving = SystemVolumes()) {
        self.url = url; self.home = home; self.volumes = volumes
    }

    func records() throws -> [SavedCodeRoot] { lock.lock(); defer { lock.unlock() }; return try load() }
    func isChosen() throws -> Bool { lock.lock(); defer { lock.unlock() }; return try loadDocument().chosen }
    func statuses() throws -> [CodeRootStatus] { try records().map(status) }
    func availableRoots() throws -> [String] { try statuses().filter { $0.state == "available" }.map(\.path) }
    /// Selections for execution-time parent checks. A root verified now (volume UUID
    /// + inode) carries this mount's st_dev; any other record is returned unchanged
    /// so the validator blocks it. Read-only: the saved file is not rewritten.
    func activeRecords() throws -> [SavedCodeRoot] {
        try records().map { record in
            let state = status(record)
            // Unverified now: an impossible st_dev guarantees the validator refuses it,
            // even if another volume happens to reuse the saved number.
            guard state.state == "available", let device = state.currentDeviceID else {
                return SavedCodeRoot(path: record.path, deviceID: .max, fileID: record.fileID, volumeUUID: record.volumeUUID)
            }
            return SavedCodeRoot(path: record.path, deviceID: device, fileID: record.fileID, volumeUUID: record.volumeUUID)
        }
    }
    /// Explicit upgrade of older records: adds the volume UUID only where the
    /// legacy st_dev + inode still match exactly at this moment. Returns upgraded paths.
    @discardableResult func upgradeLegacyRecords() throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        let document = try loadDocument()
        let upgraded = document.roots.map(upgraded)
        let changed = zip(document.roots, upgraded).filter { $0 != $1 }.map { $0.1.path }
        if !changed.isEmpty { try save(upgraded, chosen: document.chosen) }
        return changed
    }

    func add(paths: [String]) throws {
        lock.lock(); defer { lock.unlock() }
        let document = try loadDocument()
        var values = document.roots
        guard !paths.isEmpty, paths.count <= 64 else { throw failure("请选择代码目录，最多保存 64 个。") }
        for record in try paths.map(validated) { values.removeAll { $0.path == record.path }; values.append(record) }
        guard values.count <= 64 else { throw failure("最多保存 64 个代码目录。") }
        try save(values.sorted { $0.path < $1.path }, chosen: document.chosen)
    }

    /// 首次启动的选择：整份替换成这些目录（可以一个都不选），之后扫描范围只认它们
    func choose(paths: [String]) throws {
        lock.lock(); defer { lock.unlock() }
        guard paths.count <= 64 else { throw failure("最多保存 64 个代码目录。") }
        var values: [SavedCodeRoot] = []
        for record in try paths.map(validated) where !values.contains(where: { $0.path == record.path }) { values.append(record) }
        try save(values.sorted { $0.path < $1.path }, chosen: true)
    }

    private func validated(_ raw: String) throws -> SavedCodeRoot {
        let expanded = (raw as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/"), let pointer = realpath(expanded, nil) else { throw failure("目录不存在或无法读取：\(raw)") }
        let path = String(cString: pointer); free(pointer)
        guard allowed(path), ApplicationAssociations.directoryIdentities(path) != nil,
              let identity = CleanupIdentity.capture(path: path), identity.kind == .directory else { throw failure("请选择具体的代码工作目录，不能选择系统目录或整个用户目录。") }
        // Bind the stable volume UUID to the same st_dev as this directory.
        let volume = volumes.volume(path: path).flatMap { $0.deviceID == identity.deviceID ? $0 : nil }
        let record = SavedCodeRoot(path: path, deviceID: identity.deviceID, fileID: identity.fileID, volumeUUID: volume?.uuid)
        guard status(record).state == "available" else { throw failure("无法读取此目录，请检查系统访问权限：\(path)") }
        return record
    }

    func remove(path: String) throws {
        lock.lock(); defer { lock.unlock() }
        let document = try loadDocument()
        try save(document.roots.filter { $0.path != path }, chosen: document.chosen)
    }

    private func upgraded(_ record: SavedCodeRoot) -> SavedCodeRoot {
        guard record.volumeUUID == nil, let identity = CleanupIdentity.capture(path: record.path), identity.kind == .directory,
              identity.deviceID == record.deviceID, identity.fileID == record.fileID,
              let volume = volumes.volume(path: record.path), volume.deviceID == identity.deviceID else { return record }
        return SavedCodeRoot(path: record.path, deviceID: record.deviceID, fileID: record.fileID, volumeUUID: volume.uuid)
    }

    private func status(_ record: SavedCodeRoot) -> CodeRootStatus {
        let kind = record.volumeUUID == nil ? "legacy" : "volume"
        func result(_ state: String, _ reason: String, device: UInt64? = nil) -> CodeRootStatus {
            .init(path: record.path, state: state, reason: reason, identity: kind, currentDeviceID: device)
        }
        guard let identity = CleanupIdentity.capture(path: record.path) else { return result("missing", "目录不存在或无法访问；请重新选择。") }
        guard allowed(record.path), ApplicationAssociations.directoryIdentities(record.path) != nil,
              identity.kind == .directory, identity.fileID == record.fileID else {
            return result("changed", "目录或挂载位置已变化；请重新选择后再扫描。")
        }
        var remounted = false
        if let uuid = record.volumeUUID {
            // st_dev may differ after reboot/remount; the volume UUID bound to the
            // directory's current st_dev plus the same inode is the identity.
            guard let volume = volumes.volume(path: record.path), volume.deviceID == identity.deviceID, volume.uuid == uuid else {
                return result("changed", "目录所在磁盘卷已变化或无法确认卷标识；请重新选择后再扫描。")
            }
            remounted = identity.deviceID != record.deviceID
        } else if identity.deviceID != record.deviceID {
            // An older record has no stable volume identity: a new st_dev cannot be trusted.
            return result("changed", "旧版记录没有卷标识，挂载编号已变化，无法确认是同一目录；请重新选择。")
        }
        let fd = open(record.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return result("unreadable", "无法读取，请检查系统访问权限。") }
        close(fd)
        return result("available", remounted ? "已保存；磁盘重新挂载后按卷标识与目录编号确认为同一目录。" : "已保存；扫描前会重新检查位置。",
                      device: identity.deviceID)
    }

    private func allowed(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path == GitRepositoryDiscovery.normalizedPath(path), path.utf8.count <= 4096,
              path.split(separator: "/").count >= 2, path != home else { return false }
        let broad = ["/Users", "/opt", "/Volumes", "/private", "/private/var", "/private/tmp", "/var", "/tmp"]
        let system = ["/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/etc", "/dev", "/cores",
            "/private/etc", "/private/var/db", "/private/var/log", "/private/var/run", "/private/var/spool", "/private/var/vm"]
        return !broad.contains(path) && !system.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private func load() throws -> [SavedCodeRoot] { try loadDocument().roots }

    private func loadDocument() throws -> (roots: [SavedCodeRoot], chosen: Bool) {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return ([], false) }
            throw failure("代码目录配置无法读取；请修复配置后重新扫描。")
        }
        defer { close(fd) }
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_size > 0, before.st_size <= 1024 * 1024 else { throw failure("代码目录配置类型或大小异常。") }
        var bytes = [UInt8](repeating: 0, count: Int(before.st_size))
        guard read(fd, &bytes, bytes.count) == bytes.count, fstat(fd, &after) == 0,
              before.st_ino == after.st_ino, before.st_size == after.st_size,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw failure("代码目录配置读取期间发生变化。") }
        guard let document = try? JSONDecoder().decode(Document.self, from: Data(bytes)), document.version == 1,
              document.roots.count <= 64, document.roots.allSatisfy({ allowed($0.path) }),
              Set(document.roots.map(\.path)).count == document.roots.count else { throw failure("代码目录配置损坏或版本不支持；手动目录未纳入扫描。") }
        return (document.roots, document.chosen == true)
    }

    private func save(_ records: [SavedCodeRoot], chosen: Bool) throws {
        let parent = (url.path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        guard ApplicationAssociations.directoryIdentities(parent) != nil else { throw failure("代码目录配置位置不可安全写入。") }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Any explicit save also upgrades older records that can be identified reliably now.
        try encoder.encode(Document(version: 1, roots: records.map(upgraded), chosen: chosen ? true : nil)).write(to: url, options: .atomic)
    }
    private func failure(_ message: String) -> NSError { NSError(domain: "RoomyCodeRoots", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
