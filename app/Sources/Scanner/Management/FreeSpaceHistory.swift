// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// One measured day on the built-in data volume. Unknown values stay nil; they
/// are never filled in with zero, interpolated or reconstructed later.
struct FreeSpaceSample: Codable, Equatable, Sendable {
    let day: String
    let capturedAt: Date
    var volumeUUID: String?
    var volumeName: String?
    var isInternal: Bool?
    var availableBytes: UInt64?
    var totalBytes: UInt64?
    var error: String?
    /// nil = not measured this day (option off); bytes nil = measured but unreadable.
    var codexSessions: MeasuredSize?
    var claudeSessions: MeasuredSize?
    var projectArtifacts: MeasuredSize?
    var source: String
}

struct FreeSpaceSettings: Codable, Equatable, Sendable {
    var measureSessions = false
    var measureArtifacts = false
}

struct FreeSpaceRow: Codable, Sendable {
    let day: String
    let availableBytes: UInt64?
    /// Signed change against the previous known sample on the same volume.
    let deltaBytes: Int64?
    let volumeUUID: String?
    let codexSessionBytes: UInt64?
    let claudeSessionBytes: UInt64?
    let projectArtifactBytes: UInt64?
    let note: String?
}

struct FreeSpaceTrend: Codable, Sendable {
    let fromDay: String
    let toDay: String
    let spanDays: Int
    let points: Int
    /// Least-squares slope of available bytes; negative means space is shrinking.
    let bytesPerDay: Double
    let changeBytes: Int64
}

struct FreeSpaceReport: Codable, Sendable {
    let latest: FreeSpaceSample?
    let previousDay: String?
    let changeBytes: Int64?
    let trend: FreeSpaceTrend?
    let trendNote: String?
    let thresholdBytes: UInt64
    let daysToThreshold: Int?
    let thresholdNote: String
    let windowDays: Int
    let missingDays: [String]
    let rows: [FreeSpaceRow]
    let retainedSamples: Int
    let oldestDay: String?
    let stale: Bool
    let settings: FreeSpaceSettings
    let sessionChange: [String: Int64]
}

enum FreeSpaceRecordResult: Sendable {
    case recorded(FreeSpaceSample)
    case replacedUnknown(FreeSpaceSample)
    case alreadyRecorded(FreeSpaceSample)
    var sample: FreeSpaceSample {
        switch self { case .recorded(let s), .replacedUnknown(let s), .alreadyRecorded(let s): return s }
    }
}

/// What a daily sample measures. Production reads the real data volume; tests
/// substitute volumes, sizes and clocks.
struct FreeSpaceProbe {
    var volume: () -> VolumeInfo?
    var space: (VolumeInfo) -> (available: UInt64, total: UInt64)?
    var codexSessions: () -> MeasuredSize
    var claudeSessions: () -> MeasuredSize
    var projectArtifacts: () -> MeasuredSize

    static func system(home: String, volumes: VolumeResolving = SystemVolumes(),
                       artifactPaths: @escaping () -> [String]? = { nil }) -> FreeSpaceProbe {
        func sum(_ paths: [String]) -> MeasuredSize {
            var total: UInt64 = 0
            for path in paths {
                let measured = SafeTree.measure(path: path)
                guard let bytes = measured.bytes else { return MeasuredSize(bytes: nil, error: path + "：" + (measured.error ?? "无法读取")) }
                total &+= bytes
            }
            return MeasuredSize(bytes: total)
        }
        return FreeSpaceProbe(
            volume: { volumes.dataVolume() },
            space: { volume in
                var fs = statfs()
                guard statfs(volume.mountPoint, &fs) == 0, fs.f_bsize > 0, fs.f_blocks > 0 else { return nil }
                let available = UInt64(fs.f_bavail).multipliedReportingOverflow(by: UInt64(fs.f_bsize))
                let total = UInt64(fs.f_blocks).multipliedReportingOverflow(by: UInt64(fs.f_bsize))
                guard !available.overflow, !total.overflow, available.partialValue <= total.partialValue else { return nil }
                return (available.partialValue, total.partialValue)
            },
            codexSessions: { sum(FreeSpaceHistory.codexSessionPaths(home: home)) },
            claudeSessions: { sum(FreeSpaceHistory.claudeSessionPaths(home: home)) },
            projectArtifacts: {
                guard let paths = artifactPaths() else { return MeasuredSize(bytes: nil, error: "未配置产物交接目录") }
                return sum(paths)
            })
    }
}

