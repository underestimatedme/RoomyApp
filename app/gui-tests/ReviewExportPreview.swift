// Isolated UI fixture. No scanner, cleanup, restore or user-state handlers are linked.
func registerHandlers(_ bridge: Bridge) {
    bridge.register("loadState") { _ in [:] }
    bridge.register("saveState") { _ in [:] }
    bridge.register("cleanupCached") { _ in NSNull() }
    bridge.register("cleanupProtections") { _ in [] }
    bridge.register("cleanupHistory") { _ in ["operations": [], "recoverable": []] }
    bridge.register("cleanupScan") { _ in
        let url = Bundle.main.resourceURL!.appendingPathComponent("fixture.json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    }
    bridge.register("cleanupExport") { args in
        guard let ids = args["ids"] as? [String], !ids.isEmpty else { return ["cancelled": true] }
        let data = Data("# 隔离导出测试\n\n仅演示数据，无真实清理权限。\n已选编号：\(ids.joined(separator: ", "))\n".utf8)
        guard let url = try CleanupReviewExport.save(data, filename: "Roomy-review-export-test.md") else { return ["cancelled": true] }
        return ["cancelled": false, "token": "isolated-preview", "path": url.path]
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
delegate.onPageLoaded = {
    delegate.window.title = "Roomy · 清单导出测试（演示数据）"
    delegate.window.setContentSize(NSSize(width: 900, height: 600))
}
app.run()
