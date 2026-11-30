// SPDX-License-Identifier: GPL-3.0-only
// Chrome 的端侧 AI 模型（Gemini Nano，OptGuideOnDeviceModel）：几个 GB，只删目录的话 Chrome 会在后台重新下载。
// 所以执行时先写 Chrome 官方策略 GenAILocalFoundationalModelSettings = 1（不下载端侧模型），再把目录移到废纸篓。
// 恢复：defaults delete com.google.Chrome GenAILocalFoundationalModelSettings，并从废纸篓放回目录。

import Darwin
import Foundation

enum ChromeOnDeviceModelProbe {
    static let source = "chromeaimodel"
    static let rule = "Chrome 端侧 AI 模型"
    static let domain = "com.google.Chrome"
    static let policyKey = "GenAILocalFoundationalModelSettings"
    /// 策略值 1 = 不下载端侧基础模型
    static let disabledValue = "1"
    static let runningReason = "Chrome 正在运行，请先退出 Chrome（⌘Q）后重新扫描"

    static func modelPath(home: String = HOME) -> String {
        home + "/Library/Application Support/Google/Chrome/OptGuideOnDeviceModel"
    }

    /// 写策略的命令参数（defaults write …）
    static var writeArguments: [String] { ["write", domain, policyKey, "-int", disabledValue] }
    static var restoreCommand: String { "defaults delete \(domain) \(policyKey)" }

    static func probe(home: String = HOME, runner: CommandRunning = ProcessRunner(), tools: ToolLocator = ToolLocator(),
                      sizeOf: (String) -> UInt64?) -> [CleanupCandidate] {
        let path = modelPath(home: home)
        guard let identity = CleanupIdentity.capture(path: path), identity.kind == .directory,
              let size = sizeOf(path), size > 0 else { return [] }
        let policySet = policyDisablesDownload(runner: runner, tools: tools)
        let evidence = (policySet
            ? "Chrome 已设置不下载端侧模型，这是之前留下的副本"
            : "Chrome 自动下载的 Gemini Nano 模型；执行时会写入 Chrome 策略 \(policyKey)=1，防止它重新下载")
            + "。不影响正常浏览，只是「帮我写」等端侧 AI 功能不可用；恢复：\(restoreCommand)，再从废纸篓放回"
        let item = ScanItem.trashTarget(path: path, name: rule, size: size, rule: rule, evidence: evidence, risk: .amber)
        var candidate = CleanupCandidate(source: source, key: path, title: rule, size: size, evidence: evidence,
            risk: .amber, action: .chromeOnDeviceModelRemove(item: item), tier: .review,
            tierReason: "会关闭 Chrome 的端侧 AI 功能，默认不选")
        candidate.entry.path = path
        if let blocker = runningBlocker(runner: runner, tools: tools) { candidate = candidate.locked(blocker) }
        return [candidate]
    }

    /// nil = Chrome（含辅助进程）没有在运行；读不到进程列表也不放行
    static func runningBlocker(runner: CommandRunning, tools: ToolLocator) -> String? {
        guard let ps = tools.path(for: .ps) else { return "无法检查 Chrome 是否在运行" }
        let r = runner.run(ps, ["-axo", "comm="], timeout: 10)
        guard r.ok else { return "无法检查 Chrome 是否在运行" }
        let running = r.stdout.split(separator: "\n").contains { $0.contains("/Google Chrome.app/") }
        return running ? runningReason : nil
    }

    static func policyDisablesDownload(runner: CommandRunning, tools: ToolLocator) -> Bool {
        guard let defaults = tools.path(for: .defaults) else { return false }
        let r = runner.run(defaults, ["read", domain, policyKey], timeout: 10)
        return r.ok && r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == disabledValue
    }

    /// 执行前复核：还是预览时那个目录、Chrome 没在运行。nil = 可以执行
    static func executionBlocker(path: String, home: String, runner: CommandRunning, tools: ToolLocator) -> String? {
        guard path == modelPath(home: home) else { return "模型路径与预期不符，请重新扫描" }
        guard CleanupIdentity.capture(path: path)?.kind == .directory else { return "模型目录已不存在或已变化，请重新扫描" }
        return runningBlocker(runner: runner, tools: tools)
    }
}
