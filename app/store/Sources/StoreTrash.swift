import Foundation

struct StoreRecovery: Identifiable, Codable {
    var id = UUID().uuidString
    let date: Date
    let root: String
    let original: String
    let destination: String
    let bytes: UInt64
    let identity: StoreIdentity?
    let bookmark: Data?
    let parents: [StoreParent]
    var restored = false
}

enum StoreTrash {
    static func move(_ file: StoreFile, root: String) throws -> StoreRecovery {
        try StoreScanner.validate(file, root: root)
        var destination: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: file.path), resultingItemURL: &destination)
        let url = destination as URL?
        let identity = url.flatMap { StoreIdentity.read($0.path) }
        let bookmark = try? url?.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        return .init(date: Date(), root: root, original: file.path, destination: url?.path ?? "",
                     bytes: file.bytes, identity: identity, bookmark: bookmark ?? nil, parents: file.parents)
    }
    static func restore(_ item: StoreRecovery, root: String) throws {
        guard item.root == root, let bookmark = item.bookmark, let identity = item.identity else { throw StoreFailure.outsideScope }
        var stale = false
        let source = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], bookmarkDataIsStale: &stale)
        let started = source.startAccessingSecurityScopedResource()
        defer { if started { source.stopAccessingSecurityScopedResource() } }
        guard StoreIdentity.read(source.path) == identity, item.original.hasPrefix(root + "/"), item.parents.allSatisfy(\.unchanged) else { throw StoreFailure.changed }
        _ = try StoreParent.capture(root: root, path: item.original)
        guard StoreIdentity.read(item.original) == nil else { throw StoreFailure.destinationExists }
        try FileManager.default.moveItem(at: source, to: URL(fileURLWithPath: item.original))
    }
}
