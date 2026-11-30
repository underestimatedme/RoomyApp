import AppKit
import Foundation
import UserNotifications

if CommandLine.arguments.contains("--self-test") {
    let root = URL(fileURLWithPath: "/private/tmp/roomy-scheduler-self-test-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    do {
        let store = AutomationStore(directory: root)
        var environment = AutomationEnvironment()
        environment.volume = { nil }
        environment.discover = { _ in fatalError("paused worker must not scan") }
        environment.perform = { _, _ in fatalError("self-test must not delete") }
        try AutomationWorker(store: store, environment: environment).tick()
        guard try store.read().paused else { throw automationError("self-test state") }
        print("Scheduler isolated self-test passed; no service registration or user cleanup")
        exit(0)
    } catch { fputs("\(error)\n", stderr); exit(1) }
}

final class SchedulerDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = UNUserNotificationCenter.current(); center.delegate = self
        if CommandLine.arguments.contains("--request-notifications") {
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in DispatchQueue.main.async { NSApp.terminate(nil) } }
        } else if CommandLine.arguments.contains("--tick") {
            DispatchQueue.global(qos: .utility).async {
                do { try AutomationService.worker().tick() }
                catch { fputs("Roomy background check paused: \(error.localizedDescription)\n", stderr) }
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        } else { AutomationService.openHost(); DispatchQueue.main.asyncAfter(deadline: .now()+1) { NSApp.terminate(nil) } }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completion: @escaping () -> Void) {
        AutomationService.openHost(); completion()
    }
}
// 后台调度由 launchd 启动，同样只有 256 个文件的默认上限
OpenFileLimit.raise()
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = SchedulerDelegate(); app.delegate = delegate
app.run()
