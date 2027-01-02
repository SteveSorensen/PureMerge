import Foundation

// MARK: - Conditional Availability Gate

/// Surfaces the Media Migration module only when the user actually has
/// External Drives + Google Drive (`rclone` drive remote) + Jellyfin installed.
public struct MediaMigrationAvailability: Equatable, Sendable {
    public let hasExternalDrives: Bool
    public let hasGoogleDriveRclone: Bool
    public let hasJellyfin: Bool

    public var isAvailable: Bool {
        hasExternalDrives && hasGoogleDriveRclone && hasJellyfin
    }

    public init(hasExternalDrives: Bool, hasGoogleDriveRclone: Bool, hasJellyfin: Bool) {
        self.hasExternalDrives = hasExternalDrives
        self.hasGoogleDriveRclone = hasGoogleDriveRclone
        self.hasJellyfin = hasJellyfin
    }

    /// Fast, non-blocking check (never touches `/Volumes/`, never spawns `rclone`, never wakes external disks).
    public static func detect(registeredDriveCount: Int) -> MediaMigrationAvailability {
        let fm = FileManager.default
        let hasDrives = registeredDriveCount > 0
        let hasGDrive = Self.hasRcloneDriveRemote(fm: fm)
        let hasJF = JellyfinService().detectLocalInstallation().installed
        return MediaMigrationAvailability(
            hasExternalDrives: hasDrives,
            hasGoogleDriveRclone: hasGDrive,
            hasJellyfin: hasJF
        )
    }

    private static func hasRcloneDriveRemote(fm: FileManager) -> Bool {
        let configPath = fm.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/rclone/rclone.conf").path
        guard let raw = try? String(contentsOfFile: configPath, encoding: .utf8) else { return false }
        return raw.range(of: #"type\s*=\s*drive\b"#, options: .regularExpression) != nil
    }
}

// MARK: - Migration Configuration & State

public struct MediaMigrationConfig: Codable, Hashable, Sendable {
    public var sourceDirectory: String
    public var migratedHoldDirectory: String
    public var rcloneRemoteDest: String
    public var jellyfinMountDVDPath: String
    public var jellyfinDataDirectory: String
    public var transcodeEnabled: Bool
    public var transcodeMinSizeGB: Double
    public var hevcQuality: Int
    public var bwLimitKBps: Int
    public var dailyQuotaCapGB: Double
    public var rcloneChunkSizeMB: Int
    public var blackoutEnabled: Bool
    public var blackoutStartHour: Int
    public var blackoutEndHour: Int
    public var autoTriggerJellyfinScan: Bool
    /// Interval in minutes for automatic `networkQuality` checks (`0` = Off / manual only).
    public var networkCheckIntervalMinutes: Int

