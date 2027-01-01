import CryptoKit
import Foundation

/// Protocol abstraction enabling local folders in v1 and remote providers (SFTP/FTP/WebDAV/S3) in v2.
public protocol FileSystemProvider: Sendable {
    func exists(at url: URL) -> Bool
    func listEntries(under root: URL, treatBundlesAsFiles: Bool, pruneRules: [ExclusionRule]) throws -> [FileEntry]
    func sha256Hex(of url: URL) throws -> String
    func copyItem(from source: URL, to destination: URL) throws
    func trashItem(at url: URL) throws
}

public struct LocalFileSystemProvider: FileSystemProvider {
    private let ruleEngine = ExclusionRuleEngine()

    public init() {}

    public func exists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    public func listEntries(
        under root: URL,
        treatBundlesAsFiles: Bool = true,
        pruneRules: [ExclusionRule] = []
    ) throws -> [FileEntry] {
        let fm = FileManager.default
        let standardizedRoot = root.standardizedFileURL
        let rootPath = standardizedRoot.path.hasSuffix("/")
            ? standardizedRoot.path
            : standardizedRoot.path + "/"

        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .isPackageKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .ubiquitousItemDownloadingStatusKey
        ]

        var options: FileManager.DirectoryEnumerationOptions = []
        if treatBundlesAsFiles {
            options.insert(.skipsPackageDescendants)
        }

        guard let enumerator = fm.enumerator(
            at: standardizedRoot,
            includingPropertiesForKeys: Array(keys),
            options: options
        ) else {
            return []
        }

        var entries: [FileEntry] = []
        for case let fileURL as URL in enumerator {
            let values = try fileURL.resourceValues(forKeys: keys)
            let isSymlink = values.isSymbolicLink ?? false
            let isPackage = values.isPackage ?? false
            let isDir = (values.isDirectory ?? false) && !(treatBundlesAsFiles && isPackage) && !isSymlink

            let fullPath = fileURL.standardizedFileURL.path
            guard fullPath.hasPrefix(rootPath) else { continue }
            let relative = String(fullPath.dropFirst(rootPath.count))

            // Never follow symlinked directories, and skip descending into excluded directories
            // (such as .git/, node_modules/, Archive/) while keeping the folder entry itself.
            if isSymlink {
                enumerator.skipDescendants()
            } else if isDir && !pruneRules.isEmpty,
                      ruleEngine.matchingPattern(relativePath: relative, isDirectory: true, rules: pruneRules) != nil {
                enumerator.skipDescendants()
            }

            let isDataless: Bool
            if let dlStatus = values.ubiquitousItemDownloadingStatus {
                isDataless = (dlStatus == .notDownloaded)
            } else {
                isDataless = false
            }

            entries.append(FileEntry(
                relativePath: relative,
                name: fileURL.lastPathComponent,
                fullURL: fileURL,
                isDirectory: isDir,
                isSymlink: isSymlink,
                isDatalessCloudFile: isDataless,
                size: Int64(values.fileSize ?? 0),
                modifiedDate: values.contentModificationDate ?? .distantPast
            ))
        }
        return entries
    }

    public func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        let chunkSize = 256 * 1024
        while true {
            let data = try handle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func copyItem(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: source, to: destination)
    }

    public func trashItem(at url: URL) throws {
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
    }
}
