import AppKit
import SwiftUI

@main struct StorePreview {
    @MainActor static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { fatalError("Usage: StorePreview FIXTURE OUTPUT_DIRECTORY") }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .aqua)
        if let icon = NSImage(contentsOfFile: FileManager.default.currentDirectoryPath + "/app/store/Resources/AppIcon.png") { app.applicationIconImage = icon }
        let root = URL(fileURLWithPath: args[1]), output = URL(fileURLWithPath: args[2])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let model = StoreModel()
        model.root = root; model.result = try StoreScanner.scan(root: root)
        for english in [false, true] {
            model.english = english
            let host = NSHostingView(rootView: StoreContent(model: model).frame(width: 1280, height: 800).environment(\.colorScheme, .light))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            host.displayIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(english ? "en-US-analysis.png" : "zh-Hans-analysis.png"))
            window.orderOut(nil)
        }
        print("Captured actual StoreContent at 1280x800 points")
    }
}