/// Daily free-space history of the built-in data volume, kept at least 100 days
/// (400 by default). One sample per local calendar day; repeated or concurrent
/// runs on the same day leave exactly one known sample.
struct FreeSpaceHistory: Sendable {
    static let retentionDays = 400
    static let thresholdBytes: UInt64 = 20 * 1_073_741_824
    static let maxSamples = 1000
    let directory: URL
    var calendar: Calendar = .current

    // Written atomically alongside the samples so GUI readers can use the CLI's
    // forecast without running a command or independently estimating the trend.
    private struct Dashboard: Codable {
        let day: String
        let availableBytes: UInt64
        let changeBytes: Int64?
        let thresholdBytes: UInt64
        let daysToThreshold: Int?
        let hasTrend: Bool
    }

    private struct File: Codable {
        var version = 1
        var samples: [FreeSpaceSample] = []
        var dashboard: Dashboard?
    }

    static func codexSessionPaths(home: String) -> [String] { [home + "/.codex/sessions", home + "/.codex/archived_sessions"] }
    static func claudeSessionPaths(home: String) -> [String] { [home + "/.claude/projects"] }

    func dayKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    // MARK: read-only

    func samples() throws -> [FreeSpaceSample] {
        guard let data = try PrivateJSONFile.read(directory: directory, name: "free-space.json") else { return [] }
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.version == 1,
              file.samples.count <= Self.maxSamples, Set(file.samples.map(\.day)).count == file.samples.count else {
            throw storeError("空间历史格式损坏或版本不支持；原记录已保留，未写入新记录。")
        }
        return file.samples.sorted { $0.day < $1.day }
    }

    func settings() throws -> FreeSpaceSettings {
        guard let data = try PrivateJSONFile.read(directory: directory, name: "settings.json") else { return FreeSpaceSettings() }
        guard let value = try? JSONDecoder().decode(FreeSpaceSettings.self, from: data) else { throw storeError("空间记录设置损坏；未修改。") }
        return value
    }

    // MARK: mutations

    func updateSettings(_ body: (inout FreeSpaceSettings) -> Void) throws -> FreeSpaceSettings {
        try PrivateJSONFile.prepare(directory: directory)
        let lock = try WaitingFileLock.acquire(path: directory.appendingPathComponent("history.lock").path)
        return try withExtendedLifetime(lock) {
            var value = try settings()
            body(&value)
            try PrivateJSONFile.write(try JSONEncoder().encode(value), directory: directory, name: "settings.json")
            return value
        }
    }

