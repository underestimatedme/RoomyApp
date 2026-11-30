// Read-only acceptance probe. This tool never invokes an uninstall or cleanup.
import Foundation

@main struct ManagementInspect {
    static func main() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let process = ProcessRunner().run("/bin/ps", ["-axo", "comm="], timeout: 10)
        let running = process.ok ? process.stdout.split(separator: "\n").map(String.init) : []
        let inventory = ApplicationCatalog.discover(roots: ["/Applications", home + "/Applications", "/System/Applications"],
            runningPaths: running, sizeOf: ApplicationSession.measure)
        var output: [String: Any] = ["readOnly": true, "executionAuthorized": false, "processCheckAvailable": process.ok,
            "applicationCount": inventory.apps.count, "inventoryWarnings": inventory.warnings]
        if let app = inventory.apps.first(where: { $0.path == "/Applications/Sublime Text.app" }) {
            let plan = UninstallPlanner.preview(app: app, catalog: inventory.apps, home: home, temporaryDirectories: ApplicationTemporaryDirectory.current(), sizeOf: ApplicationSession.measure)
            output["application"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(app))
            output["parts"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(plan.parts))
            output["notices"] = plan.notices
        }
        let wanted = ["com.sublimetext.4", "com.google.Chrome", "com.microsoft.VSCode", "org.mozilla.firefox", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "notion.id", "md.obsidian", "us.zoom.xos", "com.spotify.client", "com.microsoft.Word", "com.docker.docker", "com.tencent.xinWeChat", "com.microsoft.Excel", "com.microsoft.Outlook", "com.todesktop.230313mzl4w4u92", "com.openai.codex", "com.anthropic.claudefordesktop", "net.whatsapp.WhatsApp", "com.jetbrains.intellij.ce"]
        output["temporaryDirectories"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ApplicationTemporaryDirectory.current()))
        output["commonApplications"] = try wanted.map { id -> [String: Any] in
            let apps = inventory.apps.filter { $0.bundleID == id }
            return ["bundleID": id, "installed": !apps.isEmpty, "previews": try apps.map { app -> [String: Any] in
                let started = Date()
                let plan = UninstallPlanner.preview(app: app, catalog: inventory.apps, home: home,
                    temporaryDirectories: ApplicationTemporaryDirectory.current(), sizeOf: ApplicationSession.measure)
                return ["title": app.title, "path": app.path, "blockReason": app.blockReason as Any? ?? NSNull(),
                        "parts": try JSONSerialization.jsonObject(with: JSONEncoder().encode(plan.parts)),
                        "notices": plan.notices, "previewSeconds": Date().timeIntervalSince(started)]
            }]
        }
        let start = Date()
        let scan = try await runIndexScan(root: URL(fileURLWithPath: "/Applications"), workerCount: 4)
        let explorer = DiskExplorer(index: scan.index, diagnostics: scan.diagnostics)
        let root = try explorer.page(id: "0")
        output["diskRoot"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(root))
        output["diskScanSeconds"] = Date().timeIntervalSince(start)
        if let directory = root.items.first(where: { $0.kind == "directory" }) {
            let child = try explorer.page(id: directory.id)
            output["drilldown"] = ["path": child.path, "children": child.total, "breadcrumbs": child.breadcrumbs.count]
        }
        let large = try explorer.page(id: "0", filesOnly: true, minBytes: 100_000_000)
        output["largeFiles"] = ["count": large.total, "returned": large.items.count, "allAtLeast100MB": large.items.allSatisfy { $0.size >= 100_000_000 && $0.kind == "file" }]
        let search = try explorer.page(id: "0", query: "Sublime Text")
        output["search"] = ["count": search.total, "returned": search.items.count]
        let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
