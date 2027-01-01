import Foundation

public enum SyncDirection: String, Codable, Sendable, CaseIterable {
    case overwriteRight
    case updateRight
    case mirrorRight
    case overwriteLeft
    case updateLeft
    case mirrorLeft
    case twoWay

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "right", "overwriteRight": self = .overwriteRight
        case "updateRight": self = .updateRight
        case "mirror", "mirrorRight": self = .mirrorRight
        case "left", "overwriteLeft": self = .overwriteLeft
        case "updateLeft": self = .updateLeft
        case "mirrorLeft": self = .mirrorLeft
        case "both", "twoWay": self = .twoWay
        default: self = .overwriteRight
        }
    }

    public var arrowSymbol: String {
        switch self {
        case .updateRight, .overwriteRight: return "→"
        case .mirrorRight: return "⇒"
        case .updateLeft, .overwriteLeft: return "←"
        case .mirrorLeft: return "⇐"
        case .twoWay: return "↔"
        }
    }

    public var displayName: String {
        switch self {
        case .overwriteRight: return "Overwrite Right"
        case .updateRight: return "Update Right"
        case .mirrorRight: return "Mirror Right"
        case .overwriteLeft: return "Overwrite Left"
        case .updateLeft: return "Update Left"
        case .mirrorLeft: return "Mirror Left"
        case .twoWay: return "Two-Way"
        }
    }

    public var sfSymbolName: String {
        switch self {
        case .updateRight, .overwriteRight: return "arrow.right"
        case .mirrorRight: return "arrow.right.to.line"
        case .updateLeft, .overwriteLeft: return "arrow.left"
        case .mirrorLeft: return "arrow.left.to.line"
        case .twoWay: return "arrow.left.arrow.right"
        }
    }

    public var isMirror: Bool {
        self == .mirrorRight || self == .mirrorLeft
    }
}

public enum CompareMode: String, Codable, Sendable, CaseIterable {
    case sizeAndDate = "Size & Date"
    case contentHash = "Content (SHA-256)"
}

public enum RuleScope: String, Codable, Sendable {
    case global
    case session
}

public struct ExclusionRule: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var pattern: String
    public var hint: String
    public var isEnabled: Bool
    public var scope: RuleScope

    public init(
        id: UUID = UUID(),
        pattern: String,
        hint: String = "Custom pattern",
        isEnabled: Bool = true,
        scope: RuleScope = .session
    ) {
        self.id = id
        self.pattern = pattern
        self.hint = hint
        self.isEnabled = isEnabled
        self.scope = scope
    }

    public static let defaultGlobalRules: [ExclusionRule] = [
        ExclusionRule(pattern: ".DS_Store", hint: "macOS metadata", isEnabled: true, scope: .global),
        ExclusionRule(pattern: ".git/", hint: "Git repository", isEnabled: true, scope: .global)
    ]
}

public struct CompareSession: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var leftLabel: String
    public var rightLabel: String
    public var direction: SyncDirection
    public var leftPath: String
    public var rightPath: String
    public var compareMode: CompareMode
    public var sessionRules: [ExclusionRule]
    public var isSaved: Bool
    public var lastOpened: Date
    public var leftBookmarkData: Data?
    public var rightBookmarkData: Data?

    public init(
        id: UUID = UUID(),
        leftLabel: String,
        rightLabel: String,
        direction: SyncDirection = .overwriteRight,
        leftPath: String,
        rightPath: String,
        compareMode: CompareMode = .contentHash,
        sessionRules: [ExclusionRule] = [],
        isSaved: Bool = true,
        lastOpened: Date = Date(),
        leftBookmarkData: Data? = nil,
        rightBookmarkData: Data? = nil
    ) {
        self.id = id
        self.leftLabel = leftLabel
        self.rightLabel = rightLabel
        self.direction = direction
        self.leftPath = leftPath
        self.rightPath = rightPath
        self.compareMode = compareMode
        self.sessionRules = sessionRules
        self.isSaved = isSaved
        self.lastOpened = lastOpened
        self.leftBookmarkData = leftBookmarkData
        self.rightBookmarkData = rightBookmarkData
    }

    public var displayTitle: String {
        guard !rightLabel.isEmpty else { return leftLabel }
        return "\(leftLabel) \(direction.arrowSymbol) \(rightLabel)"
    }
}

public struct FileEntry: Hashable, Sendable {
    public let relativePath: String
    public let name: String
    public let fullURL: URL
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let isDatalessCloudFile: Bool
    public let size: Int64
    public let modifiedDate: Date

