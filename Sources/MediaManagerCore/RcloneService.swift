import Foundation

/// Represents a configured rclone remote (e.g., `gdrive` of type `drive`).
public struct RcloneRemote: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let type: String

    public var isGoogleDrive: Bool {
        type.lowercased() == "drive"
    }

    public var rootSpec: String {
        "\(name):"
    }

    public init(name: String, type: String) {
        self.name = name
        self.type = type
    }
}

/// Utilities for converting between rclone remote specs (`gdrive:Folder/Sub`) and `rclone://` URLs.
public enum RcloneEndpoint {
    public static let scheme = "rclone"

    /// Returns true if `raw` is an rclone remote spec (`gdrive:path`) or `rclone://` URL.
    public static func isRemotePath(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\(scheme)://") { return true }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") || trimmed.hasPrefix("file://") { return false }
        guard let colonIdx = trimmed.firstIndex(of: ":") else { return false }
        let remotePart = trimmed[..<colonIdx]
        guard remotePart.count >= 2 else { return false } // avoid single-letter drive names
        return remotePart.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }

    /// Converts either a local path or an rclone remote spec (`gdrive:Photos/2026`) into a `URL`.
    public static func url(from path: String) -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\(scheme)://"), let parsed = URL(string: trimmed) {
            return parsed
        }
        if isRemotePath(trimmed), let colonIdx = trimmed.firstIndex(of: ":") {
            let remote = String(trimmed[..<colonIdx])
            let subpath = String(trimmed[trimmed.index(after: colonIdx)...])
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            var comps = URLComponents()
            comps.scheme = scheme
            comps.host = remote
            comps.path = subpath.isEmpty ? "/" : "/\(subpath)"
            if let built = comps.url {
                return built
            }
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL
    }

    /// Converts an `rclone://` URL back into an rclone CLI spec (`gdrive:Photos/2026`). Returns `nil` for local URLs.
    public static func rcloneSpec(from url: URL) -> String? {
        guard url.scheme == scheme, let remote = url.host, !remote.isEmpty else { return nil }
        let cleanPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return cleanPath.isEmpty ? "\(remote):" : "\(remote):\(cleanPath)"
    }

    /// Appends a relative path to either a local or `rclone://` root URL cleanly.
    public static func appending(relativePath: String, to root: URL) -> URL {
        if let spec = rcloneSpec(from: root) {
            let base = spec.hasSuffix(":") ? spec : "\(spec)/"
            return url(from: "\(base)\(relativePath)")
        }
        return root.appendingPathComponent(relativePath)
    }

    /// Short display label for a path (strips `gdrive:` prefix so UI can pair the icon + folder name cleanly).
    public static func displayLabel(for path: String) -> String {
        if isRemotePath(path) {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            let spec: String
            if trimmed.hasPrefix("\(scheme)://"), let u = URL(string: trimmed), let s = rcloneSpec(from: u) {
                spec = s
            } else {
                spec = trimmed
            }
            if let colonIdx = spec.firstIndex(of: ":") {
                let subpath = String(spec[spec.index(after: colonIdx)...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if subpath.isEmpty { return "My Drive" }
                return (subpath as NSString).lastPathComponent
            }
            return spec
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    /// Clean display path for a remote spec relative to `/My Drive` (e.g., `gdrive:Jellyfin/Movies` -> `/My Drive/Jellyfin/Movies`).
    public static func subpathDisplay(for path: String) -> String {
        guard isRemotePath(path) else { return path }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let spec: String
        if trimmed.hasPrefix("\(scheme)://"), let u = URL(string: trimmed), let s = rcloneSpec(from: u) {
            spec = s
        } else {
            spec = trimmed
        }
        guard let colonIdx = spec.firstIndex(of: ":") else { return spec }
        let subpath = String(spec[spec.index(after: colonIdx)...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return subpath.isEmpty ? "/My Drive" : "/My Drive/\(subpath)"
    }

    /// Strips any legacy `remote:` prefix from a saved session label (e.g., `gdrive:Jellyfin` -> `Jellyfin`).
    public static func cleanLabel(_ label: String) -> String {
        guard isRemotePath(label), let colonIdx = label.firstIndex(of: ":") else { return label }
        let sub = String(label[label.index(after: colonIdx)...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return sub.isEmpty ? "My Drive" : (sub as NSString).lastPathComponent
    }

    /// Extracts the remote name (e.g. `"gdrive"`) from `"gdrive:Jellyfin"` or `"rclone://gdrive/Jellyfin"`.
    public static func remoteName(from path: String) -> String? {
        guard isRemotePath(path) else { return nil }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\(scheme)://"), let u = URL(string: trimmed) {
            return u.host
        }
        guard let colonIdx = trimmed.firstIndex(of: ":") else { return nil }
        return String(trimmed[..<colonIdx])
    }

    /// Detects macOS Finder Google Drive CloudStorage paths (`/Library/CloudStorage/GoogleDrive-...`).
    public static func isCloudStorageGoogleDrivePath(_ path: String) -> Bool {
        path.contains("/Library/CloudStorage/GoogleDrive-")
    }

    /// Converts a macOS Google Drive CloudStorage path (`/Users/.../GoogleDrive-.../My Drive/Jellyfin`)
    /// into an equivalent direct `rclone` spec (`gdrive:Jellyfin`) using the configured Google Drive remote.
    public static func suggestedRcloneSpec(forCloudStoragePath path: String, remotes: [RcloneRemote]) -> String? {
        guard isCloudStorageGoogleDrivePath(path),
              let driveRemote = remotes.first(where: \.isGoogleDrive) else {
            return nil
        }
        if let range = path.range(of: "/My Drive") {
            let subpath = String(path[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return subpath.isEmpty ? "\(driveRemote.name):" : "\(driveRemote.name):\(subpath)"
        }
        return "\(driveRemote.name):"
    }

    /// Resolves the local macOS Google Drive CloudStorage filesystem path for an rclone spec (`gdrive:Jellyfin/Downloads`)
    /// so local apps like Jellyfin can point to the moved folder on disk.
    public static func localCloudStoragePath(forRcloneSpec spec: String) -> String? {
        guard isRemotePath(spec), let colonIdx = spec.firstIndex(of: ":") else { return nil }
        let subpath = String(spec[spec.index(after: colonIdx)...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cloudRoot = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/CloudStorage", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(at: cloudRoot, includingPropertiesForKeys: nil) else {
            return nil
        }
        guard let gdriveDir = entries.first(where: { $0.lastPathComponent.hasPrefix("GoogleDrive-") }) else {
            return nil
        }
        let myDrive = gdriveDir.appendingPathComponent("My Drive", isDirectory: true)
        guard FileManager.default.fileExists(atPath: myDrive.path) else { return nil }
        return subpath.isEmpty ? myDrive.path : myDrive.appendingPathComponent(subpath).path
    }
}

public enum RcloneError: LocalizedError, Sendable {
    case binaryNotFound
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "rclone binary not found. Install it with `brew install rclone`."
        case .commandFailed(let msg):
            return "rclone error: \(msg)"
        }
    }
}

public struct RcloneQuota: Decodable, Hashable, Sendable {
    public let total: Int64?
    public let used: Int64?
    public let free: Int64?
    public let trashed: Int64?
    public let other: Int64?

    /// Total storage consumed across Drive + Gmail/Photos (`other`), matching `total - free` when available.
    public var totalUsed: Int64? {
        if let total, let free {
            return max(0, total - free)
        }
        if let used {
            return used + (other ?? 0)
        }
        return nil
    }

    /// Formats cloud storage quotas in base-1024 (`.binary`) units to match Google Drive / Google One (5 TiB = "5 TB").
    public static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }

    public init(total: Int64?, used: Int64?, free: Int64?, trashed: Int64? = nil, other: Int64? = nil) {
        self.total = total
        self.used = used
        self.free = free
        self.trashed = trashed
        self.other = other
    }
}

public struct RcloneJSONItem: Decodable, Sendable {
    public let Path: String
    public let Name: String
    public let Size: Int64
    public let ModTime: String
    public let IsDir: Bool
    public let Hashes: [String: String]?
}

public struct RcloneService: Sendable {
    private let explicitBinaryPath: String?

    public init(binaryPath: String? = nil) {
        self.explicitBinaryPath = binaryPath
    }

    /// Finds the installed `rclone` binary on macOS (Homebrew Apple Silicon, Intel, or PATH).
    public func resolveBinaryPath() -> String? {
        if let explicitBinaryPath, FileManager.default.isExecutableFile(atPath: explicitBinaryPath) {
            return explicitBinaryPath
        }
        let candidates = [
            "/opt/homebrew/bin/rclone",
            "/usr/local/bin/rclone",
            "/usr/bin/rclone"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        if let data = try? runSync(executable: "/usr/bin/which", arguments: ["rclone"]),
           let found = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !found.isEmpty,
           FileManager.default.isExecutableFile(atPath: found) {
            return found
        }
        return nil
    }

    public var isInstalled: Bool {
        resolveBinaryPath() != nil
    }

    public func version() async throws -> String {
        let data = try await runAsync(arguments: ["version"])
        let text = String(data: data, encoding: .utf8) ?? ""
        return text.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) ?? "rclone"
    }

    public func listRemotes() async throws -> [RcloneRemote] {
        let data = try await runAsync(arguments: ["listremotes", "--long"])
        let text = String(data: data, encoding: .utf8) ?? ""
        return Self.parseListRemotesLong(text)
    }

    /// Queries available/used/total quota for a remote via `rclone about <remote>: --json`.
    public func fetchQuota(remoteName: String) async throws -> RcloneQuota {
        let clean = remoteName.trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        let data = try await runAsync(arguments: ["about", "\(clean):", "--json"])
        return try JSONDecoder().decode(RcloneQuota.self, from: data)
    }

    public static func parseListRemotesLong(_ output: String) -> [RcloneRemote] {
        var remotes: [RcloneRemote] = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, let colonIdx = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colonIdx]).trimmingCharacters(in: .whitespaces)
            let type = String(line[line.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                remotes.append(RcloneRemote(name: name, type: type.isEmpty ? "unknown" : type))
            }
        }
        return remotes.sorted { a, b in
            if a.isGoogleDrive != b.isGoogleDrive { return a.isGoogleDrive && !b.isGoogleDrive }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    public func listSubdirectories(remoteSpec: String) async throws -> [String] {
        let data = try await runAsync(arguments: ["lsf", "--dirs-only", remoteSpec])
        let text = String(data: data, encoding: .utf8) ?? ""
        return text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/ \r\t")) }
            .filter { !$0.isEmpty }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    public func listEntries(under root: URL, pruneRules: [ExclusionRule] = []) throws -> [FileEntry] {
        guard let spec = RcloneEndpoint.rcloneSpec(from: root) else {
            return []
        }
        let data = try runSync(arguments: ["lsjson", "-R", "--fast-list", "--hash", spec])
        return try Self.parseLsJson(data, rootURL: root, pruneRules: pruneRules)
    }

    public static func parseLsJson(
        _ data: Data,
        rootURL: URL,
        pruneRules: [ExclusionRule] = []
    ) throws -> [FileEntry] {
        let items = try JSONDecoder().decode([RcloneJSONItem].self, from: data)
        let ruleEngine = ExclusionRuleEngine()
        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        var entries: [FileEntry] = []
        entries.reserveCapacity(items.count)

        for item in items {
            let rel = item.Path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !rel.isEmpty else { continue }

            // Skip children of excluded directories while keeping the excluded directory entry itself
            if !pruneRules.isEmpty {
                let parts = rel.split(separator: "/")
                var prunedByParent = false
                if parts.count > 1 {
                    var prefix = ""
                    for part in parts.dropLast() {
                        prefix = prefix.isEmpty ? String(part) : "\(prefix)/\(part)"
                        if ruleEngine.matchingPattern(relativePath: prefix, isDirectory: true, rules: pruneRules) != nil {
                            prunedByParent = true
                            break
                        }
                    }
                }
                if prunedByParent { continue }
            }

            let date = isoWithFrac.date(from: item.ModTime)
                ?? isoPlain.date(from: item.ModTime)
                ?? .distantPast
            let fullURL = RcloneEndpoint.appending(relativePath: rel, to: rootURL)

            entries.append(FileEntry(
                relativePath: rel,
                name: item.Name,
                fullURL: fullURL,
                isDirectory: item.IsDir,
                isSymlink: false,
                isDatalessCloudFile: false,
                size: max(0, item.Size),
                modifiedDate: date
            ))
        }
        return entries
    }

    public func sha256Hex(of remoteURL: URL) throws -> String {
        guard let spec = RcloneEndpoint.rcloneSpec(from: remoteURL) else {
            throw RcloneError.commandFailed("Invalid rclone URL: \(remoteURL)")
        }
        // Try fast server-side sha256 first; fall back to streaming cat + CryptoKit if remote lacks sha256
        if let data = try? runSync(arguments: ["hashsum", "sha256", spec]),
           let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let firstToken = out.split(whereSeparator: { $0 == " " || $0 == "\t" }).first,
           firstToken.count == 64 {
            return String(firstToken).lowercased()
        }
        // Fallback: stream file via rclone cat to a temp file and hash locally
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mediamanager-hash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try copyItem(from: remoteURL, to: tmp)
        return try LocalFileSystemProvider().sha256Hex(of: tmp)
    }

    public func copyItem(from source: URL, to destination: URL) throws {
        let srcSpec = RcloneEndpoint.rcloneSpec(from: source) ?? source.path
        let dstSpec = RcloneEndpoint.rcloneSpec(from: destination) ?? destination.path
        if RcloneEndpoint.rcloneSpec(from: destination) == nil {
            let parent = destination.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: parent.path) {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }
        }
        _ = try runSync(arguments: ["copyto", srcSpec, dstSpec])
    }

    /// Moves a file (`rclone moveto`) or entire directory (`rclone move --delete-empty-src-dirs`).
    /// Source files are removed only after rclone verifies each transfer succeeded.
    public func moveItem(from source: URL, to destination: URL, isDirectory: Bool) throws {
        let srcSpec = RcloneEndpoint.rcloneSpec(from: source) ?? source.path
        let dstSpec = RcloneEndpoint.rcloneSpec(from: destination) ?? destination.path
        if RcloneEndpoint.rcloneSpec(from: destination) == nil {
            let parent = isDirectory ? destination : destination.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: parent.path) {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }
        }
        if isDirectory {
            _ = try runSync(arguments: ["move", "--delete-empty-src-dirs", srcSpec, dstSpec])
            // Remove the now-empty local root folder if it was a local source directory
            if RcloneEndpoint.rcloneSpec(from: source) == nil {
                let contents = (try? FileManager.default.contentsOfDirectory(atPath: source.path)) ?? []
                if contents.isEmpty {
                    try? FileManager.default.removeItem(at: source)
                }
            }
        } else {
            _ = try runSync(arguments: ["moveto", srcSpec, dstSpec])
        }
    }

    /// Deletes a remote file or empty directory. On Google Drive, `rclone deletefile` / `rmdir` moves items to Trash by default.
    public func trashItem(at remoteURL: URL) throws {
        guard let spec = RcloneEndpoint.rcloneSpec(from: remoteURL) else {
            throw RcloneError.commandFailed("Invalid rclone URL: \(remoteURL)")
        }
        do {
            _ = try runSync(arguments: ["deletefile", spec])
        } catch {
            // If the target is an empty directory, remove it cleanly with rmdir
            _ = try runSync(arguments: ["rmdir", spec])
        }
    }

    /// Streams a remote text file via `rclone cat` for side-by-side diff viewing.
    public func readTextFile(at remoteURL: URL) throws -> String {
        guard let spec = RcloneEndpoint.rcloneSpec(from: remoteURL) else {
            throw RcloneError.commandFailed("Invalid rclone URL: \(remoteURL)")
        }
        let data = try runSync(arguments: ["cat", spec])
        guard let text = String(data: data, encoding: .utf8) else {
            throw RcloneError.commandFailed("File is not valid UTF-8 text.")
        }
        return text
    }

    public func exists(at remoteURL: URL) -> Bool {
        guard let spec = RcloneEndpoint.rcloneSpec(from: remoteURL) else { return false }
        return (try? runSync(arguments: ["lsjson", "--max-depth", "1", spec])) != nil
    }

    // MARK: - Process Runners

    private func runAsync(arguments: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let data = try self.runSync(arguments: arguments)
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runSync(arguments: [String]) throws -> Data {
        guard let binary = resolveBinaryPath() else {
            throw RcloneError.binaryNotFound
        }
        return try runSync(executable: binary, arguments: arguments)
    }

    private func runSync(executable: String, arguments: [String]) throws -> Data {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        if proc.terminationStatus == 0 {
            return outData
        }
        let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        throw RcloneError.commandFailed(errMsg?.isEmpty == false ? errMsg! : "Exited with status \(proc.terminationStatus)")
    }
}
