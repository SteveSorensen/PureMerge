import Foundation
import Security

public struct JellyfinConfiguration: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var serverURL: String
    public var mediaSubpath: String

    public init(
        isEnabled: Bool = true,
        serverURL: String = "http://localhost:8096",
        mediaSubpath: String = ""
    ) {
        self.isEnabled = isEnabled
        self.serverURL = serverURL
        self.mediaSubpath = mediaSubpath
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.serverURL = try c.decodeIfPresent(String.self, forKey: .serverURL) ?? "http://localhost:8096"
        self.mediaSubpath = try c.decodeIfPresent(String.self, forKey: .mediaSubpath) ?? ""
    }
}

public struct JellyfinKeychainStore: Sendable {
    private let service = "com.stevesorensen.MediaManager.jellyfin"
    private let legacyService = "com.stevesorensen.PureMerge.jellyfin"
    private let account = "api-token"

    public init() {}

    public func saveAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard !trimmed.isEmpty else { return }

        var addQuery = query
        addQuery[kSecValueData as String] = Data(trimmed.utf8)
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw JellyfinError.keychainError(status)
        }
    }

    public func loadAPIKey() -> String {
        if let current = readKey(forService: service), !current.isEmpty {
            return current
        }
        if let legacy = readKey(forService: legacyService), !legacy.isEmpty {
            try? saveAPIKey(legacy)
            return legacy
        }
        return ""
    }

    private func readKey(forService serviceName: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return str
    }
}

public enum JellyfinError: LocalizedError, Sendable {
    case invalidURL(String)
    case missingAPIKey
    case httpError(Int, String)
    case keychainError(OSStatus)
    case localControlFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw): return "Invalid Jellyfin server URL: \(raw)"
        case .missingAPIKey: return "Add your Jellyfin API Key in Settings → Integrations."
        case .httpError(let code, let body): return "Jellyfin returned HTTP \(code): \(body)"
        case .keychainError(let status): return "Keychain error (\(status))."
        case .localControlFailed(let msg): return msg
        }
    }
}

public struct JellyfinServerStatus: Sendable {
    public let isInstalledLocally: Bool
    public let installMethod: String?
    public let isOnline: Bool
    public let serverName: String?
    public let version: String?

    public init(
        isInstalledLocally: Bool,
        installMethod: String?,
        isOnline: Bool,
        serverName: String? = nil,
        version: String? = nil
    ) {
        self.isInstalledLocally = isInstalledLocally
        self.installMethod = installMethod
        self.isOnline = isOnline
        self.serverName = serverName
        self.version = version
    }
}

public struct JellyfinMovieItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let path: String?
    public let productionYear: Int?

    public init(id: String, name: String, path: String?, productionYear: Int? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.productionYear = productionYear
    }
}

public struct JellyfinBoxSet: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let childIDs: Set<String>

    public init(id: String, name: String, childIDs: Set<String> = []) {
        self.id = id
        self.name = name
        self.childIDs = childIDs
    }
}

public struct JellyfinVirtualFolder: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let locations: [String]
    public let collectionType: String?

    public init(name: String, locations: [String], collectionType: String? = nil) {
        self.name = name
        self.locations = locations
        self.collectionType = collectionType
    }
}

public struct JellyfinValidationReport: Sendable {
    public let diskCount: Int
    public let indexedCount: Int
    public let missingFromJellyfin: [String]
    public let orphanedInJellyfin: [String]
    public let checkedAt: Date

    public var isInSync: Bool {
        missingFromJellyfin.isEmpty && orphanedInJellyfin.isEmpty
    }

    public init(
        diskCount: Int,
        indexedCount: Int,
        missingFromJellyfin: [String],
        orphanedInJellyfin: [String],
        checkedAt: Date = Date()
    ) {
        self.diskCount = diskCount
        self.indexedCount = indexedCount
        self.missingFromJellyfin = missingFromJellyfin
        self.orphanedInJellyfin = orphanedInJellyfin
        self.checkedAt = checkedAt
    }
}

public struct JellyfinCollectionSuggestion: Identifiable, Hashable, Sendable {
    public var id: String { name.lowercased() }
    public let name: String
    public let movieIDs: [String]
    public let movieTitles: [String]
    public let existingBoxSetID: String?
    public let missingMovieIDs: [String]

    public var isNewCollection: Bool { existingBoxSetID == nil }

