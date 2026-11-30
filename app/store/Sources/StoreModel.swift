import AppKit
import SwiftUI

@MainActor final class StoreModel: ObservableObject {
    @Published var english = UserDefaults.standard.string(forKey: "storeLanguage") == "en" {
        didSet { UserDefaults.standard.set(english ? "en" : "zh-Hans", forKey: "storeLanguage") }
    }
    @Published var root: URL?
    @Published var result: StoreScan?
    @Published var selected = Set<String>()
    @Published var scanning = false
    @Published var visited = 0
    @Published var message: String?
    @Published var query = ""
    @Published var showingFolders = false
    @Published var showingHistory = false
    @Published var history: [StoreRecovery] = []
    private var scopeURL: URL?
    private var scopeStarted = false
    private var task: Task<Void, Never>?
    private var historyAvailable = true
    private let state: URL
    var t: (String, String) -> String { { self.english ? $1 : $0 } }
    init() {
        state = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("RoomyStore", isDirectory: true)
        do {
            let data = try Data(contentsOf: state.appendingPathComponent("recovery.json"))
            history = try JSONDecoder().decode([StoreRecovery].self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { }
        catch { historyAvailable = false; message = "恢复记录无法读取，清理已停用；原记录未覆盖。 / Recovery history is unreadable; cleanup is disabled." }
        if let data = UserDefaults.standard.data(forKey: "selectedFolder") {
            do {
                var stale = false
                let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], bookmarkDataIsStale: &stale)
                try activate(url)
                if stale { try remember(url) }
            } catch { message = t("请重新选择目录以恢复访问权限。", "Choose the folder again to restore access.") }
        }
    }
    func chooseFolder() {
        guard !scanning else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.prompt = t("授权并分析", "Choose and Analyze")
        panel.message = t("Roomy 只分析你选择的目录。文件内容与路径不会上传。", "Roomy analyzes only the folder you choose. File contents and paths stay on your Mac.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try activate(url); try remember(url); scan() } catch { message = error.localizedDescription }
    }
    private func activate(_ url: URL) throws {
        let started = url.startAccessingSecurityScopedResource()
        guard let pointer = realpath(url.path, nil) else {
            if started { url.stopAccessingSecurityScopedResource() }; throw StoreFailure.outsideScope
        }
        let path = String(cString: pointer); free(pointer)
        guard path != "/", StoreIdentity.read(path)?.directory == true else {
            if started { url.stopAccessingSecurityScopedResource() }; throw StoreFailure.outsideScope
        }
        if scopeStarted { scopeURL?.stopAccessingSecurityScopedResource() }
        scopeURL = url; scopeStarted = started; root = URL(fileURLWithPath: path)
        result = nil; selected = []
    }
    private func remember(_ url: URL) throws {
        let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: "selectedFolder")
    }
    func scan() {
        guard !scanning, let root else { return }
        scanning = true; visited = 0; selected = []; result = nil; message = nil
        task = Task {
            let worker = Task.detached(priority: .userInitiated) {
                try StoreScanner.scan(root: root, progress: { count in Task { @MainActor in self.visited = count } })
            }
            do {
                let scan = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                if !Task.isCancelled { self.result = scan }
            } catch { self.message = error.localizedDescription }
            self.scanning = false
        }
    }
    func cancel() { task?.cancel() }
    var rows: [StoreFile] {
        let rows = showingFolders ? result?.folders ?? [] : result?.files ?? []
        return query.isEmpty ? rows : rows.filter { $0.path.localizedCaseInsensitiveContains(query) }
    }
    var selectedFiles: [StoreFile] { result?.files.filter { selected.contains($0.id) } ?? [] }
    var selectedBytes: UInt64 { selectedFiles.reduce(0) { $0 + $1.bytes } }
    func trashSelection() {
        guard !scanning, let root, !selectedFiles.isEmpty else { return }
        guard historyAvailable else { message = t("恢复记录不可读取，未执行清理。", "Recovery history is unreadable; cleanup was not performed."); return }
        let files = selectedFiles
        let alert = NSAlert()
        alert.messageText = t("将 \(files.count) 个文件移入废纸篓？", "Move \(files.count) files to Trash?")
        alert.informativeText = t("请确认这些文件不再需要。同卷移动不会立即释放空间。可在 Finder 废纸篓中还原。", "Confirm you no longer need these files. Moving to Trash on the same volume does not immediately free space. You can restore them from Finder Trash.")
            + "\n\n" + files.prefix(8).map(\.name).joined(separator: "\n")
        alert.addButton(withTitle: t("移入废纸篓", "Move to Trash")); alert.addButton(withTitle: t("取消", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var completed = 0
        for file in files {
            do {
                try StoreScanner.validate(file, root: root.path)
                // Check history is writable before the first irreversible filesystem handoff.
                try saveHistory()
                let record = try StoreTrash.move(file, root: root.path)
                completed += 1
                history.insert(record, at: 0)
                try saveHistory()
            } catch {
                message = t("已完成 \(completed) 项；后续已停止：", "Completed \(completed) items; stopped: ") + error.localizedDescription
                selected = []; result = nil; return
            }
        }
        selected = []; result = nil
        message = t("已将 \(completed) 个文件移入废纸篓。请重新扫描查看当前占用。", "Moved \(completed) files to Trash. Scan again to see current usage.")
    }
    func restore(_ item: StoreRecovery) {
        guard historyAvailable, !scanning, let root, item.root == root.path, item.bookmark != nil, item.identity != nil else {
            message = t("请在 Finder 废纸篓中还原，或先重新授权原目录。", "Restore from Finder Trash, or authorize the original folder first."); return
        }
        do {
            try StoreTrash.restore(item, root: root.path)
            if let index = history.firstIndex(where: { $0.id == item.id }) { history[index].restored = true }
            try saveHistory(); result = nil
            message = t("已还原到原位置。", "Restored to the original location.")
        } catch { message = error.localizedDescription }
    }
    private func saveHistory() throws {
        guard historyAvailable else { throw StoreFailure.incomplete }
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(history)
        guard data.count <= 32*1024*1024 else { throw StoreFailure.incomplete }
        try data.write(to: state.appendingPathComponent("recovery.json"), options: [.atomic])
    }
}
