// SPDX-License-Identifier: GPL-3.0-only
import Foundation

func cliSigned(_ value: Int64) -> String {
    value == 0 ? "±0" : (value > 0 ? "+" : "−") + cliBytes(value.magnitude)
}

private func cliDay(_ date: Date) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.string(from: date)
}

/// `roomy space`: daily free-space history of the built-in data volume.
enum CLISpace {
    static func history(state: URL) -> FreeSpaceHistory {
        FreeSpaceHistory(directory: state.appendingPathComponent("SpaceHistory", isDirectory: true))
    }

    static func run(_ options: CLIOptions, state: URL, home: String, now: Date = Date(), probe: FreeSpaceProbe? = nil,
                    confirm: (String) throws -> Void) throws -> CLIResponse {
        let store = history(state: state)
        switch options.storageAction ?? "history" {
        case "config":
            let current = try store.settings()
            var next = current
            if let sessions = options.measureSessions { next.measureSessions = sessions }
            if let artifacts = options.measureArtifacts { next.measureArtifacts = artifacts }
            let text = "可选统计：Codex/Claude 会话 \(next.measureSessions ? "开" : "关")；项目产物（交接目录）\(next.measureArtifacts ? "开" : "关")"
            guard options.apply, next != current else {
                return CLIResponse(data: ["settings": try cliObject(next), "changed": false],
                                   text: text + (next == current ? "" : "\n未保存；添加 --apply。"))
            }
            try confirm(text)
            let saved = try store.updateSettings { $0 = next }
            return CLIResponse(data: ["settings": try cliObject(saved), "changed": true], text: "已保存。" + text)
        case "record":
            try confirm("记录今天的内置数据卷可用空间（每天只保留一条）")
            let result = try record(state: state, home: home, now: now, source: "manual", probe: probe)
            return CLIResponse(data: ["result": recordName(result), "sample": try cliObject(result.sample)], text: recordText(result))
        default:
            let report = try store.report(now: now, windowDays: options.days ?? 14)
            return CLIResponse(data: ["report": try cliObject(report)], text: text(report))
        }
    }

    static func record(state: URL, home: String, now: Date, source: String, probe: FreeSpaceProbe? = nil) throws -> FreeSpaceRecordResult {
        let archive = ArtifactArchive(environment: .standard(home: home, state: state))
        let used = probe ?? .system(home: home, artifactPaths: { archive.artifactPaths() })
        return try history(state: state).recordDaily(now: now, source: source, probe: used)
    }

    static func recordName(_ result: FreeSpaceRecordResult) -> String {
        switch result { case .recorded: return "recorded"; case .replacedUnknown: return "replacedUnknown"; case .alreadyRecorded: return "alreadyRecorded" }
    }

    static func recordText(_ result: FreeSpaceRecordResult) -> String {
        let s = result.sample
        let value = s.availableBytes.map(cliBytes) ?? "未知（\(cliSafeText(s.error ?? "读取失败"))）"
        switch result {
        case .alreadyRecorded: return "空间记录：\(s.day) 今日已记录（可用 \(value)）"
        case .replacedUnknown: return "空间记录：\(s.day) 已用实测值替换先前未知记录：可用 \(value)"
        case .recorded: return "空间记录：\(s.day) 可用 \(value)"
        }
    }

    private static func measured(_ value: MeasuredSize?) -> String {
        guard let value else { return "未统计" }
        return value.bytes.map(cliBytes) ?? "未知（\(cliSafeText(value.error ?? "读取失败"))）"
    }

