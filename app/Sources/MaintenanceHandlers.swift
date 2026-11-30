// GUI bridge. Core operations remain shared with the free CLI.
import AppKit
import Foundation

private var maintenanceActivationObserver: NSObjectProtocol?
func maintenanceJSON<T: Encodable>(_ value: T) throws -> Any {
    let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
    return try JSONSerialization.jsonObject(with: encoder.encode(value))
}
private func maintenanceError(_ message: String) -> NSError { NSError(domain: "RoomyMaintenance", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
private let maintenanceDirectory = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Roomy")
let maintenanceGrowth = SpaceGrowthStore(directory: maintenanceDirectory.appendingPathComponent("SpaceGrowth"))
private struct DiskDashboardRecord: Codable {
    struct Dashboard: Codable {
        let day: String
        let availableBytes: UInt64
        let changeBytes: Int64?
        let thresholdBytes: UInt64
        let daysToThreshold: Int?
        let hasTrend: Bool
    }
    let version: Int
    let dashboard: Dashboard?
}

private func diskDashboard() throws -> Any {
    let url = maintenanceDirectory.appendingPathComponent("SpaceHistory/free-space.json")
    var info = stat()
    if lstat(url.path, &info) != 0 && errno == ENOENT { return NSNull() }
    guard let snapshot = MaintenanceFileSnapshot.read(path: url.path, maximumBytes: 16 * 1024 * 1024, requirePlist: false),
          snapshot.owner == getuid(), snapshot.mode & 0o022 == 0,
          let record = try? JSONDecoder().decode(DiskDashboardRecord.self, from: snapshot.data),
          record.version == 1 else { throw maintenanceError("每日空间记录无法安全读取。") }
    guard let dashboard = record.dashboard else { return NSNull() }
    return try maintenanceJSON(dashboard)
}

private func maintenanceInventory() -> ApplicationInventory {
    ApplicationCatalog.discover(roots: ["/Applications", NSHomeDirectory() + "/Applications", "/System/Applications"], runningPaths: [], sizeOf: { _ in 0 })
}
private func maintenanceOpen(_ url: URL) throws {
    var opened = false
    DispatchQueue.main.sync { opened = NSWorkspace.shared.open(url) }
    guard opened else { throw maintenanceError("无法打开目标，请稍后重试。") }
}
func registerMaintenanceHandlers(_ bridge: Bridge) {
    bridge.register("maintenanceFootprint") { _ in
        try maintenanceJSON(RoomyFootprintScanner.measure(appBundle: Bundle.main.bundlePath, appSupport: maintenanceDirectory.path))
    }
    bridge.register("maintenanceAbout") { _ in
        ["message": RoomyLocalization.text("完整免费，无需注册或激活。", "Fully free. No registration or activation required."),
         "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""]
    }
    bridge.register("languageSet") { args in
        guard let selection = args["selection"] as? String else { throw maintenanceError("Unsupported language") }
        let language = try RoomyLocalization.save(selection)
        DispatchQueue.main.sync { (NSApp.delegate as? AppDelegate)?.refreshLanguage() }
        return ["selection": selection, "language": language]
    }
    let author = ReleaseAuthorService()
    bridge.register("authorContent") { args in try author.content(args) }
    bridge.register("authorPopupShown") { args in
        let active = DispatchQueue.main.sync { NSApp.isActive && NSApp.keyWindow?.attachedSheet == nil }
        return ["accepted": active && author.markShown(args)]
    }
    bridge.register("maintenancePermissions") { _ in
        let inventory = maintenanceInventory()
        return ["entries": try maintenanceJSON(PermissionDiagnostics.inspect(home: NSHomeDirectory(), installedIDs: Set(inventory.apps.map(\.bundleID)))), "warnings": inventory.warnings]
    }
    bridge.register("maintenancePrivacySettings") { _ in
        try maintenanceOpen(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
        return ["opened": true]
    }
    bridge.register("maintenanceGrowth") { _ in
        var result: [String: Any] = ["reports": try maintenanceJSON(maintenanceGrowth.latestReports())]
        do { result["disk"] = try diskDashboard() }
        catch { result["diskWarning"] = error.localizedDescription }
        return result
    }
    bridge.register("maintenanceLicense") { _ in try maintenanceJSON(guiLicenseStatus()) }
    bridge.register("maintenanceActivate") { args in
        guard let token = args["token"] as? String else { throw maintenanceError("请输入许可证。") }
        try activateGUILicense(token); return try maintenanceJSON(guiLicenseStatus())
    }
    registerRoomyUpdater(bridge)
    maintenanceActivationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak bridge] _ in bridge?.emit("maintenanceReturned", [:]) }
}
