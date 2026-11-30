// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Darwin
import Foundation

// Automatic archive boundary (deliberately narrow):
//   * only sealed package files (zip / tar / tar.gz / tgz / …) that a build system
//     has finished writing, at the top level of a dedicated, pure hand-off folder
//     the user registered explicitly;
//   * never a directory, never anything inside a project, repository, worktree or
//     AI session store — marker folders found in code roots are listed, never moved;
//   * the source is removed with a single unlink of that one file, only after the
//     copy on the user-chosen external disk was re-read and its SHA256 and extended
//     attributes (including the resource fork) matched, and after the hand-off
//     authorization, protection, identity and open-file checks pass again;
//   * a verified copy on the external disk is never deleted by Roomy.

// MARK: - Model

/// The external disk the user chose. A swapped disk, a re-created folder or a
/// different volume mounted under the same name is refused.
struct ArchiveTarget: Codable, Equatable, Sendable {
    let volumeUUID: String
    var volumeName: String?
    let relativePath: String
    let rootFileID: UInt64
    let chosenAt: Date
}

/// A dedicated build-output hand-off folder registered by the user.
struct ArchiveHandoff: Codable, Equatable, Sendable {
    let path: String
    let volumeUUID: String
    let deviceID: UInt64
    let fileID: UInt64
}

struct ArchiveConfig: Codable, Equatable, Sendable {
    var version = 1
    var target: ArchiveTarget?
    var handoffs: [ArchiveHandoff] = []
    /// List (never move) folders in the selected code roots that carry a task
    /// completion marker.
    var discoverMarkers = false
    /// A package without a `.roomy-ready` marker must be unchanged this long.
    var settleMinutes = 60
    var maxBytesPerRun: UInt64 = 200 * 1_073_741_824
}

/// Identity and content of the one source file, captured before copying.
struct ArchiveFileManifest: Codable, Equatable, Sendable {
    let name: String
    let size: UInt64
    let inode: UInt64
    let mode: UInt16
    let flags: UInt32
    let mtime: Int64
    let mtimeNanos: Int64
    let ctime: Int64
    let ctimeNanos: Int64
    var sha256: String? = nil
    var xattrDigest: String? = nil
    var xattrNames: [String]? = nil
}

enum ArchivePhase: String, Codable, Sendable {
    /// copying → committed → verified → reclaiming → done
    case copying, committed, verified, reclaiming, done
    /// Source and the verified copy are both kept (source changed, authorization
    /// revoked, protection added, …). Terminal; the file may be planned again.
    case kept
    /// An unverified attempt was abandoned; only our own partial file was removed.
    case abandoned
    /// Needs a person to look; the source path is held until acknowledged.
    case attention
    var terminal: Bool { [.done, .kept, .abandoned].contains(self) }
}

struct ArchiveJob: Codable, Equatable, Sendable {
    let id: String
    let sourcePath: String
    let handoffPath: String
    let createdAt: Date
    var updatedAt: Date
    var phase: ArchivePhase
    let targetVolumeUUID: String
    let targetRelativeRoot: String
    let targetRootFileID: UInt64
    let sourceVolumeUUID: String
    var manifest: ArchiveFileManifest
    var sourceDirectoryInode: UInt64? = nil
    var stagedInode: UInt64? = nil
    var finalRelativePath: String? = nil
    var attempts = 0
    var lastError: String? = nil
    var freeBefore: UInt64? = nil
    var freeAfter: UInt64? = nil
    var completedAt: Date? = nil
    var acknowledgedAt: Date? = nil
    var bytes: UInt64 { manifest.size }
    /// Measured change of free space on the source volume around the unlink.
    var observedFreedBytes: Int64? {
        guard let freeBefore, let freeAfter else { return nil }
        return Int64(clamping: freeAfter) - Int64(clamping: freeBefore)
    }
    var reclaimName: String { ".roomy-reclaim-" + id }
    var stagingName: String { id + ".part" }
    var holdsSource: Bool { !phase.terminal && !(phase == .attention && acknowledgedAt != nil) }
}

struct ArchiveCandidate: Codable, Sendable {
    let path: String
    let origin: String
    /// ready, settling, inUse, blocked, unknown, held, displayOnly
    let state: String
    let reason: String
    let bytes: UInt64?
}

struct ArchiveTargetState: Codable, Sendable {
    let configured: Bool
    let connected: Bool
    let path: String?
    let volumeUUID: String?
    let volumeName: String?
    let availableBytes: UInt64?
    let reason: String
}

struct ArchiveTotals: Codable, Sendable {
    let archivedItems: Int
    let archivedBytes: UInt64
    let observedFreedBytes: Int64
    let inProgress: Int
    let attention: Int
    let keptBoth: Int
}

struct ArchiveStatus: Codable, Sendable {
    let config: ArchiveConfig
    let target: ArchiveTargetState
    let candidates: [ArchiveCandidate]
    let jobs: [ArchiveJob]
    let totals: ArchiveTotals
    let warnings: [String]
}

struct ArchiveOutcome: Codable, Sendable {
    let jobID: String
    let sourcePath: String
    let phase: ArchivePhase
    let message: String
    let bytes: UInt64
    let finalPath: String?
    let observedFreedBytes: Int64?
}

struct ArchiveRunSummary: Codable, Sendable {
    var ran = false
    var skippedReason: String? = nil
    var outcomes: [ArchiveOutcome] = []
    var warnings: [String] = []
    var stateError = false
    var needsAttention: Bool { stateError || outcomes.contains { $0.phase == .attention } }
}

/// Everything outside the archive's own rules is injectable: volumes, clock,
/// open-file listing, protection, code roots and fault points.
struct ArchiveEnvironment {
    var home: String
    var state: URL
    var volumes: VolumeResolving = SystemVolumes()
    var now: () -> Date = { Date() }
    var calendar: Calendar = .current
    var openFiles: () -> Set<String>? = { OpenFileSnapshot.capture(runner: ProcessRunner()) }
    var isProtected: (String) throws -> Bool
    var codeRoots: () throws -> [String] = { try CodeRootStore.shared.records().map(\.path) }
    /// Test-only fault injection at named points; throwing simulates an interruption.
    var fault: (String) throws -> Void = { _ in }

    static func standard(home: String, state: URL) -> ArchiveEnvironment {
        let protection = CleanupProtectionStore(url: state.appendingPathComponent("protected-cleanup.json"))
        return ArchiveEnvironment(home: home, state: state, isProtected: { try protection.blocks(path: $0) })
    }
}

enum OpenFileSnapshot {
    /// Paths currently open (or used as cwd) by this user's processes; nil when
    /// the listing cannot be trusted, in which case nothing is reclaimed.
    static func capture(runner: CommandRunning) -> Set<String>? {
        let result = runner.run("/usr/sbin/lsof", ["-nP", "-F0pfn", "-a", "-u", String(getuid())], timeout: 30)
        guard result.ok, result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, result.stdout.contains("\0") else { return nil }
        var paths = Set<String>(), pid: Int32?
        for raw in result.stdout.split(separator: "\0", omittingEmptySubsequences: true) {
            let field = raw.drop(while: { $0 == "\n" || $0 == "\r" })
            guard let key = field.first else { continue }
            if key == "p" { pid = Int32(field.dropFirst()) }
            else if key == "n" {
                let path = String(field.dropFirst())
                if path.hasPrefix("/"), pid != getpid() { paths.insert(path) }
            }
        }
        return paths.isEmpty ? nil : paths
    }
}

enum ArchiveFailure: Error, LocalizedError {
    /// Source differs from the manifest: keep the source.
    case sourceChanged(String)
    /// Target missing/swapped/unwritable: retry later; the source stays.
    case target(String)
    /// Something to retry later without changing the phase.
    case deferred(String)
    /// The committed copy failed verification: keep everything, ask a person.
    case corruptCopy(String)
    /// Authorization withdrawn or protection added: keep the source.
    case revoked(String)
    var errorDescription: String? {
        switch self {
        case .sourceChanged(let m): return "源文件已变化（\(m)）；源保留"
        case .target(let m), .deferred(let m), .revoked(let m): return m
        case .corruptCopy(let m): return "目标副本校验不一致（\(m)）；源与副本均保留，请核对"
        }
    }
}