    public init(
        sourceDirectory: String = "/Volumes/Media 2/DVD",
        migratedHoldDirectory: String = "/Volumes/Media 2/Migrated",
        rcloneRemoteDest: String = "gdrive:Jellyfin/DVD",
        jellyfinMountDVDPath: String = NSHomeDirectory() + "/Mounts/Jellyfin/DVD",
        jellyfinDataDirectory: String = NSHomeDirectory() + "/Library/Application Support/jellyfin/data",
        transcodeEnabled: Bool = true,
        transcodeMinSizeGB: Double = 3.0,
        hevcQuality: Int = 70,
        bwLimitKBps: Int = 0,
        dailyQuotaCapGB: Double = 680.0,
        rcloneChunkSizeMB: Int = 16,
        blackoutEnabled: Bool = true,
        blackoutStartHour: Int = 16,
        blackoutEndHour: Int = 22,
        autoTriggerJellyfinScan: Bool = true,
        networkCheckIntervalMinutes: Int = 30
    ) {
        self.sourceDirectory = sourceDirectory
        self.migratedHoldDirectory = migratedHoldDirectory
        self.rcloneRemoteDest = rcloneRemoteDest
        self.jellyfinMountDVDPath = jellyfinMountDVDPath
        self.jellyfinDataDirectory = jellyfinDataDirectory
        self.transcodeEnabled = transcodeEnabled
        self.transcodeMinSizeGB = transcodeMinSizeGB
        self.hevcQuality = hevcQuality
        self.bwLimitKBps = bwLimitKBps
        self.dailyQuotaCapGB = dailyQuotaCapGB
        self.rcloneChunkSizeMB = rcloneChunkSizeMB
        self.blackoutEnabled = blackoutEnabled
        self.blackoutStartHour = blackoutStartHour
        self.blackoutEndHour = blackoutEndHour
        self.autoTriggerJellyfinScan = autoTriggerJellyfinScan
        self.networkCheckIntervalMinutes = networkCheckIntervalMinutes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = MediaMigrationConfig()
        self.sourceDirectory = try c.decodeIfPresent(String.self, forKey: .sourceDirectory) ?? defaults.sourceDirectory
        self.migratedHoldDirectory = try c.decodeIfPresent(String.self, forKey: .migratedHoldDirectory) ?? defaults.migratedHoldDirectory
        self.rcloneRemoteDest = try c.decodeIfPresent(String.self, forKey: .rcloneRemoteDest) ?? defaults.rcloneRemoteDest
        self.jellyfinMountDVDPath = try c.decodeIfPresent(String.self, forKey: .jellyfinMountDVDPath) ?? defaults.jellyfinMountDVDPath
        self.jellyfinDataDirectory = try c.decodeIfPresent(String.self, forKey: .jellyfinDataDirectory) ?? defaults.jellyfinDataDirectory
        self.transcodeEnabled = try c.decodeIfPresent(Bool.self, forKey: .transcodeEnabled) ?? defaults.transcodeEnabled
        self.transcodeMinSizeGB = try c.decodeIfPresent(Double.self, forKey: .transcodeMinSizeGB) ?? defaults.transcodeMinSizeGB
        self.hevcQuality = try c.decodeIfPresent(Int.self, forKey: .hevcQuality) ?? defaults.hevcQuality
        self.bwLimitKBps = try c.decodeIfPresent(Int.self, forKey: .bwLimitKBps) ?? defaults.bwLimitKBps
        self.dailyQuotaCapGB = try c.decodeIfPresent(Double.self, forKey: .dailyQuotaCapGB) ?? defaults.dailyQuotaCapGB
        self.rcloneChunkSizeMB = try c.decodeIfPresent(Int.self, forKey: .rcloneChunkSizeMB) ?? defaults.rcloneChunkSizeMB
        self.blackoutEnabled = try c.decodeIfPresent(Bool.self, forKey: .blackoutEnabled) ?? defaults.blackoutEnabled
        self.blackoutStartHour = try c.decodeIfPresent(Int.self, forKey: .blackoutStartHour) ?? defaults.blackoutStartHour
        self.blackoutEndHour = try c.decodeIfPresent(Int.self, forKey: .blackoutEndHour) ?? defaults.blackoutEndHour
        self.autoTriggerJellyfinScan = try c.decodeIfPresent(Bool.self, forKey: .autoTriggerJellyfinScan) ?? defaults.autoTriggerJellyfinScan
        self.networkCheckIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .networkCheckIntervalMinutes) ?? defaults.networkCheckIntervalMinutes
    }

    /// Returns true if `date` falls inside the configured no-run blackout window.
    /// Supports both daytime windows (e.g. 16..22) and overnight windows (e.g. 22..6).
    public func isInBlackoutWindow(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard blackoutEnabled else { return false }
        let start = ((blackoutStartHour % 24) + 24) % 24
        let end = ((blackoutEndHour % 24) + 24) % 24
        guard start != end else { return false }
        let hour = calendar.component(.hour, from: date)
        if start < end {
            return hour >= start && hour < end
        } else {
            return hour >= start || hour < end
        }
    }

    public func nextWindowOpenDate(from date: Date = Date(), calendar: Calendar = .current) -> Date? {
        guard isInBlackoutWindow(at: date, calendar: calendar) else { return nil }
        let end = ((blackoutEndHour % 24) + 24) % 24
        var comps = calendar.dateComponents([.year, .month, .day], from: date)
        comps.hour = end
        comps.minute = 0
        comps.second = 0
        guard let candidate = calendar.date(from: comps) else { return nil }
        if candidate > date { return candidate }
        return calendar.date(byAdding: .day, value: 1, to: candidate)
    }

