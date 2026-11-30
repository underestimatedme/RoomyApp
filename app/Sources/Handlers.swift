// Roomy 的原生能力。全部跑在后台线程，别在这里碰 UI。
//
// 安全边界（V1）：
//   · 唯一的删除方式是移到废纸篓，可撤销
//   · 只允许删【上一次扫描报告里出现过的、非保护区、可撤销】的精确路径
//   · 符号链接本身拒删（防止跟着链接逃到别处）
//   · 路径太浅（家目录及其一二级）拒删
//   · 每一次操作写一行日志，出问题能分清是谁的责任

import Foundation
import AppKit

private let renderBenchmarkLock = NSLock()
private var renderBenchmarkRecorded = false

func recordRenderedPriorityBenchmark(_ value: [String: Any]) {
    guard let path = renderBenchmarkOutputPath else { return }
    let elapsed = (value["elapsedSeconds"] as? NSNumber)?.doubleValue ?? .nan
    let observed = (value["observedBytes"] as? NSNumber)?.uint64Value ?? 0
    let state = value["state"] as? String ?? "unknown"
    let visibility = value["visibility"] as? String ?? "unknown"
    guard RenderedPriorityBudget.accepts(elapsedSeconds: elapsed,
        observedBytes: observed, state: state, visibility: visibility) else {
        FileHandle.standardError.write(Data(
            "render benchmark rejected: elapsed=\(elapsed), bytes=\(observed), state=\(state), visibility=\(visibility)\n".utf8))
        DispatchQueue.main.async { exit(1) }
        return
    }
    renderBenchmarkLock.lock()
    guard !renderBenchmarkRecorded else { renderBenchmarkLock.unlock(); return }
    renderBenchmarkRecorded = true
    renderBenchmarkLock.unlock()
    guard let data = try? JSONSerialization.data(withJSONObject: value,
        options: [.prettyPrinted, .sortedKeys]) else { return }
    do {
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        DispatchQueue.main.async { NSApp.terminate(nil) }
    } catch {
        FileHandle.standardError.write(Data("render benchmark write failed: \(error)\n".utf8))
        DispatchQueue.main.async { exit(1) }
    }
}

private let appSupport: URL = {
    let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Roomy", isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}()
private let cacheURL = appSupport.appendingPathComponent("last-scan.json")
private let logURL   = appSupport.appendingPathComponent("operations.jsonl")
private let mapProtectionStore = UserProtectionStore(
    url: appSupport.appendingPathComponent("protected-paths.json"), home: NSHomeDirectory())
private let stateURL = appSupport.appendingPathComponent("state.json")   // 已处理标记等界面状态

private let stateLock = NSLock()
private var lastReport: ScanReport? = {
    guard let d = try? Data(contentsOf: cacheURL) else { return nil }
    return try? JSONDecoder().decode(ScanReport.self, from: d)
}()
private var cleanupReport: ScanReport?

private final class CleanupSession: @unchecked Sendable {
    private let lock = NSLock()
    private var list = CleanupList()
    private var items: [ScanItem]?
    private var probes: [CleanupCandidate]?
    private var ownerScopes: [ToolCleanCommand: String]?   // 本次扫描时各包管理器报告的缓存位置
    private var operationLease: OperationLease?
    private var reviewGate = CleanupReviewGate()
    private var sessionTiers = CleanupSessionTiers()   // 没有类别键的条目：只在本次扫描内换档

    func reviewContext() -> (CleanupList, UInt64) {
        lock.lock(); defer { lock.unlock() }; return (list, reviewGate.revision)
    }
    func rememberReview(_ value: CleanupReview, revision expected: UInt64) throws {
        lock.lock(); defer { lock.unlock() }; try reviewGate.remember(value, revision: expected)
    }
    func validateReview(token: String?, ids: [String], list protectedList: CleanupList) throws {
        lock.lock(); defer { lock.unlock() }; try reviewGate.validate(token: token, ids: ids, list: protectedList)
    }
    private(set) var running = false

    func reset() {
        lock.lock(); defer { lock.unlock() }
        reviewGate.invalidate(); sessionTiers.reset(); items = nil; probes = nil; ownerScopes = nil; list = CleanupList()
    }
    func add(items more: [ScanItem], probes moreProbes: [CleanupCandidate]) -> CleanupList {
        lock.lock(); defer { lock.unlock() }
        items = (items ?? []) + more
        probes = (probes ?? []) + moreProbes
        return rebuild()
    }
    /// 一次扫描的规则条目和探测结果一起放进来，只组装一次清单（组装要查进程、跑 git，分两次放就白做一遍）
    func setScan(items value: [ScanItem], probes found: [CleanupCandidate], ownerScopes scopes: [ToolCleanCommand: String]) -> CleanupList {
        lock.lock(); defer { lock.unlock() }; items = value; probes = found; ownerScopes = scopes; return rebuild()
    }
    func current() -> CleanupList { lock.lock(); defer { lock.unlock() }; return list }
    func beginRun() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !running, let lease = try? OperationLease.acquire(path: appSupport.appendingPathComponent("operation.lock").path) else { return false }
        operationLease = lease; running = true; return true
    }
    func endRun() { lock.lock(); running = false; operationLease = nil; lock.unlock() }

    private func rebuild() -> CleanupList {
        let running = RunningOwners.capture(runner: ProcessRunner(), tools: ToolLocator())
        let owners = ownerScopes.map { OwnerContext(scopes: $0, running: running, now: Date()) }
        let built = CleanupListBuilder.build(items: items ?? [], probes: probes ?? [],
                                             agentPaths: AppLeftoverProbe.agentDependencies(), running: running, owners: owners)
        // 读不到进程列表时不能当作"没有进程在用"：相关条目降为 C 并写明原因
        list = running == nil ? RunningOwners.markUnverified(built) : built
        list = sessionTiers.apply(to: list)
        return list
    }

    func setSessionTier(id: String, tier: CleanupTier) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard list.candidate(id: id) != nil else { return false }
        sessionTiers.set(id: id, tier: tier)
        list = sessionTiers.apply(to: list)
        return true
    }
}
private let cleanupSession = CleanupSession()
private let scanGenerations = ScanGenerations()
private let cleanupOverview = CleanupOverviewCoordinator()
private let overviewGenerationLock = NSLock()

private func beginCleanupGeneration() -> UInt64 {
    overviewGenerationLock.lock()
    defer { overviewGenerationLock.unlock() }
    cleanupOverview.invalidate()
    return scanGenerations.begin()
}

private func overviewPayload(_ outcome: CleanupOverviewOutcome? = nil) -> [String: Any] {
    let status = cleanupOverview.status()
    var result: [String: Any] = ["generation": status.generation, "phase": status.phase.rawValue, "complete": status.complete]
    if let outcome { result["outcome"] = outcome.rawValue }
    if status.generation == 0 { result["hint"] = "先完成清理扫描" }
    if let started = status.startedAt { result["startedAt"] = ISO8601DateFormatter().string(from: started) }
    if let finished = status.finishedAt { result["finishedAt"] = ISO8601DateFormatter().string(from: finished) }
    if let message = status.message { result["message"] = message }
    return result
}
private let cleanupCacheURL = appSupport.appendingPathComponent("last-cleanup.json")
private let trashLedger = TrashLedger(url: appSupport.appendingPathComponent("pending-trash.json"))
private let preferenceStore = CleanupPreferenceStore(directory: appSupport)
private let protectionStore = CleanupProtectionStore(url: appSupport.appendingPathComponent("protected-cleanup.json"))
private let applicationSession = ApplicationSession()
private let applicationRoots = ["/Applications", HOME + "/Applications"]

