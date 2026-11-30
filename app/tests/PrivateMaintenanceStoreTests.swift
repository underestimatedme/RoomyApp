// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

@main
struct PrivateMaintenanceStoreTests {
    static func main() throws {
        let fm = FileManager.default
        guard let temp = realpath(fm.temporaryDirectory.path, nil) else { throw CocoaError(.fileReadUnknown) }
        defer { free(temp) }
        let base = URL(fileURLWithPath: String(cString: temp))
            .appendingPathComponent("roomy-private-records-" + UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let dir = base.appendingPathComponent("daily")
        let original = Data("sample".utf8)
        let noSample = try PrivateJSONFile.read(directory: dir, name: "day.json")
        precondition(noSample == nil && !fm.fileExists(atPath: base.path))
        try PrivateJSONFile.prepare(directory: dir)
        try PrivateJSONFile.write(original, directory: dir, name: "day.json")
        let sample = try PrivateJSONFile.read(directory: dir, name: "day.json")
        precondition(sample == original)

        func rejected(_ check: () throws -> Void) {
            do { try check(); preconditionFailure("unsafe record access succeeded") } catch {}
        }
        let alias = base.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: dir)
        rejected { try PrivateJSONFile.prepare(directory: alias.appendingPathComponent("new")) }
        precondition(!fm.fileExists(atPath: dir.appendingPathComponent("new").path))
        rejected { _ = try PrivateJSONFile.read(directory: alias, name: "day.json") }
        rejected { try PrivateJSONFile.write(original, directory: dir, name: "../outside") }
        precondition(!fm.fileExists(atPath: base.appendingPathComponent("outside").path))
        precondition(chmod(dir.path, 0o770) == 0)
        rejected { _ = try PrivateJSONFile.read(directory: dir, name: "day.json") }
        precondition(chmod(dir.path, 0o700) == 0)
        let stored = dir.appendingPathComponent("day.json")
        precondition(chmod(stored.path, 0o660) == 0)
        rejected { _ = try PrivateJSONFile.read(directory: dir, name: "day.json") }
        let remaining = try Data(contentsOf: stored)
        precondition(remaining == original)
        print("PrivateMaintenanceStoreTests passed")
    }
}
