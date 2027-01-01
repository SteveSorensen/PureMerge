import Foundation

public enum DriveRole: String, Codable, CaseIterable, Sendable {
    case primary = "Primary"
    case secondary = "Secondary"
    case archive = "Archive"
    case unassigned = "Unassigned"
}

public enum DriveConnectionStatus: String, Sendable {
    case mounted = "Mounted"
    case unmountedConnected = "Unmounted (Connected)"
    case disconnected = "Disconnected"
    case busyBlocked = "Busy / Unmount Blocked"
}

public struct DiscoveredVolume: Identifiable, Hashable, Sendable {
    public var id: String { volumeUUID }
    public let volumeUUID: String
    public let deviceNode: String
    public let volumeName: String
    public let filesystemType: String
    public let mountPoint: String?
    public let isMounted: Bool
    public let isExternal: Bool
    public let totalCapacityBytes: Int64?
    public let availableCapacityBytes: Int64?

    public var usedCapacityBytes: Int64? {
        guard let total = totalCapacityBytes, let avail = availableCapacityBytes else { return nil }
        return max(0, total - avail)
    }

    public init(
        volumeUUID: String,
        deviceNode: String,
        volumeName: String,
        filesystemType: String,
        mountPoint: String?,
        isMounted: Bool,
        isExternal: Bool,
        totalCapacityBytes: Int64? = nil,
        availableCapacityBytes: Int64? = nil
    ) {
        self.volumeUUID = volumeUUID
        self.deviceNode = deviceNode
        self.volumeName = volumeName
        self.filesystemType = filesystemType
        self.mountPoint = mountPoint
        self.isMounted = isMounted
        self.isExternal = isExternal
        self.totalCapacityBytes = totalCapacityBytes
        self.availableCapacityBytes = availableCapacityBytes
    }
}

public struct RegisteredDrive: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var label: String
    public var volumeUUID: String
    public var filesystemType: String
    public var role: DriveRole
    public var sentinelFilename: String
    public var isJellyfinMediaDrive: Bool
    public var lastSeenAt: Date?

    public init(
        id: UUID = UUID(),
        label: String,
        volumeUUID: String,
        filesystemType: String = "apfs",
        role: DriveRole = .unassigned,
        sentinelFilename: String = ".pure_merge_ready",
        isJellyfinMediaDrive: Bool = false,
        lastSeenAt: Date? = nil
    ) {
        self.id = id
        self.label = label
        self.volumeUUID = volumeUUID
        self.filesystemType = filesystemType
        self.role = role
        self.sentinelFilename = sentinelFilename
        self.isJellyfinMediaDrive = isJellyfinMediaDrive
        self.lastSeenAt = lastSeenAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.label = try c.decode(String.self, forKey: .label)
        self.volumeUUID = try c.decode(String.self, forKey: .volumeUUID)
        self.filesystemType = try c.decodeIfPresent(String.self, forKey: .filesystemType) ?? "apfs"
        self.role = try c.decodeIfPresent(DriveRole.self, forKey: .role) ?? .unassigned
        self.sentinelFilename = try c.decodeIfPresent(String.self, forKey: .sentinelFilename) ?? ".pure_merge_ready"
        self.isJellyfinMediaDrive = try c.decodeIfPresent(Bool.self, forKey: .isJellyfinMediaDrive) ?? false
        self.lastSeenAt = try c.decodeIfPresent(Date.self, forKey: .lastSeenAt)
    }
}

public struct VolumeBlocker: Identifiable, Hashable, Sendable {
    public var id: String { "\(pid):\(processName):\(openPath ?? "")" }
    public let pid: Int
    public let processName: String
    public let openPath: String?

    public init(pid: Int, processName: String, openPath: String? = nil) {
        self.pid = pid
        self.processName = processName
        self.openPath = openPath
    }
}

public struct DriveLiveState: Identifiable, Sendable {
    public var id: UUID { drive.id }
    public let drive: RegisteredDrive
    public let volume: DiscoveredVolume?
    public let status: DriveConnectionStatus
    public let hasNoAutoRule: Bool
    public let blockers: [VolumeBlocker]

    public init(
        drive: RegisteredDrive,
        volume: DiscoveredVolume?,
        status: DriveConnectionStatus,
        hasNoAutoRule: Bool,
        blockers: [VolumeBlocker] = []
    ) {
        self.drive = drive
        self.volume = volume
        self.status = status
        self.hasNoAutoRule = hasNoAutoRule
        self.blockers = blockers
    }
}

public enum DriveBackupDirection: String, Codable, CaseIterable, Sendable {
    case mirror = "Mirror (Primary → Secondary)"
    case copyNewOnly = "Copy New Only"

    public var shortLabel: String {
        switch self {
        case .mirror: return "Mirror"
        case .copyNewOnly: return "Copy New Only"
        }
    }
}