    static func text(_ report: FreeSpaceReport) -> String {
        guard let latest = report.latest else {
            return "尚无空间记录。已安装 roomy schedule 后台时每天自动记录一次；也可运行 roomy space record --apply。"
                + (report.retainedSamples > 0 ? "\n已保留 \(report.retainedSamples) 条记录，但都未能读到可用空间。" : "")
        }
        var lines = ["内置数据卷 \(cliSafeText(latest.volumeName ?? "未知名称"))（UUID \(latest.volumeUUID ?? "未知")）"]
        lines.append("最新 \(latest.day)：可用 \(cliBytes(latest.availableBytes!))"
                     + (report.changeBytes.map { "；较 \(report.previousDay!) \(cliSigned($0))" } ?? "；暂无上一条可比记录"))
        if report.stale { lines.append("注意：最新有效记录已超过 1 天，后台可能未运行（关机/休眠期间不记录，不补估）。") }
        if let trend = report.trend {
            lines.append("趋势 \(trend.fromDay) → \(trend.toDay)（\(trend.spanDays) 天、\(trend.points) 次）：每天 \(cliSigned(Int64(trend.bytesPerDay.rounded())))，合计 \(cliSigned(trend.changeBytes))")
        } else if let note = report.trendNote { lines.append(note) }
        lines.append("距 20 GiB 余量：" + (report.daysToThreshold.map { "约 \($0) 天" } ?? "—") + "（\(report.thresholdNote)）")
        if !report.missingDays.isEmpty {
            lines.append("缺失 \(report.missingDays.count) 天：" + report.missingDays.prefix(10).joined(separator: ", ") + (report.missingDays.count > 10 ? " …" : "") + "（未补估）")
        }
        if latest.codexSessions != nil || latest.claudeSessions != nil || latest.projectArtifacts != nil {
            func change(_ key: String) -> String { report.sessionChange[key].map { "（窗口内 \(cliSigned($0))）" } ?? "" }
            lines.append("Codex 会话 \(measured(latest.codexSessions))\(change("codexSessions"))；Claude 会话 \(measured(latest.claudeSessions))\(change("claudeSessions"))；项目产物 \(measured(latest.projectArtifacts))\(change("projectArtifacts"))")
        }
        lines.append("最近 \(report.windowDays) 天：")
        for row in report.rows.reversed() {
            lines.append("  \(row.day)  \(row.availableBytes.map(cliBytes) ?? "未知")  \(row.deltaBytes.map(cliSigned) ?? "—")" + (row.note.map { "  " + cliSafeText($0) } ?? ""))
        }
        lines.append("已保留 \(report.retainedSamples) 天记录（最早 \(report.oldestDay ?? "—")，保留 \(FreeSpaceHistory.retentionDays) 天）。可用空间为 statfs 实测值，会受其他程序影响。")
        return lines.joined(separator: "\n")
    }
}

