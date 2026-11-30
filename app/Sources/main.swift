// Roomy —— 原生外壳 + WKWebView 界面
//
// 分工：重活在 Swift（文件系统、进程、系统 API），界面在 HTML。
// 这不是 Electron —— 没有打包 Chromium，用的是系统自带的 WKWebView，
// 产物只有几百 KB，冷启动几十毫秒。

import AppKit
import WebKit

let renderBenchmarkOutputPath: String? = {
    guard let index = CommandLine.arguments.firstIndex(of: "--render-benchmark-output"),
          index + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[index + 1]
}()
// ════════════════════════════════════════════════════════════════
//  JS ⇄ Swift 桥
//
//  JS  端：await native.call("methodName", {...})  → 返回 Promise
//  Swift端：Bridge.register("methodName") { args in ... }
// ════════════════════════════════════════════════════════════════
final class Bridge: NSObject, WKScriptMessageHandler {
    typealias Handler = ([String: Any]) throws -> Any?

    private var handlers: [String: Handler] = [:]
    weak var webView: WKWebView?
    var trustedWebRoot: URL?

    func register(_ name: String, _ fn: @escaping Handler) {
        handlers[name] = fn
    }

    func userContentController(_ ucc: WKUserContentController, didReceive msg: WKScriptMessage) {
        guard let root = trustedWebRoot,
              isTrustedAppURL(msg.frameInfo.request.url, under: root) else { return }
        guard let body = msg.body as? [String: Any],
              let id = body["id"] as? Int,
              let method = body["method"] as? String else { return }
        let args = body["args"] as? [String: Any] ?? [:]

        // handler 可能很慢（比如全盘扫描），一律丢到后台，别卡住 UI
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var payload: [String: Any]
            do {
                guard let fn = self.handlers[method] else {
                    throw NSError(domain: "Bridge", code: 404,
                                  userInfo: [NSLocalizedDescriptionKey: "没有注册的方法：\(method)"])
                }
                payload = ["ok": true, "value": try fn(args) ?? NSNull()]
            } catch {
                payload = ["ok": false, "error": error.localizedDescription]
            }
            self.reply(id: id, payload: payload)
        }
    }

    private func reply(id: Int, payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        // JSON 直接嵌进 JS 会被引号和换行搞坏，走 base64 最省心
        let b64 = Data(json.utf8).base64EncodedString()
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript("window.__nativeReply(\(id), \"\(b64)\")")
        }
    }

    /// 主动推给 JS（进度、增量结果之类）
    nonisolated func emit(_ event: String, _ value: Any) {
        guard let data = try? JSONSerialization.data(withJSONObject: ["event": event, "value": value]),
              let json = String(data: data, encoding: .utf8) else { return }
        let b64 = Data(json.utf8).base64EncodedString()
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript("window.__nativeEmit(\"\(b64)\")")
        }
    }
}

// 注入到页面里的 JS 侧胶水
private let BRIDGE_JS = """
(function () {
  let seq = 0;
  const pending = new Map();
  const listeners = new Map();

  window.__nativeReply = function (id, b64) {
    const p = pending.get(id); if (!p) return;
    pending.delete(id);
    const r = JSON.parse(decodeURIComponent(escape(atob(b64))));
    r.ok ? p.resolve(window.RoomyI18n?.payload(r.value) ?? r.value) :
      p.reject(new Error(window.RoomyI18n?.nativeText(r.error) ?? r.error));
  };
  window.__nativeEmit = function (b64) {
    const { event, value } = JSON.parse(decodeURIComponent(escape(atob(b64))));
    const localized = window.RoomyI18n?.payload(value) ?? value;
    (listeners.get(event) || []).forEach(fn => fn(localized));
  };

  window.native = {
    call(method, args) {
      const id = ++seq;
      return new Promise((resolve, reject) => {
        pending.set(id, { resolve, reject });
        window.webkit.messageHandlers.native.postMessage({ id, method, args: args || {} });
      });
    },
    on(event, fn) {
      if (!listeners.has(event)) listeners.set(event, []);
      listeners.get(event).push(fn);
      return () => {
        const handlers = listeners.get(event);
        const index = handlers?.indexOf(fn) ?? -1;
        if (index >= 0) handlers.splice(index, 1);
      };
    },
    available: true
  };
})();
"""

