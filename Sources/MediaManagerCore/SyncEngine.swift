import Foundation

public enum SyncActionKind: String, Sendable {
    case copyRight = "Copy → Right"
    case updateRight = "Overwrite → Right"
    case copyLeft = "Copy → Left"
    case updateLeft = "Overwrite → Left"
    case trashRight = "Move to Trash (Right)"
    case trashLeft = "Move to Trash (Left)"
}

public enum BulkSyncMode: String, Sendable {
    case overwriteRight = "Overwrite Right"
    case updateRight = "Update Right"
    case mirrorRight = "Mirror Right"
    case overwriteLeft = "Overwrite Left"
    case updateLeft = "Update Left"
    case mirrorLeft = "Mirror Left"
    case twoWay = "Two-Way Sync"

    public init(direction: SyncDirection) {
        switch direction {
        case .overwriteRight: self = .overwriteRight
        case .updateRight: self = .updateRight
        case .mirrorRight: self = .mirrorRight
        case .overwriteLeft: self = .overwriteLeft
        case .updateLeft: self = .updateLeft
        case .mirrorLeft: self = .mirrorLeft
        case .twoWay: self = .twoWay
        }
    }
}

public struct SyncOperation: Identifiable, Hashable, Sendable {
    public let id: String
    public let relativePath: String
    public let name: String
    public let kind: SyncActionKind
    public let sourceURL: URL?
    public let targetURL: URL

    public init(
        relativePath: String,
        name: String,
        kind: SyncActionKind,
        sourceURL: URL?,
        targetURL: URL
    ) {
        self.id = "\(kind.rawValue):\(relativePath)"
        self.relativePath = relativePath
        self.name = name
        self.kind = kind
        self.sourceURL = sourceURL
        self.targetURL = targetURL
    }
}

public struct ExcludedPlanItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let relativePath: String
    public let rulePattern: String

    public init(relativePath: String, rulePattern: String) {
        self.id = relativePath
        self.relativePath = relativePath
        self.rulePattern = rulePattern
    }
}

public struct SyncPlan: Sendable {
    public let mode: BulkSyncMode
    public let operations: [SyncOperation]
    public let excludedItems: [ExcludedPlanItem]
    public let protectedCount: Int

    public init(
        mode: BulkSyncMode,
        operations: [SyncOperation],
        excludedItems: [ExcludedPlanItem],
        protectedCount: Int
    ) {
        self.mode = mode
        self.operations = operations
        self.excludedItems = excludedItems
        self.protectedCount = protectedCount
    }
}

public struct SyncEngine: Sendable {
    private let provider: FileSystemProvider

    public init(provider: FileSystemProvider = CompositeFileSystemProvider()) {
        self.provider = provider
    }

    /// Single source of truth for what action a given file node will take under a sync mode.
    public static func plannedAction(for status: DiffStatus, mode: BulkSyncMode) -> SyncActionKind? {
        if status == .excluded || status == .same { return nil }
        switch mode {
        case .overwriteRight:
            if status == .leftOnly { return .copyRight }
            if status.isModified { return .updateRight }
            return nil
        case .updateRight:
            if status == .leftOnly { return .copyRight }
            if status == .modifiedLeftNewer || status == .modifiedContentOnly { return .updateRight }
            return nil
        case .mirrorRight:
            if status == .leftOnly { return .copyRight }
            if status.isModified { return .updateRight }
            if status == .rightOnly { return .trashRight }
            return nil
        case .overwriteLeft:
            if status == .rightOnly { return .copyLeft }
            if status.isModified { return .updateLeft }
            return nil
        case .updateLeft:
            if status == .rightOnly { return .copyLeft }
            if status == .modifiedRightNewer || status == .modifiedContentOnly { return .updateLeft }
            return nil
        case .mirrorLeft:
            if status == .rightOnly { return .copyLeft }
            if status.isModified { return .updateLeft }
            if status == .leftOnly { return .trashLeft }
            return nil
        case .twoWay:
            if status == .leftOnly { return .copyRight }
            if status == .rightOnly { return .copyLeft }
            if status == .modifiedLeftNewer || status == .modifiedContentOnly { return .updateRight }
            if status == .modifiedRightNewer { return .updateLeft }
            return nil
        }
    }

