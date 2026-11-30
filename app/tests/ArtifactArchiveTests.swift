// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

private func expect(_ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "expectation failed", line: UInt = #line) throws {
    if !(try condition()) { preconditionFailure("line \(line): " + message()) }
}

/// Private temporary folders standing in for volumes: prefix -> UUID. st_dev is
/// the real one so every UUID-to-device binding check runs as in production.
private final class FakeVolumes: VolumeResolving, @unchecked Sendable {
    struct Volume { var prefix: String; var uuid: String; var isInternal: Bool? }
    var volumes: [Volume] = []
    var connected = Set<String>()
    var dataUUID = ""
    var free: (String) -> UInt64? = { _ in 500 * 1_073_741_824 }
    func volume(path: String) -> VolumeInfo? {
        guard let v = volumes.filter({ path == $0.prefix || path.hasPrefix($0.prefix + "/") }).max(by: { $0.prefix.count < $1.prefix.count }),
              v.uuid == dataUUID || connected.contains(v.uuid) else { return nil }
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return VolumeInfo(uuid: v.uuid, mountPoint: v.prefix, deviceID: volumeDeviceID(st.st_dev), name: "Fake", isInternal: v.isInternal)
    }
    func mounted(uuid: String) -> VolumeInfo? { volumes.first { $0.uuid == uuid }.flatMap { volume(path: $0.prefix) } }
    func dataVolume() -> VolumeInfo? { mounted(uuid: dataUUID) }
    func availableBytes(path: String) -> UInt64? { volume(path: path).flatMap { free($0.uuid) } }
}

private final class Knobs: @unchecked Sendable {
    var now = Date().addingTimeInterval(7200)
    var open: Set<String>? = []
    var protected: [String] = []
    var protectionUnreadable = false
    var failAt: String?
    var hook: ((String) throws -> Void)?
    var openHook: (() -> Set<String>?)?
}

private struct Interrupted: Error {}