    /// Record today's sample once. A known sample is never replaced; an unknown
    /// sample of the same day may be replaced by a later successful reading.
    func recordDaily(now: Date, source: String, probe: FreeSpaceProbe) throws -> FreeSpaceRecordResult {
        let day = dayKey(now)
        // Cheap check first so repeated 15-minute launchd ticks do not re-walk directories.
        if let existing = try samples().first(where: { $0.day == day }), existing.availableBytes != nil { return .alreadyRecorded(existing) }
        let options = try settings()
        let sample = measure(day: day, now: now, source: source, options: options, probe: probe)
        try PrivateJSONFile.prepare(directory: directory)
        let lock = try WaitingFileLock.acquire(path: directory.appendingPathComponent("history.lock").path, timeout: 30)
        return try withExtendedLifetime(lock) {
            var all = try samples()
            var result = FreeSpaceRecordResult.recorded(sample)
            if let index = all.firstIndex(where: { $0.day == day }) {
                guard all[index].availableBytes == nil, sample.availableBytes != nil else { return .alreadyRecorded(all[index]) }
                all[index] = sample
                result = .replacedUnknown(sample)
            } else {
                all.append(sample)
            }
            let cutoff = dayKey(calendar.date(byAdding: .day, value: -Self.retentionDays, to: now) ?? now)
            all = all.filter { $0.day >= cutoff }.sorted { $0.day < $1.day }
            if all.count > Self.maxSamples { all.removeFirst(all.count - Self.maxSamples) }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let summary = report(samples: all, options: options, now: now, windowDays: 14)
            let dashboard = summary.latest.flatMap { sample in
                sample.availableBytes.map {
                    Dashboard(day: sample.day, availableBytes: $0, changeBytes: summary.changeBytes,
                              thresholdBytes: summary.thresholdBytes, daysToThreshold: summary.daysToThreshold,
                              hasTrend: summary.trend != nil)
                }
            }
            try PrivateJSONFile.write(try encoder.encode(File(samples: all, dashboard: dashboard)),
                                      directory: directory, name: "free-space.json")
            return result
        }
    }

    private func measure(day: String, now: Date, source: String, options: FreeSpaceSettings, probe: FreeSpaceProbe) -> FreeSpaceSample {
        var sample = FreeSpaceSample(day: day, capturedAt: now, volumeUUID: nil, volumeName: nil, isInternal: nil,
                                     availableBytes: nil, totalBytes: nil, error: nil, source: source)
        if let volume = probe.volume() {
            sample.volumeUUID = volume.uuid; sample.volumeName = volume.name; sample.isInternal = volume.isInternal
            if let space = probe.space(volume), probe.volume()?.uuid == volume.uuid {
                sample.availableBytes = space.available; sample.totalBytes = space.total
            } else {
                sample.error = "无法读取数据卷可用空间（或读取期间卷发生变化）"
            }
        } else {
            sample.error = "无法确认内置数据卷身份"
        }
        if options.measureSessions {
            sample.codexSessions = probe.codexSessions()
            sample.claudeSessions = probe.claudeSessions()
        }
        if options.measureArtifacts { sample.projectArtifacts = probe.projectArtifacts() }
        return sample
    }

    // MARK: report

    func report(now: Date, windowDays: Int = 14) throws -> FreeSpaceReport {
        try report(samples: samples(), options: settings(), now: now, windowDays: windowDays)
    }