    public init(
        name: String,
        movieIDs: [String],
        movieTitles: [String],
        existingBoxSetID: String?,
        missingMovieIDs: [String]
    ) {
        self.name = name
        self.movieIDs = movieIDs
        self.movieTitles = movieTitles
        self.existingBoxSetID = existingBoxSetID
        self.missingMovieIDs = missingMovieIDs
    }
}

public struct JellyfinService: Sendable {
    public static let supportedVideoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "wmv", "ts", "webm"
    ]

    public init() {}

    /// Pure local filesystem check (never spins up external drives).
    public func detectLocalInstallation() -> (installed: Bool, method: String?) {
        let fm = FileManager.default
        if fm.fileExists(atPath: "/Applications/Jellyfin.app") {
            return (true, "Jellyfin.app")
        }
        let home = NSHomeDirectory()
        if fm.fileExists(atPath: "\(home)/Applications/Jellyfin.app") {
            return (true, "Jellyfin.app")
        }
        if fm.isExecutableFile(atPath: "/opt/homebrew/bin/jellyfin") || fm.isExecutableFile(atPath: "/usr/local/bin/jellyfin") {
            return (true, "Homebrew")
        }
        if fm.fileExists(atPath: "\(home)/Library/Application Support/jellyfin") {
            return (true, "Local Install")
        }
        return (false, nil)
    }

    public func checkServerStatus(serverURL: String) async -> JellyfinServerStatus {
        let local = detectLocalInstallation()
        let base = normalizedBaseURL(serverURL)
        guard let url = URL(string: "\(base)/System/Info/Public") else {
            return JellyfinServerStatus(isInstalledLocally: local.installed, installMethod: local.method, isOnline: false)
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 3.0)
        req.timeoutInterval = 3.0
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return JellyfinServerStatus(isInstalledLocally: local.installed, installMethod: local.method, isOnline: false)
            }
            struct PublicInfo: Decodable {
                let ServerName: String?
                let Version: String?
            }
            let info = try? JSONDecoder().decode(PublicInfo.self, from: data)
            return JellyfinServerStatus(
                isInstalledLocally: local.installed,
                installMethod: local.method,
                isOnline: true,
                serverName: info?.ServerName,
                version: info?.Version
            )
        } catch {
            return JellyfinServerStatus(isInstalledLocally: local.installed, installMethod: local.method, isOnline: false)
        }
    }

    public func startLocalJellyfin() async throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: "/Applications/Jellyfin.app") || fm.fileExists(atPath: "\(NSHomeDirectory())/Applications/Jellyfin.app") {
            _ = try await runShell("/usr/bin/open", arguments: ["-a", "Jellyfin"])
            return
        }
        if fm.isExecutableFile(atPath: "/opt/homebrew/bin/brew") {
            _ = try await runShell("/opt/homebrew/bin/brew", arguments: ["services", "start", "jellyfin"])
            return
        }
        throw JellyfinError.localControlFailed("Could not find Jellyfin.app or Homebrew jellyfin service to start.")
    }

    public func stopLocalJellyfin() async throws {
        // 1. Gracefully quit Jellyfin.app if running
        _ = try? await runShell("/usr/bin/osascript", arguments: ["-e", "tell application \"Jellyfin\" to quit"])
        // 2. Also send SIGTERM to any user-owned jellyfin process (covers Homebrew / CLI server)
        _ = try? await runShell("/usr/bin/pkill", arguments: ["-TERM", "-f", "jellyfin"])
        try? await Task.sleep(for: .milliseconds(700))
    }

    public func fetchVirtualFolders(serverURL: String, apiKey: String) async throws -> [JellyfinVirtualFolder] {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw JellyfinError.missingAPIKey }
        let base = normalizedBaseURL(serverURL)
        guard let url = URL(string: "\(base)/Library/VirtualFolders") else {
            throw JellyfinError.invalidURL(serverURL)
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        req.setValue("MediaBrowser Token=\"\(cleanKey)\"", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw JellyfinError.httpError(http.statusCode, body)
        }

        struct RawVF: Decodable {
            let Name: String
            let Locations: [String]?
            let CollectionType: String?
        }
        let decoded = try JSONDecoder().decode([RawVF].self, from: data)
        return decoded.map {
            JellyfinVirtualFolder(name: $0.Name, locations: $0.Locations ?? [], collectionType: $0.CollectionType)
        }
    }

    /// Pure matching helper: finds any Jellyfin libraries whose configured locations equal or overlap `localPath`.
    public static func findLibrariesUsingPath(
        _ localPath: String,
        in folders: [JellyfinVirtualFolder]
    ) -> [(library: JellyfinVirtualFolder, matchedLocation: String)] {
        let normalizedTarget = URL(fileURLWithPath: localPath).standardizedFileURL.path
        let targetPrefix = normalizedTarget.hasSuffix("/") ? normalizedTarget : "\(normalizedTarget)/"
        var matches: [(JellyfinVirtualFolder, String)] = []
        for folder in folders {
            for loc in folder.locations {
                let normLoc = URL(fileURLWithPath: loc).standardizedFileURL.path
                let locPrefix = normLoc.hasSuffix("/") ? normLoc : "\(normLoc)/"
                if normLoc == normalizedTarget || normLoc.hasPrefix(targetPrefix) || normalizedTarget.hasPrefix(locPrefix) {
                    matches.append((folder, loc))
                    break
                }
            }
        }
        return matches
    }

    /// Updates a Jellyfin library location by adding `newPath`, removing `oldPath`, and triggering a library refresh.
    public func updateLibraryPath(
        serverURL: String,
        apiKey: String,
        libraryName: String,
        oldPath: String,
        newPath: String
    ) async throws {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw JellyfinError.missingAPIKey }
        let base = normalizedBaseURL(serverURL)

        // 1. Add the new path first so Jellyfin never ends up with an empty library
        guard let addURL = URL(string: "\(base)/Library/VirtualFolders/Paths?refreshLibrary=false") else {
            throw JellyfinError.invalidURL(base)
        }
        var addReq = URLRequest(url: addURL)
        addReq.httpMethod = "POST"
        addReq.setValue("MediaBrowser Token=\"\(cleanKey)\"", forHTTPHeaderField: "Authorization")
        addReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        addReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "Name": libraryName,
            "Path": newPath
        ])
        let (addData, addResp) = try await URLSession.shared.data(for: addReq)
        if let http = addResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: addData, encoding: .utf8) ?? ""
            throw JellyfinError.httpError(http.statusCode, body)
        }

        // 2. Remove the old path
        var comps = URLComponents(string: "\(base)/Library/VirtualFolders/Paths")
        comps?.queryItems = [
            URLQueryItem(name: "name", value: libraryName),
            URLQueryItem(name: "path", value: oldPath),
            URLQueryItem(name: "refreshLibrary", value: "true")
        ]
        if let delURL = comps?.url {
            var delReq = URLRequest(url: delURL)
            delReq.httpMethod = "DELETE"
            delReq.setValue("MediaBrowser Token=\"\(cleanKey)\"", forHTTPHeaderField: "Authorization")
            let (delData, delResp) = try await URLSession.shared.data(for: delReq)
            if let http = delResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let body = String(data: delData, encoding: .utf8) ?? ""
                throw JellyfinError.httpError(http.statusCode, body)
            }
        }
    }

    public func triggerLibraryScan(serverURL: String, apiKey: String) async throws {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw JellyfinError.missingAPIKey }
        let base = normalizedBaseURL(serverURL)
        guard let url = URL(string: "\(base)/Library/Refresh") else {
            throw JellyfinError.invalidURL(serverURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("MediaBrowser Token=\"\(cleanKey)\"", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw JellyfinError.httpError(http.statusCode, body)
        }
    }

    public func fetchIndexedMovies(serverURL: String, apiKey: String) async throws -> [JellyfinMovieItem] {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw JellyfinError.missingAPIKey }
        let base = normalizedBaseURL(serverURL)
        guard let url = URL(string: "\(base)/Items?IncludeItemTypes=Movie&Recursive=true&Fields=Path,ProductionYear") else {
            throw JellyfinError.invalidURL(serverURL)
        }

        var req = URLRequest(url: url)
        req.setValue("MediaBrowser Token=\"\(cleanKey)\"", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw JellyfinError.httpError(http.statusCode, body)
        }

        struct RawItem: Decodable {
            let Id: String
            let Name: String
            let Path: String?
            let ProductionYear: Int?
        }
        struct RawResponse: Decodable {
            let Items: [RawItem]
        }
        let decoded = try JSONDecoder().decode(RawResponse.self, from: data)
        return decoded.Items.map {
            JellyfinMovieItem(id: $0.Id, name: $0.Name, path: $0.Path, productionYear: $0.ProductionYear)
        }
    }

    public func fetchExistingBoxSets(serverURL: String, apiKey: String) async throws -> [JellyfinBoxSet] {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw JellyfinError.missingAPIKey }
        let base = normalizedBaseURL(serverURL)
        guard let url = URL(string: "\(base)/Items?IncludeItemTypes=BoxSet&Recursive=true") else {
            throw JellyfinError.invalidURL(serverURL)
        }

        var req = URLRequest(url: url)
        req.setValue("MediaBrowser Token=\"\(cleanKey)\"", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw JellyfinError.httpError(http.statusCode, body)
        }

        struct RawSet: Decodable {
            let Id: String
            let Name: String
        }
        struct RawResponse: Decodable {
            let Items: [RawSet]
        }
        let decoded = try JSONDecoder().decode(RawResponse.self, from: data)

        var sets: [JellyfinBoxSet] = []
        for raw in decoded.Items {
            let childIDs = (try? await fetchBoxSetChildIDs(base: base, apiKey: cleanKey, boxSetID: raw.Id)) ?? []
            sets.append(JellyfinBoxSet(id: raw.Id, name: raw.Name, childIDs: childIDs))
        }
        return sets
    }

    private func fetchBoxSetChildIDs(base: String, apiKey: String, boxSetID: String) async throws -> Set<String> {
        guard let url = URL(string: "\(base)/Items?ParentId=\(boxSetID)") else { return [] }
        var req = URLRequest(url: url)
        req.setValue("MediaBrowser Token=\"\(apiKey)\"", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return [] }
        struct RawChild: Decodable { let Id: String }
        struct RawResp: Decodable { let Items: [RawChild] }
        let decoded = try JSONDecoder().decode(RawResp.self, from: data)
        return Set(decoded.Items.map(\.Id))
    }

    public func validateLibrary(
        serverURL: String,
        apiKey: String,
        mediaRootURL: URL
    ) async throws -> JellyfinValidationReport {
        async let indexedMovies = fetchIndexedMovies(serverURL: serverURL, apiKey: apiKey)
        let diskPaths = await Task.detached {
            Self.scanVideoFiles(under: mediaRootURL)
        }.value

        let movies = try await indexedMovies
        let indexedPaths = movies.compactMap(\.path)
        return Self.compareDiskPaths(diskPaths, indexedPaths: indexedPaths, rootPrefix: mediaRootURL.path)
    }

    /// Pure, deterministic comparison of video file paths on disk vs. paths indexed in Jellyfin.
    public static func compareDiskPaths(
        _ diskPaths: [String],
        indexedPaths: [String],
        rootPrefix: String
    ) -> JellyfinValidationReport {
        let normalizedRoot = rootPrefix.hasSuffix("/") ? rootPrefix : "\(rootPrefix)/"

        func normalize(_ raw: String) -> String {
            URL(fileURLWithPath: raw).standardizedFileURL.path
        }

        let diskSet = Set(diskPaths.map(normalize))
        // Filter Jellyfin indexed paths to those under this drive/root (if any share the prefix)
        let normalizedIndexed = indexedPaths.map(normalize)
        let relevantIndexed = normalizedIndexed.filter { $0.hasPrefix(normalizedRoot) }
        let indexedSet = Set(relevantIndexed.isEmpty ? normalizedIndexed : relevantIndexed)

        let missing = diskSet.subtracting(indexedSet)
            .map { $0.hasPrefix(normalizedRoot) ? String($0.dropFirst(normalizedRoot.count)) : $0 }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        let orphaned = indexedSet.subtracting(diskSet)
            .map { $0.hasPrefix(normalizedRoot) ? String($0.dropFirst(normalizedRoot.count)) : $0 }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        return JellyfinValidationReport(
            diskCount: diskSet.count,
            indexedCount: indexedSet.count,
            missingFromJellyfin: missing,
            orphanedInJellyfin: orphaned
        )
    }

    public func auditFranchiseCollections(
        serverURL: String,
        apiKey: String
    ) async throws -> [JellyfinCollectionSuggestion] {
        async let moviesTask = fetchIndexedMovies(serverURL: serverURL, apiKey: apiKey)
        async let boxSetsTask = fetchExistingBoxSets(serverURL: serverURL, apiKey: apiKey)
        let (movies, boxSets) = try await (moviesTask, boxSetsTask)
        return Self.computeCollectionSuggestions(movies: movies, existingBoxSets: boxSets)
    }

    /// Pure franchise grouping heuristic: detects multi-movie series (2+ films sharing a colon prefix or numbered sequel root)
    /// and flags collections that don't exist yet or are missing newly added movies.
    public static func computeCollectionSuggestions(
        movies: [JellyfinMovieItem],
        existingBoxSets: [JellyfinBoxSet]
    ) -> [JellyfinCollectionSuggestion] {
        var groups: [String: [JellyfinMovieItem]] = [:]

        for movie in movies {
            guard let franchise = extractFranchiseKey(from: movie.name) else { continue }
            groups[franchise, default: []].append(movie)
        }

        let boxSetByLowerName = Dictionary(
            uniqueKeysWithValues: existingBoxSets.map { ($0.name.lowercased(), $0) }
        )

        var suggestions: [JellyfinCollectionSuggestion] = []
        for (franchise, items) in groups where items.count >= 2 {
            let sortedItems = items.sorted {
                ($0.productionYear ?? 0, $0.name) < ($1.productionYear ?? 0, $1.name)
            }
            let collectionName = "\(franchise) Collection"
            let existing = boxSetByLowerName[collectionName.lowercased()]
                ?? boxSetByLowerName[franchise.lowercased()]
            let allIDs = sortedItems.map(\.id)
            let missingIDs: [String]
            if let existing {
                missingIDs = allIDs.filter { !existing.childIDs.contains($0) }
            } else {
                missingIDs = allIDs
            }
            if !missingIDs.isEmpty {
                suggestions.append(JellyfinCollectionSuggestion(
                    name: existing?.name ?? collectionName,
                    movieIDs: allIDs,
                    movieTitles: sortedItems.map(\.name),
                    existingBoxSetID: existing?.id,
                    missingMovieIDs: missingIDs
                ))
            }
        }

        return suggestions.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func extractFranchiseKey(from title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // 1. Colon-separated franchise prefix (e.g. "Mission: Impossible - Fallout" -> "Mission: Impossible", "Star Wars: A New Hope" -> "Star Wars")
        if let colonRange = trimmed.range(of: ": ") {
            let prefix = String(trimmed[..<colonRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            if prefix.count >= 3 { return prefix }
        }
        // 2. Trailing sequel number or Roman numeral (e.g. "Toy Story 2", "Rocky III", "John Wick Chapter 4")
        let pattern = #"^(.+?)(?:\s+(?:Part|Chapter|Volume|Vol\.?))?\s+(?:[2-9]|1[0-9]|II|III|IV|V|VI|VII|VIII|IX|X)$"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let range = Range(match.range(at: 1), in: trimmed) {
            let base = String(trimmed[range]).trimmingCharacters(in: .whitespaces)
            if base.count >= 3 { return base }
        }
        return nil
    }

    public func createOrUpdateCollection(
        serverURL: String,
        apiKey: String,
        suggestion: JellyfinCollectionSuggestion
    ) async throws {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw JellyfinError.missingAPIKey }
        let base = normalizedBaseURL(serverURL)
        let idsParam = suggestion.missingMovieIDs.joined(separator: ",")

        let urlString: String
        if let existingID = suggestion.existingBoxSetID {
            urlString = "\(base)/Collections/\(existingID)/Items?Ids=\(idsParam)"
        } else {
            let encodedName = suggestion.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? suggestion.name
            urlString = "\(base)/Collections?Name=\(encodedName)&Ids=\(idsParam)"
        }

        guard let url = URL(string: urlString) else {
            throw JellyfinError.invalidURL(urlString)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("MediaBrowser Token=\"\(cleanKey)\"", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw JellyfinError.httpError(http.statusCode, body)
        }
    }

    private static func scanVideoFiles(under root: URL) -> [String] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }
        var files: [String] = []
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            if supportedVideoExtensions.contains(ext) {
                files.append(url.standardizedFileURL.path)
            }
        }
        return files
    }

    private func normalizedBaseURL(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func runShell(_ executable: String, arguments: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                let outPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = Pipe()
                do {
                    try proc.run()
                    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
