import AppKit
import WebKit

final class SnapshotDelegate: NSObject, WKNavigationDelegate {
    let output: URL
    init(output: URL) { self.output = output }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            webView.takeSnapshot(with: nil) { image, error in
                guard error == nil,
                      let data = image?.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: data),
                      let png = bitmap.representation(using: .png, properties: [:]) else {
                    fputs("snapshot failed: \(error?.localizedDescription ?? "no image")\n", stderr)
                    exit(1)
                }
                do {
                    try png.write(to: self.output, options: .atomic)
                    print(self.output.path)
                    exit(0)
                } catch {
                    fputs("snapshot write failed: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
            }
        }
    }
}

guard CommandLine.arguments.count == 3 else {
    fputs("usage: snapshot INPUT_HTML OUTPUT_PNG\n", stderr)
    exit(2)
}

let input = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let output = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1240, height: 800))
let delegate = SnapshotDelegate(output: output)
webView.navigationDelegate = delegate
let window = NSWindow(contentRect: webView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
window.contentView = webView
window.orderBack(nil)
webView.loadFileURL(input, allowingReadAccessTo: input.deletingLastPathComponent())
DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
    fputs("snapshot timed out\n", stderr)
    exit(1)
}
app.run()