public struct DriveSyncProfile: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var primaryDriveID: UUID
    public var primarySubpath: String
    public var secondaryDriveID: UUID
    public var secondarySubpath: String
    public var direction: DriveBackupDirection
    public var autoMountBeforeSync: Bool
    public var autoUnmountAfterSync: Bool
    public var dryRunBeforeWrite: Bool
    public var requireSecondarySentinel: Bool
    public var maxDeleteCountThreshold: Int
    public var maxDeletePercentThreshold: Double
    public var triggerJellyfinScan: Bool
    public var runJellyfinValidation: Bool
    public var postSyncCommand: String
    public var customExclusions: [String]

    public init(
        id: UUID = UUID(),
        name: String,
        primaryDriveID: UUID,
        primarySubpath: String = "",
        secondaryDriveID: UUID,
        secondarySubpath: String = "",
        direction: DriveBackupDirection = .mirror,
        autoMountBeforeSync: Bool = true,
        autoUnmountAfterSync: Bool = true,
        dryRunBeforeWrite: Bool = false,
        requireSecondarySentinel: Bool = false,
        maxDeleteCountThreshold: Int = 50,
        maxDeletePercentThreshold: Double = 5.0,
        triggerJellyfinScan: Bool = false,
        runJellyfinValidation: Bool = false,
        postSyncCommand: String = "",
        customExclusions: [String] = []
    ) {
        self.id = id
        self.name = name
        self.primaryDriveID = primaryDriveID
        self.primarySubpath = primarySubpath
        self.secondaryDriveID = secondaryDriveID
        self.secondarySubpath = secondarySubpath
        self.direction = direction
        self.autoMountBeforeSync = autoMountBeforeSync
        self.autoUnmountAfterSync = autoUnmountAfterSync
        self.dryRunBeforeWrite = dryRunBeforeWrite
        self.requireSecondarySentinel = requireSecondarySentinel
        self.maxDeleteCountThreshold = maxDeleteCountThreshold
        self.maxDeletePercentThreshold = maxDeletePercentThreshold
        self.triggerJellyfinScan = triggerJellyfinScan
        self.runJellyfinValidation = runJellyfinValidation
        self.postSyncCommand = postSyncCommand
        self.customExclusions = customExclusions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.primaryDriveID = try c.decode(UUID.self, forKey: .primaryDriveID)
        self.primarySubpath = try c.decodeIfPresent(String.self, forKey: .primarySubpath) ?? ""
        self.secondaryDriveID = try c.decode(UUID.self, forKey: .secondaryDriveID)
        self.secondarySubpath = try c.decodeIfPresent(String.self, forKey: .secondarySubpath) ?? ""
        self.direction = try c.decodeIfPresent(DriveBackupDirection.self, forKey: .direction) ?? .mirror
        self.autoMountBeforeSync = try c.decodeIfPresent(Bool.self, forKey: .autoMountBeforeSync) ?? true
        self.autoUnmountAfterSync = try c.decodeIfPresent(Bool.self, forKey: .autoUnmountAfterSync) ?? true
        self.dryRunBeforeWrite = try c.decodeIfPresent(Bool.self, forKey: .dryRunBeforeWrite) ?? false
        self.requireSecondarySentinel = try c.decodeIfPresent(Bool.self, forKey: .requireSecondarySentinel) ?? false
        self.maxDeleteCountThreshold = try c.decodeIfPresent(Int.self, forKey: .maxDeleteCountThreshold) ?? 50
        self.maxDeletePercentThreshold = try c.decodeIfPresent(Double.self, forKey: .maxDeletePercentThreshold) ?? 5.0
        self.triggerJellyfinScan = try c.decodeIfPresent(Bool.self, forKey: .triggerJellyfinScan) ?? false
        self.runJellyfinValidation = try c.decodeIfPresent(Bool.self, forKey: .runJellyfinValidation) ?? false
        self.postSyncCommand = try c.decodeIfPresent(String.self, forKey: .postSyncCommand) ?? ""
        self.customExclusions = try c.decodeIfPresent([String].self, forKey: .customExclusions) ?? []
    }
}

public enum DriveSyncOutcome: String, Codable, Sendable {
    case success = "Success"
    case aborted = "Aborted"
    case failed = "Failed"
    case cancelled = "Cancelled"
}

