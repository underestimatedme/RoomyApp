import AppKit
import UniformTypeIdentifiers

/// Called on the bridge's worker queue. A cancelled panel performs no write.
enum CleanupReviewExport {
    static func save(_ data: Data, filename: String) throws -> URL? {
        var destination: URL?
        DispatchQueue.main.sync {
            let panel = NSSavePanel()
            panel.title = "导出待清理清单"
            panel.message = "保存后可交给 AI 核实。清单包含完整路径和名称，分享前请检查个人信息。导出不会删除文件。"
            panel.nameFieldStringValue = filename
            panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
            if panel.runModal() == .OK { destination = panel.url }
        }
        guard let destination else { return nil }
        try data.write(to: destination, options: .atomic)
        return destination
    }
}
