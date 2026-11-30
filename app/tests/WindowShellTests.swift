// SPDX-License-Identifier: GPL-3.0-only
// The production window and web assets, with no filesystem handlers registered.
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
let verify = CommandLine.arguments.contains("--verify")
// Preview-only controls let UI QA inspect size/theme without changing system preferences.
final class PreviewControls: NSObject {
    @objc func compact() { resize(width: 900, height: 600) }
    @objc func standard() { resize(width: 1080, height: 700) }
    private func resize(width: CGFloat, height: CGFloat) {
        guard let window = delegate.window else { return }
        var frame = window.frame
        frame.origin.y += frame.height - height
        frame.size = NSSize(width: width, height: height)
        window.setFrame(frame, display: true)
    }
    @objc func dark() { theme("dark") }
    @objc func light() { theme("light") }
    private func theme(_ value: String) {
        delegate.web.evaluateJavaScript("document.documentElement.dataset.theme = '\(value)'")
        delegate.window.appearance = NSAppearance(named: value == "dark" ? .darkAqua : .aqua)
    }
}
let previewControls = PreviewControls()

delegate.onPageLoaded = {
    let window = delegate.window!
    guard delegate.web.frame.maxY <= window.contentLayoutRect.maxY else {
        fputs("FAIL: web content covers the native titlebar drag area\n", stderr); exit(1)
    }
    guard let menu = NSApp.mainMenu,
          menu.items.contains(where: { $0.submenu?.items.contains(where: { $0.action == #selector(NSApplication.terminate(_:)) && $0.keyEquivalent == "q" }) == true }) else {
        fputs("FAIL: standard Quit keyboard command is missing\n", stderr); exit(1)
    }
    print("WindowShellTests passed: native titlebar is outside web content; Quit command registered")
    if verify { exit(0) }
    window.title = "Roomy · 界面预览（演示数据）"
    let root = NSMenuItem(title: "预览", action: nil, keyEquivalent: "")
    let previewMenu = NSMenu(title: "预览")
    for (title, action) in [("小窗口 900 × 600", #selector(PreviewControls.compact)), ("标准窗口", #selector(PreviewControls.standard)), ("深色外观", #selector(PreviewControls.dark)), ("浅色外观", #selector(PreviewControls.light))] {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = previewControls
        previewMenu.addItem(item)
    }
    root.submenu = previewMenu
    NSApp.mainMenu?.addItem(root)
    let bounds = window.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    let compact = CommandLine.arguments.contains("--compact")
    let size = NSSize(width: min(compact ? 900 : 1080, bounds.width - 80), height: min(compact ? 600 : 700, bounds.height - 80))
    if CommandLine.arguments.contains("--dark") { delegate.web.evaluateJavaScript("document.documentElement.dataset.theme = 'dark'") }
    window.setFrame(NSRect(x: bounds.minX + 40, y: bounds.maxY - size.height - 40, width: size.width, height: size.height), display: true)
}
// Opt-in observation for manual/CUA drag checks, never enabled in the normal preview.
let frameTimer: Timer? = CommandLine.arguments.contains("--observe-frame") ? Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in
    guard let window = delegate.window else { return }
    try? NSStringFromRect(window.frame).write(toFile: "/tmp/roomy-window-preview-frame.txt", atomically: true, encoding: .utf8)
} : nil
app.run()
