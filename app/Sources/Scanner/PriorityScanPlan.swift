// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

struct PriorityRuleDescriptor: Equatable, Sendable {
    let name: String
    let layer: Layer
    let evidence: String
    let gentle: String?
    let hard: String
    let undo: Bool
    let protect: Bool
    let note: String
    let rebuild: Rebuild
}

struct PriorityPathCandidate: Equatable, Sendable {
    let path: String
    let rule: PriorityRuleDescriptor
    let ordinal: Int
}

struct PriorityScanRoot: Equatable, Sendable {
    let id: String
    let path: String
    let rule: PriorityRuleDescriptor
    let ordinal: Int
}

enum PriorityPathInspection: Equatable, Sendable {
    case directory(deviceID: UInt64)
    case symbolicLink
    case other
    case missing
    case inaccessible
}

struct PriorityScanPlan: Equatable, Sendable {
    let roots: [PriorityScanRoot]
    let checkedLocations: Int
    let configuredLocations: Int
    let unresolvedLocations: Int

    init(roots: [PriorityScanRoot], checkedLocations: Int,
         configuredLocations: Int, unresolvedLocations: Int = 0) {
        self.roots = roots
        self.checkedLocations = checkedLocations
        self.configuredLocations = configuredLocations
        self.unresolvedLocations = unresolvedLocations
    }
}

struct PriorityScanPlanner {
    typealias Inspector = (String) -> PriorityPathInspection

    func plan(
        scanRoot: String,
        rootDevice: UInt64,
        candidates: [PriorityPathCandidate],
        inspect: Inspector
    ) -> PriorityScanPlan {
        let root = Self.normalized(scanRoot)
        var accepted: [PriorityPathCandidate] = []
        var checkedLocations = 0
        var unresolvedLocations = 0

        for candidate in candidates {
            let path = Self.normalized(candidate.path)
            guard Self.contains(root: root, path: path) else { continue }
            switch Self.inspectDirectoryChain(root: root, path: path,
                rootDevice: rootDevice, inspect: inspect) {
            case .accepted:
                checkedLocations += 1
            case .rejected:
                checkedLocations += 1
                continue
            case .unresolved:
                unresolvedLocations += 1
                continue
            }
            accepted.append(PriorityPathCandidate(path: path, rule: candidate.rule,
                ordinal: candidate.ordinal))
        }

        // Own an overlapping subtree at its shallowest safe root. The best-ranked
        // rule inside that subtree supplies the display classification.
        var groups: [[PriorityPathCandidate]] = []
        for candidate in accepted.sorted(by: Self.shallowPathFirst) {
            if let index = groups.firstIndex(where: {
                Self.contains(root: $0[0].path, path: candidate.path)
            }) {
                groups[index].append(candidate)
            } else {
                groups.append([candidate])
            }
        }

        let roots = groups.map { group -> PriorityScanRoot in
            let owner = group[0]
            let classification = group.min(by: Self.productOrder) ?? owner
            return PriorityScanRoot(id: owner.path, path: owner.path,
                rule: classification.rule, ordinal: classification.ordinal)
        }.sorted { lhs, rhs in
            Self.productOrder(
                PriorityPathCandidate(path: lhs.path, rule: lhs.rule, ordinal: lhs.ordinal),
                PriorityPathCandidate(path: rhs.path, rule: rhs.rule, ordinal: rhs.ordinal))
        }

        return PriorityScanPlan(roots: roots, checkedLocations: checkedLocations,
            configuredLocations: candidates.count, unresolvedLocations: unresolvedLocations)
    }

    private enum ChainInspection { case accepted, rejected, unresolved }

    private static func inspectDirectoryChain(
        root: String,
        path: String,
        rootDevice: UInt64,
        inspect: Inspector
    ) -> ChainInspection {
        for component in pathChain(root: root, path: path) {
            switch inspect(component) {
            case .directory(let deviceID) where deviceID == rootDevice:
                continue
            case .inaccessible:
                return .unresolved
            default:
                return .rejected
            }
        }
        return .accepted
    }