@main
struct ArtifactArchiveTests {
    static func sha(_ path: String) -> String {
        let fd = open(path, O_RDONLY); defer { close(fd) }
        return try! SafeTree.sha256(fd: fd)
    }
    static func zip(_ path: String, size: Int = 200_000, seed: UInt8 = 1) {
        var bytes: [UInt8] = [0x50, 0x4b, 0x03, 0x04]
        bytes += (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }
        bytes += [0x50, 0x4b, 0x05, 0x06] + [UInt8](repeating: 0, count: 18)
        FileManager.default.createFile(atPath: path, contents: Data(bytes))
    }
    static func tgz(_ path: String, size: Int = 50_000, seed: UInt8 = 7) {
        FileManager.default.createFile(atPath: path, contents: Data([0x1f, 0x8b, 0x08, 0x00] + (0..<size).map { UInt8(truncatingIfNeeded: $0 ^ Int(seed)) }))
    }
    static func xattr(_ path: String, _ name: String, _ value: String) {
        let data = Array(value.utf8)
        precondition(setxattr(path, name, data, data.count, 0, XATTR_NOFOLLOW) == 0, "setxattr \(name)")
    }
    static func getxattr(_ path: String, _ name: String) -> String? {
        let n = Darwin.getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard n >= 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: n)
        _ = Darwin.getxattr(path, name, &buffer, n, 0, XATTR_NOFOLLOW)
        return String(decoding: buffer, as: UTF8.self)
    }
    static func ready(_ path: String) { FileManager.default.createFile(atPath: path + ".roomy-ready", contents: Data()) }

    static func main() throws {
        let fm = FileManager.default
        let root = "/private/tmp/roomy-archive-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }
        let data = root + "/Data", ext = root + "/Ext", ext2 = root + "/Ext2"
        let home = data + "/Home", handoff = home + "/Handoff", code = home + "/code", repo = code + "/repo"
        let sessions = home + "/.codex/sessions", claude = home + "/.claude/projects/p"
        for dir in [handoff, repo + "/.git", repo + "/build", sessions, claude, ext + "/Archive", ext2 + "/Archive", home + "/Other/sub"] {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        try Data("session transcript".utf8).write(to: URL(fileURLWithPath: sessions + "/rollout.jsonl"))
        try Data("claude transcript".utf8).write(to: URL(fileURLWithPath: claude + "/s.jsonl"))
        zip(repo + "/build/app.zip"); zip(sessions + "/old.zip")
        let protectedFiles = [sessions + "/rollout.jsonl", sessions + "/old.zip", claude + "/s.jsonl", repo + "/build/app.zip"]
        let protectedHashes = protectedFiles.map(sha)

        let D = "D0000000-0000-0000-0000-000000000001", E = "E0000000-0000-0000-0000-000000000002", F = "F0000000-0000-0000-0000-000000000003"
        let volumes = FakeVolumes()
        volumes.dataUUID = D
        volumes.volumes = [.init(prefix: data, uuid: D, isInternal: true), .init(prefix: ext, uuid: E, isInternal: false), .init(prefix: ext2, uuid: F, isInternal: false)]
        volumes.connected = [E]
        // Source free space follows what really sits in the hand-off folder.
        volumes.free = { uuid in
            guard uuid == D else { return 500 * 1_073_741_824 }
            let used = ((try? fm.contentsOfDirectory(atPath: handoff)) ?? []).reduce(UInt64(0)) { total, name in
                total + ((try? fm.attributesOfItem(atPath: handoff + "/" + name)[.size] as? UInt64) ?? 0)
            }
            return 100 * 1_073_741_824 - used
        }
        let knobs = Knobs()
        let state = URL(fileURLWithPath: data + "/State")
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        var env = ArchiveEnvironment(home: home, state: state, isProtected: { path in
            if knobs.protectionUnreadable { throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "protection list unreadable"]) }
            return knobs.protected.contains { path == $0 || path.hasPrefix($0 + "/") }
        })
        env.volumes = volumes
        env.now = { knobs.now }
        env.calendar = calendar
        env.openFiles = { knobs.openHook?() ?? knobs.open }
        env.codeRoots = { [code] }
        env.fault = { point in
            if knobs.failAt == point { knobs.failAt = nil; throw Interrupted() }
            try knobs.hook?(point)
        }
        let archive = ArtifactArchive(environment: env)
        func copies(_ stem: String) -> [String] {
            let target = ext + "/Archive"
            return ((try? fm.contentsOfDirectory(atPath: target)) ?? []).filter { !$0.hasPrefix(".") }.flatMap { day in
                ((try? fm.contentsOfDirectory(atPath: target + "/" + day)) ?? []).filter { $0.hasPrefix(stem) }.map { target + "/" + day + "/" + $0 }
            }
        }
        func job(_ path: String) throws -> ArchiveJob? { try archive.store.jobs().last { $0.sourcePath == path } }

        // --- Configuration is explicit and strict -------------------------------------------------
        try expect(try archive.status().target.configured == false && !fm.fileExists(atPath: state.path), "status is read-only")
        try expect(archive.run().skippedReason != nil && !fm.fileExists(atPath: state.path), "unconfigured run does nothing")
        for bad in [home + "/Other", ext] { do { _ = try archive.chooseTarget(path: bad); preconditionFailure("bad target \(bad)") } catch {} }
        volumes.volumes[1].isInternal = nil
        do { _ = try archive.chooseTarget(path: ext + "/Archive"); preconditionFailure("unknown internal flag accepted") } catch {}
        volumes.volumes[1].isInternal = false
        _ = try archive.chooseTarget(path: ext + "/Archive")
        for bad in [sessions, claude, home, repo + "/build", code, home + "/Other", root + "/nope"] {
            do { _ = try archive.addHandoff(path: bad); preconditionFailure("bad hand-off accepted: \(bad)") } catch {}
        }
        _ = try archive.addHandoff(path: handoff)
        try expect(try archive.store.config().handoffs.map(\.path) == [handoff])

        // --- A finished package with a marker: verified copy, single-file reclaim ------------------
        let first = handoff + "/release-1.zip"
        zip(first); xattr(first, "com.apple.ResourceFork", "resource-fork-bytes"); xattr(first, "com.example.tag", "build-42")
        ready(first)
        let firstHash = sha(first)
        try Data("keep".utf8).write(to: URL(fileURLWithPath: handoff + "/notes.txt"))
        var summary = archive.run()
        try expect(summary.ran && summary.outcomes.count == 1 && summary.outcomes[0].phase == .done, "\(summary)")
        try expect(!fm.fileExists(atPath: first), "source reclaimed")
        try expect(fm.fileExists(atPath: first + ".roomy-ready"), "only the verified package is unlinked; the marker is left alone")
        try expect(fm.fileExists(atPath: handoff + "/notes.txt"), "non-package files are never moved")
        let firstCopy = copies("release-1")
        try expect(firstCopy.count == 1 && sha(firstCopy[0]) == firstHash, "copy matches SHA256")
        try expect(getxattr(firstCopy[0], "com.apple.ResourceFork") == "resource-fork-bytes" && getxattr(firstCopy[0], "com.example.tag") == "build-42",
                   "resource fork and xattrs preserved")
        try expect((summary.outcomes[0].observedFreedBytes ?? 0) > 0, "actual free-space change recorded")
        try expect(fm.fileExists(atPath: ext + "/Archive/.roomy-manifests/\(summary.outcomes[0].jobID).json"), "manifest kept on the target")
        let status = try archive.status()
        try expect(status.totals.archivedItems == 1 && status.totals.observedFreedBytes > 0)

        // A prior user file at a reserved destination must survive a retry.
        let collision = handoff + "/collision.zip"
        zip(collision)
        knobs.failAt = "afterCopy"
        _ = archive.run()
        let interrupted = try job(collision)!
        let manifestURL = URL(fileURLWithPath: ext + "/Archive/.roomy-manifests/" + interrupted.id + ".json")
        let unrelated = Data("keep existing file".utf8)
        try unrelated.write(to: manifestURL, options: .withoutOverwriting)
        _ = archive.run()
        try expect(try Data(contentsOf: manifestURL) == unrelated && fm.fileExists(atPath: collision))
        try fm.removeItem(at: manifestURL)
        _ = archive.run()
        try expect(try job(collision)?.phase == .done)

        // --- Settling, in use, unknown open state --------------------------------------------------
        let settling = handoff + "/nightly.tgz"
        tgz(settling)
        knobs.now = Date()
        summary = archive.run()
        try expect(fm.fileExists(atPath: settling) && copies("nightly").isEmpty, "recently written package waits")
        knobs.now = Date().addingTimeInterval(7200)
        knobs.open = [settling]
        _ = archive.run()
        try expect(fm.fileExists(atPath: settling) && copies("nightly").isEmpty, "open package is kept")
        knobs.open = nil
        _ = archive.run()
        try expect(fm.fileExists(atPath: settling) && copies("nightly").isEmpty, "unknown open state keeps the source")
        knobs.open = []

        // --- Disconnected, swapped disk, recreated target folder -----------------------------------
        volumes.connected = []
        summary = archive.run()
        try expect(fm.fileExists(atPath: settling) && copies("nightly").isEmpty && !summary.warnings.isEmpty, "disconnected disk keeps source")
        volumes.connected = [F]
        volumes.volumes[1].uuid = "AAAAAAAA-0000-0000-0000-00000000000A"   // a different disk mounted at the same place
        volumes.connected.insert("AAAAAAAA-0000-0000-0000-00000000000A")
        _ = archive.run()
        try expect(fm.fileExists(atPath: settling) && copies("nightly").isEmpty, "swapped disk refused")
        volumes.volumes[1].uuid = E; volumes.connected = [E]
        try fm.moveItem(atPath: ext + "/Archive", toPath: ext + "/Archive-real")
        try fm.createDirectory(atPath: ext + "/Archive", withIntermediateDirectories: false)
        _ = archive.run()
        try expect(fm.fileExists(atPath: settling) && fm.contentsOfDirectory(atPath: ext + "/Archive").isEmpty, "recreated target folder refused")
        try fm.removeItem(atPath: ext + "/Archive"); try fm.moveItem(atPath: ext + "/Archive-real", toPath: ext + "/Archive")
        summary = archive.run()
        try expect(!fm.fileExists(atPath: settling) && copies("nightly").count == 1, "reconnected: archived \(summary)")

        // --- Interruption at every phase, then resume ----------------------------------------------
        for (index, point) in ["copyChunk", "afterCopy", "afterCommit", "afterVerify", "afterReclaimRename", "beforeUnlink"].enumerated() {
            let path = handoff + "/fault-\(index).zip"
            zip(path, size: 1_500_000, seed: UInt8(index + 10)); ready(path)
            let hash = sha(path)
            knobs.failAt = point
            summary = archive.run()
            try expect(knobs.failAt == nil, "fault \(point) reached")
            let current = try job(path)
            try expect(current != nil && current!.phase != .done, "\(point): interrupted")
            try expect(fm.fileExists(atPath: path) || fm.fileExists(atPath: handoff + "/" + current!.reclaimName), "\(point): source still present")
            summary = archive.run()
            try expect(try job(path)?.phase == .done, "\(point): resumed to done: \(summary)")
            let made = copies("fault-\(index)")
            try expect(made.count == 1 && sha(made[0]) == hash, "\(point): exactly one verified copy: \(made)")
            try expect(!fm.fileExists(atPath: path) && !(try fm.contentsOfDirectory(atPath: handoff)).contains { $0.hasPrefix(".roomy-reclaim") }, "\(point): reclaimed")
        }

        // --- Source written after verification: both kept, re-archived later ----------------------
        let edited = handoff + "/edited.zip"
        zip(edited, seed: 99); ready(edited)
        let editedOld = sha(edited)
        knobs.hook = { point in
            guard point == "afterVerify" else { return }
            knobs.hook = nil
            let h = FileHandle(forWritingAtPath: edited)!; h.seekToEndOfFile(); h.write(Data("late write".utf8)); h.closeFile()
        }
        summary = archive.run()
        try expect(try job(edited)?.phase == .kept && fm.fileExists(atPath: edited) && sha(edited) != editedOld, "changed source kept")
        try expect(copies("edited").count == 1 && sha(copies("edited")[0]) == editedOld, "verified copy retained, not deleted")
        try fm.removeItem(atPath: edited + ".roomy-ready")
        let editedNew = sha(edited)
        _ = archive.run()
        try expect(!fm.fileExists(atPath: edited) && copies("edited").count == 2 && copies("edited").map(sha).contains(editedNew), "new version archived without overwrite")

        // --- Write to the private reclaim name: put back, never unlinked ---------------------------
        let raced = handoff + "/raced.zip"
        zip(raced, seed: 55); ready(raced)
        knobs.hook = { point in
            guard point == "afterReclaimRename", let j = try? archive.store.jobs().last(where: { $0.sourcePath == raced }) else { return }
            knobs.hook = nil
            let h = FileHandle(forWritingAtPath: handoff + "/" + j.reclaimName)!; h.seekToEndOfFile(); h.write(Data("writer".utf8)); h.closeFile()
        }
        _ = archive.run()
        try expect(try job(raced)?.phase == .kept && fm.fileExists(atPath: raced), "racing writer: source put back")
        try expect((try Data(contentsOf: URL(fileURLWithPath: raced))).suffix(6) == Data("writer".utf8), "the late write survives")
        try fm.removeItem(atPath: raced)

        // --- Authorization revoked / protection added mid-run --------------------------------------
        let revoked = handoff + "/revoked.zip"
        zip(revoked, seed: 66); ready(revoked)
        knobs.hook = { point in if point == "afterVerify" { knobs.hook = nil; _ = try archive.removeHandoff(path: handoff) } }
        _ = archive.run()
        try expect(try job(revoked)?.phase == .kept && fm.fileExists(atPath: revoked), "revoked hand-off keeps source")
        _ = try archive.addHandoff(path: handoff)
        try fm.removeItem(atPath: revoked)
        let guarded = handoff + "/guarded.zip"
        zip(guarded, seed: 67); ready(guarded)
        knobs.hook = { point in if point == "afterReclaimRename" { knobs.hook = nil; knobs.protected = [guarded] } }
        _ = archive.run()
        try expect(try job(guarded)?.phase == .kept && fm.fileExists(atPath: guarded), "protection added during reclaim: put back")
        knobs.protected = []
        try fm.removeItem(atPath: guarded)

        // --- Protection list unreadable: nothing starts, and a mid-run failure keeps the source ------
        let unreadable = handoff + "/unreadable.zip"
        zip(unreadable, seed: 72); ready(unreadable)
        knobs.protectionUnreadable = true
        _ = archive.run()
        try expect(fm.fileExists(atPath: unreadable) && copies("unreadable").isEmpty && (try job(unreadable)) == nil, "unreadable protection list: not even copied")
        knobs.protectionUnreadable = false
        knobs.hook = { point in if point == "afterVerify" { knobs.hook = nil; knobs.protectionUnreadable = true } }
        _ = archive.run()
        try expect(try job(unreadable)?.phase == .kept && fm.fileExists(atPath: unreadable), "protection unreadable before reclaim: source kept")
        try expect(copies("unreadable").count == 1, "verified copy retained")
        knobs.protectionUnreadable = false
        try fm.removeItem(atPath: unreadable)

        // --- Opened just before reclaim: deferred, finished next run --------------------------------
        let opened = handoff + "/opened.zip"
        zip(opened, seed: 68); ready(opened)
        var openCalls = 0
        knobs.openHook = { openCalls += 1; return openCalls >= 2 ? [opened] : [] }
        _ = archive.run()
        try expect(try job(opened)?.phase == .verified && fm.fileExists(atPath: opened), "opened source stays")
        knobs.openHook = nil
        _ = archive.run()
        try expect(try job(opened)?.phase == .done && !fm.fileExists(atPath: opened))

        // --- Corrupt copy on the disk: attention, nothing deleted ----------------------------------
        let corrupt = handoff + "/corrupt.zip"
        zip(corrupt, seed: 69); ready(corrupt)
        knobs.hook = { point in
            guard point == "afterCommit", let j = try? archive.store.jobs().last(where: { $0.sourcePath == corrupt }), let rel = j.finalRelativePath else { return }
            knobs.hook = nil
            let h = FileHandle(forWritingAtPath: ext + "/Archive/" + rel)!; h.seek(toFileOffset: 100); h.write(Data("XXXX".utf8)); h.closeFile()
        }
        _ = archive.run()
        let corruptJob = try job(corrupt)!
        try expect(corruptJob.phase == .attention && fm.fileExists(atPath: corrupt) && copies("corrupt").count == 1, "corrupt copy: everything kept")
        _ = archive.run()
        try expect(try job(corrupt)?.phase == .attention && fm.fileExists(atPath: corrupt), "held until acknowledged")
        try archive.acknowledge(jobID: corruptJob.id)
        _ = archive.run()
        try expect(!fm.fileExists(atPath: corrupt) && copies("corrupt").count == 2, "after acknowledgement a fresh verified copy is made")

        // --- Impure hand-off, hard links, wrong magic ----------------------------------------------
        let linked = handoff + "/linked.zip"
        zip(linked); try fm.linkItem(atPath: linked, toPath: home + "/Other/linked-copy.zip"); ready(linked)
        let fake = handoff + "/fake.zip"
        try Data("not a zip at all".utf8).write(to: URL(fileURLWithPath: fake))
        _ = archive.run()
        try expect(fm.fileExists(atPath: linked) && fm.fileExists(atPath: fake) && copies("linked").isEmpty && copies("fake").isEmpty, "hard link / bad magic blocked")
        let pending = handoff + "/pending.zip"
        zip(pending, seed: 70); ready(pending)
        try fm.createDirectory(atPath: handoff + "/subdir", withIntermediateDirectories: false)
        summary = archive.run()
        try expect(fm.fileExists(atPath: pending) && summary.warnings.contains { $0.contains("纯交接目录") }, "a folder inside makes the hand-off impure")
        try fm.removeItem(atPath: handoff + "/subdir")
        try fm.createSymbolicLink(atPath: handoff + "/link.zip", withDestinationPath: sessions + "/old.zip")
        _ = archive.run()
        try expect(fm.fileExists(atPath: pending), "a symlink makes the hand-off impure")
        try fm.removeItem(atPath: handoff + "/link.zip")
        try fm.removeItem(atPath: linked); try fm.removeItem(atPath: linked + ".roomy-ready")

        // --- Shared operation lease and concurrent runs --------------------------------------------
        var lease: OperationLease? = try OperationLease.acquire(path: state.appendingPathComponent("operation.lock").path)
        summary = archive.run()
        try expect(!summary.ran && fm.fileExists(atPath: pending), "busy GUI/CLI operation: skipped")
        withExtendedLifetime(lease) {}; lease = nil
        let group = DispatchGroup(), lock = NSLock()
        var ranCount = 0
        for _ in 0..<4 {
            group.enter()
            DispatchQueue.global().async {
                let s = ArtifactArchive(environment: env).run()
                lock.lock(); if s.ran { ranCount += 1 }; lock.unlock(); group.leave()
            }
        }
        group.wait()
        try expect(ranCount >= 1 && copies("pending").count == 1 && !fm.fileExists(atPath: pending), "concurrent runs archive once")

        // --- Marker folders in code roots: listed, never moved -------------------------------------
        try fm.createDirectory(atPath: repo + "/out/run-1", withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: repo + "/out/run-1/.roomy-archive-ready"))
        _ = try archive.setDiscovery(true)
        let listed = try archive.status().candidates.filter { $0.origin == "marker" }
        try expect(listed.count == 1 && listed[0].state == "displayOnly")
        _ = archive.run()
        try expect(fm.fileExists(atPath: repo + "/out/run-1/.roomy-archive-ready"), "marker folders are never archived")

        // --- Corrupt journal / config: refuse and keep sources -------------------------------------
        let held = handoff + "/held.zip"
        zip(held, seed: 71); ready(held)
        let journal = state.appendingPathComponent("Archive/jobs.json")
        let goodJournal = try Data(contentsOf: journal)
        var text = String(decoding: goodJournal, as: UTF8.self)
        let firstID = try archive.store.jobs()[0].id
        text = text.replacingOccurrences(of: firstID, with: "../../escape")
        try Data(text.utf8).write(to: journal)
        summary = archive.run()
        try expect(!summary.ran && fm.fileExists(atPath: held), "corrupt journal: nothing runs")
        do { _ = try archive.status(); preconditionFailure("corrupt journal accepted") } catch {}
        try goodJournal.write(to: journal)
        let configURL = state.appendingPathComponent("Archive/config.json")
        let goodConfig = try Data(contentsOf: configURL)
        try Data(String(decoding: goodConfig, as: UTF8.self).replacingOccurrences(of: "\"Archive\"", with: "\"..\\/..\\/etc\"").utf8).write(to: configURL)
        summary = archive.run()
        try expect(!summary.ran && fm.fileExists(atPath: held), "corrupt target path: nothing runs")
        try goodConfig.write(to: configURL)
        _ = archive.run()
        try expect(!fm.fileExists(atPath: held))

        // --- CLI surface ---------------------------------------------------------------------------
        let cliStatus = try CLIArchive.run(try CLIOptions.parse(["archive"]), environment: env, confirm: { _ in })
        try expect(cliStatus.text.contains("已归档") && cliStatus.text.contains("displayOnly"), cliStatus.text)
        let preview = try CLIArchive.run(try CLIOptions.parse(["archive", "handoff", "remove", handoff]), environment: env, confirm: { _ in })
        try expect(preview.text.contains("未更改") && (try archive.store.config()).handoffs.count == 1, "no --apply, no change")
        for args in [["archive", "status", "--apply"], ["archive", "target"], ["archive", "handoff", "x", "/tmp"], ["archive", "settle", "5"], ["archive", "discover", "maybe"]] {
            do { _ = try CLIOptions.parse(args); preconditionFailure("accepted \(args)") } catch {}
        }

        // Protected data was never touched by any of the above.
        try expect(protectedFiles.map(sha) == protectedHashes, "sessions, repository and Claude data untouched")

        try simulateHundredDays(root: root + "/Sim")
        print("ArtifactArchiveTests passed")
    }

    /// 100 simulated days of builds dropping packages, with disconnects, a disk
    /// swap, interruptions and sleep, plus the daily space record.
    static func simulateHundredDays(root: String) throws {
        let fm = FileManager.default
        let data = root + "/Data", ext = root + "/Ext", home = data + "/Home", handoff = home + "/dist-handoff"
        let sessions = home + "/.codex/sessions", repo = home + "/code/app"
        for dir in [handoff, ext + "/Archive", sessions, repo + "/.git", repo + "/node_modules/x"] { try fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }
        try Data("dependency".utf8).write(to: URL(fileURLWithPath: repo + "/node_modules/x/index.js"))
        let D = "D1000000-0000-0000-0000-000000000001", E = "E1000000-0000-0000-0000-000000000002"
        let volumes = FakeVolumes()
        volumes.dataUUID = D
        volumes.volumes = [.init(prefix: data, uuid: D, isInternal: true), .init(prefix: ext, uuid: E, isInternal: false)]
        volumes.connected = [E]
        var sessionBytes: UInt64 = 0
        volumes.free = { uuid in
            guard uuid == D else { return 900 * 1_073_741_824 }
            let used = ((try? fm.contentsOfDirectory(atPath: handoff)) ?? []).reduce(UInt64(0)) { $0 + ((try? fm.attributesOfItem(atPath: handoff + "/" + $1)[.size] as? UInt64) ?? 0) }
            return 60 * 1_073_741_824 - used * 1000 - sessionBytes * 10_000   // amplified so the trend is visible
        }
        let knobs = Knobs()
        let base = Date().addingTimeInterval(7200)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let state = URL(fileURLWithPath: data + "/State")
        var env = ArchiveEnvironment(home: home, state: state, isProtected: { _ in false })
        env.volumes = volumes; env.now = { knobs.now }; env.calendar = calendar
        env.openFiles = { knobs.open }; env.codeRoots = { [home + "/code"] }
        env.fault = { point in if knobs.failAt == point { knobs.failAt = nil; throw Interrupted() } }
        let archive = ArtifactArchive(environment: env)
        knobs.now = base
        _ = try archive.chooseTarget(path: ext + "/Archive")
        _ = try archive.addHandoff(path: handoff)
        let history = FreeSpaceHistory(directory: state.appendingPathComponent("SpaceHistory"), calendar: calendar)
        let probe = FreeSpaceProbe(volume: { volumes.dataVolume() }, space: { v in volumes.free(v.uuid).map { ($0, 1000 * 1_073_741_824) } },
                                   codexSessions: { MeasuredSize(bytes: sessionBytes) }, claudeSessions: { MeasuredSize(bytes: 0) },
                                   projectArtifacts: { MeasuredSize(bytes: nil, error: "n/a") })
        var hashes: [String: String] = [:]
        let points = ["copyChunk", "afterCopy", "afterCommit", "afterVerify", "afterReclaimRename", "beforeUnlink"]
        for day in 0..<100 {
            for tick in 0..<4 {   // 15-minute launchd ticks
                knobs.now = base.addingTimeInterval(Double(day) * 86400 + Double(tick) * 900)
                if tick == 0 {
                    let name = "build-\(String(format: "%03d", day)).tar.gz"
                    tgz(handoff + "/" + name, size: 20_000 + day * 100, seed: UInt8(day % 251))
                    if day % 2 == 0 { ready(handoff + "/" + name) }
                    hashes[name] = sha(handoff + "/" + name)
                    sessionBytes += 1_000
                    try Data(repeating: 1, count: 1_000).write(to: URL(fileURLWithPath: sessions + "/day-\(day).jsonl"))
                    if day % 11 == 3 { knobs.failAt = points[day % points.count] }
                }
                volumes.connected = (day % 13 == 5 || day == 50) ? [] : [E]
                if day % 9 == 4 { continue }   // asleep all day: no record, no archive
                _ = try history.recordDaily(now: knobs.now, source: "schedule", probe: probe)
                _ = archive.run()
            }
        }
        volumes.connected = [E]
        knobs.now = base.addingTimeInterval(101 * 86400)
        _ = archive.run(); _ = archive.run()
        let jobs = try archive.store.jobs()
        for (name, hash) in hashes {
            let done = jobs.filter { $0.sourcePath == handoff + "/" + name && $0.phase == .done }
            try expect(done.count == 1, "\(name) archived exactly once: \(jobs.filter { $0.sourcePath.hasSuffix(name) }.map(\.phase))")
            let copy = archive.finalPath(done[0])!
            try expect(sha(copy) == hash, "\(name) hash")
        }
        try expect(try fm.contentsOfDirectory(atPath: handoff).allSatisfy { $0.hasSuffix(".roomy-ready") }, "hand-off drained of packages")
        try expect(try fm.contentsOfDirectory(atPath: sessions).count == 100, "sessions untouched")
        try expect(fm.fileExists(atPath: repo + "/node_modules/x/index.js"), "project untouched")
        let samples = try history.samples()
        try expect(samples.count >= 85 && samples.allSatisfy { $0.availableBytes != nil }, "daily records: \(samples.count)")
        let report = try history.report(now: knobs.now, windowDays: 30)
        try expect(report.trend != nil && report.trend!.bytesPerDay < 0 && report.daysToThreshold != nil, "trend and days to 20 GiB")
        try expect(archive.totals(jobs).archivedItems == 100 && archive.totals(jobs).observedFreedBytes > 0)
    }
}
