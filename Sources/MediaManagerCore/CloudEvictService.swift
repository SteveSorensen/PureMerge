import Darwin
import Foundation

// MARK: - Cloud Evict Models

public enum CloudEvictScope: String, CaseIterable, Codable, Sendable {
    case allCloud = "All Cloud"
    case iCloudOnly = "iCloud Drive"
    case cloudStorageOnly = "CloudStorage"
    case custom = "Custom Folder"
}

public struct CloudEvictCandidate: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let name: String
    public let rootLabel: String
    public let relativePath: String
    public let topFolder: String
    public let allocatedBytes: UInt64
    public let logicalBytes: UInt64
    public let isPackage: Bool
    public let modifiedDate: Date?

    public init(
        url: URL,
        name: String,
        rootLabel: String,
        relativePath: String,
        topFolder: String,
        allocatedBytes: UInt64,
        logicalBytes: UInt64,
        isPackage: Bool,
        modifiedDate: Date?
    ) {
        self.url = url
        self.name = name
        self.rootLabel = rootLabel
        self.relativePath = relativePath
        self.topFolder = topFolder
        self.allocatedBytes = allocatedBytes
        self.logicalBytes = logicalBytes
        self.isPackage = isPackage
        self.modifiedDate = modifiedDate
    }
}

public struct CloudEvictScanResult: Sendable {
    public let candidates: [CloudEvictCandidate]
    public let scannedRoots: [URL]
    public let directoriesScanned: Int
    public let datalessDirectoriesSkipped: Int
    public let alreadyDatalessFiles: Int
    public let skippedNotUploaded: Int
    public let skippedConflicted: Int
    public let skippedNonUbiquitous: Int
    public let totalReclaimableBytes: UInt64
    public let elapsedSeconds: Double

    public init(
        candidates: [CloudEvictCandidate],
        scannedRoots: [URL],
        directoriesScanned: Int,
        datalessDirectoriesSkipped: Int,
        alreadyDatalessFiles: Int,
        skippedNotUploaded: Int,
        skippedConflicted: Int,
        skippedNonUbiquitous: Int,
        totalReclaimableBytes: UInt64,
        elapsedSeconds: Double
    ) {
        self.candidates = candidates
        self.scannedRoots = scannedRoots
        self.directoriesScanned = directoriesScanned
        self.datalessDirectoriesSkipped = datalessDirectoriesSkipped
        self.alreadyDatalessFiles = alreadyDatalessFiles
        self.skippedNotUploaded = skippedNotUploaded
        self.skippedConflicted = skippedConflicted
        self.skippedNonUbiquitous = skippedNonUbiquitous
        self.totalReclaimableBytes = totalReclaimableBytes
        self.elapsedSeconds = elapsedSeconds
    }
}

public struct CloudEvictExecutionResult: Sendable {
    public let evictedPaths: Set<String>
    public let evictedCount: Int
    public let failedCount: Int
    public let reclaimedBytes: UInt64
    public let failures: [(path: String, message: String)]

    public init(
        evictedPaths: Set<String>,
        evictedCount: Int,
        failedCount: Int,
        reclaimedBytes: UInt64,
        failures: [(path: String, message: String)]
    ) {
        self.evictedPaths = evictedPaths
        self.evictedCount = evictedCount
        self.failedCount = failedCount
        self.reclaimedBytes = reclaimedBytes
        self.failures = failures
    }
}

// MARK: - Zero-Download-Safe Cloud Evict Engine

/// Fast, zero-download-safe cloud eviction engine (ported from Phoenix `Evict.swift`).
/// Uses `lstat` + `SF_DATALESS` before inspecting ubiquitous metadata so dataless files
/// are never materialized during scanning.
public struct CloudEvictService: Sendable {
    public init() {}

