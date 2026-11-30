// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// Volume model for private temporary directories: path prefix -> UUID. The
/// reported st_dev is the real one, so the UUID-to-device binding stays honest.
final class IdentityFakeVolumes: VolumeResolving, @unchecked Sendable {
    var mapping: [(prefix: String, uuid: String)] = []
    var failLookups = false
    func volume(path: String) -> VolumeInfo? {
        guard !failLookups, let match = mapping.filter({ path == $0.prefix || path.hasPrefix($0.prefix + "/") }).max(by: { $0.prefix.count < $1.prefix.count }) else { return nil }
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return VolumeInfo(uuid: match.uuid, mountPoint: match.prefix, deviceID: volumeDeviceID(st.st_dev), isInternal: true)
    }
    func mounted(uuid: String) -> VolumeInfo? { mapping.first { $0.uuid == uuid }.flatMap { volume(path: $0.prefix) } }
    func dataVolume() -> VolumeInfo? { nil }
    func availableBytes(path: String) -> UInt64? { nil }
}

private func expect(_ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "expectation failed", line: UInt = #line) throws {
    if !(try condition()) { preconditionFailure("line \(line): " + message()) }
}

@main
struct CodeRootVolumeIdentityTests {
    static func main() throws {
        let fm = FileManager.default
        let root = "/private/tmp/roomy-root-identity-\(UUID().uuidString)"
        try fm.createDirectory(atPath: root + "/home/code/project", withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: root) }
        let home = root + "/home", code = home + "/code"
        let volumes = IdentityFakeVolumes()
        volumes.mapping = [(root, "11111111-1111-1111-1111-111111111111")]
        let url = URL(fileURLWithPath: root + "/settings/code-roots.json")
        let store = CodeRootStore(url: url, home: home, volumes: volumes)
        try store.add(paths: [code])
        let saved = try store.records()
        try expect(saved.count == 1 && saved[0].volumeUUID == "11111111-1111-1111-1111-111111111111", "new records keep the stable volume UUID")
        var st = stat(); try expect(lstat(code, &st) == 0)
        let realDevice = volumeDeviceID(st.st_dev)

        // Simulate a reboot/remount of the same volume: the saved st_dev is now stale.
        func writeRecords(_ records: [SavedCodeRoot]) throws {
            struct Doc: Codable { let version: Int; let roots: [SavedCodeRoot]; let chosen: Bool }
            try JSONEncoder().encode(Doc(version: 1, roots: records, chosen: true)).write(to: url)
        }
        let staleDevice = realDevice ^ 0x5a5a
        try writeRecords([SavedCodeRoot(path: code, deviceID: staleDevice, fileID: saved[0].fileID, volumeUUID: saved[0].volumeUUID)])
        let before = try Data(contentsOf: url)
        var status = try store.statuses()
        try expect(status[0].state == "available" && status[0].identity == "volume", "same volume after remount must still scan: \(status)")
        try expect(try store.availableRoots() == [code])
        try expect(CodeRoots.configuration(store: store, automatic: []).roots == [code], "scan scope includes the remounted root")
        let active = try store.activeRecords()
        try expect(active[0].deviceID == realDevice, "execution checks use this mount's st_dev")
        try expect(try Data(contentsOf: url) == before, "reads never rewrite the user's settings")

        // Another volume, same path and inode: refused.
        volumes.mapping = [(root, "22222222-2222-2222-2222-222222222222")]
        status = try store.statuses()
        try expect(status[0].state == "changed", "a different volume must be refused")
        try expect(try store.activeRecords()[0].deviceID == .max, "unverified roots carry an impossible device so execution refuses")
        volumes.mapping = [(root, "11111111-1111-1111-1111-111111111111")]
        // UUID lookup failing (uncertain) is refused too.
        volumes.failLookups = true
        try expect(try store.statuses()[0].state == "changed", "unknown volume identity must be refused")
        volumes.failLookups = false

        // Legacy record (no UUID): only accepted while st_dev and inode match exactly.
        try writeRecords([SavedCodeRoot(path: code, deviceID: realDevice, fileID: saved[0].fileID)])
        try expect(try store.statuses()[0].state == "available" && (try store.statuses()[0].identity) == "legacy")
        try writeRecords([SavedCodeRoot(path: code, deviceID: staleDevice, fileID: saved[0].fileID)])
        try expect(try store.statuses()[0].state == "changed", "legacy record with a new st_dev cannot be trusted")
        try expect(try store.upgradeLegacyRecords().isEmpty, "an unreliable legacy record is not upgraded")
        try writeRecords([SavedCodeRoot(path: code, deviceID: realDevice, fileID: saved[0].fileID)])
        try expect(try store.upgradeLegacyRecords() == [code], "explicit upgrade adds the UUID when identity is exact")
        try expect(try store.records()[0].volumeUUID == "11111111-1111-1111-1111-111111111111")

        // Replaced directory (new inode) is refused even on the right volume.
        try writeRecords([SavedCodeRoot(path: code, deviceID: staleDevice, fileID: saved[0].fileID, volumeUUID: saved[0].volumeUUID)])
        try fm.moveItem(atPath: code, toPath: home + "/code-old")
        try fm.createDirectory(atPath: code, withIntermediateDirectories: true)
        try expect(try store.statuses()[0].state == "changed", "replacement directory must be refused")
        try fm.removeItem(atPath: code)
        // Symlink in place of the directory, pointing at the original inode: refused.
        try fm.createSymbolicLink(atPath: code, withDestinationPath: home + "/code-old")
        try expect(try store.statuses()[0].state == "changed", "symlink must be refused")
        try fm.removeItem(atPath: code)
        // Symlinked parent: refused.
        try fm.moveItem(atPath: home + "/code-old", toPath: root + "/elsewhere")
        try fm.moveItem(atPath: home, toPath: root + "/home-real")
        try fm.createSymbolicLink(atPath: home, withDestinationPath: root + "/home-real")
        try fm.moveItem(atPath: root + "/elsewhere", toPath: root + "/home-real/code")
        try expect(try store.statuses()[0].state == "changed", "path through a symlinked parent must be refused")

        // Real system volumes: a private temporary directory resolves to the data volume UUID.
        let system = SystemVolumes()
        let tmp = system.volume(path: root + "/home-real/code"), data = system.dataVolume()
        try expect(tmp != nil && data != nil && tmp!.uuid == data!.uuid && !tmp!.uuid.isEmpty, "real volume UUID lookup")
        try expect(system.mounted(uuid: data!.uuid)?.uuid == data!.uuid)
        try expect(system.mounted(uuid: UUID().uuidString) == nil)
        print("CodeRootVolumeIdentityTests passed")
    }
}