    public init(
        relativePath: String,
        name: String,
        fullURL: URL,
        isDirectory: Bool,
        isSymlink: Bool = false,
        isDatalessCloudFile: Bool = false,
        size: Int64,
        modifiedDate: Date
    ) {
        self.relativePath = relativePath
        self.name = name
        self.fullURL = fullURL
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.isDatalessCloudFile = isDatalessCloudFile
        self.size = size
        self.modifiedDate = modifiedDate
    }
}

public enum DiffStatus: String, Codable, Sendable {
    case same
    case modifiedLeftNewer
    case modifiedRightNewer
    case modifiedContentOnly
    case leftOnly
    case rightOnly
    case excluded

    public var isModified: Bool {
        switch self {
        case .modifiedLeftNewer, .modifiedRightNewer, .modifiedContentOnly:
            return true
        default:
            return false
        }
    }

    public var isOrphan: Bool {
        self == .leftOnly || self == .rightOnly
    }
}

public struct DiffNode: Identifiable, Hashable, Sendable {
    public let id: String
    public let relativePath: String
    public let name: String
    public let isDirectory: Bool
    public let depth: Int
    public let left: FileEntry?
    public let right: FileEntry?
    public let status: DiffStatus
    public let matchedRulePattern: String?
    public var children: [DiffNode]

    /// Counts non-excluded files under this node that will be affected by the given sync direction.
    public func pendingFileCount(for direction: SyncDirection) -> Int {
        if status == .excluded { return 0 }
        if !isDirectory {
            switch direction {
            case .overwriteRight:
                return (status.isModified || status == .leftOnly) ? 1 : 0
            case .updateRight:
                return (status == .modifiedLeftNewer || status == .modifiedContentOnly || status == .leftOnly) ? 1 : 0
            case .mirrorRight:
                return (status.isModified || status.isOrphan) ? 1 : 0
            case .overwriteLeft:
                return (status.isModified || status == .rightOnly) ? 1 : 0
            case .updateLeft:
                return (status == .modifiedRightNewer || status == .modifiedContentOnly || status == .rightOnly) ? 1 : 0
            case .mirrorLeft:
                return (status.isModified || status.isOrphan) ? 1 : 0
            case .twoWay:
                return (status.isModified || status.isOrphan) ? 1 : 0
            }
        }
        return children.reduce(0) { $0 + $1.pendingFileCount(for: direction) }
    }

    /// Recursively sums non-excluded file sizes on the Left or Right side for folder rows.
    public func totalSize(isLeft: Bool) -> Int64 {
        if status == .excluded { return 0 }
        if !isDirectory {
            return isLeft ? (left?.size ?? 0) : (right?.size ?? 0)
        }
        return children.reduce(0) { $0 + $1.totalSize(isLeft: isLeft) }
    }

    public init(
        relativePath: String,
        name: String,
        isDirectory: Bool,
        depth: Int,
        left: FileEntry?,
        right: FileEntry?,
        status: DiffStatus,
        matchedRulePattern: String? = nil,
        children: [DiffNode] = []
    ) {
        self.id = relativePath
        self.relativePath = relativePath
        self.name = name
        self.isDirectory = isDirectory
        self.depth = depth
        self.left = left
        self.right = right
        self.status = status
        self.matchedRulePattern = matchedRulePattern
        self.children = children
    }
}

public struct CompareResult: Sendable {
    public let roots: [DiffNode]
    public let durationMilliseconds: Int
    public let modifiedCount: Int
    public let leftOnlyCount: Int
    public let rightOnlyCount: Int
    public let sameCount: Int
    public let excludedCount: Int

    public init(
        roots: [DiffNode],
        durationMilliseconds: Int,
        modifiedCount: Int,
        leftOnlyCount: Int,
        rightOnlyCount: Int,
        sameCount: Int,
        excludedCount: Int
    ) {
        self.roots = roots
        self.durationMilliseconds = durationMilliseconds
        self.modifiedCount = modifiedCount
        self.leftOnlyCount = leftOnlyCount
        self.rightOnlyCount = rightOnlyCount
        self.sameCount = sameCount
        self.excludedCount = excludedCount
    }

    public var totalDifferences: Int {
        modifiedCount + leftOnlyCount + rightOnlyCount
    }

    /// Number of pending operations for a given session sync mode (reaches 0 / ✓ after running that mode).
    public func pendingCount(for direction: SyncDirection) -> Int {
        roots.reduce(0) { $0 + $1.pendingFileCount(for: direction) }
    }

    public var totalActiveCount: Int {
        modifiedCount + leftOnlyCount + rightOnlyCount + sameCount
    }
}