private func codeRootSettingsPayload() -> [String: Any] {
    let configuration = CodeRoots.configuration()
    return ["automatic": configuration.automatic, "manual": (try? jsonObject(configuration.manual)) ?? [],
            "effective": configuration.roots, "warnings": configuration.warnings, "chosen": configuration.chosen]
}

private func runningApplicationPaths() throws -> [String] {
    let result = ProcessRunner().run("/bin/ps", ["-axo", "comm="], timeout: 10)
    guard result.ok else { throw err("无法检查运行中的应用，已暂停卸载") }
    return result.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        + NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path }
}

private func applicationPreviewPayload(_ plan: UninstallPlan) throws -> [String: Any] {
    let protected = try plan.applying(protectionStore)
    return ["token": protected.token, "app": try jsonObject(protected.app),
            "parts": try jsonObject(protected.parts), "notices": protected.notices]
}

/// 首屏缓存在两条后台线上更新（看不懂的大目录、空间去向、健康提醒）；每次拿到的是一份完整快照
private final class ReportCache: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any]
    init(_ initial: [String: Any]) { values = initial }
    /// 更新一项并立刻存盘，整个过程在锁里：多条后台线不会乱序写盘，
    /// 也不会在新一轮扫描开始之后，用旧一轮的结果覆盖缓存（锁内再核对一次是不是当前这一轮）
    func set(_ key: String, _ value: Any, to url: URL, ifCurrent: () -> Bool) {
        lock.lock(); defer { lock.unlock() }
        guard ifCurrent() else { return }
        values[key] = value
        CleanupCache.save(values, to: url)
    }
}

private func pendingTrashPayload() -> [String: Any] {
    let pending = trashLedger.pending()
    return ["count": pending.count, "size": pending.reduce(UInt64(0)) { $0 + $1.bytes }]
}

/// 遍历结束后写空间变化快照：每个根一次，子项取父目录正好是该根的目录。失败只提示，不影响扫描
private func recordSpaceGrowth(walk: CleanupOverviewResult, bridge: Bridge) {
    var saved: [SpaceGrowthReport] = [], failure: String?, skipped: [[String: String]] = []
    guard walk.complete else { return }
    let generation = walk.generation
    for (root, total) in walk.rootTotals.sorted(by: { $0.key < $1.key }) {
        guard cleanupOverview.isCurrent(captureID: walk.captureID) else { return }
        // 有读不到的目录时这一根的总量偏小，记下来会在授权后变成假的增长：本次不记录，保留之前的历史
        guard SpaceGrowthStore.coverageComplete(root: root, unreadable: walk.unreadable) else {
            skipped.append(["root": root, "reason": "部分目录读不到，本次未记录"]); continue
        }
        let children = walk.dirs.filter { FolderTree.parent(of: $0.key) == root }.map { (path: $0.key, bytes: $0.value) }
        do {
            let report = try maintenanceGrowth.record(root: root, total: total, children: children, capturedAt: walk.capturedAt, event: walk.event, captureID: walk.captureID)
            if report.snapshotCount > 0 { saved.append(report) } else { failure = report.reason }   // 0 = 被拒绝，没有保存
        } catch { failure = error.localizedDescription }
    }
    guard cleanupOverview.isCurrent(captureID: walk.captureID) else { return }
    var payload: [String: Any] = ["generation": generation, "capturedAt": ISO8601DateFormatter().string(from: walk.capturedAt)]
    if let reports = try? maintenanceJSON(saved) { payload["reports"] = reports }
    if let failure { payload["error"] = failure }
    if !skipped.isEmpty { payload["skipped"] = skipped }
    bridge.emit("spaceGrowth", payload)
}

private func cleanupPayload(_ list: CleanupList, scanning: Bool, generation: UInt64) -> [String: Any] {
    let (total, free) = diskUsage()
    let entries: [CleanupEntry]
    var protectionError: String? = nil
    let learning = CleanupPreferenceLearning(store: preferenceStore, source: .gui)
    do { entries = learning.decorate(try protectionStore.apply(to: list).entries) }
    catch { entries = []; protectionError = error.localizedDescription }
    var payload: [String: Any] = ["generation": generation, "categories": (try? jsonObject(CleanupCategories.all)) ?? [], "entries": (try? jsonObject(entries)) ?? [],
            "protected": ["count": list.protectedCount, "size": list.protectedSize],
            "disk": ["total": total, "free": free], "scanning": scanning,
            "pendingTrash": pendingTrashPayload()]
    if let protectionError { payload["protectionError"] = protectionError }
    payload["preferenceWarning"] = learning.warnings.joined(separator: "；")
    return payload
}
private final class HistoryConversionControl {
    private let lock = NSLock()
    private var running = false
    private var cancelled = false

    func begin() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !running else { return false }
        running = true; cancelled = false
        return true
    }

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func shouldContinue() -> Bool { lock.lock(); defer { lock.unlock() }; return !cancelled }
    func finish() { lock.lock(); running = false; lock.unlock() }
}
private let historyConversion = HistoryConversionControl()

private func err(_ msg: String, code: Int = 400) -> NSError {
    NSError(domain: "roomy", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
}
private func jsonObject<T: Encodable>(_ v: T) throws -> Any {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(v))
}
private func appendLog(_ entry: [String: Any]) {
    try? OperationLogStore(url: logURL).append(entry)
}
private func isoNow() -> String {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f.string(from: Date())
}

private final class ScanBridgeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<[String: Any], Error>?
    let finished = DispatchSemaphore(value: 0)

    func complete(_ value: Result<[String: Any], Error>) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = value
        lock.unlock()
        finished.signal()
    }

    func value() throws -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return try result!.get()
    }
}

private func indexSummary(_ index: ScanIndex) -> [String: Any] {
    [
        "root": index.rootPath,
        "entries": index.entries.count,
        "allocatedBytes": index.entries.isEmpty ? 0 : index.totalAllocated(of: 0)
    ]
}

private final class UnifiedReportGate: @unchecked Sendable {
    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<ScanReport, Error>?
}

private final class ScanBridgeRuntime: @unchecked Sendable {
    private let lock = NSLock()
    private let transitionLock = NSLock()
    private let coordinator = ScanCoordinator()
    private var handle: ScanHandle?
    private var state = ScanBridgeState()
    private var starting = false
    private var pending: [ScanEvent] = []
    private var gates: [ScanGeneration: UnifiedReportGate] = [:]
    private var terminal: [ScanGeneration: Result<ScanReport, Error>] = [:]
    private var cachedGeneration: ScanGeneration?
    private var priorityCleanupItems: [String: ScanItem] = [:]
    private var lastPrioritySequence: UInt64 = 0
    private let processingQueue = DispatchQueue(label: "app.roomy.scan-bridge")