    /// Fast, non-blocking check for whether iCloud Drive or CloudStorage directories exist.
    public static func isAvailable() -> Bool {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let mobileDocs = home.appendingPathComponent("Library/Mobile Documents").path
        let cloudStorage = home.appendingPathComponent("Library/CloudStorage").path
        return fm.fileExists(atPath: mobileDocs) || fm.fileExists(atPath: cloudStorage)
    }

    public struct POSIXStatInfo: Sendable {
        public let isRegularFile: Bool
        public let isDirectory: Bool
        public let isSymlink: Bool
        public let isDataless: Bool
        public let allocatedBytes: UInt64
        public let logicalBytes: UInt64
        public let modifiedDate: Date?
    }

    @inline(__always)
    public static func lstatInfo(forPath path: String) -> POSIXStatInfo? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let fileType = st.st_mode & S_IFMT
        let dataless = (st.st_flags & UInt32(SF_DATALESS)) != 0
        let allocated = st.st_blocks > 0 ? UInt64(st.st_blocks) * 512 : 0
        let logical = st.st_size > 0 ? UInt64(st.st_size) : 0
        let mtime = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
        return POSIXStatInfo(
            isRegularFile: fileType == S_IFREG,
            isDirectory: fileType == S_IFDIR,
            isSymlink: fileType == S_IFLNK,
            isDataless: dataless,
            allocatedBytes: allocated,
            logicalBytes: logical,
            modifiedDate: mtime
        )
    }

    private static let resourceKeys: Set<URLResourceKey> = [
        .isDirectoryKey,
        .isPackageKey,
        .isSymbolicLinkKey,
        .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey,
        .ubiquitousItemIsUploadedKey,
        .ubiquitousItemIsUploadingKey,
        .ubiquitousItemHasUnresolvedConflictsKey
    ]

    public func resolveRoots(scope: CloudEvictScope, customRoot: URL? = nil) -> [(url: URL, label: String)] {
        let fm = FileManager.default
        let homeURL = fm.homeDirectoryForCurrentUser.standardizedFileURL
        var rawCandidates: [(URL, String)] = []

        switch scope {
        case .custom:
            if let custom = customRoot?.standardizedFileURL, custom.path != homeURL.path {
                rawCandidates.append((custom, custom.lastPathComponent))
            }
        case .allCloud, .iCloudOnly, .cloudStorageOnly:
            let includeICloud = (scope != .cloudStorageOnly)
            let includeCloudStorage = (scope != .iCloudOnly)

            if includeICloud {
                let mobileDocs = homeURL.appendingPathComponent("Library/Mobile Documents", isDirectory: true)
                if fm.fileExists(atPath: mobileDocs.path) {
                    rawCandidates.append((mobileDocs, "iCloud Drive"))
                }
                for folderName in ["Documents", "Desktop"] {
                    let folderURL = homeURL.appendingPathComponent(folderName, isDirectory: true)
                    if let vals = try? folderURL.resourceValues(forKeys: [.isDirectoryKey, .isUbiquitousItemKey]),
                       vals.isDirectory == true && vals.isUbiquitousItem == true {
                        rawCandidates.append((folderURL, "iCloud \(folderName)"))
                    }
                }
            }
            if includeCloudStorage {
                let cloudStorage = homeURL.appendingPathComponent("Library/CloudStorage", isDirectory: true)
                if fm.fileExists(atPath: cloudStorage.path) {
                    rawCandidates.append((cloudStorage, "CloudStorage"))
                }
            }
        }

        var seen = Set<String>()
        var valid: [(URL, String)] = []
        for (url, label) in rawCandidates {
            let canonical = url.resolvingSymlinksInPath().standardizedFileURL.path
            if seen.contains(canonical) { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            seen.insert(canonical)
            valid.append((url, label))
        }
        return valid
    }

    public func scan(
        scope: CloudEvictScope,
        customRoot: URL? = nil,
        onProgress: (@Sendable (Int, UInt64) -> Void)? = nil
    ) async -> CloudEvictScanResult {
        await Task.detached(priority: .userInitiated) {
            let startTime = CFAbsoluteTimeGetCurrent()
            let roots = self.resolveRoots(scope: scope, customRoot: customRoot)
            let fm = FileManager.default

            var candidates: [CloudEvictCandidate] = []
            var directoriesScanned = 0
            var datalessDirectoriesSkipped = 0
            var alreadyDatalessFiles = 0
            var skippedNotUploaded = 0
            var skippedConflicted = 0
            var skippedNonUbiquitous = 0
            var totalReclaimable: UInt64 = 0

            for (rootURL, rootLabel) in roots {
                if Task.isCancelled { break }
                if let rootStat = Self.lstatInfo(forPath: rootURL.path), rootStat.isDataless {
                    datalessDirectoriesSkipped += 1
                    continue
                }
                guard let enumerator = fm.enumerator(
                    at: rootURL,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles],
                    errorHandler: { _, _ in true }
                ) else {
                    continue
                }

                let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"

                while let obj = enumerator.nextObject() {
                    if Task.isCancelled { break }
                    guard let url = obj as? URL else { continue }
                    let name = url.lastPathComponent
                    if name.hasPrefix(".") {
                        enumerator.skipDescendants()
                        continue
                    }

                    guard let st = Self.lstatInfo(forPath: url.path) else { continue }
                    if st.isSymlink { continue }

                    if st.isDirectory {
                        if st.isDataless {
                            datalessDirectoriesSkipped += 1
                            enumerator.skipDescendants()
                            continue
                        }
                        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
                        if isPackage {
                            enumerator.skipDescendants()
                            let check = Self.evaluateEvictSafety(url: url)
                            switch check {
                            case .eligible:
                                let pkgBytes = Self.allocatedBytesForPackage(at: url)
                                if pkgBytes == 0 {
                                    alreadyDatalessFiles += 1
                                    continue
                                }
                                let rel = Self.cleanRelativePath(url.path, stripping: rootPrefix)
                                let top = Self.topFolderName(relativePath: rel, rootLabel: rootLabel)
                                candidates.append(CloudEvictCandidate(
                                    url: url,
                                    name: name,
                                    rootLabel: rootLabel,
                                    relativePath: rel,
                                    topFolder: top,
                                    allocatedBytes: pkgBytes,
                                    logicalBytes: pkgBytes,
                                    isPackage: true,
                                    modifiedDate: st.modifiedDate
                                ))
                                totalReclaimable &+= pkgBytes
                                if candidates.count % 50 == 0 {
                                    onProgress?(candidates.count, totalReclaimable)
                                }
                            case .alreadyDataless: alreadyDatalessFiles += 1
                            case .notUploaded: skippedNotUploaded += 1
                            case .conflicted: skippedConflicted += 1
                            case .nonUbiquitous: skippedNonUbiquitous += 1
                            }
                        } else {
                            directoriesScanned += 1
                        }
                        continue
                    }

                    guard st.isRegularFile else { continue }
                    if st.isDataless {
                        alreadyDatalessFiles += 1
                        continue
                    }

                    switch Self.evaluateEvictSafety(url: url) {
                    case .eligible:
                        let bytes = st.allocatedBytes
                        let rel = Self.cleanRelativePath(url.path, stripping: rootPrefix)
                        let top = Self.topFolderName(relativePath: rel, rootLabel: rootLabel)
                        candidates.append(CloudEvictCandidate(
                            url: url,
                            name: name,
                            rootLabel: rootLabel,
                            relativePath: rel,
                            topFolder: top,
                            allocatedBytes: bytes,
                            logicalBytes: st.logicalBytes,
                            isPackage: false,
                            modifiedDate: st.modifiedDate
                        ))
                        totalReclaimable &+= bytes
                        if candidates.count % 50 == 0 {
                            onProgress?(candidates.count, totalReclaimable)
                        }
                    case .alreadyDataless: alreadyDatalessFiles += 1
                    case .notUploaded: skippedNotUploaded += 1
                    case .conflicted: skippedConflicted += 1
                    case .nonUbiquitous: skippedNonUbiquitous += 1
                    }
                }
            }

            candidates.sort { $0.allocatedBytes > $1.allocatedBytes }
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            return CloudEvictScanResult(
                candidates: candidates,
                scannedRoots: roots.map(\.url),
                directoriesScanned: directoriesScanned,
                datalessDirectoriesSkipped: datalessDirectoriesSkipped,
                alreadyDatalessFiles: alreadyDatalessFiles,
                skippedNotUploaded: skippedNotUploaded,
                skippedConflicted: skippedConflicted,
                skippedNonUbiquitous: skippedNonUbiquitous,
                totalReclaimableBytes: totalReclaimable,
                elapsedSeconds: elapsed
            )
        }.value
    }

    public func evict(
        candidates: [CloudEvictCandidate],
        onProgress: (@Sendable (Int, Int, UInt64) -> Void)? = nil
    ) async -> CloudEvictExecutionResult {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var evictedPaths = Set<String>()
            var evictedCount = 0
            var failedCount = 0
            var reclaimed: UInt64 = 0
            var failures: [(String, String)] = []
            let total = candidates.count

            for (idx, item) in candidates.enumerated() {
                if Task.isCancelled { break }
                // Re-verify safety immediately before evicting
                guard Self.evaluateEvictSafety(url: item.url) == .eligible else {
                    failedCount += 1
                    failures.append((item.url.path, "Skipped: item is no longer safely uploaded or has conflicts"))
                    continue
                }
                do {
                    try fm.evictUbiquitousItem(at: item.url)
                    evictedPaths.insert(item.url.path)
                    evictedCount += 1
                    reclaimed &+= item.allocatedBytes
                } catch {
                    failedCount += 1
                    failures.append((item.url.path, error.localizedDescription))
                }
                if (idx + 1) % 10 == 0 || idx + 1 == total {
                    onProgress?(idx + 1, total, reclaimed)
                }
            }

            return CloudEvictExecutionResult(
                evictedPaths: evictedPaths,
                evictedCount: evictedCount,
                failedCount: failedCount,
                reclaimedBytes: reclaimed,
                failures: failures
            )
        }.value
    }

    // MARK: - Helpers

    private enum SafetyCheck {
        case eligible, alreadyDataless, notUploaded, conflicted, nonUbiquitous
    }

    private static func evaluateEvictSafety(url: URL) -> SafetyCheck {
        guard let values = try? url.resourceValues(forKeys: resourceKeys) else {
            return .nonUbiquitous
        }
        guard values.isUbiquitousItem == true else {
            return .nonUbiquitous
        }
        if values.ubiquitousItemDownloadingStatus == .notDownloaded {
            return .alreadyDataless
        }
        if values.ubiquitousItemHasUnresolvedConflicts == true {
            return .conflicted
        }
        if values.ubiquitousItemIsUploading == true || values.ubiquitousItemIsUploaded == false {
            return .notUploaded
        }
        return .eligible
    }

    private static func allocatedBytesForPackage(at packageURL: URL) -> UInt64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: packageURL,
            includingPropertiesForKeys: nil,
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }
        var total: UInt64 = 0
        for case let itemURL as URL in enumerator {
            if let info = lstatInfo(forPath: itemURL.path), !info.isDataless {
                total &+= info.allocatedBytes
            }
        }
        return total
    }

    private static func cleanRelativePath(_ fullPath: String, stripping prefix: String) -> String {
        var rel = fullPath.hasPrefix(prefix) ? String(fullPath.dropFirst(prefix.count)) : fullPath
        if rel.hasPrefix("com~apple~CloudDocs/") {
            rel = String(rel.dropFirst("com~apple~CloudDocs/".count))
        }
        return rel
    }

    private static func topFolderName(relativePath: String, rootLabel: String) -> String {
        let parts = relativePath.split(separator: "/")
        if parts.count > 1 {
            return "\(rootLabel) / \(parts[0])"
        }
        return rootLabel
    }
}