// MARK: - Validation

enum ArchiveValidation {
    static func uuid(_ value: String) -> Bool { UUID(uuidString: value) != nil && value.count == 36 }
    static func jobID(_ value: String) -> Bool { uuid(value) && value == value.lowercased() }
    /// A plain relative path below an archive root: no "..", ".", empty parts.
    static func relative(_ value: String, components: ClosedRange<Int> = 1...32) -> Bool {
        guard !value.hasPrefix("/"), !value.hasSuffix("/"), value.utf8.count <= 1024, !value.utf8.contains(0) else { return false }
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        return components.contains(parts.count) && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
    static func absolute(_ value: String) -> Bool {
        value.hasPrefix("/") && value == GitRepositoryDiscovery.normalizedPath(value) && !value.utf8.contains(0)
            && !value.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) && value.split(separator: "/").count >= 2
    }
    static func fileName(_ value: String) -> Bool {
        !value.utf8.contains(0) && !value.isEmpty && !value.contains("/") && value != "." && value != ".." && !value.hasPrefix(".") && value.utf8.count <= 255
    }
    static func sha(_ value: String?) -> Bool {
        guard let value else { return false }
        return value.count == 64 && value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
    static func dayFolder(_ value: String) -> Bool {
        let parts = value.split(separator: "-")
        return value.count == 10 && parts.count == 3 && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    static func validate(_ config: ArchiveConfig) throws {
        guard config.version == 1, (10...10080).contains(config.settleMinutes), config.maxBytesPerRun > 0,
              config.handoffs.count <= 32, Set(config.handoffs.map(\.path)).count == config.handoffs.count else {
            throw storeError("归档配置无效；未执行转存，源文件保留。")
        }
        if let t = config.target {
            guard uuid(t.volumeUUID), relative(t.relativePath), t.rootFileID > 0 else { throw storeError("归档目标记录无效；未执行转存。") }
        }
        for h in config.handoffs {
            guard absolute(h.path), uuid(h.volumeUUID), h.fileID > 0 else { throw storeError("交接目录记录无效：\(h.path)；未执行转存。") }
        }
    }

    static func validate(_ job: ArchiveJob) throws {
        let m = job.manifest
        guard jobID(job.id), absolute(job.sourcePath), absolute(job.handoffPath),
              (job.sourcePath as NSString).deletingLastPathComponent == job.handoffPath,
              (job.sourcePath as NSString).lastPathComponent == m.name, fileName(m.name), ArtifactArchive.packageKind(m.name) != nil,
              uuid(job.targetVolumeUUID), uuid(job.sourceVolumeUUID), relative(job.targetRelativeRoot), job.targetRootFileID > 0,
              m.inode > 0, m.size > 0, job.attempts >= 0 else { throw storeError("归档记录损坏（\(job.id)）；为保护源文件，未执行转存。") }
        if let final = job.finalRelativePath {
            let parts = final.split(separator: "/")
            guard relative(final, components: 2...2), dayFolder(String(parts[0])), fileName(String(parts[1])) else {
                throw storeError("归档记录中的目标位置无效（\(job.id)）；未执行转存。")
            }
        }
        if [.committed, .verified, .reclaiming, .done].contains(job.phase) {
            guard job.finalRelativePath != nil, sha(m.sha256), sha(m.xattrDigest), m.xattrNames != nil else {
                throw storeError("归档记录缺少校验信息（\(job.id)）；未执行转存。")
            }
        }
    }
}

// MARK: - Store

struct ArchiveStore: Sendable {
    let directory: URL
    private struct Journal: Codable { var version = 1; var jobs: [ArchiveJob] = [] }

    func config() throws -> ArchiveConfig {
        guard let data = try PrivateJSONFile.read(directory: directory, name: "config.json") else { return ArchiveConfig() }
        guard let value = try? JSONDecoder().decode(ArchiveConfig.self, from: data) else { throw storeError("归档配置损坏；未执行转存。") }
        try ArchiveValidation.validate(value)
        return value
    }
    func jobs() throws -> [ArchiveJob] {
        guard let data = try PrivateJSONFile.read(directory: directory, name: "jobs.json", limit: 64 * 1024 * 1024) else { return [] }
        guard let value = try? JSONDecoder().decode(Journal.self, from: data), value.version == 1,
              Set(value.jobs.map(\.id)).count == value.jobs.count else { throw storeError("归档记录损坏；为保护源文件，未执行转存。") }
        try value.jobs.forEach(ArchiveValidation.validate)
        return value.jobs
    }
    func updateConfig(_ body: (inout ArchiveConfig) throws -> Void) throws -> ArchiveConfig {
        try PrivateJSONFile.prepare(directory: directory)
        let lock = try WaitingFileLock.acquire(path: directory.appendingPathComponent("state.lock").path)
        return try withExtendedLifetime(lock) {
            var value = try config()
            try body(&value)
            try ArchiveValidation.validate(value)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try PrivateJSONFile.write(try encoder.encode(value), directory: directory, name: "config.json")
            return value
        }
    }
    func updateJobs<T>(_ body: (inout [ArchiveJob]) throws -> T) throws -> T {
        try PrivateJSONFile.prepare(directory: directory)
        let lock = try WaitingFileLock.acquire(path: directory.appendingPathComponent("state.lock").path)
        return try withExtendedLifetime(lock) {
            var value = try jobs()
            let result = try body(&value)
            try value.forEach(ArchiveValidation.validate)
            try PrivateJSONFile.write(try JSONEncoder().encode(Journal(jobs: value)), directory: directory, name: "jobs.json")
            return result
        }
    }
}

// MARK: - Engine

final class ArtifactArchive {
    static let markerName = ".roomy-archive-ready"
    static let readySuffix = ".roomy-ready"
    /// Sealed package formats; longer suffixes first.
    static let packageFormats: [(suffix: String, kind: String)] = [
        (".tar.gz", "gzip"), (".tgz", "gzip"), (".tar.xz", "xz"), (".txz", "xz"), (".tar.bz2", "bzip2"), (".tbz2", "bzip2"),
        (".tar.zst", "zstd"), (".tzst", "zstd"), (".tar", "tar"), (".zip", "zip"), (".7z", "7z")]
    static func packageKind(_ name: String) -> String? {
        let lower = name.lowercased()
        return packageFormats.first { lower.hasSuffix($0.suffix) && lower.count > $0.suffix.count }?.kind
    }

    let env: ArchiveEnvironment
    let store: ArchiveStore

    init(environment: ArchiveEnvironment) {
        env = environment
        store = ArchiveStore(directory: environment.state.appendingPathComponent("Archive", isDirectory: true))
    }

    // MARK: path policy

    /// GPT/Codex/Claude conversation data and app state.
    func sessionRoots() -> [String] {
        let h = env.home
        return [h + "/.codex", h + "/.claude", h + "/.claude.json", h + "/.config/claude", h + "/.openai",
                h + "/Library/Application Support/Claude", h + "/Library/Application Support/com.openai.chat",
                h + "/Library/Application Support/ChatGPT", h + "/Library/Containers/com.openai.chat",
                h + "/Library/Group Containers/group.com.openai.chat", h + "/Library/Application Support/Codex"]
    }

    private func overlaps(_ a: String, _ b: String) -> Bool {
        let lhs = a.precomposedStringWithCanonicalMapping.lowercased()
        let rhs = b.precomposedStringWithCanonicalMapping.lowercased()
        return lhs == rhs || lhs.hasPrefix(rhs + "/") || rhs.hasPrefix(lhs + "/")
    }

    /// Reason this path may not be touched by the archive at all, or nil.
    func pathBlocker(_ path: String) -> String? {
        guard ArchiveValidation.absolute(path) else { return "路径无效" }
        let parts = path.lowercased().split(separator: "/").map(String.init)
        if parts.contains(where: { [".codex", ".claude", ".git", ".openai"].contains($0) }) { return "属于 AI 会话或 Git 数据，受保护" }
        if sessionRoots().contains(where: { overlaps(path, $0) }) { return "属于 GPT/Codex/Claude 会话或应用数据，受保护" }
        if overlaps(path, env.home + "/Library") || path == env.home || overlaps(path, env.home + "/.Trash") { return "系统或用户资料目录，不转存" }
        let system = ["/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/etc", "/dev", "/private/etc", "/private/var", "/cores", "/Volumes"]
        if system.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return "系统位置，不转存" }
        guard let roots = try? env.codeRoots() else { return "代码目录配置无法读取，源保留" }
        if roots.contains(where: { overlaps(path, $0) }) { return "位于代码目录中，活动项目不自动转存" }
        do { if try env.isProtected(path) { return "在保护清单中" } } catch { return "保护清单无法读取" }
        return nil
    }

    func enclosingRepository(_ path: String) -> String? {
        var current = path
        while current != "/" && !current.isEmpty {
            var st = stat()
            if lstat(current + "/.git", &st) == 0 || errno != ENOENT { return current }
            current = (current as NSString).deletingLastPathComponent
        }
        return nil
    }

    // MARK: identities

    private static func hasNoACL(_ fd: Int32) -> Bool {
        if let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) {
            acl_free(UnsafeMutableRawPointer(acl))
            return false
        }
        return errno == ENOENT
    }

