// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct CleanupAuthorization: Sendable {
    private let items: [String: ScanItem]

    init(report: ScanReport?, priorityItems: [ScanItem] = []) {
        var authorized: [String: ScanItem] = [:]
        for item in priorityItems where Self.isCompletePriorityItem(item) {
            authorized[Self.normalized(item.path)] = item
        }
        if let report, report.complete {
            for item in report.layers.flatMap(\.items) {
                authorized[Self.normalized(item.path)] = item
            }
        }
        items = authorized
    }

    func item(for path: String) -> ScanItem? {
        guard let item = items[Self.normalized(path)], item.undo,
              item.risk != .lock else { return nil }
        return item
    }

    private static func isCompletePriorityItem(_ item: ScanItem) -> Bool {
        guard item.undo, item.risk != .lock, let identity = item.identity else { return false }
        return identity.logicalSize != nil && identity.modifiedNanoseconds != nil
    }

    private static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}
