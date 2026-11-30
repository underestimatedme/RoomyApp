// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

private func expect(_ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "expectation failed", line: UInt = #line) throws {
    if !(try condition()) { preconditionFailure("line \(line): " + message()) }
}

private final class Box: @unchecked Sendable {
    var available: UInt64? = 100 * 1_073_741_824
    var uuid: String? = "AAAAAAAA-0000-0000-0000-000000000001"
    var codex = MeasuredSize(bytes: 1_000)
    var claude = MeasuredSize(bytes: 2_000)
    var probes = 0
}

@main
struct FreeSpaceHistoryTests {
    static func main() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/roomy-space-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let dir = root.appendingPathComponent("State/SpaceHistory")
        let history = FreeSpaceHistory(directory: dir, calendar: calendar)
        let box = Box()
        let probe = FreeSpaceProbe(
            volume: { box.probes += 1; return box.uuid.map { VolumeInfo(uuid: $0, mountPoint: "/fake", deviceID: 1, name: "Fake Data", isInternal: true) } },
            space: { _ in box.available.map { ($0, 500 * 1_073_741_824) } },
            codexSessions: { box.codex }, claudeSessions: { box.claude }, projectArtifacts: { MeasuredSize(bytes: nil, error: "未配置产物交接目录") })
        let start = Date(timeIntervalSince1970: 1_800_000_000)   // fake clock
        let day: TimeInterval = 86400

        // Read-only views never create state.
        let empty = try history.report(now: start)
        try expect(empty.latest == nil && !fm.fileExists(atPath: root.path), "reports must not create files")
        try expect(try history.settings() == FreeSpaceSettings() && !fm.fileExists(atPath: root.path))

        // Idempotent per day; a later tick the same day keeps the first known sample.
        let first = try history.recordDaily(now: start, source: "schedule", probe: probe)
        guard case .recorded = first else { preconditionFailure("first record") }
        box.available! -= 1_000_000
        let again = try history.recordDaily(now: start.addingTimeInterval(900), source: "schedule", probe: probe)
        guard case .alreadyRecorded(let kept) = again else { preconditionFailure("second tick must not record again") }
        try expect(kept.availableBytes == 100 * 1_073_741_824 && (try history.samples()).count == 1)
        try expect(first.sample.codexSessions == nil, "optional measurements are off by default")
        let mode = try fm.attributesOfItem(atPath: dir.appendingPathComponent("free-space.json").path)[.posixPermissions] as? Int
        try expect(mode == 0o600, "history is private")

        // Unknown reading stays unknown, and only a later real reading replaces it.
        box.available = nil
        let unknown = try history.recordDaily(now: start.addingTimeInterval(day), source: "schedule", probe: probe)
        try expect(unknown.sample.availableBytes == nil && unknown.sample.error != nil, "failed read is recorded as unknown, never zero")
        let stillUnknown = try history.recordDaily(now: start.addingTimeInterval(day + 900), source: "schedule", probe: probe)
        guard case .alreadyRecorded = stillUnknown else { preconditionFailure("unknown not replaced by unknown") }
        box.available = 99 * 1_073_741_824
        let replaced = try history.recordDaily(now: start.addingTimeInterval(day + 1800), source: "schedule", probe: probe)
        guard case .replacedUnknown = replaced else { preconditionFailure("unknown replaced by a real reading") }
        try expect(try history.samples().count == 2)

        // Settings: opt-in session statistics; unreadable sizes stay unknown.
        _ = try history.updateSettings { $0.measureSessions = true; $0.measureArtifacts = true }
        box.claude = MeasuredSize(bytes: nil, error: "权限不足")
        box.available = 98 * 1_073_741_824
        let withSessions = try history.recordDaily(now: start.addingTimeInterval(2 * day), source: "schedule", probe: probe).sample
        try expect(withSessions.codexSessions?.bytes == 1_000 && withSessions.claudeSessions?.bytes == nil && withSessions.claudeSessions?.error != nil)
        try expect(withSessions.projectArtifacts?.bytes == nil, "unconfigured artifacts are unknown, not zero")

