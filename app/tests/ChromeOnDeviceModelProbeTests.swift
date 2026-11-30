// SPDX-License-Identifier: GPL-3.0-only
import Foundation

private final class ChromeRunner: CommandRunning {
    var processes = ""
    var policy: String? = nil          // defaults read 的输出；nil = 未设置（退出码 1）
    var writeFails = false
    private(set) var calls: [String] = []
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> CommandResult {
        let key = ([executable] + arguments).joined(separator: " ")
        calls.append(key)
        switch key {
        case "/bin/ps -axo comm=": return CommandResult(status: 0, stdout: processes, stderr: "", timedOut: false)
        case "/usr/bin/defaults read com.google.Chrome GenAILocalFoundationalModelSettings":
            return CommandResult(status: policy == nil ? 1 : 0, stdout: (policy ?? "") + "\n", stderr: "", timedOut: false)
        case "/usr/bin/defaults write com.google.Chrome GenAILocalFoundationalModelSettings -int 1":
            if !writeFails { policy = "1" }
            return CommandResult(status: writeFails ? 1 : 0, stdout: "", stderr: writeFails ? "denied" : "", timedOut: false)
        default:
            preconditionFailure("unexpected command \(key)")
        }
    }
}

@main struct ChromeOnDeviceModelProbeTests {
    static func main() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("roomy-chrome-model-\(UUID())").resolvingSymlinksInPath().path
        defer { try? fm.removeItem(atPath: home) }
        let tools = ToolLocator(searchDirectories: [], isExecutable: { ["/bin/ps", "/usr/bin/defaults"].contains($0) })
        let model = ChromeOnDeviceModelProbe.modelPath(home: home)
        let sibling = home + "/Library/Application Support/Google/Chrome/Default"
        func reset() throws {
            try? fm.removeItem(atPath: model)
            try fm.createDirectory(atPath: model + "/2025.8.8.1141", withIntermediateDirectories: true)
            try Data("weights".utf8).write(to: URL(fileURLWithPath: model + "/2025.8.8.1141/weights.bin"))
            try fm.createDirectory(atPath: sibling, withIntermediateDirectories: true)
        }
        try reset()

        // 没有模型目录时不出现
        let empty = fm.temporaryDirectory.appendingPathComponent("roomy-chrome-empty-\(UUID())").path
        precondition(ChromeOnDeviceModelProbe.probe(home: empty, runner: ChromeRunner(), tools: tools, sizeOf: { _ in 1 }).isEmpty,
                     "missing model directory must not produce a candidate")

        // Chrome 未运行：可选，但默认不勾选；动作是写策略 + 进废纸篓
        let runner = ChromeRunner()
        runner.processes = "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder\n"
        var found = ChromeOnDeviceModelProbe.probe(home: home, runner: runner, tools: tools, sizeOf: { $0 == model ? 4_300_000_000 : nil })
        precondition(found.count == 1, "model directory must produce exactly one candidate")
        let c = found[0]
        precondition(c.entry.selectable && !c.entry.defaultChecked && c.entry.tier == .review, "model removal must be selectable but opt-in")
        precondition(c.entry.reversible && c.entry.path == model && c.entry.size == 4_300_000_000)
        precondition(c.entry.evidence.contains("GenAILocalFoundationalModelSettings=1"), "evidence must name the policy that will be written")
        guard case .chromeOnDeviceModelRemove(let item)? = c.action, item.path == model else { preconditionFailure("wrong action") }
        precondition(CleanupCategories.assign(c).entry.category == "ai")

        // Chrome 或其辅助进程在运行：锁定
        let busy = ChromeRunner()
        busy.processes = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper\n"
        let locked = ChromeOnDeviceModelProbe.probe(home: home, runner: busy, tools: tools, sizeOf: { _ in 10 })
        precondition(locked.count == 1 && !locked[0].entry.selectable && locked[0].action == nil
                     && locked[0].entry.lockReason == ChromeOnDeviceModelProbe.runningReason, "running Chrome must lock the item")

        var trashed: [String] = []
        func environment(_ r: ChromeRunner) -> CleanupEnvironment {
            var env = CleanupEnvironment()
            env.runner = r; env.tools = tools; env.roots = [home]; env.selectedCodeRoots = []; env.home = home
            env.codeRoots = []; env.diskFree = { 0 }
            env.trash = { path in trashed.append(path); try fm.removeItem(atPath: path); return "/Trash/OptGuideOnDeviceModel" }
            return env
        }
        var list = CleanupList(); list.candidates = found

        // 写策略失败：目录不动
        let failing = ChromeRunner(); failing.writeFails = true
        var summary = CleanupRunner.run(ids: [c.entry.id], list: list, env: environment(failing)) { _ in }
        precondition(!summary.outcomes[0].ok && trashed.isEmpty && fm.fileExists(atPath: model), "policy failure must leave the model in place")

        // Chrome 在扫描后被打开：执行前复核拦下
        summary = CleanupRunner.run(ids: [c.entry.id], list: list, env: environment(busy)) { _ in }
        precondition(!summary.outcomes[0].ok && trashed.isEmpty, "Chrome opened after the scan must block execution")
        precondition(!busy.calls.contains { $0.contains("defaults write") }, "blocked run must not write the policy")

        // 正常：先写策略，再把模型目录移到废纸篓，同级的配置目录不动
        summary = CleanupRunner.run(ids: [c.entry.id], list: list, env: environment(runner)) { _ in }
        precondition(summary.outcomes[0].ok, "expected success, got \(summary.outcomes[0].message)")
        precondition(trashed == [model] && !fm.fileExists(atPath: model) && fm.fileExists(atPath: sibling))
        precondition(summary.outcomes[0].trashedTo == "/Trash/OptGuideOnDeviceModel" && summary.trashedBytes == 4_300_000_000)
        let write = runner.calls.firstIndex { $0.hasSuffix("defaults write com.google.Chrome GenAILocalFoundationalModelSettings -int 1") }
        precondition(write != nil, "execution must write the Chrome policy")

        // 策略已设置后再出现的副本：说明里写明
        try reset()
        found = ChromeOnDeviceModelProbe.probe(home: home, runner: runner, tools: tools, sizeOf: { _ in 10 })
        precondition(found.first?.entry.evidence.hasPrefix("Chrome 已设置不下载端侧模型") == true)
        print("ChromeOnDeviceModelProbeTests passed")
    }
}
