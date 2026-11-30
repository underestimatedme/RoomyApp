import Foundation

@main struct StoreTrashTests {
    static func main() throws {
        let fm = FileManager.default
        let parent = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = parent.appendingPathComponent("RoomyGeneratedTrashTest-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("generated.bin"), bytes = Data(repeating: 19, count: 4096)
        try bytes.write(to: file)
        let scan = try StoreScanner.scan(root: root)
        let record = try StoreTrash.move(scan.files[0], root: root.path)
        precondition(!fm.fileExists(atPath: file.path))
        let serialized = try JSONEncoder().encode(record)
        let reloaded = try JSONDecoder().decode(StoreRecovery.self, from: serialized)
        try StoreTrash.restore(reloaded, root: root.path)
        let restored = try Data(contentsOf: file)
        precondition(restored == bytes)
        let again = try StoreScanner.scan(root: root)
        let second = try StoreTrash.move(again.files[0], root: root.path)
        try Data("keep existing".utf8).write(to: file)
        do { try StoreTrash.restore(second, root: root.path); preconditionFailure("restore overwrote an existing file") }
        catch StoreFailure.destinationExists { }
        try fm.removeItem(at: file)
        try StoreTrash.restore(second, root: root.path)
        let restoredAgain = try Data(contentsOf: file)
        precondition(restoredAgain == bytes)
        let output = parent.appendingPathComponent("roomy-trash-test-result.json")
        try Data("{\"sandboxTrash\":true,\"persistedRestore\":true,\"overwriteRefused\":true}\n".utf8).write(to: output)
        print("StoreTrashTests passed")
    }
}