    private func report(samples all: [FreeSpaceSample], options: FreeSpaceSettings,
                        now: Date, windowDays: Int) -> FreeSpaceReport {
        let window = max(7, min(Self.retentionDays, windowDays))
        let today = dayKey(now)
        let start = dayKey(calendar.date(byAdding: .day, value: -window, to: now) ?? now)
        let latest = all.last(where: { $0.availableBytes != nil })
        let sameVolume = all.filter { $0.availableBytes != nil && $0.volumeUUID == latest?.volumeUUID }
        let previous = sameVolume.dropLast().last
        let change: Int64? = latest.flatMap { l in previous.map { Int64(clamping: l.availableBytes!) - Int64(clamping: $0.availableBytes!) } }

        // Rows: every sample inside the window, each compared with the previous
        // known sample on the same volume (gaps are shown, never estimated).
        var rows: [FreeSpaceRow] = []
        var lastKnown: [String: UInt64] = [:]
        for sample in all {
            let delta: Int64? = sample.availableBytes.flatMap { now in
                sample.volumeUUID.flatMap { lastKnown[$0] }.map { Int64(clamping: now) - Int64(clamping: $0) }
            }
            if let bytes = sample.availableBytes, let uuid = sample.volumeUUID { lastKnown[uuid] = bytes }
            guard sample.day >= start, sample.day <= today else { continue }
            var note = sample.error
            if let uuid = latest?.volumeUUID, let own = sample.volumeUUID, own != uuid { note = (note.map { $0 + "；" } ?? "") + "其他数据卷，未计入趋势" }
            rows.append(FreeSpaceRow(day: sample.day, availableBytes: sample.availableBytes, deltaBytes: delta, volumeUUID: sample.volumeUUID,
                                     codexSessionBytes: sample.codexSessions?.bytes, claudeSessionBytes: sample.claudeSessions?.bytes,
                                     projectArtifactBytes: sample.projectArtifacts?.bytes, note: note))
        }
        var missing: [String] = []
        if let first = all.first?.day {
            var cursor = calendar.date(byAdding: .day, value: -window, to: now) ?? now
            let present = Set(all.map(\.day))
            while dayKey(cursor) <= today {
                let key = dayKey(cursor)
                if key >= first, !present.contains(key) { missing.append(key) }
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = next
            }
        }

        let points = sameVolume.filter { $0.day >= start && $0.day <= today }
        var trend: FreeSpaceTrend?, trendNote: String?
        if let first = points.first, let last = points.last, points.count >= 3,
           let span = calendar.dateComponents([.day], from: calendar.startOfDay(for: first.capturedAt), to: calendar.startOfDay(for: last.capturedAt)).day,
           span >= 7 {
            let xs = points.map { $0.capturedAt.timeIntervalSince(first.capturedAt) / 86400 }
            let ys = points.map { Double($0.availableBytes!) }
            let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
            let sxx = zip(xs, xs).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - mx) }
            let sxy = zip(xs, ys).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) }
            let slope = sxx > 0 ? sxy / sxx : 0
            trend = FreeSpaceTrend(fromDay: first.day, toDay: last.day, spanDays: span, points: points.count, bytesPerDay: slope,
                                   changeBytes: Int64(clamping: last.availableBytes!) - Int64(clamping: first.availableBytes!))
        } else {
            let span = points.first.flatMap { f in points.last.flatMap { l in
                calendar.dateComponents([.day], from: calendar.startOfDay(for: f.capturedAt), to: calendar.startOfDay(for: l.capturedAt)).day } } ?? 0
            trendNote = "趋势需要同一数据卷至少 7 天跨度、3 次有效记录（当前 \(span) 天、\(points.count) 次）"
        }

        var days: Int?, note: String
        if let available = latest?.availableBytes {
            if available <= Self.thresholdBytes {
                days = 0; note = "当前可用空间已不高于 20 GiB"
            } else if let trend, trend.bytesPerDay < 0 {
                let estimate = (Double(available - Self.thresholdBytes) / -trend.bytesPerDay).rounded(.down)
                days = Int(exactly: estimate)
                note = days.map { "按最近趋势约 \($0) 天后降到 20 GiB" } ?? "下降速度过小，暂不估算剩余天数"
            } else if trend != nil {
                note = "最近趋势未下降，暂不估算到 20 GiB 的天数"
            } else {
                note = "记录不足，暂不估算到 20 GiB 的天数"
            }
        } else {
            note = "尚无有效记录"
        }

        var sessionChange: [String: Int64] = [:]
        let inWindow = all.filter { $0.day >= start && $0.day <= today }
        for (key, value) in [("codexSessions", \FreeSpaceSample.codexSessions), ("claudeSessions", \.claudeSessions), ("projectArtifacts", \.projectArtifacts)] {
            let known = inWindow.compactMap { $0[keyPath: value]?.bytes }
            if let first = known.first, let last = known.last, known.count >= 2 { sessionChange[key] = Int64(clamping: last) - Int64(clamping: first) }
        }
        let stale = latest.map { (calendar.dateComponents([.day], from: calendar.startOfDay(for: $0.capturedAt), to: calendar.startOfDay(for: now)).day ?? 0) >= 2 } ?? true
        return FreeSpaceReport(latest: latest, previousDay: previous?.day, changeBytes: change, trend: trend, trendNote: trendNote,
                               thresholdBytes: Self.thresholdBytes, daysToThreshold: days, thresholdNote: note, windowDays: window,
                               missingDays: missing, rows: rows, retainedSamples: all.count, oldestDay: all.first?.day, stale: stale,
                               settings: options, sessionChange: sessionChange)
    }
}