    func start(root: URL, bridge: Bridge, useCache: Bool = true) -> ScanGeneration {
        transitionLock.lock()
        defer { transitionLock.unlock() }
        lock.lock()
        let displacedGeneration = state.generation.flatMap {
            state.isActive(generation: $0) ? $0 : nil
        }
        let displacedHandle = displacedGeneration == nil ? nil : handle
        if let displacedGeneration { _ = state.cancel(generation: displacedGeneration) }
        starting = true
        pending = []
        priorityCleanupItems.removeAll()
        lastPrioritySequence = 0
        lock.unlock()
        displacedHandle?.cancel()
        if let displacedGeneration {
            finish(generation: displacedGeneration, result: .failure(CancellationError()))
        }
        stateLock.lock(); cleanupReport = nil; stateLock.unlock()
        let callback: ScanCoordinator.EventHandler = { [weak self, weak bridge] event in
            guard let self, let bridge else { return }
            self.receive(event, bridge: bridge)
        }
        let handle = useCache
            ? coordinator.resume(root: root, priorityPlan: nil, onEvent: callback)
            : coordinator.start(root: root, priorityPlan: nil, onEvent: callback)
        lock.lock()
        self.handle = handle
        state.start(generation: handle.generation)
        cachedGeneration = nil
        starting = false
        let queued = pending
        pending = []
        lock.unlock()
        queued.forEach { event in processingQueue.async { self.process(event, bridge: bridge) } }
        return handle.generation
    }

    func wait(for generation: ScanGeneration) throws -> ScanReport {
        let gate = UnifiedReportGate()
        lock.lock()
        if let result = terminal.removeValue(forKey: generation) {
            lock.unlock()
            return try result.get()
        }
        gates[generation] = gate
        lock.unlock()
        gate.semaphore.wait()
        lock.lock()
        let result = gate.result
        gates[generation] = nil
        lock.unlock()
        return try result!.get()
    }

    @discardableResult
    func cancel(generation: ScanGeneration) -> Bool {
        lock.lock()
        let accepted = state.cancel(generation: generation)
        if accepted { priorityCleanupItems.removeAll() }
        if accepted { lastPrioritySequence = 0 }
        let active = accepted ? handle : nil
        lock.unlock()
        active?.cancel()
        return accepted
    }

    func priorityItemsForCleanup() -> [ScanItem] {
        lock.lock(); defer { lock.unlock() }
        return Array(priorityCleanupItems.values)
    }

    func acknowledgePriorityRendered(generation: ScanGeneration, sequence: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard state.isActive(generation: generation), sequence > 0,
              sequence <= lastPrioritySequence else { return false }
        return true
    }

    private func receive(_ event: ScanEvent, bridge: Bridge) {
        lock.lock()
        if starting {
            pending.append(event)
            lock.unlock()
            return
        }
        lock.unlock()
        processingQueue.async { self.process(event, bridge: bridge) }
    }

    private func process(_ event: ScanEvent, bridge: Bridge) {
        switch event {
        case .cached(let cached):
            if publish(index: cached.index, diagnostics: [], generation: cached.generation,
                complete: false, cacheTrust: cached.trust, bridge: bridge) != nil {
                lock.lock(); cachedGeneration = cached.generation; lock.unlock()
            }
        case .validation(let validation):
            guard isActive(validation.generation) else { return }
            bridge.emit("scanValidation", [
                "generation": validation.generation,
                "trust": validation.trust.rawValue
            ])
        case .progress(let progress):
            guard isActive(progress.generation) else { return }
            bridge.emit("scanProgress", [
                "generation": progress.generation, "phase": progress.phase.rawValue,
                "files": progress.files, "directories": progress.directories,
                "allocatedBytes": progress.allocatedBytes, "path": progress.currentPath
            ])
        case .partial(let partial):
            guard isActive(partial.generation) else { return }
            bridge.emit("scanProgress", [
                "generation": partial.generation, "sequence": partial.sequence,
                "files": partial.files, "directories": partial.directories,
                "allocatedBytes": partial.allocatedBytes
            ])
            lock.lock(); let hasCachedTree = cachedGeneration == partial.generation; lock.unlock()
            if !hasCachedTree { publish(partial: partial, bridge: bridge) }
        case .priority(let incoming):
            lock.lock()
            let next = state.sequence + 1
            let accepted = state.accept(generation: incoming.generation, sequence: next)
            if accepted {
                lastPrioritySequence = next
                for candidate in incoming.candidates {
                    let path = URL(fileURLWithPath: candidate.path).standardizedFileURL.path
                    if candidate.state == .complete, let item = candidate.cleanupItem,
                       item.undo, item.risk != .lock,
                       item.identity?.logicalSize != nil,
                       item.identity?.modifiedNanoseconds != nil {
                        priorityCleanupItems[path] = item
                    } else {
                        priorityCleanupItems[path] = nil
                    }
                }
            }
            lock.unlock()
            guard accepted else { return }
            let snapshot = incoming.remapped(generation: incoming.generation, sequence: next)
            bridge.emit("scanPrioritySnapshot", (try? jsonObject(snapshot)) ?? [:])
        case .completed(let completion):
            guard let report = publish(index: completion.index, diagnostics: completion.diagnostics,
                generation: completion.generation, complete: true, cacheTrust: .fresh,
                bridge: bridge) else { return }
            bridge.emit("scanFinished", (try? jsonObject(report)) ?? [:])
            lock.lock(); priorityCleanupItems.removeAll(); lastPrioritySequence = 0; lock.unlock()
            finish(generation: completion.generation, result: .success(report))
            _ = terminate(completion.generation)
        case .cancelled(let generation):
            guard isCurrent(generation) else { return }
            lock.lock(); priorityCleanupItems.removeAll(); lastPrioritySequence = 0; lock.unlock()
            bridge.emit("scanCancelled", ["generation": generation])
            finish(generation: generation, result: .failure(CancellationError()))
        case .failed(let generation, let message):
            guard terminate(generation) else { return }
            lock.lock(); priorityCleanupItems.removeAll(); lastPrioritySequence = 0; lock.unlock()
            bridge.emit("scanFailed", ["generation": generation, "message": message])
            finish(generation: generation, result: .failure(err(message, code: 500)))
        }
    }

    @discardableResult
    private func publish(
        index: ScanIndex,
        diagnostics: [ScanDiagnostic],
        generation: ScanGeneration,
        complete: Bool,
        cacheTrust: CacheTrustState,
        bridge: Bridge
    ) -> ScanReport? {
        lock.lock(); let next = state.sequence + 1; lock.unlock()
        var report = buildUnifiedReport(index: index, diagnostics: diagnostics,
            generation: generation, sequence: next, complete: complete)
        if cacheTrust == .stale || cacheTrust == .unavailable { report.trust = .needsAttention }
        lock.lock()
        let accepted = state.accept(generation: generation, sequence: next)
        lock.unlock()
        guard accepted else { return nil }
        stateLock.lock()
        lastReport = report
        if complete { cleanupReport = report }
        stateLock.unlock()
        if complete, let data = try? JSONEncoder().encode(report) {
            try? data.write(to: cacheURL, options: .atomic)
        }
        var payload = (try? jsonObject(report)) as? [String: Any] ?? [:]
        payload["cached"] = cacheTrust == .validating
        bridge.emit("scanSnapshot", payload)
        return report
    }

    private func publish(partial: PartialScanSnapshot, bridge: Bridge) {
        lock.lock(); let next = state.sequence + 1; lock.unlock()
        let report = buildPartialReport(partial, sequence: next)
        lock.lock()
        let accepted = state.accept(generation: partial.generation, sequence: next)
        lock.unlock()
        guard accepted else { return }
        bridge.emit("scanSnapshot", (try? jsonObject(report)) ?? [:])
    }