        // Too little history: no trend, no estimate.
        var report = try history.report(now: start.addingTimeInterval(2 * day))
        try expect(report.trend == nil && report.daysToThreshold == nil && report.trendNote != nil)
        try expect(report.changeBytes == -Int64(1_073_741_824), "signed change vs previous known sample: \(String(describing: report.changeBytes))")

        // Sleep/off days are gaps, not estimates.
        box.available = 95 * 1_073_741_824
        _ = try history.recordDaily(now: start.addingTimeInterval(6 * day), source: "schedule", probe: probe)
        box.available = 93 * 1_073_741_824
        _ = try history.recordDaily(now: start.addingTimeInterval(9 * day), source: "schedule", probe: probe)
        report = try history.report(now: start.addingTimeInterval(9 * day))
        try expect(report.missingDays.count == 5, "gaps listed: \(report.missingDays)")
        try expect(report.trend != nil && report.trend!.spanDays == 9 && report.trend!.bytesPerDay < 0, "7+ day trend")
        let expectedDays = Int((Double(93 * 1_073_741_824 - FreeSpaceHistory.thresholdBytes) / -report.trend!.bytesPerDay).rounded(.down))
        try expect(report.daysToThreshold == expectedDays && expectedDays > 0, "days to 20 GiB")
        try expect(report.rows.last?.deltaBytes == -2 * 1_073_741_824)
        try expect(report.sessionChange["codexSessions"] == 0)

        // Volume identity change: other volume samples are not mixed into the trend.
        box.uuid = "BBBBBBBB-0000-0000-0000-000000000002"
        box.available = 400 * 1_073_741_824
        _ = try history.recordDaily(now: start.addingTimeInterval(10 * day), source: "schedule", probe: probe)
        report = try history.report(now: start.addingTimeInterval(10 * day))
        try expect(report.latest?.volumeUUID == box.uuid && report.changeBytes == nil && report.trend == nil, "new volume starts a new series")
        box.uuid = "AAAAAAAA-0000-0000-0000-000000000001"

        // 450-day simulation with sleep gaps: at least 100 days retained, bounded file.
        let long = FreeSpaceHistory(directory: root.appendingPathComponent("Long"), calendar: calendar)
        var free: UInt64 = 200 * 1_073_741_824
        for d in 0..<450 {
            free -= 300 * 1_048_576       // usage grows every day, measured or not
            if d % 9 == 4 { continue }   // asleep that whole day: no sample, no estimate
            box.available = free
            for tick in 0..<3 { _ = try long.recordDaily(now: start.addingTimeInterval(Double(d) * day + Double(tick) * 900), source: "schedule", probe: probe) }
        }
        let kept450 = try long.samples()
        try expect(kept450.count >= 100 && kept450.count <= FreeSpaceHistory.retentionDays + 1, "retention: \(kept450.count)")
        let oldest = calendar.dateComponents([.day], from: calendar.date(from: DateComponents(calendar: calendar, year: Int(kept450.first!.day.prefix(4)), month: Int(kept450.first!.day.dropFirst(5).prefix(2)), day: Int(kept450.first!.day.suffix(2))))!, to: start.addingTimeInterval(449 * day)).day!
        try expect(oldest >= 100 && oldest <= FreeSpaceHistory.retentionDays, "oldest kept is \(oldest) days old")
        let longReport = try long.report(now: start.addingTimeInterval(449 * day), windowDays: 30)
        try expect(longReport.trend != nil && abs(longReport.trend!.bytesPerDay + 300 * 1_048_576) < 1_048_576, "slope ≈ −300 MiB/day: \(longReport.trend!.bytesPerDay)")
        try expect(longReport.daysToThreshold != nil)