    private static func pathChain(root: String, path: String) -> [String] {
        guard path != root else { return [root] }
        let suffix = path.dropFirst(root.count).split(separator: "/")
        var current = root
        var result = [root]
        for component in suffix {
            current = current == "/" ? "/\(component)" : "\(current)/\(component)"
            result.append(current)
        }
        return result
    }

    fileprivate static func normalized(_ path: String) -> String {
        let value = URL(fileURLWithPath: path).standardizedFileURL.path
        return value.count > 1 && value.hasSuffix("/") ? String(value.dropLast()) : value
    }

    fileprivate static func contains(root: String, path: String) -> Bool {
        root == "/" || path == root || path.hasPrefix(root + "/")
    }

    private static func layerRank(_ layer: Layer) -> Int {
        switch layer {
        case .models: return 0
        case .mobile: return 1
        case .sess: return 2
        case .cache: return 3
        }
    }

    private static func productOrder(_ lhs: PriorityPathCandidate,
                                     _ rhs: PriorityPathCandidate) -> Bool {
        let left = layerRank(lhs.rule.layer)
        let right = layerRank(rhs.rule.layer)
        if left != right { return left < right }
        if lhs.ordinal != rhs.ordinal { return lhs.ordinal < rhs.ordinal }
        return lhs.path < rhs.path
    }

    private static func shallowPathFirst(_ lhs: PriorityPathCandidate,
                                         _ rhs: PriorityPathCandidate) -> Bool {
        let leftDepth = lhs.path.split(separator: "/").count
        let rightDepth = rhs.path.split(separator: "/").count
        if leftDepth != rightDepth { return leftDepth < rightDepth }
        return lhs.path < rhs.path
    }
}

enum PriorityPathMatcher {
    static func isHighPriority(path: String, roots: [PriorityScanRoot]) -> Bool {
        isHighPriority(path: path, rootPaths: roots.map(\.path))
    }

    static func isHighPriority(path: String, rootPaths: [String]) -> Bool {
        let path = PriorityScanPlanner.normalized(path)
        return rootPaths.contains { value in
            let root = PriorityScanPlanner.normalized(value)
            return PriorityScanPlanner.contains(root: root, path: path)
                || PriorityScanPlanner.contains(root: path, path: root)
        }
    }
}

func livePriorityScanPlan(scanRoot: URL, rootDevice: UInt64) -> PriorityScanPlan {
    let root = PriorityScanPlanner.normalized(scanRoot.path)
    let candidates = configuredPriorityPathCandidates()
    return PriorityScanPlanner().plan(scanRoot: root, rootDevice: rootDevice,
        candidates: candidates) { path in
            secureDirectoryInspection(scanRoot: root, path: path)
        }
}

private func secureDirectoryInspection(scanRoot: String, path: String) -> PriorityPathInspection {
    let normalized = PriorityScanPlanner.normalized(path)
    guard PriorityScanPlanner.contains(root: scanRoot, path: normalized) else { return .missing }

    var descriptor = open(scanRoot, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else {
        if errno == ELOOP { return .symbolicLink }
        return errno == EACCES || errno == EPERM ? .inaccessible : .missing
    }
    defer { close(descriptor) }

    if normalized != scanRoot {
        let suffix = normalized.dropFirst(scanRoot.count).split(separator: "/")
        for component in suffix {
            let next = component.withCString {
                openat(descriptor, $0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            }
            guard next >= 0 else {
                if errno == ELOOP { return .symbolicLink }
                return errno == EACCES || errno == EPERM ? .inaccessible : .missing
            }
            close(descriptor)
            descriptor = next
        }
    }

    var value = stat()
    guard fstat(descriptor, &value) == 0 else {
        return errno == EACCES || errno == EPERM ? .inaccessible : .missing
    }
    guard value.st_mode & S_IFMT == S_IFDIR else { return .other }
    return .directory(deviceID: UInt64(UInt32(bitPattern: value.st_dev)))
}