    private static func privatelyWritable(_ fd: Int32) -> Bool {
        var st = stat()
        return fstat(fd, &st) == 0 && st.st_uid == getuid() && st.st_mode & 0o022 == 0 && hasNoACL(fd)
    }

    private func directoryIdentity(_ path: String) -> (fileID: UInt64, device: UInt64, volume: VolumeInfo?)? {
        guard ApplicationAssociations.directoryIdentities(path) != nil, let identity = CleanupIdentity.capture(path: path),
              identity.kind == .directory else { return nil }
        guard let fd = SafeTree.openDirectory(path) else { return nil }
        defer { close(fd) }
        guard Self.privatelyWritable(fd) else { return nil }
        let volume = env.volumes.volume(path: path).flatMap { $0.deviceID == identity.deviceID ? $0 : nil }
        return (identity.fileID, identity.deviceID, volume)
    }

    /// The hand-off folder is still the registered one, on the same volume, and
    /// still outside every protected area.
    func handoffProblem(_ handoff: ArchiveHandoff) -> String? {
        guard let identity = directoryIdentity(handoff.path), identity.fileID == handoff.fileID else { return "交接目录不存在、已替换或包含链接" }
        guard let volume = identity.volume, volume.uuid == handoff.volumeUUID else { return "交接目录所在卷无法确认或已变化" }
        if let reason = pathBlocker(handoff.path) { return reason }
        if enclosingRepository(handoff.path) != nil { return "交接目录位于 Git 仓库内" }
        return nil
    }

    struct ResolvedTarget { let fd: Int32; let path: String; let volume: VolumeInfo }

    /// Resolve an archive root by stable identity. Any doubt means "not connected".
    func resolveTarget(uuid: String, relative: String, rootFileID: UInt64) -> Result<ResolvedTarget, ArchiveFailure> {
        guard ArchiveValidation.relative(relative) else { return .failure(.target("目标记录无效；源保留")) }
        guard let mounted = env.volumes.mounted(uuid: uuid) else { return .failure(.target("目标盘未连接；源保留")) }
        guard !mounted.isReadOnly, mounted.isLocal else { return .failure(.target("目标盘只读或不是本机磁盘；源保留")) }
        guard mounted.isInternal == false else { return .failure(.target("无法确认目标是外置盘；源保留")) }
        guard let data = env.volumes.dataVolume(), data.uuid != uuid else { return .failure(.target("无法确认目标与内置数据卷不同；源保留")) }
        let path = mounted.mountPoint + "/" + relative
        guard let fd = SafeTree.openDirectory(path) else { return .failure(.target("目标目录不存在或包含链接；源保留")) }
        var st = stat()
        guard Self.privatelyWritable(fd), fstat(fd, &st) == 0, st.st_ino == rootFileID, let volume = env.volumes.volume(path: path), volume.uuid == uuid,
              volume.deviceID == volumeDeviceID(st.st_dev) else {
            close(fd); return .failure(.target("目标目录或磁盘已更换；源保留"))
        }
        return .success(ResolvedTarget(fd: fd, path: path, volume: volume))
    }

    // MARK: configuration (explicit user choices)

    func chooseTarget(path raw: String) throws -> ArchiveConfig {
        let path = try canonicalDirectory(raw)
        guard let identity = directoryIdentity(path), let volume = identity.volume else { throw storeError("无法确认目标目录所在磁盘卷的标识") }
        guard let data = env.volumes.dataVolume() else { throw storeError("无法确认内置数据卷身份") }
        guard volume.uuid != data.uuid else { throw storeError("目标目录在内置数据卷上，转存不会释放空间；请选择外置盘上的目录") }
        guard volume.isInternal == false else { throw storeError("无法确认目标是外置盘（内置或未知）；请选择外置盘上的目录") }
        guard volume.isLocal, !volume.isReadOnly else { throw storeError("目标卷必须是本机可写磁盘（不支持网络或只读卷）") }
        guard path.hasPrefix(volume.mountPoint + "/") else { throw storeError("请在外置盘上选择或新建一个专用文件夹，而不是整个磁盘根目录") }
        guard let fd = SafeTree.openDirectory(path) else { throw storeError("目标目录无法安全打开") }
        defer { close(fd) }
        let probe = ".roomy-write-probe-" + UUID().uuidString
        let file = openat(fd, probe, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw storeError("目标目录不可写入") }
        close(file); unlinkat(fd, probe, 0)
        let target = ArchiveTarget(volumeUUID: volume.uuid, volumeName: volume.name,
                                   relativePath: String(path.dropFirst(volume.mountPoint.count + 1)),
                                   rootFileID: identity.fileID, chosenAt: env.now())
        return try store.updateConfig { config in
            guard !config.handoffs.contains(where: { $0.volumeUUID == volume.uuid }) else { throw storeError("目标不能与交接目录在同一磁盘卷") }
            config.target = target
        }
    }

    func clearTarget() throws -> ArchiveConfig { try store.updateConfig { $0.target = nil } }

    func addHandoff(path raw: String) throws -> ArchiveConfig {
        let path = try canonicalDirectory(raw)
        let broad = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Public"].map { env.home + "/" + $0 }
        guard !broad.contains(where: { $0.caseInsensitiveCompare(path) == .orderedSame }) else { throw storeError("请选择专用交接子目录") }
        if let reason = pathBlocker(path) { throw storeError("不能用作交接目录：" + reason) }
        if let repo = enclosingRepository(path) { throw storeError("交接目录不能位于 Git 仓库或 worktree 内：\(repo)") }
        guard let identity = directoryIdentity(path) else { throw storeError("交接目录无法安全读取") }
        guard let volume = identity.volume else { throw storeError("无法确认交接目录所在卷的标识") }
        if let problem = purityProblem(path) { throw storeError("交接目录必须是只放封包文件的专用目录：" + problem) }
        let record = ArchiveHandoff(path: path, volumeUUID: volume.uuid, deviceID: identity.device, fileID: identity.fileID)
        return try store.updateConfig { config in
            if let target = config.target, volume.uuid == target.volumeUUID { throw storeError("交接目录与目标在同一磁盘卷上") }
            guard config.handoffs.count < 32 else { throw storeError("最多 32 个交接目录") }
            config.handoffs.removeAll { $0.path == path }
            config.handoffs.append(record)
            config.handoffs.sort { $0.path < $1.path }
        }
    }

    func removeHandoff(path raw: String) throws -> ArchiveConfig {
        let path = GitRepositoryDiscovery.normalizedPath((raw as NSString).expandingTildeInPath)
        let resolved = realpath(path, nil).map { p -> String in defer { free(p) }; return String(cString: p) } ?? path
        return try store.updateConfig { config in
            guard config.handoffs.contains(where: { $0.path == path || $0.path == resolved }) else { throw storeError("交接目录不在配置中") }
            config.handoffs.removeAll { $0.path == path || $0.path == resolved }
        }
    }

    func setDiscovery(_ on: Bool) throws -> ArchiveConfig { try store.updateConfig { $0.discoverMarkers = on } }
    func setSettle(minutes: Int) throws -> ArchiveConfig {
        guard (10...10080).contains(minutes) else { throw storeError("静置时间必须在 10–10080 分钟之间") }
        return try store.updateConfig { $0.settleMinutes = minutes }
    }