// ════════════════════════════════════════════════════════════════
final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate {
    var window: NSWindow!
    var web: WKWebView!
    let bridge = Bridge()
    private var automationObserver: NSObjectProtocol?
    private var automationRequested = CommandLine.arguments.contains("--automation")

    func applicationDidFinishLaunching(_ n: Notification) {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(bridge, name: "native")
        cfg.userContentController.addUserScript(
            WKUserScript(source: BRIDGE_JS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if renderBenchmarkOutputPath != nil {
            cfg.userContentController.addUserScript(WKUserScript(
                source: "window.__renderBenchmarkMode = true;",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        if CommandLine.arguments.contains("--interaction-demo") || CommandLine.arguments.contains("--interaction-probe") {
            cfg.userContentController.addUserScript(WKUserScript(
                source: "window.__roomyInteractionDemo = true; window.__errors = []; window.addEventListener('error', e => window.__errors.push(e.message)); window.addEventListener('unhandledrejection', e => window.__errors.push(String(e.reason)));",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // Inspection is opt-in for local development; normal app launches keep it off.
        let webInspectorEnabled = CommandLine.arguments.contains("--web-inspector")
        cfg.preferences.setValue(webInspectorEnabled, forKey: "developerExtrasEnabled")
        if webInspectorEnabled {
            cfg.userContentController.addUserScript(WKUserScript(
                source: "window.__roomyWebInspectorEnabled = true;",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }

        web = WKWebView(frame: .zero, configuration: cfg)
        refreshLanguage()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.isInspectable = webInspectorEnabled
        web.setValue(false, forKey: "drawsBackground")      // 让窗口背景透出来，避免白闪
        bridge.webView = web

        registerHandlers(bridge)
        automationObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.atlaspaces.roomy.openAutomation"), object: nil, queue: .main) { [weak self] _ in
            self?.automationRequested = true
            self?.showAutomation()
        }

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = RoomyLocalization.text("腾地儿", "Roomy")
        window.titlebarAppearsTransparent = false
        window.titleVisibility = .visible
        window.backgroundColor = .windowBackgroundColor
        window.minSize = NSSize(width: 900, height: 600)
        window.contentView = web
        window.center()
        window.setFrameAutosaveName("RoomyMain")
        window.makeKeyAndOrderFront(nil)
        if renderBenchmarkOutputPath != nil { window.orderFrontRegardless() }

        let mapMode = renderBenchmarkOutputPath != nil || ["--map-probe", "--interaction-demo", "--interaction-probe"].contains(where: CommandLine.arguments.contains)
        let page = mapMode ? "space-map" : "index"
        guard let url = Bundle.main.url(forResource: page, withExtension: "html",
                                        subdirectory: "web") else {
            fatalError("Resources/web/index.html 没打进 app 包")
        }
        let webRoot = url.deletingLastPathComponent()
        bridge.trustedWebRoot = webRoot
        web.loadFileURL(url, allowingReadAccessTo: webRoot)

        NSApp.activate(ignoringOtherApps: true)
    }

    // Standard responder-chain commands also work while the web search field has focus.
    func refreshLanguage() {
        let controller = web.configuration.userContentController
        let scripts = controller.userScripts.filter { !$0.source.hasPrefix("window.RoomyLanguageConfig = ") }
        controller.removeAllUserScripts()
        scripts.forEach(controller.addUserScript)
        controller.addUserScript(WKUserScript(source: "window.RoomyLanguageConfig = " + RoomyLocalization.scriptConfig,
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true))
        window?.title = RoomyLocalization.text("腾地儿", "Roomy")
        installMainMenu()
    }

    private func installMainMenu() {
        let bar = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach { menu.addItem($0) }
            root.submenu = menu
            bar.addItem(root)
            return menu
        }
        _ = submenu("Roomy", [
            NSMenuItem(title: RoomyLocalization.text("关于腾地儿", "About Roomy"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""),
            .separator(),
            NSMenuItem(title: RoomyLocalization.text("隐藏腾地儿", "Hide Roomy"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
            .separator(),
            NSMenuItem(title: RoomyLocalization.text("退出腾地儿", "Quit Roomy"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        ])
        _ = submenu(RoomyLocalization.text("编辑", "Edit"), [
            NSMenuItem(title: RoomyLocalization.text("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z"),
            .separator(),
            NSMenuItem(title: RoomyLocalization.text("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: RoomyLocalization.text("复制", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: RoomyLocalization.text("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: RoomyLocalization.text("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        ])
        NSApp.windowsMenu = submenu(RoomyLocalization.text("窗口", "Window"), [
            NSMenuItem(title: RoomyLocalization.text("最小化", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
            NSMenuItem(title: RoomyLocalization.text("缩放", "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""),
            NSMenuItem(title: RoomyLocalization.text("关闭窗口", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        ])
        NSApp.mainMenu = bar
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    // 页面真的加载完了再做自检；固定延时会在大页面上抢跑到 about:blank
    var onPageLoaded: (() -> Void)?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onPageLoaded?(); onPageLoaded = nil
        if automationRequested { showAutomation() }
    }

    private func showAutomation() {
        web?.evaluateJavaScript("document.querySelector('[data-view=settings]')?.click(); document.getElementById('automationPanel')?.scrollIntoView(); window.RoomyAutomation?.refresh();", completionHandler: nil)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard frame.isMainFrame, let root = bridge.trustedWebRoot,
              isTrustedAppURL(frame.request.url, under: root), let window = webView.window else {
            completionHandler(false)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = RoomyLocalization.text("确认操作", "Confirm Action")
        alert.informativeText = message
        // 取消是默认按钮：回车不会意外批准不可撤销的清理。
        let cancel = alert.addButton(withTitle: RoomyLocalization.text("取消", "Cancel"))
        let proceed = alert.addButton(withTitle: RoomyLocalization.text("继续", "Continue"))
        alert.layout()
        cancel.keyEquivalent = "\r"
        proceed.keyEquivalent = ""
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        alert.beginSheetModal(for: window) { [alert] response in
            // Keep the alert alive until the sheet closes; deallocation can end it early.
            withExtendedLifetime(alert) {
                completionHandler(response == .alertSecondButtonReturn)
            }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard frame.isMainFrame, let root = bridge.trustedWebRoot,
              isTrustedAppURL(frame.request.url, under: root), let window = webView.window else {
            completionHandler()
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = RoomyLocalization.text("Roomy 提示", "Roomy")
        alert.informativeText = message
        alert.addButton(withTitle: RoomyLocalization.text("好", "OK"))
        alert.beginSheetModal(for: window) { [alert] _ in
            withExtendedLifetime(alert) { completionHandler() }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if let root = bridge.trustedWebRoot, isTrustedAppURL(url, under: root) {
            decisionHandler(.allow)
        } else {
            if action.navigationType == .linkActivated, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }
}

// ════════════════════════════════════════════════════════════════
// Read licensing under the original application identity without opening any window.
if CommandLine.arguments.contains("--automation-license-check") {
    do { try requireGUIAccess(); print("allowed"); exit(0) }
    catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
}
// Finder 打开的 App 默认只能同时打开 256 个文件，扫描会不够用
OpenFileLimit.raise()
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate

// --probe：不弹窗自检，真跑一次 JS → Swift → JS 往返。
// 只验证"窗口没崩"是不够的 —— 桥是这个脚手架的全部价值，必须测到。
if CommandLine.arguments.contains("--probe") {
    var probePageReady = false
    delegate.onPageLoaded = {
        probePageReady = true
        guard let web = delegate.web else { print("probe FAIL: 没有 webview"); exit(1) }
        web.callAsyncJavaScript("""
            try {
              const p = await native.call('ping', { msg: 'probe' });
              const d = await native.call('lastScan');
              let threw = false;
              try { await native.call('nosuchmethod'); } catch (e) { threw = true; }
              // 安全护栏：不在扫描报告里的路径必须被拒，且一个字节都不动
              let guardOk = false, guardMsg = "";
              try {
                const t = await native.call('trash', { paths: ['/tmp/roomy-probe-should-be-refused'] });
                guardOk = t.results.length === 1 && t.results[0].ok === false && t.freed === 0;
                guardMsg = t.results[0].error;
              } catch (e) { guardOk = e.message === (window.RoomyI18n?.nativeText('还没有可清理的完整扫描结果，不能删除任何东西') ?? '还没有可清理的完整扫描结果，不能删除任何东西'); guardMsg = e.message; }
              const st = await native.call('loadState');
              return JSON.stringify({ pong: p.pong, echo: p.echo, hasCache: d !== null, errorPathWorks: threw, trashGuard: guardOk, guardMsg,
                stateOk: !!(st && typeof st.reviewed === 'object'), reviewedCount: st && st.reviewed ? Object.keys(st.reviewed).length : -1,
                href: location.href.split('/').slice(-2).join('/'), title: document.title, bodyLen: document.body ? document.body.innerHTML.length : -1,
                overlay: (document.querySelector('#ovMain') || {}).textContent || null, hasHUD: !!document.querySelector('.hud'), errors: window.__errors || [] });
            } catch (e) { return "PROBE-ERR " + (e && e.message) + " | typeof native=" + typeof window.native + " webkit=" + typeof window.webkit + " ready=" + document.readyState + " href=" + location.href.split('/').pop() + " errors=" + JSON.stringify(window.__errors || []); }
        """, arguments: [:], in: nil, in: .page) { result in
            switch result {
            case .success(let v):
                guard isValidStartupProbe(v) else {
                    print("probe FAIL: 桥接断言或页面检查未通过 \(v)")
                    exit(1)
                }
                print("probe ok: 桥往返成功 \(v)")
                exit(0)
            case .failure(let e):
                print("probe FAIL: \(e.localizedDescription)")
                exit(1)
            }
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
        print("probe FAIL: 超时，页面就绪=\(probePageReady)，桥没有回应")
        exit(1)
    }
}

if CommandLine.arguments.contains("--map-probe") {
    delegate.onPageLoaded = {
        guard let web = delegate.web else { print("probe FAIL: 没有 webview"); exit(1) }
        web.callAsyncJavaScript("""
            try {
              const p = await native.call('ping', { msg: 'probe' });
              const d = await native.call('lastScan');
              let threw = false;
              try { await native.call('nosuchmethod'); } catch (e) { threw = true; }
              // 安全护栏：不在扫描报告里的路径必须被拒，且一个字节都不动
              let guardOk = false, guardMsg = "";
              try {
                const t = await native.call('trash', { paths: ['/tmp/roomy-probe-should-be-refused'] });
                guardOk = t.results.length === 1 && t.results[0].ok === false && t.freed === 0;
                guardMsg = t.results[0].error;
              } catch (e) { guardOk = /没有.*扫描结果|没有可清理/.test(e.message); guardMsg = e.message; }
              const st = await native.call('loadState');
              const priorityProbeStartedAt = performance.now();
              const priorityStart = await window.__roomyStartScan(true);
              const priorityGeneration = Number(priorityStart.generation);
              const priorityDeadline = priorityProbeStartedAt + 3000;
              const hasUsefulEvidence = value => !!(value &&
                value.generation === priorityGeneration && Number.isFinite(value.sequence) &&
                Number.isFinite(value.elapsedSeconds) && value.elapsedSeconds <= 3 &&
                (Number(value.observedBytes) > 0 || (value.state === 'complete' || value.state === 'reported')) &&
                /^(已发现至少|扫描完成|未发现高价值占用)/.test(value.copy || ''));
              const priorityDomCopies = () => Array.from(document.querySelectorAll(
                '#priorityCards small, #priorityCards .priority-empty'))
                .map(node => node.textContent || '');
              const priorityDomContains = value => !!(value &&
                priorityDomCopies().includes(value.copy));
              while (performance.now() < priorityDeadline &&
                     !hasUsefulEvidence(window.__priorityRenderAck) &&
                     !hasUsefulEvidence(window.__priorityDomCommit)) {
                await new Promise(resolve => setTimeout(resolve, 50));
              }
              const priorityAck = window.__priorityRenderAck || null;
              const priorityDomCommit = window.__priorityDomCommit || null;
              const priorityRendered = !!(priorityAck && priorityAck.accepted &&
                hasUsefulEvidence(priorityAck) && priorityDomContains(priorityAck));
              const priorityTruthfulCopy = hasUsefulEvidence(priorityAck);
              const priorityDomCommitted = hasUsefulEvidence(priorityDomCommit) &&
                priorityDomCommit.displayedCopy === priorityDomCommit.copy;
              const priorityPresented = (priorityRendered && priorityTruthfulCopy) ||
                priorityDomCommitted;
              document.querySelector('#zoomIn').click();
              const zoomed = document.querySelector('#zoomLabel').textContent === '150%';
              document.querySelector('#zoomFit').click();
              const zoomRestored = document.querySelector('#zoomLabel').textContent === '100%';
              if (!p.pong || p.echo !== 'probe' || !threw || !guardOk || !priorityPresented ||
                  !zoomed || !zoomRestored ||
                  (window.__errors || []).length) {
                throw new Error('probe invariant failed: ' + JSON.stringify({
                  pong:p.pong,echo:p.echo,threw,guardOk,priorityRendered,priorityTruthfulCopy,
                  priorityDomCommitted,priorityStart,priorityAck,priorityDomCommit,zoomed,zoomRestored,
                  visibility:document.visibilityState,focused:document.hasFocus(),
                  errors:window.__errors||[]}));
              }
              return JSON.stringify({ pong: p.pong, echo: p.echo, hasCache: d !== null, errorPathWorks: threw, trashGuard: guardOk, guardMsg,
                stateOk: !!(st && typeof st.reviewed === 'object'), reviewedCount: st && st.reviewed ? Object.keys(st.reviewed).length : -1,
                priorityRendered, priorityTruthfulCopy, priorityDomCommitted, priorityAck,
                priorityDomCommit,zoomed,zoomRestored,
                focused: document.hasFocus(),
                href: location.href.split('/').slice(-2).join('/'), title: document.title, bodyLen: document.body ? document.body.innerHTML.length : -1,
                overlay: (document.querySelector('#ovMain') || {}).textContent || null, hasHUD: !!document.querySelector('.hud'), errors: window.__errors || [] });
            } catch (e) { return "PROBE-ERR " + (e && e.message) + " | typeof native=" + typeof window.native + " webkit=" + typeof window.webkit + " ready=" + document.readyState + " href=" + location.href.split('/').pop() + " errors=" + JSON.stringify(window.__errors || []); }
        """, arguments: [:], in: nil, in: .page) { result in
            switch result {
            case .success(let v):
                if let text = v as? String, text.hasPrefix("PROBE-ERR") {
                    print("probe FAIL: \(text)")
                    exit(1)
                }
                print("probe ok: 桥往返成功 \(v)")
                exit(0)
            case .failure(let e):
                print("probe FAIL: \(e.localizedDescription)")
                exit(1)
            }
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
        print("probe FAIL: 超时，桥没有回应")
        exit(1)
    }
}
// Run the UI integration script against the same WKWebView used by the app.
// Demo mode uses fixed data and does not start a disk scan.
if let index = CommandLine.arguments.firstIndex(of: "--interaction-probe"),
   index + 1 < CommandLine.arguments.count {
    let scriptPath = CommandLine.arguments[index + 1]
    delegate.onPageLoaded = {
        do {
            let script = try String(contentsOfFile: scriptPath, encoding: .utf8)
            delegate.window.orderFrontRegardless()
            delegate.web.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
                switch result {
                case .success(let value):
                    print("interaction probe ok: \(value)")
                    exit(0)
                case .failure(let error):
                    print("interaction probe FAIL: \(error.localizedDescription)")
                    exit(1)
                }
            }
        } catch {
            print("interaction probe FAIL: \(error)")
            exit(1)
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 25) {
        print("interaction probe FAIL: timeout")
        exit(1)
    }
}
if renderBenchmarkOutputPath != nil {
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
        FileHandle.standardError.write(Data("render benchmark timed out\n".utf8))
        exit(1)
    }
}

app.run()
