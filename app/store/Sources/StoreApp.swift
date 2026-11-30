import AppKit
import SwiftUI

#if !ROOMY_STORE_PREVIEW
@main struct RoomyStoreApp: App {
    @StateObject private var model = StoreModel()
    var body: some Scene {
        WindowGroup("Roomy") { StoreContent(model: model).frame(minWidth: 960, minHeight: 640) }
            .defaultSize(width: 1180, height: 760)
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button(model.t("选择目录…", "Choose Folder…"), action: model.chooseFolder).keyboardShortcut("o")
                    Button(model.t("重新扫描", "Scan Again"), action: model.scan).keyboardShortcut("r").disabled(model.root == nil || model.scanning)
                }
            }
    }
}
#endif

struct StoreContent: View {
    @ObservedObject var model: StoreModel
    private let accent = Color(red: 0.18, green: 0.40, blue: 0.94)
    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 220)
            Divider()
            VStack(alignment: .leading, spacing: 22) {
                header
                if let message = model.message {
                    Label(message, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if model.showingHistory { history }
                else if let result = model.result { results(result) }
                else { welcome }
                Spacer(minLength: 0)
                footer
            }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.tint(accent).background(Color(nsColor: .textBackgroundColor))
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 42, height: 42)
                VStack(alignment: .leading) { Text("Roomy").font(.title2.bold()); Text(model.t("给空间，留余地", "Make room for more")).font(.caption).foregroundStyle(.secondary) }
            }.padding(.bottom, 16)
            Button { model.showingHistory = false } label: { Label(model.t("空间分析", "Space Analysis"), systemImage: "chart.pie.fill").frame(maxWidth: .infinity, alignment: .leading).padding(10) }
                .buttonStyle(.bordered).tint(model.showingHistory ? .secondary : accent)
            Button { model.showingHistory = true } label: { Label(model.t("记录与恢复", "History & Restore"), systemImage: "clock.arrow.circlepath").frame(maxWidth: .infinity, alignment: .leading).padding(10) }.buttonStyle(.borderless)
            Divider()
            Label(model.t("你的授权，你的选择", "Your files. Your choice."), systemImage: "hand.raised.fill").font(.callout.weight(.medium))
            Text(model.t("选择一个目录开始分析。所有结果仅保存在这台 Mac 上。", "Choose a folder to begin. Results stay on this Mac.")).font(.callout).foregroundStyle(.secondary).lineSpacing(4)
            Spacer()
            Picker("Language", selection: $model.english) { Text("简体中文").tag(false); Text("English").tag(true) }.labelsHidden()
            HStack(spacing: 14) {
                Link(model.t("隐私政策", "Privacy Policy"), destination: URL(string: "https://www.atlaspaces.com/roomy/privacy.html?lang=\(model.english ? "en" : "zh-Hans")")!)
                Link(model.t("技术支持", "Support"), destination: URL(string: "https://www.atlaspaces.com/roomy/support.html?lang=\(model.english ? "en" : "zh-Hans")")!)
            }.font(.caption).help(model.t("在浏览器中打开", "Open in your browser"))
            Text(model.t("免费 · 无需账号", "Free · No account needed")).font(.caption).foregroundStyle(.secondary)
        }.padding(22).background(Color(nsColor: .windowBackgroundColor))
    }
    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.showingHistory ? model.t("记录与恢复", "History & Restore") : model.t("看清空间，再做选择", "See your space. Choose what stays.")).font(.system(size: 27, weight: .bold))
                Text(model.root?.path ?? model.t("先选择你想了解的目录", "Start with the folder you want to explore")).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            Spacer()
            Button(action: model.chooseFolder) { Label(model.t("选择目录", "Choose Folder"), systemImage: "folder.badge.plus") }.disabled(model.scanning)
            Button(action: model.scan) { Label(model.t("扫描", "Scan"), systemImage: "magnifyingglass") }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.root == nil || model.scanning)
        }
    }
    private var welcome: some View {
        VStack(spacing: 22) {
            if model.scanning {
                ProgressView().controlSize(.large)
                Text(model.t("正在分析目录…", "Analyzing your folder…")).font(.title2.weight(.semibold))
                Text(model.t("已检查 \(model.visited) 个条目", "Checked \(model.visited) items")).foregroundStyle(.secondary)
                Button(model.t("取消扫描", "Cancel Scan"), action: model.cancel)
            } else {
                Image(systemName: "externaldrive.badge.magnifyingglass").font(.system(size: 72)).foregroundStyle(accent.gradient)
                Text(model.t("从一个目录开始，找回整理的从容", "A clearer view of what takes up space")).font(.title2.bold())
                Text(model.t("分析占用分布，定位大文件，确认后移入废纸篓。", "Explore usage, find large files, and move selected files to Trash.")).foregroundStyle(.secondary)
                Button(model.t("选择目录并分析", "Choose a Folder to Analyze"), action: model.chooseFolder).buttonStyle(.borderedProminent).controlSize(.large)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }
    private func results(_ result: StoreScan) -> some View {
        VStack(spacing: 18) {
            HStack(spacing: 16) {
                metric(model.t("已统计占用", "Measured Usage"), StoreContent.bytes(result.bytes), "externaldrive")
                metric(model.t("文件", "Files"), result.fileCount.formatted(), "doc.on.doc")
                metric(model.t("目录", "Folders"), result.folderCount.formatted(), "folder")
                metric(model.t("未读取", "Unreadable"), result.unreadable.formatted(), "exclamationmark.shield")
            }
            categories(result)
            HStack {
                Picker("", selection: $model.showingFolders) { Text(model.t("大文件", "Large Files")).tag(false); Text(model.t("目录占用", "Folder Usage")).tag(true) }.pickerStyle(.segmented).frame(width: 240)
                Spacer()
                TextField(model.t("搜索路径或文件名", "Search names or paths"), text: $model.query).textFieldStyle(.roundedBorder).frame(width: 260)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.rows) { file in
                        HStack(spacing: 12) {
                            if !file.isDirectory {
                                Toggle("", isOn: Binding(get: { model.selected.contains(file.id) }, set: { value in if value { model.selected.insert(file.id) } else { model.selected.remove(file.id) } }))
                                    .labelsHidden().toggleStyle(.checkbox).disabled(!file.canTrash)
                            }
                            Image(systemName: file.isDirectory ? "folder.fill" : "doc.fill").foregroundStyle(file.isDirectory ? accent : .secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(file.name).font(.callout.weight(.medium)).lineLimit(1)
                                Text(file.path.replacingOccurrences(of: result.root + "/", with: "")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Text(Self.bytes(file.bytes)).monospacedDigit().font(.callout)
                            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)]) } label: { Image(systemName: "arrow.up.forward.square") }.buttonStyle(.borderless).help(model.t("在 Finder 中显示", "Show in Finder"))
                        }.padding(.vertical, 11).padding(.horizontal, 12)
                        Divider()
                    }
                }
            }.background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Text(model.t("已选 \(model.selected.count) 项 · \(Self.bytes(model.selectedBytes))", "\(model.selected.count) selected · \(Self.bytes(model.selectedBytes))")).foregroundStyle(.secondary)
                Spacer()
                Button(action: model.trashSelection) { Label(model.t("移入废纸篓", "Move to Trash"), systemImage: "trash") }.disabled(model.selected.isEmpty || model.scanning).buttonStyle(.bordered)
            }
        }
    }
    private func metric(_ label: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(label, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 26, weight: .semibold)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18).background(accent.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
    }
    private func categories(_ result: StoreScan) -> some View {
        let names = ["images": model.t("图片", "Images"), "video": model.t("视频", "Video"), "audio": model.t("音频", "Audio"), "archives": model.t("归档与镜像", "Archives"), "development": model.t("开发文件", "Development"), "documents": model.t("文档", "Documents"), "other": model.t("其他", "Other")]
        let items = result.categories.sorted { $0.value > $1.value }
        let colors: [Color] = [accent, .cyan, .purple, .orange, .green, .pink, .gray]
        return VStack(alignment: .leading, spacing: 10) {
            GeometryReader { proxy in HStack(spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.element.key) { index, item in
                    RoundedRectangle(cornerRadius: 3).fill(colors[index % colors.count]).frame(width: max(1, (proxy.size.width - Double(max(0, items.count-1))*2) * Double(item.value) / Double(max(1, result.bytes))))
                }
            }}.frame(height: 16)
            HStack(spacing: 14) { ForEach(Array(items.enumerated()), id: \.element.key) { index, item in
                Label(names[item.key] ?? item.key, systemImage: "circle.fill").font(.caption).foregroundStyle(colors[index % colors.count])
            }}
        }
    }
    private var history: some View {
        ScrollView {
            if model.history.isEmpty { Text(model.t("还没有清理记录。", "No cleanup history yet.")).foregroundStyle(.secondary).padding(60) }
            LazyVStack(alignment: .leading, spacing: 14) { ForEach(model.history) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(URL(fileURLWithPath: item.original).lastPathComponent).font(.headline)
                        Text(item.original).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        Text(item.date, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Self.bytes(item.bytes)).monospacedDigit()
                    if item.restored { Text(model.t("已还原", "Restored")).foregroundStyle(.green) }
                    else if item.bookmark != nil && item.identity != nil { Button(model.t("还原", "Restore")) { model.restore(item) } }
                    else { Text(model.t("请从 Finder 废纸篓还原", "Restore from Finder Trash")).font(.caption).foregroundStyle(.secondary) }
                }.padding(16).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
            }}
        }
    }
    private var footer: some View {
        Text(model.t("仅统计已授权且可读取的内容；最多展示 1000 个大文件与 300 个目录。符号链接不跟随，硬链接按文件身份去重。", "Measures authorized, readable contents only. Shows up to 1,000 largest files and 300 folders. Skips symbolic links and deduplicates hard links."))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    static func bytes(_ value: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file) }
}
