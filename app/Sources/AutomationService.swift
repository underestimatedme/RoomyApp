// GUI/background host integration. Core policy remains usable without GUI licensing.
import AppKit
import Foundation
import ServiceManagement
import UserNotifications

enum AutomationService {
    static let identifier = "com.atlaspaces.roomy.scheduler"
    static let plistName = identifier + ".plist"
    static var directory: URL { URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Roomy") }
    static var store: AutomationStore { AutomationStore(directory: directory) }
    static var hostBundle: Bundle {
        if Bundle.main.bundleIdentifier == identifier {
            let url = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            if let bundle = Bundle(url: url), bundle.bundleIdentifier == "com.atlaspaces.roomy" { return bundle }
        }
        return Bundle.main
    }
    static var service: SMAppService { SMAppService.agent(plistName: plistName) }
    static func status() -> [String: Any] {
        let value: String, message: String
        switch service.status {
        case .enabled: value = "enabled"; message = "系统后台服务已启用；清醒时约每 15 分钟检查"
        case .requiresApproval: value = "requiresApproval"; message = "请在系统设置的登录项与扩展中允许 Roomy 后台活动，再点击启用"
        case .notRegistered: value = "notRegistered"; message = "后台服务未启用"
        case .notFound: value = "notFound"; message = "后台组件缺失，请使用完整安装包"
        @unknown default: value = "unknown"; message = "无法确认系统后台状态"
        }
        return ["state": value, "message": message]
    }
    static func setEnabled(_ enabled: Bool) throws {
        if !enabled {
            try store.update { $0.paused = true }
            if service.status != .notRegistered && service.status != .notFound { try service.unregister() }
            return
        }
        try requireGUIAccess()
        try service.register()
        guard service.status == .enabled else { throw automationError("系统尚未允许后台运行，请打开登录项与扩展设置后重试") }
        try store.update { $0.paused = false }
        // Helper owns its notification identity. Request permission interactively only on enable.
        let helper = hostBundle.bundleURL.appendingPathComponent("Contents/Library/RoomyScheduler.app")
        DispatchQueue.main.async {
            let config = NSWorkspace.OpenConfiguration(); config.arguments = ["--request-notifications"]; config.activates = false
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: helper, configuration: config)
        }
    }
    static func worker() -> AutomationWorker {
        var env = AutomationEnvironment()
        env.cleanup.applicationCacheMeasurement = { CleanupEvidence.inventory($0)?.bytes }
        env.access = {
            if Bundle.main.bundleIdentifier == identifier {
                guard hostBundle.bundleIdentifier == "com.atlaspaces.roomy", let executable = hostBundle.executableURL else {
                    throw automationError("无法核实后台程序所属应用")
                }
                let result = ProcessRunner().run(executable.path, ["--automation-license-check"], timeout: 10)
                guard result.ok, result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "allowed" else {
                    throw automationError("后台许可检查未通过，请打开 Roomy 查看许可或钥匙串状态")
                }
            } else { try requireGUIAccess() }
        }
        env.notify = { run in notify(run) }
        return AutomationWorker(store: store, environment: env)
    }
    static func notify(_ run: AutomationRun) -> Bool {
        // Only helper sends notifications; GUI-created pending records are picked up next tick.
        guard Bundle.main.bundleIdentifier == identifier else { return false }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = run.status == .awaitingConfirmation ? "清理计划等待确认" : "清理计划执行结果"
        content.body = run.title + "：" + run.message
        content.sound = .default
        let request = UNNotificationRequest(identifier: run.id + ":" + run.status.rawValue, content: content, trigger: nil)
        let semaphore = DispatchSemaphore(value: 0)
        final class Delivery: @unchecked Sendable { var ok = false }
        let delivery = Delivery()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { semaphore.signal(); return }
            center.add(request) { error in delivery.ok = error == nil; semaphore.signal() }
        }
        return semaphore.wait(timeout: .now() + 5) == .success && delivery.ok
    }
    static func openHost() {
        let configuration = NSWorkspace.OpenConfiguration(); configuration.arguments = ["--automation"]
        NSWorkspace.shared.openApplication(at: hostBundle.bundleURL, configuration: configuration) { _, error in
            if error == nil { DistributedNotificationCenter.default().postNotificationName(Notification.Name("com.atlaspaces.roomy.openAutomation"), object: nil) }
        }
    }
}