/// `roomy archive`: explicit external-disk archive of sealed build packages.
enum CLIArchive {
    static func run(_ options: CLIOptions, environment: ArchiveEnvironment, confirm: (String) throws -> Void) throws -> CLIResponse {
        let archive = ArtifactArchive(environment: environment)
        let action = options.storageAction ?? "status"
        func change(_ description: String, _ body: () throws -> ArchiveConfig) throws -> CLIResponse {
            guard options.apply else { return CLIResponse(data: ["executionAuthorized": false], text: description + "\n未更改；添加 --apply。") }
            try confirm(description)
            let config = try body()
            return CLIResponse(data: ["config": try cliObject(config)], text: "已保存：" + description)
        }
        switch action {
        case "target":
            let value = options.storageArgument ?? ""
            if value == "clear" { return try change("清除外置目标盘设置（进行中的任务仍只写入原目标盘）") { try archive.clearTarget() } }
            return try change("将外置目标设为：\(cliSafeText(value))\n按卷 UUID 与目录编号识别；换盘、断开或目录被替换时一律保留源文件。") { try archive.chooseTarget(path: value) }
        case "handoff":
            let path = options.storageArgument ?? ""
            if options.subject == "remove" { return try change("移除交接目录授权：\(cliSafeText(path))（不改动其中文件）") { try archive.removeHandoff(path: path) } }
            return try change("授权专用交接目录：\(cliSafeText(path))\n只自动转存其中顶层、已完成的封包文件（zip/tar/tar.gz/tgz 等）；目录、链接一律不处理。") { try archive.addHandoff(path: path) }
        case "discover":
            let on = options.storageArgument == "on"
            return try change("代码目录中的完成标记目录\(on ? "开启" : "关闭")展示（只展示，永不自动转存）") { try archive.setDiscovery(on) }
        case "settle":
            let minutes = Int(options.storageArgument ?? "") ?? 0
            return try change("无完成标记的封包需静置 \(minutes) 分钟后才转存") { try archive.setSettle(minutes: minutes) }
        case "acknowledge":
            let id = options.storageArgument ?? ""
            guard options.apply else { return CLIResponse(data: ["executionAuthorized": false], text: "确认已人工核对归档记录 \(cliSafeText(id))\n未更改；添加 --apply。") }
            try confirm("确认已人工核对归档记录 \(cliSafeText(id))；之后该源文件可再次参与转存")
            try archive.acknowledge(jobID: id)
            return CLIResponse(data: ["acknowledged": id], text: "已记录人工核对：\(cliSafeText(id))")
        case "run" where options.apply:
            try confirm("立即检查并转存已完成的封包文件到外置盘（校验 SHA256 后才回收源文件）")
            let summary = archive.run()
            return CLIResponse(data: ["summary": try cliObject(summary)], text: summaryText(summary), status: summary.needsAttention ? 3 : 0)
        case "history":
            let jobs = try archive.store.jobs()
            return CLIResponse(data: ["jobs": try cliObject(jobs), "totals": try cliObject(archive.totals(jobs))],
                               text: jobs.isEmpty ? "暂无归档记录。" : jobs.reversed().map { jobText($0, archive) }.joined(separator: "\n"))
        default:
            let status = try archive.status()
            return CLIResponse(data: ["status": try cliObject(status), "executionAuthorized": false], text: statusText(status, archive)
                + (action == "run" ? "\n未执行；添加 --apply 立即转存。" : ""))
        }
    }

    static func jobText(_ job: ArchiveJob, _ archive: ArtifactArchive) -> String {
        "\(job.id)  \(job.phase.rawValue)  \(cliBytes(job.bytes))  \(cliSafeText(job.sourcePath))"
            + (archive.finalPath(job).map { "\n  → " + cliSafeText($0) } ?? "")
            + (job.observedFreedBytes.map { "\n  源卷可用空间实测变化 \(cliSigned($0))" } ?? "")
            + (job.lastError.map { "\n  " + cliSafeText($0) } ?? "")
    }

    static func statusText(_ status: ArchiveStatus, _ archive: ArtifactArchive) -> String {
        var lines: [String] = []
        let t = status.target
        lines.append("外置目标：" + (t.configured ? "\(cliSafeText(t.volumeName ?? "未命名"))（\(t.volumeUUID ?? "")）" + (t.connected ? " 已连接 \(cliSafeText(t.path ?? ""))，可用 \(t.availableBytes.map(cliBytes) ?? "未知")" : " 未就绪：\(cliSafeText(t.reason))") : "未设置"))
        lines.append("交接目录：" + (status.config.handoffs.isEmpty ? "未设置" : status.config.handoffs.map { cliSafeText($0.path) }.joined(separator: "，")) + "；静置 \(status.config.settleMinutes) 分钟")
        let x = status.totals
        lines.append("已归档 \(x.archivedItems) 个，共 \(cliBytes(x.archivedBytes))；源卷可用空间实测累计变化 \(cliSigned(x.observedFreedBytes))；进行中 \(x.inProgress)；待核对 \(x.attention)；源与副本均保留 \(x.keptBoth)")
        for c in status.candidates {
            lines.append("  [\(c.state)] \(cliSafeText(c.path))\(c.bytes.map { "  " + cliBytes($0) } ?? "")  \(cliSafeText(c.reason))")
        }
        for w in status.warnings { lines.append("注意：" + cliSafeText(w)) }
        for job in status.jobs.suffix(10).reversed() { lines.append(jobText(job, archive)) }
        return lines.joined(separator: "\n")
    }

