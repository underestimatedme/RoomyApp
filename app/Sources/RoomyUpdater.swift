// GUI-only update delivery, implemented by Sparkle's signed update workflow.
import AppKit
import Sparkle

private var roomyUpdater: SPUStandardUpdaterController?
private func updaterConfigured() -> Bool {
    guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
          let url = URL(string: feed), url.scheme == "https", url.host != nil,
          let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
          Data(base64Encoded: key)?.count == 32 else { return false }
    return true
}
func registerRoomyUpdater(_ bridge: Bridge) {
    // registerHandlers is called on the main thread during application startup.
    if updaterConfigured() {
        roomyUpdater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }
    bridge.register("maintenanceRoomyUpdate") { args in
        var result: [String: Any] = [:]
        DispatchQueue.main.sync {
            guard let controller = roomyUpdater else {
                result = ["configured": false, "message": "当前构建未连接发布频道。正式下载版将提供签名更新。", "automatic": false]; return
            }
            if let automatic = args["automatic"] as? Bool { controller.updater.automaticallyChecksForUpdates = automatic }
            if args["check"] as? Bool == true { controller.checkForUpdates(nil) }
            result = ["configured": true, "message": "通过签名更新频道检查 Roomy 新版本。", "automatic": controller.updater.automaticallyChecksForUpdates]
        }
        return result
    }
}
