import Foundation

/// Stores Jellyfin and AI provider API keys in a local owner-readable (`0600`) JSON file
/// (`~/Library/Application Support/MediaManager/api-keys.json`) so ad-hoc / local rebuilds
/// never trigger macOS Keychain permission dialogs that stall unattended transfers.
public struct LocalAPIKeyStore: Sendable {
    public struct Payload: Codable, Equatable, Sendable {
        public var jellyfinAPIKey: String
        public var aiKeys: [String: String]

        public init(jellyfinAPIKey: String = "", aiKeys: [String: String] = [:]) {
            self.jellyfinAPIKey = jellyfinAPIKey
            self.aiKeys = aiKeys
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.jellyfinAPIKey = try c.decodeIfPresent(String.self, forKey: .jellyfinAPIKey) ?? ""
            self.aiKeys = try c.decodeIfPresent([String: String].self, forKey: .aiKeys) ?? [:]
        }
    }

    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.fileURL = appSupport
                .appendingPathComponent("MediaManager", isDirectory: true)
                .appendingPathComponent("api-keys.json")
        }
    }

    public func loadPayload() -> Payload {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(Payload.self, from: data) else {
            return Payload()
        }
        return decoded
    }

    public func savePayload(_ payload: Payload) throws {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        try data.write(to: fileURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    public func loadJellyfinAPIKey() -> String {
        loadPayload().jellyfinAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func saveJellyfinAPIKey(_ key: String) throws {
        var payload = loadPayload()
        payload.jellyfinAPIKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try savePayload(payload)
    }

    public func loadAIAPIKey(for provider: AIProviderKind) -> String {
        (loadPayload().aiKeys[provider.rawValue] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func saveAIAPIKey(_ key: String, for provider: AIProviderKind) throws {
        var payload = loadPayload()
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            payload.aiKeys.removeValue(forKey: provider.rawValue)
        } else {
            payload.aiKeys[provider.rawValue] = trimmed
        }
        try savePayload(payload)
    }
}