    public var transcodeThresholdBytes: Int64 {
        Int64(max(0, transcodeMinSizeGB) * 1_000_000_000.0)
    }

    public var dailyQuotaCapBytes: Int64 {
        Int64(max(1, dailyQuotaCapGB) * 1_000_000_000.0)
    }
}

public enum MediaMigrationStage: String, Codable, Hashable, Sendable {
    case pending = "Pending"
    case transcoding = "Transcoding"
    case exportingMetadata = "Exporting NFO"
    case uploading = "Uploading"
    case verifying = "Verifying"
    case updatingCollections = "Updating Collection"
    case completed = "Completed"
    case failed = "Failed"
    case skipped = "Skipped"

    public var isActive: Bool {
        switch self {
        case .transcoding, .exportingMetadata, .uploading, .verifying, .updatingCollections:
            return true
        default:
            return false
        }
    }
}

public struct MediaMigrationItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String { filename }
    public let filename: String
    public let sourcePath: String
    public var originalSizeBytes: Int64
    public var autoTranscode: Bool
    public var transcodeOverride: Bool?
    public var stage: MediaMigrationStage
    public var transcodedSizeBytes: Int64?
    public var remoteFilename: String?
    public var errorMessage: String?
    public var completedAt: Date?
    public var durationSeconds: Double?

    public var effectiveTranscode: Bool {
        transcodeOverride ?? autoTranscode
    }

    public var bytesSaved: Int64 {
        guard let transcoded = transcodedSizeBytes, transcoded > 0, transcoded < originalSizeBytes else {
            return 0
        }
        return originalSizeBytes - transcoded
    }

    public var savingsPercent: Double {
        guard originalSizeBytes > 0, bytesSaved > 0 else { return 0 }
        return (Double(bytesSaved) / Double(originalSizeBytes)) * 100.0
    }

    public init(
        filename: String,
        sourcePath: String,
        originalSizeBytes: Int64,
        autoTranscode: Bool,
        transcodeOverride: Bool? = nil,
        stage: MediaMigrationStage = .pending,
        transcodedSizeBytes: Int64? = nil,
        remoteFilename: String? = nil,
        errorMessage: String? = nil,
        completedAt: Date? = nil,
        durationSeconds: Double? = nil
    ) {
        self.filename = filename
        self.sourcePath = sourcePath
        self.originalSizeBytes = originalSizeBytes
        self.autoTranscode = autoTranscode
        self.transcodeOverride = transcodeOverride
        self.stage = stage
        self.transcodedSizeBytes = transcodedSizeBytes
        self.remoteFilename = remoteFilename
        self.errorMessage = errorMessage
        self.completedAt = completedAt
        self.durationSeconds = durationSeconds
    }
}

public struct UploadLedgerEntry: Codable, Hashable, Sendable {
    public let timestamp: Date
    public let bytes: Int64

    public init(timestamp: Date, bytes: Int64) {
        self.timestamp = timestamp
        self.bytes = bytes
    }
}

public struct MediaMigrationState: Codable, Sendable {
    public static let rollingQuotaWindowSeconds: TimeInterval = 24 * 60 * 60

    public var config: MediaMigrationConfig
    public var items: [MediaMigrationItem]
    public var dailyUploadedBytes: [String: Int64]
    public var recentUploads: [UploadLedgerEntry]
    public var lastUpdated: Date

    public init(
        config: MediaMigrationConfig = MediaMigrationConfig(),
        items: [MediaMigrationItem] = [],
        dailyUploadedBytes: [String: Int64] = [:],
        recentUploads: [UploadLedgerEntry] = [],
        lastUpdated: Date = Date()
    ) {
        self.config = config
        self.items = items
        self.dailyUploadedBytes = dailyUploadedBytes
        self.recentUploads = recentUploads
        self.lastUpdated = lastUpdated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.config = try c.decodeIfPresent(MediaMigrationConfig.self, forKey: .config) ?? MediaMigrationConfig()
        self.items = try c.decodeIfPresent([MediaMigrationItem].self, forKey: .items) ?? []
        self.dailyUploadedBytes = try c.decodeIfPresent([String: Int64].self, forKey: .dailyUploadedBytes) ?? [:]
        self.recentUploads = try c.decodeIfPresent([UploadLedgerEntry].self, forKey: .recentUploads) ?? []
        self.lastUpdated = try c.decodeIfPresent(Date.self, forKey: .lastUpdated) ?? Date()
    }

