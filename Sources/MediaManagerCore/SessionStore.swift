import Foundation

public struct PersistedWorkspace: Codable, Sendable {
    public var sessions: [CompareSession]
    public var globalRules: [ExclusionRule]
    public var theme: MediaManagerTheme
    public var aiConfig: AIConfiguration

    public init(
        sessions: [CompareSession] = [],
        globalRules: [ExclusionRule] = ExclusionRule.defaultGlobalRules,
        theme: MediaManagerTheme = .default,
        aiConfig: AIConfiguration = AIConfiguration()
    ) {
        self.sessions = sessions
        self.globalRules = globalRules
        self.theme = theme
        self.aiConfig = aiConfig
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessions = try c.decodeIfPresent([CompareSession].self, forKey: .sessions) ?? []
        self.globalRules = try c.decodeIfPresent([ExclusionRule].self, forKey: .globalRules) ?? ExclusionRule.defaultGlobalRules
        self.theme = try c.decodeIfPresent(MediaManagerTheme.self, forKey: .theme) ?? .default
        self.aiConfig = try c.decodeIfPresent(AIConfiguration.self, forKey: .aiConfig) ?? AIConfiguration()
    }
}

public struct SessionStore: Sendable {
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
                .appendingPathComponent("workspace.json")
            self.legacyFileURL = appSupport
                .appendingPathComponent("PureMerge", isDirectory: true)
                .appendingPathComponent("workspace.json")
        }
    }

    public func load() -> PersistedWorkspace {
        migrateLegacyFileIfNeeded()
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(PersistedWorkspace.self, from: data) else {
            return PersistedWorkspace()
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

    public func save(_ workspace: PersistedWorkspace) throws {
        let dir = fileURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(workspace)
        try data.write(to: fileURL, options: .atomic)
    }
}