    private func isActive(_ generation: ScanGeneration) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return state.isActive(generation: generation)
    }

    private func isCurrent(_ generation: ScanGeneration) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return state.generation == generation
    }

    private func terminate(_ generation: ScanGeneration) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return state.cancel(generation: generation)
    }

    private func finish(generation: ScanGeneration, result: Result<ScanReport, Error>) {
        lock.lock()
        if let gate = gates[generation] {
            gate.result = result
            gate.semaphore.signal()
        } else {
            terminal[generation] = result
        }
        lock.unlock()
    }
}

private let scanBridgeRuntime = ScanBridgeRuntime()

private func preferencePayload() throws -> [String: Any] {
    let learning = CleanupPreferenceLearning(store: preferenceStore, source: .gui)
    let entries = learning.decorate(try protectionStore.apply(to: cleanupSession.current()).entries)
    do {
        let snapshot = try preferenceStore.snapshot()
        return ["enabled": snapshot.enabled, "available": true,
                "rows": try maintenanceJSON(CleanupPreferencePolicy.rows(snapshot: snapshot)),
                "tierOverrides": CleanupTierAdjustments.payload(snapshot, titles: CleanupTierAdjustments.titles(of: entries)),
                "entries": try jsonObject(entries), "warning": learning.warnings.joined(separator: "；")]
    } catch {
        return ["available": false, "rows": [], "tierOverrides": ["overrides": [], "history": []],
                "entries": try jsonObject(entries), "warning": error.localizedDescription]
    }
}

/// 档位调整记录 + 重新装饰后的当前清单；换档、撤销、重置后共用。
private func tierAdjustmentPayload(remembered: Bool? = nil) throws -> [String: Any] {
    let learning = CleanupPreferenceLearning(store: preferenceStore, source: .gui)
    let entries = learning.decorate(try protectionStore.apply(to: cleanupSession.current()).entries)
    var payload = CleanupTierAdjustments.payload(try preferenceStore.snapshot(), titles: CleanupTierAdjustments.titles(of: entries))
    payload["entries"] = try jsonObject(entries)
    payload["warnings"] = learning.warnings
    if let remembered { payload["remembered"] = remembered }
    return payload
}