public struct DriveSyncRunLog: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var profileID: UUID
    public var profileName: String
    public var timestamp: Date
    public var outcome: DriveSyncOutcome
    public var isDryRun: Bool
    public var durationSeconds: Double
    public var filesCopied: Int
    public var filesUpdated: Int
    public var filesDeleted: Int
    public var bytesTransferred: Int64
    public var skippedOrErrorPaths: [String]
    public var summaryMessage: String

    public init(
        id: UUID = UUID(),
        profileID: UUID,
        profileName: String,
        timestamp: Date = Date(),
        outcome: DriveSyncOutcome,
        isDryRun: Bool = false,
        durationSeconds: Double,
        filesCopied: Int = 0,
        filesUpdated: Int = 0,
        filesDeleted: Int = 0,
        bytesTransferred: Int64 = 0,
        skippedOrErrorPaths: [String] = [],
        summaryMessage: String = ""
    ) {
        self.id = id
        self.profileID = profileID
        self.profileName = profileName
        self.timestamp = timestamp
        self.outcome = outcome
        self.isDryRun = isDryRun
        self.durationSeconds = durationSeconds
        self.filesCopied = filesCopied
        self.filesUpdated = filesUpdated
        self.filesDeleted = filesDeleted
        self.bytesTransferred = bytesTransferred
        self.skippedOrErrorPaths = skippedOrErrorPaths
        self.summaryMessage = summaryMessage
    }
}

public struct MassDeleteWarning: Sendable {
    public let pendingDeleteCount: Int
    public let totalTargetFileCount: Int
    public let deletePercentage: Double
    public let samplePaths: [String]
    public let thresholdCount: Int
    public let thresholdPercent: Double

    public init(
        pendingDeleteCount: Int,
        totalTargetFileCount: Int,
        deletePercentage: Double,
        samplePaths: [String],
        thresholdCount: Int,
        thresholdPercent: Double
    ) {
        self.pendingDeleteCount = pendingDeleteCount
        self.totalTargetFileCount = totalTargetFileCount
        self.deletePercentage = deletePercentage
        self.samplePaths = samplePaths
        self.thresholdCount = thresholdCount
        self.thresholdPercent = thresholdPercent
    }
}

public struct DriveSyncProgress: Sendable {
    public let phase: String
    public let currentPath: String
    public let completedFiles: Int
    public let totalFiles: Int
    public let bytesTransferred: Int64
    public let bytesPerSecond: Double

    public init(
        phase: String,
        currentPath: String,
        completedFiles: Int,
        totalFiles: Int,
        bytesTransferred: Int64,
        bytesPerSecond: Double
    ) {
        self.phase = phase
        self.currentPath = currentPath
        self.completedFiles = completedFiles
        self.totalFiles = totalFiles
        self.bytesTransferred = bytesTransferred
        self.bytesPerSecond = bytesPerSecond
    }
}

public struct PersistedExternalDrives: Codable, Sendable {
    public var drives: [RegisteredDrive]
    public var profiles: [DriveSyncProfile]
    public var runHistory: [DriveSyncRunLog]
    public var jellyfinConfig: JellyfinConfiguration

    public init(
        drives: [RegisteredDrive] = [],
        profiles: [DriveSyncProfile] = [],
        runHistory: [DriveSyncRunLog] = [],
        jellyfinConfig: JellyfinConfiguration = JellyfinConfiguration()
    ) {
        self.drives = drives
        self.profiles = profiles
        self.runHistory = runHistory
        self.jellyfinConfig = jellyfinConfig
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.drives = try c.decodeIfPresent([RegisteredDrive].self, forKey: .drives) ?? []
        self.profiles = try c.decodeIfPresent([DriveSyncProfile].self, forKey: .profiles) ?? []
        self.runHistory = try c.decodeIfPresent([DriveSyncRunLog].self, forKey: .runHistory) ?? []
        self.jellyfinConfig = try c.decodeIfPresent(JellyfinConfiguration.self, forKey: .jellyfinConfig) ?? JellyfinConfiguration()
    }
}

public struct ExternalDriveStore: Sendable {
    private let fileURL: URL
    private let legacyFileURL: URL?

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
            self.legacyFileURL = nil
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.fileURL = appSupport
                .appendingPathComponent("MediaManager", isDirectory: true)
                .appendingPathComponent("external-drives.json")
            self.legacyFileURL = appSupport
                .appendingPathComponent("PureMerge", isDirectory: true)
                .appendingPathComponent("external-drives.json")
        }
    }

    public func load() -> PersistedExternalDrives {
        migrateLegacyFileIfNeeded()
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(PersistedExternalDrives.self, from: data) else {
            return PersistedExternalDrives()
        }
        return decoded
    }

    private func migrateLegacyFileIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: fileURL.path),
              let legacyFileURL,
              fm.fileExists(atPath: legacyFileURL.path) else { return }
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.copyItem(at: legacyFileURL, to: fileURL)
    }

    public func save(_ state: PersistedExternalDrives) throws {
        let dir = fileURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: fileURL, options: .atomic)
    }

    public func appendRunLog(_ log: DriveSyncRunLog, maxEntries: Int = 200) throws {
        var state = load()
        state.runHistory.insert(log, at: 0)
        if state.runHistory.count > maxEntries {
            state.runHistory = Array(state.runHistory.prefix(maxEntries))
        }
        try save(state)
    }
}