    public func buildPlan(
        mode: BulkSyncMode,
        result: CompareResult,
        leftRoot: URL,
        rightRoot: URL
    ) -> SyncPlan {
        buildPlan(mode: mode, nodes: result.roots, leftRoot: leftRoot, rightRoot: rightRoot)
    }

    /// Returns `true` if `node` contains any excluded descendant other than disposable OS metadata (`.DS_Store`),
    /// meaning Mirror mode must preserve this parent directory so excluded user files/folders are not lost.
    public static func hasProtectedExcludedDescendant(_ node: DiffNode) -> Bool {
        for child in node.children {
            if child.status == .excluded {
                if !child.isDirectory && child.name == ".DS_Store" {
                    continue
                }
                return true
            }
            if child.isDirectory && hasProtectedExcludedDescendant(child) {
                return true
            }
        }
        return false
    }

    /// Builds a rule-safe SyncPlan for either the full tree or a single targeted subfolder.
    public func buildPlan(
        mode: BulkSyncMode,
        nodes: [DiffNode],
        leftRoot: URL,
        rightRoot: URL
    ) -> SyncPlan {
        var ops: [SyncOperation] = []
        var excluded: [ExcludedPlanItem] = []

        func visit(_ list: [DiffNode]) {
            for node in list {
                if node.status == .excluded {
                    excluded.append(ExcludedPlanItem(
                        relativePath: node.isDirectory ? "\(node.relativePath)/" : node.relativePath,
                        rulePattern: node.matchedRulePattern ?? "Rule"
                    ))
                    continue
                }
                if node.isDirectory {
                    // Visit children first (post-order) so nested files & subfolders are trashed before their parent
                    visit(node.children)
                    // Under Mirror modes, also clean up orphaned directories unless they protect an excluded item
                    if mode == .mirrorRight,
                       node.status == .rightOnly,
                       !Self.hasProtectedExcludedDescendant(node),
                       let target = node.right?.fullURL {
                        ops.append(SyncOperation(
                            relativePath: "\(node.relativePath)/",
                            name: node.name,
                            kind: .trashRight,
                            sourceURL: nil,
                            targetURL: target
                        ))
                    } else if mode == .mirrorLeft,
                              node.status == .leftOnly,
                              !Self.hasProtectedExcludedDescendant(node),
                              let target = node.left?.fullURL {
                        ops.append(SyncOperation(
                            relativePath: "\(node.relativePath)/",
                            name: node.name,
                            kind: .trashLeft,
                            sourceURL: nil,
                            targetURL: target
                        ))
                    }
                    continue
                }

                guard let action = Self.plannedAction(for: node.status, mode: mode) else { continue }
                let leftTarget = RcloneEndpoint.appending(relativePath: node.relativePath, to: leftRoot)
                let rightTarget = RcloneEndpoint.appending(relativePath: node.relativePath, to: rightRoot)

                switch action {
                case .copyRight, .updateRight:
                    if let src = node.left?.fullURL {
                        ops.append(SyncOperation(relativePath: node.relativePath, name: node.name, kind: action, sourceURL: src, targetURL: rightTarget))
                    }
                case .copyLeft, .updateLeft:
                    if let src = node.right?.fullURL {
                        ops.append(SyncOperation(relativePath: node.relativePath, name: node.name, kind: action, sourceURL: src, targetURL: leftTarget))
                    }
                case .trashRight:
                    if let target = node.right?.fullURL {
                        ops.append(SyncOperation(relativePath: node.relativePath, name: node.name, kind: .trashRight, sourceURL: nil, targetURL: target))
                    }
                case .trashLeft:
                    if let target = node.left?.fullURL {
                        ops.append(SyncOperation(relativePath: node.relativePath, name: node.name, kind: .trashLeft, sourceURL: nil, targetURL: target))
                    }
                }
            }
        }

        visit(nodes)
        return SyncPlan(mode: mode, operations: ops, excludedItems: excluded, protectedCount: excluded.count)
    }

    public func execute(
        plan: SyncPlan,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws {
        let total = plan.operations.count
        for (idx, op) in plan.operations.enumerated() {
            try Task.checkCancellation()
            switch op.kind {
            case .copyRight, .updateRight, .copyLeft, .updateLeft:
                if let src = op.sourceURL {
                    try provider.copyItem(from: src, to: op.targetURL)
                }
            case .trashRight, .trashLeft:
                try provider.trashItem(at: op.targetURL)
            }
            onProgress?(idx + 1, total)
        }
    }
}