    static func summaryText(_ summary: ArchiveRunSummary) -> String {
        if let reason = summary.skippedReason { return "归档：未执行（\(cliSafeText(reason))）" }
        var lines = summary.outcomes.map {
            "归档 \($0.phase.rawValue)  \(cliBytes($0.bytes))  \(cliSafeText($0.sourcePath))" + ($0.finalPath.map { " → " + cliSafeText($0) } ?? "")
                + ($0.observedFreedBytes.map { "  源卷实测 \(cliSigned($0))" } ?? "") + ($0.message.isEmpty ? "" : "\n  " + cliSafeText($0.message))
        }
        lines += summary.warnings.map { "归档注意：" + cliSafeText($0) }
        return lines.isEmpty ? "归档：没有需要转存的封包文件。" : lines.joined(separator: "\n")
    }
}

/// `roomy roots`: saved code directories and the identity each one relies on.
enum CLIRoots {
    static func run(_ options: CLIOptions, store: CodeRootStore = .shared, confirm: (String) throws -> Void) throws -> CLIResponse {
        if options.storageAction == "upgrade" {
            guard options.apply else { return CLIResponse(data: ["executionAuthorized": false], text: "为旧记录补充卷 UUID（只在当前挂载编号与目录编号完全一致时）\n未更改；添加 --apply。") }
            try confirm("为旧代码目录记录补充卷 UUID")
            let upgraded = try store.upgradeLegacyRecords()
            return CLIResponse(data: ["upgraded": upgraded], text: upgraded.isEmpty ? "没有可安全升级的旧记录。" : "已升级：\n" + upgraded.map(cliSafeText).joined(separator: "\n"))
        }
        let statuses = try store.statuses(), chosen = try store.isChosen()
        return CLIResponse(data: ["roots": try cliObject(statuses), "chosen": chosen],
            text: statuses.isEmpty ? "没有手动保存的代码目录。" : statuses.map {
                "\($0.state)  \($0.identity == "volume" ? "卷UUID+目录编号" : "旧记录（仅当前挂载）")  \(cliSafeText($0.path))\n  \(cliSafeText($0.reason))"
            }.joined(separator: "\n"))
    }
}

/// Work the existing `schedule run --apply` launchd job performs every tick,
/// independent of whether any cleanup rule exists.
struct CLIBackgroundServices {
    var recordSpace: (Date) -> (text: String, data: Any)
    var archive: () -> (text: String, data: Any, attention: Bool)

    static func standard(state: URL, home: String) -> CLIBackgroundServices {
        CLIBackgroundServices(
            recordSpace: { now in
                do {
                    let result = try CLISpace.record(state: state, home: home, now: now, source: "schedule")
                    return (CLISpace.recordText(result), ["result": CLISpace.recordName(result), "day": result.sample.day,
                                                          "availableBytes": result.sample.availableBytes.map { $0 as Any } ?? NSNull()])
                } catch { return ("空间记录失败：" + cliSafeText(error.localizedDescription), ["error": error.localizedDescription]) }
            },
            archive: {
                let archive = ArtifactArchive(environment: .standard(home: home, state: state))
                let summary = archive.run()
                // Not configured at all: stay silent in the schedule output.
                if !summary.ran, let config = try? archive.store.config(), config.target == nil, config.handoffs.isEmpty,
                   (try? archive.store.jobs())?.isEmpty ?? false {
                    return ("", (try? cliObject(summary)) ?? [:], false)
                }
                return (CLIArchive.summaryText(summary), (try? cliObject(summary)) ?? [:], summary.needsAttention)
            })
    }
}