func registerHandlers(_ bridge: Bridge) {
    bridge.register("cleanupCodeRoots") { _ in codeRootSettingsPayload() }
    bridge.register("cleanupCodeRootAdd") { args in
        try requireGUIAccess()
        guard let paths = args["paths"] as? [String] else { throw err("请输入代码目录路径。") }
        guard cleanupSession.beginRun() else { throw err("其他操作尚未结束，请稍后再试。") }
        defer { cleanupSession.endRun() }
        try CodeRootStore.shared.add(paths: paths)
        _ = beginCleanupGeneration(); cleanupSession.reset()
        return codeRootSettingsPayload()
    }
    bridge.register("cleanupCodeRootChoose") { _ in
        try requireGUIAccess()
        guard cleanupSession.beginRun() else { throw err("其他操作尚未结束，请稍后再试。") }
        defer { cleanupSession.endRun() }
        var paths: [String] = []
        DispatchQueue.main.sync {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false
            panel.allowsMultipleSelection = true; panel.canCreateDirectories = false; panel.showsHiddenFiles = true
            panel.message = "选择代码仓库或 worktree 所在的目录，可选择多个位置。"
            if panel.runModal() == .OK { paths = panel.urls.map(\.path) }
        }
        guard !paths.isEmpty else { return ["cancelled": true] }
        try CodeRootStore.shared.add(paths: paths)
        _ = beginCleanupGeneration(); cleanupSession.reset()
        return codeRootSettingsPayload()
    }
    // 首次启动的选择面板："添加文件夹…"只把选中的路径交回页面，确认时才一起保存
    bridge.register("cleanupCodeRootPick") { _ in
        try requireGUIAccess()
        var paths: [String] = []
        DispatchQueue.main.sync {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false
            panel.allowsMultipleSelection = true; panel.canCreateDirectories = false; panel.showsHiddenFiles = true
            panel.message = "选择代码仓库或 worktree 所在的目录，可选择多个位置。"
            if panel.runModal() == .OK { paths = panel.urls.map(\.path) }
        }
        return ["paths": paths]
    }
    // 确认选择：扫描范围就是这些目录（可以一个都不选），之后不再并入自动发现的位置
    bridge.register("cleanupCodeRootSetup") { args in
        try requireGUIAccess()
        guard let paths = args["paths"] as? [String], paths.count <= 64, paths.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 4096 }) else {
            throw err("代码目录参数无效。")
        }
        guard cleanupSession.beginRun() else { throw err("其他操作尚未结束，请稍后再试。") }
        defer { cleanupSession.endRun() }
        try CodeRootStore.shared.choose(paths: paths)
        _ = beginCleanupGeneration(); cleanupSession.reset()
        return codeRootSettingsPayload()
    }
    bridge.register("cleanupCodeRootRemove") { args in
        try requireGUIAccess()
        guard let path = args["path"] as? String else { throw err("缺少代码目录路径。") }
        guard cleanupSession.beginRun() else { throw err("其他操作尚未结束，请稍后再试。") }
        defer { cleanupSession.endRun() }
        try CodeRootStore.shared.remove(path: path)
        _ = beginCleanupGeneration(); cleanupSession.reset()
        return codeRootSettingsPayload()
    }
    bridge.register("cleanupPreferences") { args in
        if args["enabled"] != nil || args["reset"] != nil {
            guard cleanupSession.beginRun() else { throw err("操作尚未结束，请稍后再试") }
            defer { cleanupSession.endRun() }
            if args["reset"] as? Bool == true { try preferenceStore.reset() }
            else if let enabled = args["enabled"] as? Bool { try preferenceStore.setEnabled(enabled) }
            else { throw err("偏好设置参数无效") }
        }
        return try preferencePayload()
    }
    registerAutomationHandlers(bridge)
    cleanupOverview.observe { [weak bridge] status in
        bridge?.emit("cleanupOverview", ["phase": status.phase.rawValue, "generation": status.generation])
    }
    bridge.register("cleanupOverviewStatus") { _ in overviewPayload() }
    bridge.register("cleanupOverviewStart") { _ in overviewPayload(cleanupOverview.refresh(event: .scan)) }
    registerMaintenanceHandlers(bridge)
    bridge.register("applicationList") { _ in
        try requireGUIAccess()
        let inventory = ApplicationCatalog.discover(roots: applicationRoots + ["/System/Applications"],
            runningPaths: try runningApplicationPaths(), sizeOf: ApplicationSession.measure)
        applicationSession.replace(inventory.apps)
        return try jsonObject(inventory)
    }
    bridge.register("applicationPreview") { args in
        try requireGUIAccess()
        guard let id = args["id"] as? String else { throw err("请选择应用") }
        return try applicationPreviewPayload(applicationSession.preview(id: id, home: HOME, runningPaths: runningApplicationPaths()))
    }
    bridge.register("applicationProtect") { args in
        guard let token = args["token"] as? String, let id = args["id"] as? String else { throw err("缺少保护项目") }
        guard cleanupSession.beginRun() else { throw err("操作尚未结束，请稍后再试") }
        defer { cleanupSession.endRun() }
        let plan = try applicationSession.current(token: token)
        guard let candidate = plan.candidates.first(where: { $0.entry.id == id }), candidate.action != nil else { throw err("项目不可处理") }
        try protectionStore.set(candidate, protected: true)
        return try applicationPreviewPayload(plan)
    }
    bridge.register("applicationUninstall") { args in
        try requireGUIAccess()
        guard let token = args["token"] as? String, let ids = args["ids"] as? [String] else { throw err("缺少卸载预览") }
        guard cleanupSession.beginRun() else { throw err("操作尚未结束，请稍后再试") }
        defer { cleanupSession.endRun() }
        let plan = try applicationSession.current(token: token)
        var env = CleanupEnvironment()
        env.log = { entry in var entry = entry; entry["source"] = "uninstall"; appendLog(entry) }
        let result = try UninstallRunner.run(plan: plan, ids: ids, store: protectionStore, appRoots: applicationRoots, catalogRoots: applicationRoots + ["/System/Applications"],
            env: env, runningPaths: runningApplicationPaths)
        trashLedger.record(result.outcomes.compactMap { outcome in
            guard outcome.ok, let destination = outcome.trashedTo else { return nil }
            let candidate = plan.candidates.first { $0.entry.id == outcome.id }
            return TrashedItem(path: destination, bytes: outcome.bytes, title: candidate?.entry.title ?? plan.app.title,
                               originalPath: candidate?.entry.path)
        })
        applicationSession.invalidate()
        let (total, free) = diskUsage()
        return ["outcomes": try jsonObject(result.outcomes), "freed": result.freedBytes, "trashed": result.trashedBytes,
                "pendingTrash": pendingTrashPayload(), "disk": ["total": total, "free": free]]
    }
    // Fresh free-space measurement after a cleanup; moving to Trash is not freeing bytes.
    bridge.register("diskSpace") { _ in
        let (total, free) = diskUsage()
        return ["total": total, "free": free]
    }


    bridge.register("ping") { args in
        ["pong": true, "echo": args["msg"] as? String ?? "", "at": isoNow()]
    }

    // 上次扫描结果，秒开用。没有就返回 null
    bridge.register("lastScan") { _ in
        stateLock.lock(); defer { stateLock.unlock() }
        guard let r = lastReport else { return NSNull() }
        bridge.emit("scanCached", ["trust": "fresh", "report": try jsonObject(r)])
        return try jsonObject(r)
    }

    // 用户主动查看时才读取历史；没有可比较的上一份快照就返回 null。
    bridge.register("scanGrowth") { args in
        let root = URL(fileURLWithPath: args["root"] as? String ?? NSHomeDirectory())
            .standardizedFileURL
        let resources = try root.resourceValues(forKeys: [.volumeUUIDStringKey])
        guard let uuidString = resources.volumeUUIDString,
              let volumeUUID = UUID(uuidString: uuidString) else {
            throw err("无法识别扫描磁盘")
        }
        let store = SnapshotStore(directory: appSupport)
        let history = store.listHistory(for: volumeUUID, rootPath: root.path)
        guard let current = history.first, current.isCurrent else { return NSNull() }
        for older in history.dropFirst() {
            if let pair = store.loadGrowthPair(newerID: current.id, olderID: older.id,
                newerRevision: current.revision, olderRevision: older.revision,
                for: volumeUUID, rootPath: root.path) {
                return try jsonObject(SnapshotGrowthAnalyzer.compare(
                    current: pair.current, previous: pair.previous, limit: 20))
            }
        }
        return NSNull()
    }

    bridge.register("scanHistory") { args in
        let root = URL(fileURLWithPath: args["root"] as? String ?? NSHomeDirectory())
            .standardizedFileURL
        let resources = try root.resourceValues(forKeys: [.volumeUUIDStringKey])
        guard let uuidString = resources.volumeUUIDString,
              let volumeUUID = UUID(uuidString: uuidString) else {
            throw err("无法识别扫描磁盘")
        }
        return try jsonObject(SnapshotStore(directory: appSupport)
            .listHistory(for: volumeUUID, rootPath: root.path))
    }

    bridge.register("compactScanHistory") { args in
        let root = URL(fileURLWithPath: args["root"] as? String ?? NSHomeDirectory())
            .standardizedFileURL
        let resources = try root.resourceValues(forKeys: [.volumeUUIDStringKey])
        guard let uuidString = resources.volumeUUIDString,
              let volumeUUID = UUID(uuidString: uuidString) else {
            throw err("无法识别扫描磁盘")
        }
        guard historyConversion.begin() else { throw err("已有历史压缩正在进行") }
        defer { historyConversion.finish() }
        let result = SnapshotStore(directory: appSupport).compactLegacyHistory(
            for: volumeUUID, rootPath: root.path,
            shouldContinue: { historyConversion.shouldContinue() },
            onProgress: { progress in
                if let value = try? jsonObject(progress) {
                    bridge.emit("historyCompressionProgress", value)
                }
            })
        return try jsonObject(result)
    }

    bridge.register("cancelScanHistoryCompaction") { _ in
        historyConversion.cancel()
        return ["cancelled": true]
    }

    bridge.register("compareScans") { args in
        let root = URL(fileURLWithPath: args["root"] as? String ?? NSHomeDirectory())
            .standardizedFileURL
        guard let newerID = args["newer"] as? String,
              let olderID = args["older"] as? String else { throw err("请选择两次扫描") }
        let resources = try root.resourceValues(forKeys: [.volumeUUIDStringKey])
        guard let uuidString = resources.volumeUUIDString,
              let volumeUUID = UUID(uuidString: uuidString) else {
            throw err("无法识别扫描磁盘")
        }
        let store = SnapshotStore(directory: appSupport)
        guard let pair = store.loadGrowthPair(newerID: newerID, olderID: olderID,
            newerRevision: args["newerRevision"] as? String,
            olderRevision: args["olderRevision"] as? String,
            for: volumeUUID, rootPath: root.path) else {
            throw err("扫描历史已变化，请重新打开对比")
        }
        return try jsonObject(SnapshotGrowthAnalyzer.compare(current: pair.current,
            previous: pair.previous, limit: 20))
    }

    bridge.register("operationLog") { _ in
        try OperationLogStore(url: logURL).recent(limit: 100)
    }

    bridge.register("protectedPaths") { _ in
        try mapProtectionStore.list()
    }
    bridge.register("protectPath") { args in
        guard let path = args["path"] as? String else { throw err("缺少要保护的路径") }
        do { return try mapProtectionStore.add(path) }
        catch UserProtectionError.invalidPath { throw err("只能保护用户目录中现存的文件或文件夹") }
    }
    bridge.register("unprotectPath") { args in
        guard let path = args["path"] as? String else { throw err("缺少要移除的路径") }
        do { return try mapProtectionStore.remove(path) }
        catch UserProtectionError.invalidPath { throw err("无效的保护路径") }
    }
    bridge.register("openFullDiskAccessSettings") { _ in
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") else {
            throw err("无法打开系统设置")
        }
        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
        return true
    }

    // 兼容旧网页：等待新流式扫描结束后返回最终报告。
    bridge.register("scan") { args in
        try requireGUIAccess()
        let root = URL(fileURLWithPath: args["root"] as? String ?? NSHomeDirectory())
        let generation = scanBridgeRuntime.start(root: root, bridge: bridge)
        return try jsonObject(scanBridgeRuntime.wait(for: generation))
    }

    bridge.register("scanStart") { args in
        try requireGUIAccess()
        let root = URL(fileURLWithPath: args["root"] as? String ?? NSHomeDirectory())
        let useCache = renderBenchmarkOutputPath == nil &&
            !(args["fresh"] as? Bool ?? false)
        return ["generation": scanBridgeRuntime.start(root: root, bridge: bridge,
            useCache: useCache)]
    }
    bridge.register("scanCancel") { args in
        let generation = (args["generation"] as? NSNumber)?.uint64Value ?? 0
        return ["cancelled": scanBridgeRuntime.cancel(generation: generation)]
    }
    bridge.register("scanPriorityRendered") { args in
        let generation = (args["generation"] as? NSNumber)?.uint64Value ?? 0
        let sequence = (args["sequence"] as? NSNumber)?.uint64Value ?? 0
        let accepted = scanBridgeRuntime.acknowledgePriorityRendered(
            generation: generation, sequence: sequence)
        if accepted, renderBenchmarkOutputPath != nil {
            recordRenderedPriorityBenchmark([
                "generation": generation,
                "sequence": sequence,
                "elapsedSeconds": (args["elapsedSeconds"] as? NSNumber)?.doubleValue ?? -1,
                "observedBytes": (args["observedBytes"] as? NSNumber)?.uint64Value ?? 0,
                "state": args["state"] as? String ?? "unknown",
                "visibility": args["visibility"] as? String ?? "unknown"
            ])
        }
        return ["accepted": accepted]
    }

    // 移到废纸篓。逐项返回结果，绝不因为一项失败就整批放弃
    bridge.register("trash") { args in
        try requireGUIAccess()
        guard let paths = args["paths"] as? [String], !paths.isEmpty else { throw err("没有要处理的路径") }
        guard cleanupSession.beginRun() else { throw err("操作尚未结束，请稍后再试") }
        defer { cleanupSession.endRun() }
        stateLock.lock(); let report = cleanupReport; stateLock.unlock()
        let priorityItems = scanBridgeRuntime.priorityItemsForCleanup()
        guard report != nil || !priorityItems.isEmpty else {
            throw err("还没有可清理的完整扫描结果，不能删除任何东西")
        }

        let authorization = CleanupAuthorization(report: report, priorityItems: priorityItems)
        let home = NSHomeDirectory()
        let learning = CleanupPreferenceLearning(store: preferenceStore, source: .gui)
        let batch = learning.begin()

        var results: [[String: Any]] = []
        var freed: UInt64 = 0
        var needsRescan = false

        for path in paths {
            func fail(_ why: String, source: String = "rule") {
                results.append(["path": path, "ok": false, "error": why])
                // --probe 自检用的哨兵路径不写进用户的真实操作日志
                if !path.hasPrefix("/tmp/roomy-probe") {
                    appendLog(["at": isoNow(), "path": path, "ok": false, "error": why, "source": source])
                }
            }
            guard let item = authorization.item(for: path) else {
                fail("不在本次可清理结果里，或该项目仅供查看"); continue
            }
            if try protectionStore.blocks(path: path) { fail("此项目在保护清单中"); continue }
            let live: LiveFile
            switch CleanupValidator().validate(path: path, expected: item, home: home) {
            case .allowed(let value): live = value
            case .changed(let reason):
                needsRescan = true
                fail("文件在扫描后发生变化：\(reason)，请重新扫描", source: "identity_changed")
                continue
            case .blocked(let reason):
                fail(reason)
                continue
            }

            var out: NSURL?
            do {
                _ = live.parentDescriptor
                try mapProtectionStore.performIfUnprotected(path) {
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: path),
                        resultingItemURL: &out)
                }
                freed += item.size
                results.append(["path": path, "ok": true, "trashedTo": out?.path ?? "", "bytes": item.size])
                if let destination = out?.path {
                    var candidate = CleanupCandidate(source: "manual", key: path, title: item.name, size: item.size,
                        evidence: item.evidence, risk: item.risk, action: .trash(item: item))
                    candidate.entry.preferenceKey = CleanupPreferenceKeys.forRule(item)
                    learning.record(outcomes: [.init(id: candidate.entry.id, ok: true, message: "", bytes: item.size, trashedTo: destination)],
                        list: CleanupList(candidates: [candidate]), ledger: trashLedger, batch: batch)
                }
                appendLog(["at": isoNow(), "path": path, "ok": true, "bytes": item.size,
                           "trashedTo": out?.path ?? "", "rule": item.rule, "risk": item.risk.rawValue, "source": "rule"])
            } catch UserProtectionError.protected {
                fail("位于你设置的保护区内，请先从保护区移除")
            } catch {
                let ns = error as NSError
                let why: String
                switch ns.code {
                case NSFileWriteNoPermissionError, 513: why = "没有权限。到 系统设置 → 隐私与安全性 → 完全磁盘访问 里勾上腾地儿"
                case NSFileLockingError:                why = "文件正被别的程序占用，先退出那个程序"
                default:                                why = ns.localizedDescription
                }
                fail(why)
            }
        }
        if needsRescan {
            _ = scanBridgeRuntime.start(root: URL(fileURLWithPath: home), bridge: bridge)
        }
        return ["results": results, "freed": freed, "warnings": learning.warnings]
    }

    // 界面状态（目前只有"已处理标记"）。按路径存，跨扫描、跨启动都认得
    bridge.register("loadState") { _ in
        guard let d = try? Data(contentsOf: stateURL),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return ["reviewed": [:]] }
        return o
    }
    bridge.register("saveState") { args in
        var state = args
        if let rev = args["reviewed"] as? [String: Any] {
            // 磁盘上已经不存在的路径没必要再记着（比如已经腾掉的）；相对路径（演示数据）原样保留
            state["reviewed"] = rev.filter { k, _ in !k.hasPrefix("/") || access(k, F_OK) == 0 }
        }
        let d = try JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys])
        try d.write(to: stateURL, options: .atomic)
        return ["saved": (state["reviewed"] as? [String: Any])?.count ?? 0]
    }

    bridge.register("reveal") { args in
        guard let path = args["path"] as? String else { throw err("缺少 path") }
        DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        return true
    }

    bridge.register("openLog") { _ in
        DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([logURL]) }
        return logURL.path
    }

    bridge.register("cleanupProtections") { _ in
        return try jsonObject(protectionStore.all())
    }
    bridge.register("cleanupHistory") { _ in
        let recoverable = trashLedger.recoveryItems().map { item -> [String: Any] in
            ["id": item.recoveryID, "title": item.title, "size": item.bytes, "trashPath": item.path,
             "originalPath": item.originalPath ?? "", "at": item.recordedAt ?? "",
             "note": item.recoveryNote ?? "", "canRestore": item.originalPath != nil && item.deviceID != nil && item.fileID != nil]
        }
        return ["recoverable": recoverable, "operations": try OperationHistory.read(url: logURL)]
    }
    bridge.register("cleanupRestore") { args in
        guard let id = args["id"] as? String else { throw err("缺少恢复项目") }
        guard cleanupSession.beginRun() else { throw err("操作尚未结束，请稍后再试") }
        defer { cleanupSession.endRun() }
        let learning = CleanupPreferenceLearning(store: preferenceStore, source: .gui)
        let item = try learning.restore(ledger: trashLedger, id: id)
        appendLog(["at": isoNow(), "title": item.title, "path": item.originalPath ?? "", "ok": true,
                   "bytes": item.bytes, "source": "restore", "action": "还原到原位置", "message": item.recoveryNote ?? ""])
        let current: [CleanupEntry]
        do { current = try protectionStore.apply(to: cleanupSession.current()).entries } catch { current = [] }
        learning.applyLearning(entries: current)
        let (total, free) = diskUsage()
        return ["pendingTrash": pendingTrashPayload(), "disk": ["total": total, "free": free], "note": item.recoveryNote ?? "", "warnings": learning.warnings]
    }
    bridge.register("cleanupProtect") { args in
        guard let id = args["id"] as? String, let protect = args["protected"] as? Bool else { throw err("缺少保护项目") }
        guard cleanupSession.beginRun() else { throw err("操作尚未结束，请稍后再试") }
        defer { cleanupSession.endRun() }
        let learning = CleanupPreferenceLearning(store: preferenceStore, source: .gui)
        if protect {
            guard let candidate = cleanupSession.current().candidate(id: id), candidate.action != nil else {
                throw err("此项目不在当前清单中，请重新扫描")
            }
            try protectionStore.set(candidate, protected: true)
            learning.attempt { try preferenceStore.protect(candidateID: id, title: candidate.entry.title,
                path: candidate.entry.path, key: candidate.entry.preferenceKey) }
        } else {
            try protectionStore.remove(id: id)
            learning.attempt { try preferenceStore.unprotect(candidateID: id) }
        }
        return ["protections": try jsonObject(protectionStore.all()), "warnings": learning.warnings,
                "entries": try jsonObject(learning.decorate(protectionStore.apply(to: cleanupSession.current()).entries))]
    }

    bridge.register("cleanupTierSet") { args in
        guard let id = args["id"] as? String, let name = args["tier"] as? String,
              let tier = CleanupTier(rawValue: name) ?? CleanupTierAdjustments.tier(letter: name) else { throw err("档位参数无效") }
        guard cleanupSession.beginRun() else { throw err("操作尚未结束，请稍后再试") }
        defer { cleanupSession.endRun() }
        let learning = CleanupPreferenceLearning(store: preferenceStore, source: .gui)
        let shown = learning.decorate(try protectionStore.apply(to: cleanupSession.current()).entries)
        guard let entry = shown.first(where: { $0.id == id }) else { throw err("此项目不在当前清单中，请重新扫描") }
        switch try CleanupTierMove.decide(entry: entry, to: tier) {
        case .unchanged:
            var payload = try tierAdjustmentPayload()
            payload["unchanged"] = true; payload["notice"] = CleanupTierAdjustments.unchangedNotice
            return payload
        case .remember(let key, let from):
            try preferenceStore.setTier(key: key, tier: tier, from: from, origin: .manual, reason: "你调整过")
            return try tierAdjustmentPayload(remembered: true)
        case .sessionOnly:
            guard cleanupSession.setSessionTier(id: id, tier: tier) else { throw err("此项目不在当前清单中，请重新扫描") }
            return try tierAdjustmentPayload(remembered: false)
        }
    }
    bridge.register("cleanupTierOverrides") { _ in
        var payload = CleanupTierAdjustments.payload(try preferenceStore.snapshot(),
            titles: CleanupTierAdjustments.titles(of: cleanupSession.current().entries))
        payload["available"] = true
        return payload
    }
    bridge.register("cleanupTierUndo") { args in
        guard let keyID = args["keyID"] as? String, !keyID.isEmpty else { throw err("缺少要撤销的调整") }
        guard cleanupSession.beginRun() else { throw err("操作尚未结束，请稍后再试") }
        defer { cleanupSession.endRun() }
        try preferenceStore.undoOverride(keyID: keyID)
        return try tierAdjustmentPayload()
    }
    bridge.register("cleanupTierResetManual") { _ in
        guard cleanupSession.beginRun() else { throw err("操作尚未结束，请稍后再试") }
        defer { cleanupSession.endRun() }
        try preferenceStore.resetManualOverrides()
        return try tierAdjustmentPayload()
    }

    // 一次扫描 = 发现 → 统计（只遍历一遍）→ 组装；每段推一次进度，最后推清单、"看不懂的大目录"，并写入首屏缓存
    bridge.register("cleanupScan") { _ in
        try requireGUIAccess()
        let generation = beginCleanupGeneration()
        cleanupSession.reset()
        func emitStage(_ stage: String, _ state: String, _ seconds: Double) {
            guard scanGenerations.isCurrent(generation) else { return }
            bridge.emit("cleanupStage", ["generation": generation, "stage": stage, "state": state, "seconds": seconds])
        }
        let result = ScanPipeline.run(stage: emitStage)
        guard scanGenerations.isCurrent(generation) else { throw err("已有更新的一次扫描") }
        var payload = cleanupPayload(cleanupSession.setScan(items: result.items, probes: result.probes, ownerScopes: result.ownerScopes),
                                     scanning: false, generation: generation)
        payload["codeRoots"] = result.codeRoots
        payload["codeRootWarnings"] = result.rootWarnings
        payload["rootSettings"] = codeRootSettingsPayload()
        bridge.emit("cleanupList", payload)

        var cache = payload
        cache.removeValue(forKey: "rootSettings")
        cache["entries"] = try jsonObject(cleanupSession.current().entries)
        cache.removeValue(forKey: "preferenceWarning")
        cache.removeValue(forKey: "pendingTrash")
        CleanupCache.save(cache, to: cleanupCacheURL)

        // 受保护文件夹里的规则：读的时候可能弹授权框，放在后台，好了再并进清单
        DispatchQueue.global(qos: .utility).async {
            let extra = ScanPipeline.protectedResults()
            guard scanGenerations.isCurrent(generation), !(extra.items.isEmpty && extra.probes.isEmpty) else { return }
            bridge.emit("cleanupList", cleanupPayload(cleanupSession.add(items: extra.items, probes: extra.probes),
                                                       scanning: false, generation: generation))
        }

        // 清单已经能用了；"按文件夹看"要走完整个家目录和系统区域，放到后台慢慢算，算完通知页面再取。
        // 空间去向 / 读不到的空间 / 空间变化 用同一次遍历的结果；健康提醒的命令可能卡到超时，另起一条线，两路都不挡清单
        let cacheBox = ReportCache(cache)
        let agents = cleanupSession.current().candidates.filter { $0.entry.source == "agenthealth" }
        func emitReport(_ fields: [String: Any]) {
            guard scanGenerations.isCurrent(generation) else { return }
            bridge.emit("cleanupReport", fields.merging(["generation": generation]) { a, _ in a })
            for (key, value) in fields where key != "error" {
                cacheBox.set(key, value, to: cleanupCacheURL) { scanGenerations.isCurrent(generation) }
            }
        }
        DispatchQueue.global(qos: .utility).async {
            let findings = HealthReport.collect(runner: ProcessRunner(), tools: ToolLocator(), launchAgents: agents)
            emitReport(["health": (try? jsonObject(findings)) ?? []])
        }
        overviewGenerationLock.lock()
        guard scanGenerations.isCurrent(generation) else {
            overviewGenerationLock.unlock()
            throw err("已有更新的一次扫描")
        }
        cleanupOverview.prepare(generation: generation, walk: { shouldContinue in
            // A requested refresh can follow cleanup. Measure fresh tree sizes for every capture.
            let walk = ScanPipeline.folderWalk(roots: result.sizeRoots, shouldContinue: shouldContinue)
            return CleanupOverviewResult(generation: generation, dirs: walk.dirs, rootTotals: walk.rootTotals,
                                         unreadable: walk.unreadable, complete: walk.complete)
        }, deliver: { walk in
            guard cleanupOverview.isCurrent(captureID: walk.captureID) else { return }
            bridge.emit("cleanupFoldersReady", ["generation": generation])
            if let usage = SpaceOverview.dataVolumeUsage() {
                let overview = SpaceOverview.compute(dataUsed: usage.used, free: usage.free, areaSizes: walk.rootTotals,
                    unreadable: SpaceOverview.unreadableHints(walkUnreadable: walk.unreadable))
                var json = (try? jsonObject(overview)) as? [String: Any] ?? [:]
                json["home"] = HOME
                emitReport(["overview": json])
            } else {
                emitReport(["overview": NSNull(), "error": "无法读取数据卷的用量"])
            }
            // 空间变化：每个遍历根各记一次快照（根的总量 + 够大的直接子目录）
            recordSpaceGrowth(walk: walk, bridge: bridge)
        })
        overviewGenerationLock.unlock()
        return payload
    }

    // 取消正在进行的扫描：作废当前这一批，正在跑的那次扫描完成后会因"已有更新的一次扫描"丢弃结果，不再推进度、不写缓存
    bridge.register("cleanupCancel") { _ in
        _ = beginCleanupGeneration()
        return ["cancelled": true]
    }

    // "按文件夹看"：最近一次完整遍历里某个目录的直接子目录，配上清单里对应的条目（档位、能不能选）。遍历还没完成时 pending
    bridge.register("cleanupFolders") { args in
        let path = args["path"] as? String ?? "/"
        guard path == "/" || (path.hasPrefix("/") && !path.hasSuffix(FolderTree.restSuffix)) else { throw err("目录参数无效") }
        guard let walk = cleanupOverview.result() else {
            return ["pending": true, "overview": overviewPayload(cleanupOverview.request())]
        }
        let learning = CleanupPreferenceLearning(store: preferenceStore, source: .gui)
        let entries = learning.decorate(try protectionStore.apply(to: cleanupSession.current()).entries)
        let nodes = FolderTree.children(of: path, dirs: walk.dirs, rootTotals: walk.rootTotals, unreadable: walk.unreadable, entries: entries)
        var payload: [String: Any] = ["nodes": try jsonObject(nodes),
                                      "total": FolderTree.total(of: path, dirs: walk.dirs, rootTotals: walk.rootTotals)]
        payload["parent"] = FolderTree.parentPath(of: path, rootTotals: walk.rootTotals) ?? NSNull()
        return payload
    }

    // 看板详情里展开一项：只认当前清单里的条目，列出它的文件夹下直接子项各占多少（只读）
    bridge.register("cleanupEntryContents") { args in
        guard let id = args["id"] as? String,
              let entry = cleanupSession.current().candidates.first(where: { $0.entry.id == id })?.entry else {
            throw err("这一项不在当前清单里，请重新扫描")
        }
        guard let path = entry.path, let contents = FolderContents.list(path: path) else { throw err("这一项没有可以展开的文件夹") }
        return try jsonObject(contents)
    }

    // 打开即显示：上次的清单（只读展示，不能执行），磁盘容量和待永久删除换成现在的
    bridge.register("cleanupCached") { _ in
        guard var cached = CleanupCache.load(from: cleanupCacheURL) else { return NSNull() }
        if let raw = cached["entries"], let data = try? JSONSerialization.data(withJSONObject: raw),
           let entries = try? JSONDecoder().decode([CleanupEntry].self, from: data) {
            let list = CleanupList(candidates: entries.map { CleanupCandidate(entry: $0, action: nil) })
            let learning = CleanupPreferenceLearning(store: preferenceStore, source: .gui)
            cached["entries"] = try jsonObject(learning.decorate(protectionStore.apply(to: list).entries))
            cached["preferenceWarning"] = learning.warnings.joined(separator: "；")
        }
        let (total, free) = diskUsage()
        cached["disk"] = ["total": total, "free": free]
        cached["pendingTrash"] = pendingTrashPayload()
        cached["generation"] = 0
        cached["fromCache"] = true
        return cached
    }

    bridge.register("cleanupExport") { args in
        guard let ids = args["ids"] as? [String] else { throw err("请选择要导出的清理项") }
        guard cleanupSession.beginRun() else { throw err("其他操作尚未结束，请稍后再试") }
        defer { cleanupSession.endRun() }
        let (current, revision) = cleanupSession.reviewContext()
        let list = try protectionStore.apply(to: current)
        let review = try CleanupReview(ids: ids, list: list)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        let data = Data(try review.markdown(appVersion: version).utf8)
        guard let destination = try CleanupReviewExport.save(data, filename: "腾地儿-待清理清单-" + String(review.token.prefix(8)) + ".md") else { return ["cancelled": true] }
        try cleanupSession.rememberReview(review, revision: revision)
        return ["cancelled": false, "token": review.token, "path": destination.path]
    }

    bridge.register("cleanupRun") { args in
        try requireGUIAccess()
        guard let ids = args["ids"] as? [String], !ids.isEmpty else { throw err("没有选中任何项目") }
        guard cleanupSession.beginRun() else { throw err("上一次清理还没结束") }
        defer { cleanupSession.endRun() }
        var env = CleanupEnvironment()
        env.log = { appendLog($0) }
        let list = try protectionStore.apply(to: cleanupSession.current())
        try cleanupSession.validateReview(token: args["reviewToken"] as? String, ids: ids, list: list)
        let learning = CleanupPreferenceLearning(store: preferenceStore, source: .gui)
        let batch = learning.begin()
        let summary = CleanupRunner.run(ids: ids, list: list, env: env) { outcome in
            bridge.emit("cleanupProgress", (try? jsonObject(outcome)) ?? [:])
        }
        learning.record(outcomes: summary.outcomes, list: list, ledger: trashLedger, batch: batch)
        // 只有真的清理了别的项，没勾的 A 档项才算"取消勾选"
        if summary.outcomes.contains(where: \.ok) {
            learning.recordDeclined(list: list, ranIDs: ids, batch: batch)
            cleanupOverview.refresh(event: .cleanup)
        }
        learning.applyLearning(entries: list.entries, batch: batch)
        let (total, free) = diskUsage()
        return ["warnings": learning.warnings, "outcomes": try jsonObject(summary.outcomes), "freed": summary.freedBytes, "trashed": summary.trashedBytes,
                "permanent": summary.permanentBytes, "pendingTrash": pendingTrashPayload(), "disk": ["total": total, "free": free]]
    }

    // 只永久删除账本里 Roomy 自己移进废纸篓、且仍是原物的项；网页不能指定路径
    bridge.register("cleanupPurge") { _ in
        try requireGUIAccess()
        guard cleanupSession.beginRun() else { throw err("上一次清理还没结束") }
        defer { cleanupSession.endRun() }
        let before = diskUsage().1
        let result = trashLedger.purge { path in try TrashLedger.forceRemove(path) }
        for item in result.removed {
            appendLog(["at": isoNow(), "path": item.path, "ok": true, "bytes": item.bytes, "source": "purge"])
        }
        for (item, why) in result.failed {
            appendLog(["at": isoNow(), "path": item.path, "ok": false, "error": why, "source": "purge"])
        }
        if !result.removed.isEmpty { cleanupOverview.refresh(event: .cleanup) }
        let (total, after) = diskUsage()
        return ["removed": result.removed.count, "failed": result.failed.map { ["title": $0.0.title, "error": $0.1] },
                "freed": after > before ? after - before : 0, "pendingTrash": pendingTrashPayload(),
                "disk": ["total": total, "free": after]]
    }
}
