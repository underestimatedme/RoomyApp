// SPDX-License-Identifier: GPL-3.0-only
// Loaded by run-dialog-test.sh after the real AppDelegate and bridge definitions.
// The bundle contains a plain test page and never scans or cleans user files.
// Exercise actual AppKit sheet buttons inside this isolated test process.
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
var handledSheets = 0
var pendingSheet: NSWindow?
var firstSeen: Date?
func buttons(in view: NSView) -> [NSButton] {
    (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
}
let sheetTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
    guard let sheet = delegate.window?.attachedSheet, let content = sheet.contentView else { return }
    if pendingSheet !== sheet {
        pendingSheet = sheet
        firstSeen = Date()
        return
    }
    // A dialog must remain pending, not silently authorize before a button is pressed.
    guard let firstSeen, Date().timeIntervalSince(firstSeen) > 0.5 else { return }
    let controls = buttons(in: content)
    let cancel = RoomyLocalization.text("取消", "Cancel")
    let proceed = RoomyLocalization.text("继续", "Continue")
    let title = handledSheets == 0 ? proceed : handledSheets < 3 ? cancel : RoomyLocalization.text("好", "OK")
    guard let button = controls.first(where: { $0.title == title }) else { return }
    if handledSheets < 3 {
        guard controls.first(where: { $0.title == cancel })?.cell === sheet.defaultButtonCell,
              controls.first(where: { $0.title == proceed })?.keyEquivalent == "" else {
            for control in controls { print(control.title, control.keyEquivalent.debugDescription, control.cell === sheet.defaultButtonCell) }
            fputs("FAIL: cancellation must be the default action\n", stderr); exit(1)
        }
    }
    handledSheets += 1
    pendingSheet = nil
    if handledSheets == 3 {
        // Send Return through AppKit in this test window to exercise the default action.
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        NSApp.sendEvent(event)
    } else {
        button.performClick(nil)
    }
}
app.delegate = delegate
delegate.onPageLoaded = {
    delegate.web.callAsyncJavaScript("""
        let actions = 0;
        if (confirm('隔离测试 1/4：点击「继续」，只增加测试计数，不删除文件。')) actions++;
        if (confirm('隔离测试 2/4：点击「取消」，测试计数应保持不变。')) actions++;
        if (confirm('隔离测试 3/4：按回车，默认取消，测试计数应保持不变。')) actions++;
        alert('隔离测试 4/4：错误提示能够正常显示。');
        return actions;
    """, arguments: [:], in: nil, in: .page) { result in
        switch result {
        case .success(let value):
            guard (value as? Int) == 1, handledSheets == 4 else {
                fputs("FAIL: accepted confirmation must run once; cancellation must not run (actions=\(value))\n", stderr)
                exit(1)
            }
            print("DialogTests passed: 4 real sheets, confirm accepted, button cancelled, Return cancelled, alert completed; no files deleted")
            exit(0)
        case .failure(let error):
            fputs("FAIL: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
    fputs("FAIL: dialog test timed out\n", stderr)
    exit(1)
}
app.run()
