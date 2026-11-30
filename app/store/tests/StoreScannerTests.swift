import Foundation

@main struct StoreScannerTests {
    static func main() throws {
        let fm = FileManager.default, root = URL(fileURLWithPath: "/private/tmp/roomy-store-test-\(UUID())")
        try fm.createDirectory(at: root.appendingPathComponent("nested"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("nested/file.bin")
        try Data(repeating: 42, count: 16384).write(to: file)
        try fm.linkItem(at: file, to: root.appendingPathComponent("hardlink.bin"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("outside-link"), withDestinationURL: URL(fileURLWithPath: "/Users"))
        try fm.createDirectory(at: root.appendingPathComponent("Example.app/Contents"), withIntermediateDirectories: true)
        try Data("application".utf8).write(to: root.appendingPathComponent("Example.app/Contents/main"))
        let report = try StoreScanner.scan(root: root)
        precondition(report.fileCount == 3 && report.files.count == 2, "hard links must be charged once")
        precondition(report.linksSkipped == 1 && report.unreadable == 0)
        precondition(report.folders.contains { $0.name == "nested" })
        precondition(report.bytes == report.files.reduce(0) { $0 + $1.bytes }, "root usage must not charge the second hard link")
        precondition(report.files.contains { $0.path.contains("Example.app") && !$0.canTrash }, "application bundles are not deletion candidates")
        let chosen = report.files.first { $0.canTrash }!
        try StoreScanner.validate(chosen, root: root.path)
        do { try StoreScanner.validate(chosen, root: root.appendingPathComponent("other").path); preconditionFailure("out of scope item allowed") } catch {}
        try fm.removeItem(atPath: chosen.path)
        try Data("replacement".utf8).write(to: URL(fileURLWithPath: chosen.path))
        do { try StoreScanner.validate(chosen, root: root.path); preconditionFailure("replacement allowed") } catch {}
        let newReport = try StoreScanner.scan(root: root)
        let nested = newReport.files.first { $0.path.contains("nested/") }!
        try fm.moveItem(at: root.appendingPathComponent("nested"), to: root.appendingPathComponent("original-parent"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("nested"), withDestinationURL: root.appendingPathComponent("original-parent"))
        do { try StoreScanner.validate(nested, root: root.path); preconditionFailure("symlink parent allowed") } catch {}
        do { _ = try StoreScanner.scan(root: URL(fileURLWithPath: "/")); preconditionFailure("implicit whole-disk scan allowed") } catch {}
        print("StoreScannerTests passed")
    }
}