    public static func dayKey(for date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }

    public func uploadedBytesToday(at date: Date = Date()) -> Int64 {
        dailyUploadedBytes[Self.dayKey(for: date)] ?? 0
    }

    /// Records a completed upload into both the rolling 24-hour ledger and the calendar-day history map.
    public mutating func recordUpload(bytes: Int64, at date: Date = Date()) {
        guard bytes > 0 else { return }
        let key = Self.dayKey(for: date)
        dailyUploadedBytes[key, default: 0] += bytes
        recentUploads.append(UploadLedgerEntry(timestamp: date, bytes: bytes))
        // Keep ledger compact (retain 48 hours of entries)
        let cutoff = date.addingTimeInterval(-(Self.rollingQuotaWindowSeconds * 2))
        recentUploads.removeAll { $0.timestamp < cutoff }
    }

    /// Rolling 24-hour upload total, respecting Google Drive's 24-hour quota window.
    /// Takes `max` with today's calendar bucket so pre-upgrade uploads from earlier today are never undercounted.
    public func uploadedBytesLast24Hours(at date: Date = Date()) -> Int64 {
        let cutoff = date.addingTimeInterval(-Self.rollingQuotaWindowSeconds)
        let rollingSum = recentUploads
            .filter { $0.timestamp > cutoff && $0.timestamp <= date }
            .reduce(Int64(0)) { $0 + $1.bytes }
        return max(rollingSum, uploadedBytesToday(at: date))
    }

    /// Estimates when enough bytes will age out of the rolling 24-hour window to drop below `capBytes`.
    public func nextQuotaAvailabilityDate(
        capBytes: Int64,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) -> Date? {
        let currentUsage = uploadedBytesLast24Hours(at: date)
        guard currentUsage >= capBytes else { return nil }

        let cutoff = date.addingTimeInterval(-Self.rollingQuotaWindowSeconds)
        let activeEntries = recentUploads
            .filter { $0.timestamp > cutoff && $0.timestamp <= date }
            .sorted { $0.timestamp < $1.timestamp }

        let rollingSum = activeEntries.reduce(Int64(0)) { $0 + $1.bytes }
        if rollingSum >= capBytes {
            var remaining = rollingSum
            for entry in activeEntries {
                remaining -= entry.bytes
                if remaining < capBytes {
                    return entry.timestamp.addingTimeInterval(Self.rollingQuotaWindowSeconds)
                }
            }
            if let last = activeEntries.last {
                return last.timestamp.addingTimeInterval(Self.rollingQuotaWindowSeconds)
            }
        }

        // Legacy fallback if cap was reached purely via pre-upgrade calendar-day totals
        return calendar.nextDate(
            after: date,
            matching: DateComponents(hour: 0, minute: 0, second: 0),
            matchingPolicy: .nextTime
        )
    }
}

// MARK: - Persistence Store

public struct MediaMigrationStore: Sendable {
    public let fileURL: URL
    private let legacyFileURL: URL?

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
            self.legacyFileURL = nil
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.fileURL = appSupport
                .appendingPathComponent("MediaManager", isDirectory: true)
                .appendingPathComponent("media-migration.json")
            self.legacyFileURL = appSupport
                .appendingPathComponent("PureMerge", isDirectory: true)
                .appendingPathComponent("media-migration.json")
        }
    }

    public func load() -> MediaMigrationState {
        migrateLegacyFileIfNeeded()
        guard let data = try? Data(contentsOf: fileURL) else {
            return MediaMigrationState()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(MediaMigrationState.self, from: data)) ?? MediaMigrationState()
    }

    private func migrateLegacyFileIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: fileURL.path),
              let legacyFileURL,
              fm.fileExists(atPath: legacyFileURL.path) else { return }
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.copyItem(at: legacyFileURL, to: fileURL)
    }

    public func save(_ state: MediaMigrationState) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(state)
        try data.write(to: fileURL, options: .atomic)
    }
}
