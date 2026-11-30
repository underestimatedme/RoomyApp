import AppKit
import Foundation
import ServiceManagement

private func automationJSON<T: Encodable>(_ value: T) throws -> Any {
    let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
    return try JSONSerialization.jsonObject(with: encoder.encode(value))
}
private func scopeID(_ scope: AutomationScope) -> String { CleanupCandidate.stableID("automation-scope", scope.kind.rawValue + ":" + scope.path) }
func registerAutomationHandlers(_ bridge: Bridge) {
    bridge.register("automationStatus") { _ in
        let db = try AutomationService.store.read()
        return ["database": try automationJSON(db), "scopeIDs": Dictionary(uniqueKeysWithValues: db.rules.map { ($0.id, $0.scopes.map(scopeID)) }), "service": AutomationService.status(), "volume": try AutomationDiscovery.volume().map { try automationJSON($0) } ?? NSNull()] as [String: Any]
    }
    bridge.register("automationScopes") { _ in
        try requireGUIAccess()
        let scopes = try AutomationDiscovery.scopes()
        return try scopes.map { scope -> [String: Any] in
            ["id": scopeID(scope), "scope": try automationJSON(scope)]
        }
    }
    bridge.register("automationSave") { args in
        try requireGUIAccess()
        guard let volume = AutomationDiscovery.volume() else { throw automationError("无法读取磁盘容量") }
        let saved = try AutomationRuleRequest.save(args: args, volume: volume, store: AutomationService.store)
        var result: [String: Any] = ["id": saved.id, "title": saved.title, "revision": saved.revision]
        if let next = saved.nextDue { result["nextDue"] = ISO8601DateFormatter().string(from: next) }
        return result
    }
    bridge.register("automationToggle") { args in
        guard let id = args["id"] as? String, let enabled = args["enabled"] as? Bool else { throw automationError("规则参数无效") }
        if enabled { try requireGUIAccess() }
        try AutomationService.store.update { db in
            guard let i = db.rules.firstIndex(where: { $0.id == id }) else { throw automationError("规则不存在") }
            guard !enabled || !db.runs.contains(where: { $0.ruleID == id && $0.intentID != nil && $0.acknowledgedAt == nil }) else {
                throw automationError("请先核对执行记录中结果不确定的项目")
            }
            db.invalidateRuns(ruleID: id, message: enabled ? "规则已恢复，重新检查" : "规则已暂停")
            db.rules[i].enabled = enabled; db.rules[i].revision += 1
            db.runtimes[id]?.activeRunID = nil; db.runtimes[id]?.blocker = nil; db.runtimes[id]?.failures = 0; db.runtimes[id]?.retryAt = nil
        }
        return ["updated": true]
    }
    bridge.register("automationDelete") { args in
        guard let id = args["id"] as? String else { throw automationError("缺少规则编号") }
        try AutomationService.store.update { db in
            db.invalidateRuns(ruleID: id, message: "规则已删除")
            db.rules.removeAll { $0.id == id }; db.runtimes.removeValue(forKey: id)
        }
        return ["deleted": true]
    }
    bridge.register("automationBackground") { args in
        if args["settings"] as? Bool == true { DispatchQueue.main.async { SMAppService.openSystemSettingsLoginItems() }; return ["opened": true] }
        guard let enabled = args["enabled"] as? Bool else { throw automationError("缺少后台开关") }
        try AutomationService.setEnabled(enabled)
        return AutomationService.status()
    }
    bridge.register("automationRefresh") { args in
        guard let id = args["runID"] as? String else { throw automationError("缺少任务编号") }
        try AutomationService.worker().refresh(runID: id); return ["refreshed": true]
    }
    bridge.register("automationApprove") { args in
        guard let id = args["runID"] as? String, let token = args["token"] as? String, let ids = args["ids"] as? [String],
              args["confirmed"] as? Bool == true else { throw automationError("请确认当前清单") }
        try AutomationService.worker().approve(runID: id, token: token, ids: ids); return ["finished": true]
    }
    bridge.register("automationSkip") { args in
        guard let id = args["runID"] as? String else { throw automationError("缺少任务编号") }
        try AutomationService.worker().skip(runID: id); return ["skipped": true]
    }
    bridge.register("automationAcknowledge") { args in
        guard let id = args["runID"] as? String, args["confirmed"] as? Bool == true else { throw automationError("请先人工核对原目录和废纸篓") }
        try AutomationService.worker().acknowledge(runID: id); return ["acknowledged": true]
    }
}