        // Concurrent ticks on the same new day: exactly one sample, file stays valid.
        let concurrent = FreeSpaceHistory(directory: root.appendingPathComponent("Concurrent"), calendar: calendar)
        box.available = 50 * 1_073_741_824
        let group = DispatchGroup()
        let errors = Box(); errors.probes = 0
        let lock = NSLock()
        for i in 0..<12 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                do { _ = try concurrent.recordDaily(now: start.addingTimeInterval(Double(i)), source: "schedule", probe: probe) }
                catch { lock.lock(); errors.probes += 1; fputs("concurrent error: \(error)\n", stderr); lock.unlock() }
            }
        }
        group.wait()
        try expect(try concurrent.samples().count == 1 && errors.probes == 0, "concurrent runs serialize: \(errors.probes) errors")

        // Corrupt history is never overwritten.
        let corruptDir = root.appendingPathComponent("Corrupt")
        try fm.createDirectory(at: corruptDir, withIntermediateDirectories: true)
        try Data("{broken".utf8).write(to: corruptDir.appendingPathComponent("free-space.json"))
        let corrupt = FreeSpaceHistory(directory: corruptDir, calendar: calendar)
        do { _ = try corrupt.recordDaily(now: start, source: "schedule", probe: probe); preconditionFailure("corrupt history accepted") } catch {}
        try expect(try Data(contentsOf: corruptDir.appendingPathComponent("free-space.json")) == Data("{broken".utf8))

        // CLI: read-only view and arguments.
        let state = root.appendingPathComponent("CLIState")
        let viewed = try CLISpace.run(try CLIOptions.parse(["space"]), state: state, home: root.path, now: start, probe: probe, confirm: { _ in })
        try expect(viewed.text.contains("尚无空间记录") && !fm.fileExists(atPath: state.path), "space view is read-only")
        let preview = try CLISpace.run(try CLIOptions.parse(["space", "config", "--sessions", "on"]), state: state, home: root.path, now: start, probe: probe, confirm: { _ in })
        try expect(preview.text.contains("未保存") && !fm.fileExists(atPath: state.path), "config without --apply changes nothing")
        var confirmed = 0
        _ = try CLISpace.run(try CLIOptions.parse(["space", "record", "--apply", "--yes"]), state: state, home: root.path, now: start, probe: probe, confirm: { _ in confirmed += 1 })
        let shown = try CLISpace.run(try CLIOptions.parse(["space", "--days", "7"]), state: state, home: root.path, now: start, probe: probe, confirm: { _ in })
        try expect(confirmed == 1 && shown.text.contains("可用") && shown.text.contains("距 20 GiB"), shown.text)
        for args in [["space", "--apply"], ["space", "record"], ["space", "--days", "3"], ["space", "history", "--sessions", "on"], ["space", "x"]] {
            do { _ = try CLIOptions.parse(args); preconditionFailure("accepted \(args)") } catch {}
        }

        // The existing launchd entry records once a day even with no cleanup rules.
        let schedState = root.appendingPathComponent("ScheduleState")
        var ticks = 0
        let services = CLIBackgroundServices(recordSpace: { now in
            ticks += 1
            let result = try! CLISpace.history(state: schedState).recordDaily(now: now, source: "schedule", probe: probe)
            return (CLISpace.recordText(result), ["result": CLISpace.recordName(result)])
        }, archive: { ("", [:], false) })
        for tick in 0..<4 {
            let response = try CLISchedule.run(try CLIOptions.parse(["schedule", "run", "--apply", "--yes"]), state: schedState, home: root.path,
                                               now: start.addingTimeInterval(Double(tick) * 900), background: services, confirm: { _ in })
            try expect(response.text.contains("空间记录") && response.status == 0)
        }
        try expect(ticks == 4 && (try CLISpace.history(state: schedState).samples()).count == 1, "four ticks, one daily sample")
        try expect(!fm.fileExists(atPath: schedState.appendingPathComponent("CLISchedules").path), "no cleanup rules or worker created")
        _ = try CLISchedule.run(try CLIOptions.parse(["schedule", "run"]), state: schedState, home: root.path,
                                now: start.addingTimeInterval(day), background: services, confirm: { _ in })
        try expect(ticks == 4, "run without --apply does not record")
        print("FreeSpaceHistoryTests passed")
    }
}