    func acknowledge(jobID: String) throws {
        try store.updateJobs { jobs in
            guard let index = jobs.firstIndex(where: { $0.id == jobID }), jobs[index].phase == .attention,
                  jobs[index].acknowledgedAt == nil else { throw storeError("没有待人工核对的归档记录") }
            jobs[index].acknowledgedAt = env.now()
            jobs[index].updatedAt = env.now()
        }
    }

    private func canonicalDirectory(_ raw: String) throws -> String {
        let expanded = GitRepositoryDiscovery.normalizedPath((raw as NSString).expandingTildeInPath)
        guard expanded.hasPrefix("/"), let pointer = realpath(expanded, nil) else { throw storeError("目录不存在：\(raw)") }
        let path = String(cString: pointer); free(pointer)
        guard path == expanded || path == "/private" + expanded else { throw storeError("请直接指定真实目录，不能经由符号链接：\(raw)") }
        guard CleanupIdentity.capture(path: path)?.kind == .directory, ApplicationAssociations.directoryIdentities(path) != nil else {
            throw storeError("目录不可安全读取：\(raw)")
        }
        return path
    }

    // MARK: hand-off contents

    /// Only flat folders qualify. Non-package regular files are never candidates.
    func purityProblem(_ path: String) -> String? {
        guard let fd = SafeTree.openDirectory(path) else { return "无法打开" }
        defer { close(fd) }
        guard let names = try? SafeTree.names(fd) else { return "无法读取" }
        for name in names {
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return "无法读取 \(name)" }
            if name == ".git" { return "包含 Git 数据" }
            guard st.st_mode & S_IFMT == S_IFREG else { return "包含子目录、链接或特殊文件（\(name)）" }
        }
        return nil
    }

    private func magicMatches(_ fd: Int32, kind: String, size: UInt64) -> Bool {
        var head = [UInt8](repeating: 0, count: 512)
        let n = head.withUnsafeMutableBytes { pread(fd, $0.baseAddress, 512, 0) }
        guard n > 0 else { return false }
        func starts(_ bytes: [UInt8]) -> Bool { n >= bytes.count && Array(head[0..<bytes.count]) == bytes }
        switch kind {
        case "gzip": return starts([0x1f, 0x8b])
        case "xz": return starts([0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00])
        case "bzip2": return starts([0x42, 0x5a, 0x68])
        case "zstd": return starts([0x28, 0xb5, 0x2f, 0xfd])
        case "7z": return starts([0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c])
        case "tar": return n >= 262 && Array(head[257..<262]) == Array("ustar".utf8)
        case "zip":
            // A finished zip ends with an end-of-central-directory record.
            guard starts([0x50, 0x4b, 0x03, 0x04]) || starts([0x50, 0x4b, 0x05, 0x06]) else { return false }
            let tail = Int(min(size, 65_557))
            guard tail >= 22 else { return false }
            var buffer = [UInt8](repeating: 0, count: tail)
            let read = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, tail, off_t(size) - off_t(tail)) }
            guard read == tail else { return false }
            return (0...(tail - 22)).contains { buffer[$0] == 0x50 && buffer[$0 + 1] == 0x4b && buffer[$0 + 2] == 0x05 && buffer[$0 + 3] == 0x06 }
        default: return false
        }
    }

    static func manifestEntry(_ st: stat, name: String) -> ArchiveFileManifest {
        ArchiveFileManifest(name: name, size: UInt64(max(0, st.st_size)), inode: st.st_ino, mode: UInt16(st.st_mode & 0o7777),
                            flags: st.st_flags, mtime: Int64(st.st_mtimespec.tv_sec), mtimeNanos: Int64(st.st_mtimespec.tv_nsec),
                            ctime: Int64(st.st_ctimespec.tv_sec), ctimeNanos: Int64(st.st_ctimespec.tv_nsec))
    }

    private func sameSource(_ st: stat, _ m: ArchiveFileManifest, checkCtime: Bool = true) -> Bool {
        st.st_mode & S_IFMT == S_IFREG && st.st_nlink == 1 && st.st_ino == m.inode && UInt64(max(0, st.st_size)) == m.size
            && UInt16(st.st_mode & 0o7777) == m.mode && st.st_flags == m.flags
            && Int64(st.st_mtimespec.tv_sec) == m.mtime && Int64(st.st_mtimespec.tv_nsec) == m.mtimeNanos
            && (!checkCtime || (Int64(st.st_ctimespec.tv_sec) == m.ctime && Int64(st.st_ctimespec.tv_nsec) == m.ctimeNanos))
    }

    /// Sorted names and a digest over every extended attribute (resource fork,
    /// Finder info, quarantine …), read through the descriptor.
    static func xattrs(_ fd: Int32) throws -> XattrDigest {
        let size = flistxattr(fd, nil, 0, 0)
        guard (0...1024*1024).contains(size) else { throw TreeError(message: "扩展属性列表过大或无法读取") }
        var names: [String] = []
        if size > 0 {
            var buffer = [CChar](repeating: 0, count: size)
            let got = flistxattr(fd, &buffer, size, 0)
            guard got >= 0 else { throw TreeError(message: "无法读取扩展属性") }
            names = buffer.prefix(got).split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }.sorted()
        }
        var hasher = SHA256()
        for name in names {
            let length = fgetxattr(fd, name, nil, 0, 0, 0)
            guard (0...16*1024*1024).contains(length) else { throw TreeError(message: "扩展属性过大或无法读取： \(name)") }
            var value = [UInt8](repeating: 0, count: length)
            if length > 0 { guard fgetxattr(fd, name, &value, length, 0, 0) == length else { throw TreeError(message: "扩展属性读取不完整") } }
            hasher.update(data: Data(name.utf8)); hasher.update(data: Data([0]))
            hasher.update(data: withUnsafeBytes(of: UInt64(length).littleEndian) { Data($0) }); hasher.update(data: Data(value))
        }
        return XattrDigest(names: names, digest: hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    private struct Candidate {
        let path: String
        let origin: String
        let handoff: ArchiveHandoff?
        let manifest: ArchiveFileManifest?
        let state: String
        let reason: String
        var summary: ArchiveCandidate { ArchiveCandidate(path: path, origin: origin, state: state, reason: reason, bytes: manifest?.size) }
    }

    /// Eligibility of one top-level file in a hand-off folder.
    private func evaluate(handoff: ArchiveHandoff, parent: Int32, name: String, names: Set<String>, settle: TimeInterval,
                          open: inout Set<String>??, held: Set<String>) -> Candidate {
        let path = handoff.path + "/" + name
        func result(_ state: String, _ reason: String, _ m: ArchiveFileManifest? = nil) -> Candidate {
            Candidate(path: path, origin: "handoff", handoff: handoff, manifest: m, state: state, reason: reason)
        }
        if held.contains(path) { return result("held", "已有进行中或待核对的归档记录") }
        guard ArchiveValidation.fileName(name), let kind = Self.packageKind(name) else { return result("blocked", "不是封包文件（只转存 zip/tar/tar.gz/tgz 等）") }
        if let reason = pathBlocker(path) { return result("blocked", reason) }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return result("blocked", "无法读取") }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return result("blocked", "不是普通文件") }
        guard st.st_uid == getuid() else { return result("blocked", "文件所有者不是当前用户") }
        guard st.st_nlink == 1 else { return result("blocked", "有硬链接，删除源不一定释放空间") }
        guard st.st_size > 0 else { return result("blocked", "空文件") }
        guard st.st_flags & 0xffff0000 == 0 else { return result("blocked", "带系统文件标志，不自动转存") }
        guard Self.privatelyWritable(fd) else { return result("blocked", "不能确认文件仅由当前用户写入，或含有额外的访问权限") }
        let m = Self.manifestEntry(st, name: name)
        guard magicMatches(fd, kind: kind, size: m.size) else { return result("blocked", "文件头与扩展名不符或封包未写完") }
        let changed = TimeInterval(max(m.mtime, m.ctime))
        let now = env.now().timeIntervalSince1970
        var marker = stat()
        if names.contains(name + Self.readySuffix), fstatat(parent, name + Self.readySuffix, &marker, AT_SYMLINK_NOFOLLOW) == 0,
           marker.st_mode & S_IFMT == S_IFREG, marker.st_uid == getuid(), marker.st_nlink == 1,
           changed <= TimeInterval(marker.st_mtimespec.tv_sec) {
            let at = TimeInterval(marker.st_mtimespec.tv_sec)
            guard now - at >= 120 else { return result("settling", "刚写入完成标记，稍后转存", m) }
        } else {
            guard now - changed >= settle else { return result("settling", "最近仍有改动，静置后再转存", m) }
        }
        if open == nil { open = .some(env.openFiles()) }
        guard let paths = open ?? nil else { return result("unknown", "无法确认文件是否被打开，源保留", m) }
        if paths.contains(path) { return result("inUse", "有程序正在使用此文件", m) }
        return result("ready", "已完成，可转存", m)
    }

    private func candidates(config: ArchiveConfig, held: Set<String>, warnings: inout [String]) -> [Candidate] {
        var out: [Candidate] = [], open: Set<String>?? = nil
        for handoff in config.handoffs {
            if let problem = handoffProblem(handoff) { warnings.append(handoff.path + "：" + problem + "；不转存"); continue }
            if let problem = purityProblem(handoff.path) { warnings.append(handoff.path + "：不是纯交接目录（\(problem)）；不转存"); continue }
            guard let fd = SafeTree.openDirectory(handoff.path) else { warnings.append(handoff.path + "：无法打开"); continue }
            defer { close(fd) }
            let names = (try? SafeTree.names(fd)) ?? []
            let set = Set(names)
            for name in names where !name.hasPrefix(".") && !name.hasSuffix(Self.readySuffix) {
                out.append(evaluate(handoff: handoff, parent: fd, name: name, names: set, settle: TimeInterval(config.settleMinutes * 60),
                                    open: &open, held: held))
            }
        }
        if config.discoverMarkers {
            out += displayOnlyMarkers(warnings: &warnings).map {
                Candidate(path: $0, origin: "marker", handoff: nil, manifest: nil, state: "displayOnly",
                          reason: "目录产物仅展示，不自动转存；如需转存请由构建打包后放入交接目录")
            }
        }
        return out
    }

    /// Folders in the selected code roots carrying a task completion marker.
    /// Listed for the user only; the archive never moves or deletes them.
    private func displayOnlyMarkers(warnings: inout [String]) -> [String] {
        var out: [String] = [], visited = 0
        let deadline = Date().addingTimeInterval(20)
        let skip: Set<String> = ["node_modules", "Pods", "DerivedData", "vendor", "venv", "__pycache__"]
        guard let roots = try? env.codeRoots() else { warnings.append("代码目录配置无法读取"); return [] }
        for root in roots {
            var stack: [(String, Int)] = [(root, 0)]
            while let (dir, depth) = stack.popLast() {
                visited += 1
                guard visited < 50_000, Date() < deadline else { warnings.append("完成标记搜索达到上限，部分目录未检查"); return out }
                guard let fd = SafeTree.openDirectory(dir) else { continue }
                let names = (try? SafeTree.names(fd)) ?? []
                close(fd)
                if dir != root, names.contains(Self.markerName) { out.append(dir); continue }
                guard depth < 6 else { continue }
                for name in names where !name.hasPrefix(".") && !skip.contains(name) {
                    var st = stat()
                    if lstat(dir + "/" + name, &st) == 0, st.st_mode & S_IFMT == S_IFDIR { stack.append((dir + "/" + name, depth + 1)) }
                }
            }
        }
        return out
    }

    // MARK: status (read-only)

    func status() throws -> ArchiveStatus {
        let config = try store.config(), jobs = try store.jobs()
        var warnings: [String] = []
        var targetState = ArchiveTargetState(configured: false, connected: false, path: nil, volumeUUID: nil, volumeName: nil,
                                             availableBytes: nil, reason: "未设置外置目标盘")
        if let t = config.target {
            switch resolveTarget(uuid: t.volumeUUID, relative: t.relativePath, rootFileID: t.rootFileID) {
            case .success(let r):
                targetState = ArchiveTargetState(configured: true, connected: true, path: r.path, volumeUUID: t.volumeUUID, volumeName: t.volumeName,
                                                 availableBytes: env.volumes.availableBytes(path: r.path), reason: "已连接")
                close(r.fd)
            case .failure(let e):
                targetState = ArchiveTargetState(configured: true, connected: false, path: nil, volumeUUID: t.volumeUUID, volumeName: t.volumeName,
                                                 availableBytes: nil, reason: e.localizedDescription)
            }
        }
        let held = Set(jobs.filter(\.holdsSource).map(\.sourcePath))
        let found = candidates(config: config, held: held, warnings: &warnings).map(\.summary)
        return ArchiveStatus(config: config, target: targetState, candidates: found, jobs: jobs, totals: totals(jobs), warnings: warnings)
    }

    func totals(_ jobs: [ArchiveJob]) -> ArchiveTotals {
        let done = jobs.filter { $0.phase == .done }
        let bytes = done.reduce(UInt64(0)) { total, job in
            let sum = total.addingReportingOverflow(job.bytes)
            return sum.overflow ? UInt64.max : sum.partialValue
        }
        let measured = done.compactMap(\.observedFreedBytes).reduce(Int64(0)) { total, delta in
            let sum = total.addingReportingOverflow(delta)
            return sum.overflow ? (delta < 0 ? Int64.min : Int64.max) : sum.partialValue
        }
        return ArchiveTotals(archivedItems: done.count, archivedBytes: bytes,
                             observedFreedBytes: measured,
                             inProgress: jobs.filter { !$0.phase.terminal && $0.phase != .attention }.count,
                             attention: jobs.filter { $0.phase == .attention && $0.acknowledgedAt == nil }.count,
                             keptBoth: jobs.filter { $0.phase == .kept }.count)
    }

    // MARK: run (mutation)

    func run() -> ArchiveRunSummary {
        var summary = ArchiveRunSummary()
        let config: ArchiveConfig, existing: [ArchiveJob]
        do { config = try store.config(); existing = try store.jobs() }
        catch { summary.stateError = true; summary.skippedReason = error.localizedDescription; return summary }
        let unfinished = existing.filter { !$0.phase.terminal && $0.phase != .attention }
        guard (config.target != nil && !config.handoffs.isEmpty) || !unfinished.isEmpty else {
            summary.skippedReason = config.target == nil ? "未设置外置目标盘" : "未设置交接目录"
            return summary
        }
        let pass: WaitingFileLock, lease: OperationLease
        do {
            try PrivateJSONFile.prepare(directory: store.directory)
            pass = try WaitingFileLock.acquire(path: store.directory.appendingPathComponent("pass.lock").path, wait: false)
        } catch { summary.skippedReason = "另一个归档进程正在运行"; return summary }
        do { lease = try OperationLease.acquire(path: env.state.appendingPathComponent("operation.lock").path) }
        catch { summary.skippedReason = "Roomy 的其他窗口或命令正在处理文件，下次再转存"; return summary }
        return withExtendedLifetime((pass, lease)) {
            let config: ArchiveConfig, unfinished: [ArchiveJob]
            do {
                config = try store.config()
                unfinished = try store.jobs().filter { !$0.phase.terminal && $0.phase != .attention }
            } catch { summary.stateError = true; summary.skippedReason = error.localizedDescription; return summary }
            summary.ran = true
            // 1. Resume interrupted work with the same checks as a fresh run.
            for job in unfinished { summary.outcomes.append(advance(job, config: config)) }
            // 2. New packages, only to the configured, connected target.
            guard let target = config.target else { return summary }
            let jobs: [ArchiveJob]
            do { jobs = try store.jobs() } catch { summary.stateError = true; summary.warnings.append(error.localizedDescription); return summary }
            let held = Set(jobs.filter(\.holdsSource).map(\.sourcePath))
            let ready = candidates(config: config, held: held, warnings: &summary.warnings).filter { $0.state == "ready" }
            guard !ready.isEmpty else { return summary }
            let resolved: ResolvedTarget
            switch resolveTarget(uuid: target.volumeUUID, relative: target.relativePath, rootFileID: target.rootFileID) {
            case .success(let r): resolved = r
            case .failure(let e): summary.warnings.append(e.localizedDescription); return summary
            }
            close(resolved.fd)
            var budget = config.maxBytesPerRun
            for candidate in ready {
                guard let manifest = candidate.manifest, let handoff = candidate.handoff else { continue }
                guard manifest.size <= budget else { summary.warnings.append(candidate.path + "：超过本轮转存上限，下次继续"); continue }
                guard let sourceVolume = env.volumes.volume(path: handoff.path), sourceVolume.uuid == handoff.volumeUUID else {
                    summary.warnings.append(candidate.path + "：源所在卷无法确认，源保留"); continue
                }
                guard sourceVolume.uuid != target.volumeUUID else { summary.warnings.append(candidate.path + "：与目标同卷，不转存"); continue }
                guard let free = env.volumes.availableBytes(path: resolved.path), free > manifest.size + max(1_073_741_824, manifest.size / 20) else {
                    summary.warnings.append(candidate.path + "：目标盘空间不足或无法读取，源保留"); continue
                }
                let now = env.now()
                let job = ArchiveJob(id: UUID().uuidString.lowercased(), sourcePath: candidate.path, handoffPath: handoff.path,
                                     createdAt: now, updatedAt: now, phase: .copying, targetVolumeUUID: target.volumeUUID,
                                     targetRelativeRoot: target.relativePath, targetRootFileID: target.rootFileID,
                                     sourceVolumeUUID: sourceVolume.uuid, manifest: manifest, sourceDirectoryInode: handoff.fileID)
                do { try store.updateJobs { $0.append(job); prune(&$0) } }
                catch { summary.stateError = true; summary.warnings.append("无法保存归档记录，未转存：\(error.localizedDescription)"); return summary }
                budget -= manifest.size
                summary.outcomes.append(advance(job, config: config))
            }
            return summary
        }
    }

    private func prune(_ jobs: inout [ArchiveJob]) {
        let cutoff = env.now().addingTimeInterval(-400 * 86400)
        jobs.removeAll { $0.phase.terminal && $0.updatedAt < cutoff }
        while jobs.count > 5000, let index = jobs.firstIndex(where: { $0.phase.terminal }) { jobs.remove(at: index) }
    }

    private func save(_ job: ArchiveJob) throws {
        var job = job
        job.updatedAt = env.now()
        try store.updateJobs { jobs in
            guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { throw storeError("归档记录已变化") }
            jobs[index] = job
        }
    }

    func finalPath(_ job: ArchiveJob) -> String? {
        guard let relative = job.finalRelativePath else { return nil }
        let root = env.volumes.mounted(uuid: job.targetVolumeUUID).map { $0.mountPoint + "/" + job.targetRelativeRoot }
        return (root ?? "[卷 \(job.targetVolumeUUID)]/" + job.targetRelativeRoot) + "/" + relative
    }

    private func outcome(_ job: ArchiveJob, _ message: String) -> ArchiveOutcome {
        ArchiveOutcome(jobID: job.id, sourcePath: job.sourcePath, phase: job.phase, message: message, bytes: job.bytes,
                       finalPath: finalPath(job), observedFreedBytes: job.observedFreedBytes)
    }

    /// Drive one job forward as far as is safe right now. Every phase is persisted
    /// before the next begins, so an interruption resumes at the same point.
    private func advance(_ initial: ArchiveJob, config: ArchiveConfig) -> ArchiveOutcome {
        var job = initial
        do {
            while true {
                switch job.phase {
                case .copying:
                    if try adoptCommitted(&job) { continue }
                    try authorize(job, config: config)
                    job.attempts += 1
                    try save(job)
                    try copy(&job)
                    try env.fault("afterCopy")
                    try commit(&job)
                    try env.fault("afterCommit")
                case .committed, .verified:
                    try verifyTarget(job)
                    if job.phase != .verified { job.phase = .verified; job.lastError = nil; try save(job) }
                    try env.fault("afterVerify")
                    try reclaim(&job, config: config)
                    return outcome(job, "已转存到外置盘并回收源文件")
                case .reclaiming:
                    try resumeReclaim(&job, config: config)
                    if job.phase == .done { return outcome(job, "已转存到外置盘并回收源文件") }
                case .done, .kept, .abandoned, .attention:
                    return outcome(job, job.lastError ?? "")
                }
            }
        } catch let back as PutBack {
            return outcome(job, back.message)
        } catch let failure as ArchiveFailure {
            switch failure {
            case .sourceChanged, .revoked:
                if job.phase == .copying {
                    // No verified copy exists: drop only our own partial file.
                    removeStaging(job)
                    job.phase = .abandoned
                } else if [.committed, .verified].contains(job.phase) {
                    job.phase = .kept   // the verified copy and the source both stay
                }
            case .corruptCopy:
                if job.phase != .reclaiming { job.phase = .attention }
            case .target, .deferred:
                break
            }
            job.lastError = failure.localizedDescription
            try? save(job)
            return outcome(job, job.lastError ?? failure.localizedDescription)
        } catch {
            job.lastError = "已中断，下次重试：" + error.localizedDescription
            try? save(job)
            return outcome(job, job.lastError!)
        }
    }

    private func target(for job: ArchiveJob) throws -> ResolvedTarget {
        switch resolveTarget(uuid: job.targetVolumeUUID, relative: job.targetRelativeRoot, rootFileID: job.targetRootFileID) {
        case .success(let r): return r
        case .failure(let e): throw e
        }
    }

    /// The authorization this job relies on must still hold right now: same
    /// registered pure hand-off folder on the same volume, path not protected.
    private func authorize(_ job: ArchiveJob, config: ArchiveConfig) throws {
        let current: ArchiveConfig
        do { current = try store.config() } catch { throw ArchiveFailure.deferred("归档配置无法读取；源保留") }
        guard let target = current.target, target.volumeUUID == job.targetVolumeUUID,
              target.rootFileID == job.targetRootFileID, target.relativePath == job.targetRelativeRoot else {
            throw ArchiveFailure.revoked("外盘授权已撤销或更换；源保留")
        }
        guard let handoff = current.handoffs.first(where: { $0.path == job.handoffPath }), handoff.volumeUUID == job.sourceVolumeUUID else {
            throw ArchiveFailure.revoked("交接目录授权已撤销；源保留")
        }
        if let problem = handoffProblem(handoff) { throw ArchiveFailure.revoked("交接目录已变化（\(problem)）；源保留") }
        if let problem = purityProblem(handoff.path) { throw ArchiveFailure.revoked("交接目录不再是纯交接目录（\(problem)）；源保留") }
        if let reason = pathBlocker(job.sourcePath) { throw ArchiveFailure.revoked("源进入保护范围（\(reason)）；源保留") }
    }

    private func openHandoff(_ job: ArchiveJob) throws -> Int32 {
        guard let fd = SafeTree.openDirectory(job.handoffPath) else { throw ArchiveFailure.deferred("交接目录无法安全打开；源保留") }
        var st = stat()
        let registered = (try? store.config())?.handoffs.first { $0.path == job.handoffPath && $0.volumeUUID == job.sourceVolumeUUID }
        guard let inode = job.sourceDirectoryInode ?? registered?.fileID, Self.privatelyWritable(fd), fstat(fd, &st) == 0, inode == st.st_ino,
              let volume = env.volumes.volume(path: job.handoffPath), volume.uuid == job.sourceVolumeUUID,
              volume.deviceID == volumeDeviceID(st.st_dev) else {
            close(fd); throw ArchiveFailure.deferred("源所在卷无法确认；源保留")
        }
        return fd
    }

    private func fullSync(_ fd: Int32) -> Bool { fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 }

    private func ensureDirectory(_ parent: Int32, _ name: String) throws -> Int32 {
        if mkdirat(parent, name, 0o700) != 0 && errno != EEXIST { throw ArchiveFailure.target("无法在目标盘创建目录：\(String(cString: strerror(errno)))") }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ArchiveFailure.target("目标盘目录不可用：\(name)") }
        guard Self.privatelyWritable(fd) else { close(fd); throw ArchiveFailure.target("目标子目录的权限不适合归档") }
        return fd
    }

    /// Our own unverified partial file only; a single unlink, never a tree.
    private func removeStaging(_ job: ArchiveJob) {
        guard case .success(let t) = resolveTarget(uuid: job.targetVolumeUUID, relative: job.targetRelativeRoot, rootFileID: job.targetRootFileID) else { return }
        defer { close(t.fd) }
        let staging = openat(t.fd, ".roomy-staging", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard staging >= 0 else { return }
        defer { close(staging) }
        var st = stat()
        if let inode = job.stagedInode, Self.privatelyWritable(staging),
           fstatat(staging, job.stagingName, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_ino == inode,
           st.st_nlink == 1, st.st_mode & S_IFMT == S_IFREG { unlinkat(staging, job.stagingName, 0) }
    }

    private func dayFolder(_ date: Date) -> String {
        let parts = env.calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Interrupted between the rename into place and saving it: find the staged
    /// file by its inode in the day folder instead of copying a second time.
    private func adoptCommitted(_ job: inout ArchiveJob) throws -> Bool {
        guard let inode = job.stagedInode, job.manifest.sha256 != nil else { return false }
        let target = try target(for: job)
        defer { close(target.fd) }
        var st = stat()
        if let staging = SafeTree.openDirectory(target.path + "/.roomy-staging") {
            defer { close(staging) }
            if fstatat(staging, job.stagingName, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_ino == inode { return false }
        }
        let day = dayFolder(job.updatedAt)
        guard let dayFD = SafeTree.openDirectory(target.path + "/" + day) else { return false }
        defer { close(dayFD) }
        for name in (try? SafeTree.names(dayFD)) ?? [] where fstatat(dayFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 && st.st_ino == inode {
            job.finalRelativePath = day + "/" + name
            job.phase = .committed
            try save(job)
            return true
        }
        return false
    }

    /// Copy data with a running SHA256, then extended attributes (including the
    /// resource fork), mode, user flags and times; compare attributes by digest.
    private func copy(_ job: inout ArchiveJob) throws {
        let target = try target(for: job)
        defer { close(target.fd) }
        let staging = try ensureDirectory(target.fd, ".roomy-staging")
        defer { close(staging) }
        removeStaging(job)
        let handoff = try openHandoff(job)
        defer { close(handoff) }
        let src = openat(handoff, job.manifest.name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard src >= 0 else { throw errno == ENOENT ? ArchiveFailure.sourceChanged("源文件已不在") : ArchiveFailure.deferred("源文件无法打开") }
        defer { close(src) }
        var st = stat()
        guard fstat(src, &st) == 0, sameSource(st, job.manifest) else { throw ArchiveFailure.sourceChanged("身份或修改时间不同") }
        let dst = openat(staging, job.stagingName, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard dst >= 0 else { throw ArchiveFailure.target("目标盘写入失败：\(String(cString: strerror(errno)))") }
        defer { close(dst) }
        var partial = stat()
        guard fstat(dst, &partial) == 0 else { throw ArchiveFailure.target("暂存文件身份无法确认") }
        job.stagedInode = partial.st_ino
        job.manifest.sha256 = nil
        try save(job)
        var hasher = SHA256Stream()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var total: UInt64 = 0
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(src, $0.baseAddress, $0.count) }
            if n < 0 { if errno == EINTR { continue }; throw ArchiveFailure.deferred("读取源文件失败") }
            if n == 0 { break }
            hasher.update(buffer, count: n)
            total += UInt64(n)
            var offset = 0
            while offset < n {
                let w = buffer.withUnsafeBytes { Darwin.write(dst, $0.baseAddress! + offset, n - offset) }
                if w <= 0 { if w < 0 && errno == EINTR { continue }; throw ArchiveFailure.target("目标盘写入失败：\(String(cString: strerror(errno)))") }
                offset += w
            }
            try env.fault("copyChunk")
        }
        guard total == job.manifest.size, fstat(src, &st) == 0, sameSource(st, job.manifest) else { throw ArchiveFailure.sourceChanged("复制期间被写入") }
        guard fcopyfile(src, dst, nil, copyfile_flags_t(COPYFILE_XATTR)) == 0 else { throw ArchiveFailure.target("扩展属性（含资源分叉）复制失败；源保留") }
        let source: XattrDigest, copied: XattrDigest
        do { source = try Self.xattrs(src); copied = try Self.xattrs(dst) }
        catch { throw ArchiveFailure.target("扩展属性无法读取；源保留") }
        guard source == copied else { throw ArchiveFailure.target("目标盘未完整保存扩展属性（含资源分叉）；源保留") }
        var times = [timespec(tv_sec: Int(job.manifest.mtime), tv_nsec: Int(job.manifest.mtimeNanos)),
                     timespec(tv_sec: Int(job.manifest.mtime), tv_nsec: Int(job.manifest.mtimeNanos))]
        guard fchmod(dst, mode_t(job.manifest.mode)) == 0, futimens(dst, &times) == 0,
              job.manifest.flags == 0 || fchflags(dst, job.manifest.flags & 0xffff) == 0 else { throw ArchiveFailure.target("目标盘未能保存文件属性") }
        guard fullSync(dst), fullSync(staging) else { throw ArchiveFailure.target("目标盘未能持久保存") }
        var staged = stat()
        guard fstat(dst, &staged) == 0 else { throw ArchiveFailure.target("目标盘副本不可读取") }
        job.manifest.sha256 = hasher.hex()
        job.manifest.xattrDigest = source.digest
        job.manifest.xattrNames = source.names
        job.stagedInode = staged.st_ino
        try save(job)
    }

    /// Atomically place the staged copy; never replaces an existing name.
    private func commit(_ job: inout ArchiveJob) throws {
        let target = try target(for: job)
        defer { close(target.fd) }
        let manifests = try ensureDirectory(target.fd, ".roomy-manifests")
        defer { close(manifests) }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        let record = try encoder.encode(TargetManifest(id: job.id, source: job.sourcePath, createdAt: job.createdAt, file: job.manifest))
        let manifestName = job.id + ".json"
        let mf = openat(manifests, manifestName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if mf >= 0 {
            let written = record.withUnsafeBytes { Darwin.write(mf, $0.baseAddress, $0.count) }
            let synced = fullSync(mf)
            close(mf)
            guard written == record.count, synced, fullSync(manifests) else { throw ArchiveFailure.target("目标盘清单未能持久保存") }
        } else {
            guard errno == EEXIST else { throw ArchiveFailure.target("无法在目标盘保存清单") }
            let prior = openat(manifests, manifestName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard prior >= 0 else { throw ArchiveFailure.target("目标清单无法核对") }
            defer { close(prior) }
            var st = stat()
            var bytes = [UInt8](repeating: 0, count: record.count)
            guard fstat(prior, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
                  st.st_size == record.count, read(prior, &bytes, bytes.count) == bytes.count, Data(bytes) == record,
                  fullSync(prior), fullSync(manifests) else { throw ArchiveFailure.target("已存在的目标清单无法核对") }
        }
        let day = dayFolder(job.updatedAt)
        let dayFD = try ensureDirectory(target.fd, day)
        defer { close(dayFD) }
        let staging = try ensureDirectory(target.fd, ".roomy-staging")
        defer { close(staging) }
        var st = stat()
        guard fstatat(staging, job.stagingName, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_ino == job.stagedInode else { throw ArchiveFailure.target("暂存副本不存在") }
        let base = job.manifest.name
        let ext = Self.packageFormats.first { base.lowercased().hasSuffix($0.suffix) }?.suffix.count ?? 0
        let stem = String(base.dropLast(ext)), suffix = String(base.suffix(ext))
        for attempt in 1...999 {
            let name = attempt == 1 ? base : "\(stem) (\(attempt))\(suffix)"
            if renameatx_np(staging, job.stagingName, dayFD, name, UInt32(RENAME_EXCL)) == 0 {
                guard fullSync(dayFD), fullSync(staging) else { throw ArchiveFailure.target("目标盘未能持久保存") }
                job.finalRelativePath = day + "/" + name
                job.phase = .committed; job.lastError = nil
                try save(job)
                return
            }
            guard errno == EEXIST else { throw ArchiveFailure.target("无法放入归档目录：\(String(cString: strerror(errno)))") }
        }
        throw ArchiveFailure.target("归档目录中同名项目过多")
    }

    /// Re-read the committed copy from the external disk (uncached) and compare
    /// size, mode, mtime, SHA256 and every extended attribute.
    private func verifyTarget(_ job: ArchiveJob) throws {
        guard let relative = job.finalRelativePath else { throw ArchiveFailure.deferred("缺少目标位置") }
        let target = try target(for: job)
        defer { close(target.fd) }
        let parts = relative.split(separator: "/").map(String.init)
        let day = openat(target.fd, parts[0], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard day >= 0 else { throw ArchiveFailure.corruptCopy("目标日期目录缺失") }
        defer { close(day) }
        let fd = openat(day, parts[1], O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw ArchiveFailure.corruptCopy("目标副本缺失") }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1, st.st_ino == job.stagedInode,
              st.st_flags == job.manifest.flags, st.st_size >= 0, UInt64(st.st_size) == job.manifest.size,
              UInt16(st.st_mode & 0o7777) == job.manifest.mode, Int64(st.st_mtimespec.tv_sec) == job.manifest.mtime else {
            throw ArchiveFailure.corruptCopy("大小、权限或修改时间不同")
        }
        let hash: String, attributes: XattrDigest
        do { hash = try SafeTree.sha256(fd: fd, uncached: true); attributes = try Self.xattrs(fd) }
        catch { throw ArchiveFailure.target("目标副本暂不可读取；源保留") }
        guard hash == job.manifest.sha256 else { throw ArchiveFailure.corruptCopy("SHA256") }
        guard attributes.digest == job.manifest.xattrDigest else { throw ArchiveFailure.corruptCopy("扩展属性") }
    }

    /// Full source checks: identity, content hash, attributes. Used by both a
    /// fresh reclaim and a resumed one.
    private func checkSource(_ handoff: Int32, name: String, job: ArchiveJob, checkCtime: Bool) throws {
        let fd = openat(handoff, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw ArchiveFailure.sourceChanged(errno == ENOENT ? "已不在原处" : "无法打开") }
        defer { close(fd) }
        var st = stat()
        guard Self.privatelyWritable(fd), fstat(fd, &st) == 0, sameSource(st, job.manifest, checkCtime: checkCtime) else { throw ArchiveFailure.sourceChanged("身份或修改时间不同") }
        let hash: String, attributes: XattrDigest
        do { hash = try SafeTree.sha256(fd: fd); attributes = try Self.xattrs(fd) }
        catch { throw ArchiveFailure.deferred("源文件暂不可读取；源保留") }
        guard hash == job.manifest.sha256, attributes.digest == job.manifest.xattrDigest,
              fstat(fd, &st) == 0, sameSource(st, job.manifest, checkCtime: checkCtime) else { throw ArchiveFailure.sourceChanged("内容或扩展属性不同") }
    }

    private func notOpen(_ paths: [String]) throws {
        guard let open = env.openFiles() else { throw ArchiveFailure.deferred("无法确认文件是否被打开；副本已校验，源暂保留") }
        if paths.contains(where: open.contains) { throw ArchiveFailure.deferred("源文件正被使用；副本已校验，源暂保留") }
    }

    /// Rename the one source file to a private name in the same folder, check it
    /// once more, then unlink that single file. Nothing else is ever removed.
    private func reclaim(_ job: inout ArchiveJob, config: ArchiveConfig) throws {
        try authorize(job, config: config)
        let handoff = try openHandoff(job)
        defer { close(handoff) }
        try checkSource(handoff, name: job.manifest.name, job: job, checkCtime: true)
        try notOpen([job.sourcePath])
        job.freeBefore = env.volumes.availableBytes(path: job.handoffPath)
        job.phase = .reclaiming
        try save(job)
        guard renameatx_np(handoff, job.manifest.name, handoff, job.reclaimName, UInt32(RENAME_EXCL)) == 0 else {
            let reason = String(cString: strerror(errno))
            job.phase = .verified
            throw ArchiveFailure.deferred("源文件无法移交回收：\(reason)")
        }
        _ = fullSync(handoff)
        try env.fault("afterReclaimRename")
        try finishReclaim(&job, handoff: handoff, config: config)
    }

    private func putBack(_ job: inout ArchiveJob, handoff: Int32, phase: ArchivePhase, _ message: String) throws {
        if renameatx_np(handoff, job.reclaimName, handoff, job.manifest.name, UInt32(RENAME_EXCL)) == 0 {
            _ = fullSync(handoff)
            job.phase = phase; job.lastError = message + "；源已放回原处"
        } else {
            job.phase = .attention; job.lastError = message + "；原名已被占用，源保留在 \(job.reclaimName)，请核对"
        }
        try save(job)
    }

    private func finishReclaim(_ job: inout ArchiveJob, handoff: Int32, config: ArchiveConfig) throws {
        // Everything is re-checked on the private name; any doubt puts it back.
        do {
            try authorize(job, config: config)
            try env.fault("beforeUnlink")
            try verifyTarget(job)
            try checkSource(handoff, name: job.reclaimName, job: job, checkCtime: false)
            try notOpen([job.sourcePath, job.handoffPath + "/" + job.reclaimName])
            try authorize(job, config: config)
        } catch let failure as ArchiveFailure {
            switch failure {
            case .target, .deferred: try putBack(&job, handoff: handoff, phase: .verified, failure.localizedDescription)
            case .corruptCopy: try putBack(&job, handoff: handoff, phase: .attention, failure.localizedDescription)
            case .sourceChanged, .revoked: try putBack(&job, handoff: handoff, phase: .kept, failure.localizedDescription)
            }
            throw PutBack(message: job.lastError ?? failure.localizedDescription)
        }
        var st = stat()
        guard fstatat(handoff, job.reclaimName, &st, AT_SYMLINK_NOFOLLOW) == 0, sameSource(st, job.manifest, checkCtime: false),
              unlinkat(handoff, job.reclaimName, 0) == 0 else {
            throw ArchiveFailure.deferred("源文件回收未完成：\(String(cString: strerror(errno)))")
        }
        _ = fullSync(handoff)
        job.freeAfter = env.volumes.availableBytes(path: job.handoffPath)
        job.phase = .done; job.completedAt = env.now(); job.lastError = nil
        try save(job)
    }

    private func resumeReclaim(_ job: inout ArchiveJob, config: ArchiveConfig) throws {
        let handoff = try openHandoff(job)
        defer { close(handoff) }
        var st = stat()
        if fstatat(handoff, job.reclaimName, &st, AT_SYMLINK_NOFOLLOW) == 0 {
            guard st.st_mode & S_IFMT == S_IFREG, st.st_ino == job.manifest.inode else {
                job.phase = .attention; job.lastError = "回收文件身份不符，未删除"; try save(job); return
            }
            try finishReclaim(&job, handoff: handoff, config: config)
            return
        }
        if fstatat(handoff, job.manifest.name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_ino == job.manifest.inode {
            job.phase = .verified; try save(job); return   // the rename never happened
        }
        // The private file is gone and the original name is not ours: the unlink completed.
        job.freeAfter = env.volumes.availableBytes(path: job.handoffPath)
        job.phase = .done; job.completedAt = env.now(); job.lastError = nil
        try save(job)
    }

    /// Hand-off folders, for optional size statistics.
    func artifactPaths() -> [String]? {
        guard let config = try? store.config(), !config.handoffs.isEmpty else { return nil }
        return config.handoffs.map(\.path)
    }
}

/// The source was put back after a failed last check; phase and message are final.
struct PutBack: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct XattrDigest: Equatable {
    let names: [String]
    let digest: String
}

/// Written next to the archive on the external disk so the copy can be checked
/// without Roomy's local state.
struct TargetManifest: Codable {
    let id: String
    let source: String
    let createdAt: Date
    let file: ArchiveFileManifest
}

struct SHA256Stream {
    private var hasher = SHA256()
    mutating func update(_ buffer: [UInt8], count: Int) {
        buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(count))) }
    }
    func hex() -> String { hasher.finalize().map { String(format: "%02x", $0) }.joined() }
}
