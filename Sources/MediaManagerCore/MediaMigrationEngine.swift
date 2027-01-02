import Foundation
import Network
import SQLite3

/// Monitors macOS network reachability using `NWPathMonitor` so the migration pipeline
/// can pause cleanly during Wi-Fi drops or router reboots and resume once connectivity returns.
public final class NetworkReachabilityMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.mediamanager.network-reachability", qos: .utility)
    private let lock = NSLock()
    private var _isOnline: Bool = true
    private var _onStatusChange: (@Sendable (Bool) -> Void)?

    public var isOnline: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isOnline
    }

    public init(onStatusChange: (@Sendable (Bool) -> Void)? = nil) {
        self._onStatusChange = onStatusChange
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let online = (path.status == .satisfied)
            var callback: (@Sendable (Bool) -> Void)?
            var changed = false
            self.lock.lock()
            if self._isOnline != online {
                self._isOnline = online
                changed = true
                callback = self._onStatusChange
            }
            self.lock.unlock()
            if changed { callback?(online) }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }

    public func setOnStatusChange(_ handler: (@Sendable (Bool) -> Void)?) {
        lock.lock()
        _onStatusChange = handler
        let current = _isOnline
        lock.unlock()
        handler?(current)
    }

    /// Suspends until the system reports a satisfied network path, plus a brief stabilization delay
    /// so DHCP/DNS settle after a Wi-Fi reconnect or router reboot.
    public func waitUntilOnline(stabilizationSeconds: Double = 3.0) async throws {
        while !isOnline {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(2))
        }
        if stabilizationSeconds > 0 {
            try await Task.sleep(for: .seconds(stabilizationSeconds))
        }
    }
}

public enum MediaMigrationError: LocalizedError, Sendable {
    case sourceMissing(String)
    case toolMissing(String)
    case transcodeFailed(String)
    case uploadFailed(String)
    case googleQuotaExceeded(String)
    case checksumFailed(String)
    case cancelled

    public var isRecoverableNetworkError: Bool {
        switch self {
        case .uploadFailed, .checksumFailed: return true
        default: return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .sourceMissing(let path): return "Source not found: \(path)"
        case .toolMissing(let tool): return "Required tool not found: \(tool)"
        case .transcodeFailed(let msg): return "HEVC transcode failed: \(msg)"
        case .uploadFailed(let msg): return "rclone upload failed: \(msg)"
        case .googleQuotaExceeded(let msg): return "Google Drive 24-hour upload quota reached: \(msg)"
        case .checksumFailed(let msg): return "rclone check failed (source untouched): \(msg)"
        case .cancelled: return "Migration paused by user."
        }
    }
}

public struct MediaMigrationStepProgress: Sendable {
    public let filename: String
    public let stage: MediaMigrationStage
    public let detail: String
    public let fraction: Double?

    public init(filename: String, stage: MediaMigrationStage, detail: String, fraction: Double? = nil) {
        self.filename = filename
        self.stage = stage
        self.detail = detail
        self.fraction = fraction
    }
}

public struct MediaMigrationItemResult: Sendable {
    public let remoteFilename: String
    public let uploadedBytes: Int64
    public let transcodedSizeBytes: Int64?
    public let collectionsUpdated: Int
    public let durationSeconds: Double
}

/// Executes the atomic per-movie migration pipeline:
/// 1. Optional HEVC (`hevc_videotoolbox -tag:v hvc1`) transcode
/// 2. Export Jellyfin `.nfo` + artwork sidecars from `jellyfin.db` (read-only)
/// 3. Upload via `rclone copy` + mandatory `rclone check --one-way`
/// 4. Rewrite `<Path>` in any matching Jellyfin `collection.xml`
/// 5. Move local original to `Migrated/` (never delete) and clean temp scratch
public struct MediaMigrationEngine: Sendable {
    private static let supportedVideoExtensions: Set<String> = ["m4v", "mp4", "mkv", "mov"]

    public init() {}

    // MARK: - Tool Discovery

    public static func findBinary(_ name: String) -> String? {
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    // MARK: - Source Scanning

    public func scanSourceDirectory(
        config: MediaMigrationConfig,
        existingItems: [MediaMigrationItem]
    ) throws -> [MediaMigrationItem] {
        let fm = FileManager.default
        let dirPath = (config.sourceDirectory as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dirPath, isDirectory: &isDir), isDir.boolValue else {
            throw MediaMigrationError.sourceMissing(dirPath)
        }

        let existingByName = Dictionary(uniqueKeysWithValues: existingItems.map { ($0.filename, $0) })
        let entries = try fm.contentsOfDirectory(atPath: dirPath)
        let threshold = config.transcodeThresholdBytes

        var discovered: [MediaMigrationItem] = []
        var seenNames = Set<String>()

        for name in entries.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            if name.hasPrefix(".") { continue }
            let ext = (name as NSString).pathExtension.lowercased()
            guard Self.supportedVideoExtensions.contains(ext) else { continue }
            let fullPath = (dirPath as NSString).appendingPathComponent(name)
            guard let attrs = try? fm.attributesOfItem(atPath: fullPath),
                  let fileType = attrs[.type] as? FileAttributeType,
                  fileType == .typeRegular,
                  let size = attrs[.size] as? NSNumber else {
                continue
            }
            let sizeBytes = size.int64Value
            seenNames.insert(name)

            if var existing = existingByName[name] {
                existing.originalSizeBytes = sizeBytes
                existing.autoTranscode = config.transcodeEnabled && (sizeBytes >= threshold)
                if existing.stage.isActive {
                    existing.stage = .pending
                }
                discovered.append(existing)
            } else {
                discovered.append(MediaMigrationItem(
                    filename: name,
                    sourcePath: fullPath,
                    originalSizeBytes: sizeBytes,
                    autoTranscode: config.transcodeEnabled && (sizeBytes >= threshold)
                ))
            }
        }

        // Reconcile already-migrated movies from migratedHoldDirectory (e.g., `/Volumes/Media 2/Migrated`)
        // so movies migrated before MediaManager (or on another run) appear in Metrics & Completed history
        // with their real HEVC savings compared against the mounted Google Drive folder.
        var completedByName: [String: MediaMigrationItem] = [:]
        for item in existingItems where item.stage == .completed && !seenNames.contains(item.filename) {
            completedByName[item.filename] = item
        }

        let holdDir = (config.migratedHoldDirectory as NSString).expandingTildeInPath
        let mountDir = (config.jellyfinMountDVDPath as NSString).expandingTildeInPath
        if let holdEntries = try? fm.contentsOfDirectory(atPath: holdDir) {
            for name in holdEntries.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                if name.hasPrefix(".") || seenNames.contains(name) { continue }
                let ext = (name as NSString).pathExtension.lowercased()
                guard Self.supportedVideoExtensions.contains(ext) else { continue }
                let holdFullPath = (holdDir as NSString).appendingPathComponent(name)
                guard let attrs = try? fm.attributesOfItem(atPath: holdFullPath),
                      let fileType = attrs[.type] as? FileAttributeType,
                      fileType == .typeRegular,
                      let size = attrs[.size] as? NSNumber else {
                    continue
                }
                let origBytes = size.int64Value

                if var existing = completedByName[name] {
                    // Backfill transcodedSizeBytes if missing and mount has a smaller .mp4
                    if existing.transcodedSizeBytes == nil {
                        let (rName, rSize) = Self.lookupMountedRemoteFile(originalFilename: name, mountDir: mountDir, fm: fm)
                        if let rSize, rSize > 0, rSize < origBytes {
                            existing.transcodedSizeBytes = rSize
                            existing.remoteFilename = rName
                            existing.autoTranscode = true
                        }
                    }
                    completedByName[name] = existing
                } else {
                    let (rName, rSize) = Self.lookupMountedRemoteFile(originalFilename: name, mountDir: mountDir, fm: fm)
                    let wasCompressed = (rSize != nil && rSize! > 0 && rSize! < origBytes)
                    let migratedDate = (attrs[.modificationDate] as? Date)
                    completedByName[name] = MediaMigrationItem(
                        filename: name,
                        sourcePath: (dirPath as NSString).appendingPathComponent(name),
                        originalSizeBytes: origBytes,
                        autoTranscode: wasCompressed || (config.transcodeEnabled && origBytes >= threshold),
                        stage: .completed,
                        transcodedSizeBytes: wasCompressed ? rSize : nil,
                        remoteFilename: rName ?? name,
                        completedAt: migratedDate
                    )
                }
            }
        }

        let completedHistory = completedByName.values.sorted {
            ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast)
        }
        return discovered + completedHistory
    }

    private static func lookupMountedRemoteFile(
        originalFilename: String,
        mountDir: String,
        fm: FileManager
    ) -> (remoteFilename: String?, sizeBytes: Int64?) {
        let baseName = (originalFilename as NSString).deletingPathExtension
        let mp4Name = "\(baseName).mp4"
        let candidates = (mp4Name == originalFilename) ? [originalFilename] : [mp4Name, originalFilename]
        for candidate in candidates {
            let full = (mountDir as NSString).appendingPathComponent(candidate)
            if let attrs = try? fm.attributesOfItem(atPath: full),
               let sz = attrs[.size] as? NSNumber {
                return (candidate, sz.int64Value)
            }
        }
        return (nil, nil)
    }

    // MARK: - Single Movie Atomic Pipeline

    public func migrateItem(
        _ item: MediaMigrationItem,
        config: MediaMigrationConfig,
        reachability: NetworkReachabilityMonitor? = nil,
        onProgress: @escaping @Sendable (MediaMigrationStepProgress) -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> MediaMigrationItemResult {
        let startTime = CFAbsoluteTimeGetCurrent()
        let fm = FileManager.default

        guard fm.fileExists(atPath: item.sourcePath) else {
            throw MediaMigrationError.sourceMissing(item.sourcePath)
        }
        guard let rcloneBin = Self.findBinary("rclone") else {
            throw MediaMigrationError.toolMissing("rclone")
        }

        let baseName = (item.filename as NSString).deletingPathExtension
        let scratchRoot = fm.temporaryDirectory.appendingPathComponent("MediaManagerMigration-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: scratchRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratchRoot) }

        let remoteFilename: String
        var transcodedSize: Int64? = nil
        let uploadVideoURL: URL

        // Step 1: Optional HEVC Transcode
        if item.effectiveTranscode {
            guard let ffmpegBin = Self.findBinary("ffmpeg") else {
                throw MediaMigrationError.toolMissing("ffmpeg")
            }
            remoteFilename = "\(baseName).mp4"
            let dstURL = scratchRoot.appendingPathComponent(remoteFilename)
            onProgress(MediaMigrationStepProgress(
                filename: item.filename,
                stage: .transcoding,
                detail: "Transcoding to HEVC (-q:v \(config.hevcQuality))…"
            ))
            onLog("Transcoding \(item.filename) → \(remoteFilename) (hevc_videotoolbox -q:v \(config.hevcQuality))")

            let totalDuration = Self.probeDurationSeconds(path: item.sourcePath)
            let args = [
                "-nostdin",
                "-y", "-i", item.sourcePath,
                "-map", "0:v:0", "-map", "0:a", "-map", "0:s?", "-map_metadata", "0", "-map_chapters", "0",
                "-c:v", "hevc_videotoolbox", "-q:v", "\(config.hevcQuality)", "-tag:v", "hvc1",
                "-c:a", "copy",
                "-c:s", "copy",
                "-movflags", "+faststart",
                dstURL.path
            ]
            let (exitCode, stderrTail) = try await Self.runProcess(
                executable: ffmpegBin,
                arguments: args,
                onStderrLine: { line in
                    if line.contains("time=") {
                        let elapsedSec = Self.parseFFmpegTimeSeconds(from: line)
                        let frac: Double? = {
                            guard let e = elapsedSec, let t = totalDuration, t > 0 else { return nil }
                            return min(1.0, max(0.0, e / t))
                        }()
                        let pctStr = frac.map { "\(Int(($0 * 100).rounded()))%" } ?? "Encoding"
                        let speedStr = Self.parseFFmpegSpeed(from: line) ?? ""
                        let summary = speedStr.isEmpty ? "HEVC \(pctStr)" : "HEVC \(pctStr) · \(speedStr)"
                        onProgress(MediaMigrationStepProgress(
                            filename: item.filename,
                            stage: .transcoding,
                            detail: summary,
                            fraction: frac
                        ))
                    }
                }
            )
            guard exitCode == 0, fm.fileExists(atPath: dstURL.path) else {
                throw MediaMigrationError.transcodeFailed(stderrTail)
            }

            // Preserve original modification timestamp
            if let origAttrs = try? fm.attributesOfItem(atPath: item.sourcePath),
               let mdate = origAttrs[.modificationDate] as? Date {
                try? fm.setAttributes([.modificationDate: mdate], ofItemAtPath: dstURL.path)
            }
            let outSize = ((try? fm.attributesOfItem(atPath: dstURL.path)[.size] as? NSNumber)?.int64Value) ?? 0
            guard outSize > 0 else {
                throw MediaMigrationError.transcodeFailed("Output file is 0 bytes")
            }
            transcodedSize = outSize
            uploadVideoURL = dstURL
            onLog("Transcoded \(item.filename): \(ByteCountFormatter.string(fromByteCount: item.originalSizeBytes, countStyle: .file)) → \(ByteCountFormatter.string(fromByteCount: outSize, countStyle: .file))")
        } else {
            remoteFilename = item.filename
            uploadVideoURL = URL(fileURLWithPath: item.sourcePath)
        }

        try Task.checkCancellation()

        // Step 2: Export Jellyfin NFO & Artwork Sidecars (into scratchRoot)
        onProgress(MediaMigrationStepProgress(
            filename: item.filename,
            stage: .exportingMetadata,
            detail: "Exporting .nfo and artwork sidecars from Jellyfin…"
        ))
        let sidecarsExported = Self.exportJellyfinSidecars(
            sourcePath: item.sourcePath,
            baseName: baseName,
            jellyfinDataDir: (config.jellyfinDataDirectory as NSString).expandingTildeInPath,
            destinationDir: scratchRoot
        )
        onLog("Exported \(sidecarsExported) metadata/artwork sidecars for \(baseName)")

        try Task.checkCancellation()

        // Step 3: Upload via rclone copy (with automatic offline recovery + exponential backoff
        // so an already-transcoded file in scratchRoot is never re-transcoded on a network drop)
        let rcloneCommonArgs: [String] = {
            var args = [
                "--drive-chunk-size", "\(max(8, config.rcloneChunkSizeMB))M",
                "--drive-stop-on-upload-limit",
                "--timeout", "2m",
                "--contimeout", "30s",
                "--low-level-retries", "10",
                "--transfers", "2",
                "--checkers", "4",
                "--stats", "10s",
                "-v"
            ]
            if config.bwLimitKBps > 0 {
                args.append(contentsOf: ["--bwlimit", "\(config.bwLimitKBps)k"])
            }
            return args
        }()

        let uploadBytesTotal = transcodedSize ?? item.originalSizeBytes

        try await Self.runWithNetworkRetry(
            stage: .uploading,
            filename: item.filename,
            reachability: reachability,
            onProgress: onProgress,
            onLog: onLog
        ) {
            onProgress(MediaMigrationStepProgress(
                filename: item.filename,
                stage: .uploading,
                detail: "Uploading \(remoteFilename) to \(config.rcloneRemoteDest)…"
            ))
            let uploadStart = CFAbsoluteTimeGetCurrent()

            if item.effectiveTranscode {
                // Everything (transcoded mp4 + sidecars) is in scratchRoot
                let (code, err) = try await Self.runProcess(
                    executable: rcloneBin,
                    arguments: ["copy", scratchRoot.path, config.rcloneRemoteDest] + rcloneCommonArgs,
                    onStderrLine: { line in
                        if let parsed = Self.parseRcloneProgress(from: line) {
                            let smooth = Self.formatSmoothUploadDetail(
                                fraction: parsed.fraction,
                                totalBytes: uploadBytesTotal,
                                elapsedSeconds: CFAbsoluteTimeGetCurrent() - uploadStart
                            )
                            onProgress(MediaMigrationStepProgress(
                                filename: item.filename,
                                stage: .uploading,
                                detail: smooth,
                                fraction: parsed.fraction
                            ))
                        }
                    }
                )
                if code != 0 {
                    if Self.isGoogleUploadQuotaError(err) {
                        throw MediaMigrationError.googleQuotaExceeded(err)
                    }
                    throw MediaMigrationError.uploadFailed(err)
                }
            } else {
                // Upload sidecars first (tiny), then video directly from sourcePath
                if sidecarsExported > 0 {
                    let (sCode, sErr) = try await Self.runProcess(
                        executable: rcloneBin,
                        arguments: ["copy", scratchRoot.path, config.rcloneRemoteDest] + rcloneCommonArgs
                    )
                    if sCode != 0 {
                        if Self.isGoogleUploadQuotaError(sErr) {
                            throw MediaMigrationError.googleQuotaExceeded(sErr)
                        }
                        throw MediaMigrationError.uploadFailed(sErr)
                    }
                }
                let remoteFileSpec = Self.joinRemote(config.rcloneRemoteDest, filename: remoteFilename)
                let videoUploadStart = CFAbsoluteTimeGetCurrent()
                let (vCode, vErr) = try await Self.runProcess(
                    executable: rcloneBin,
                    arguments: ["copyto", uploadVideoURL.path, remoteFileSpec] + rcloneCommonArgs,
                    onStderrLine: { line in
                        if let parsed = Self.parseRcloneProgress(from: line) {
                            let smooth = Self.formatSmoothUploadDetail(
                                fraction: parsed.fraction,
                                totalBytes: uploadBytesTotal,
                                elapsedSeconds: CFAbsoluteTimeGetCurrent() - videoUploadStart
                            )
                            onProgress(MediaMigrationStepProgress(
                                filename: item.filename,
                                stage: .uploading,
                                detail: smooth,
                                fraction: parsed.fraction
                            ))
                        }
                    }
                )
                if vCode != 0 {
                    if Self.isGoogleUploadQuotaError(vErr) {
                        throw MediaMigrationError.googleQuotaExceeded(vErr)
                    }
                    throw MediaMigrationError.uploadFailed(vErr)
                }
            }
        }

        try Task.checkCancellation()

        // Step 4: Mandatory rclone check --one-way (with offline recovery + retry)
        try await Self.runWithNetworkRetry(
            stage: .verifying,
            filename: item.filename,
            reachability: reachability,
            onProgress: onProgress,
            onLog: onLog
        ) {
            onProgress(MediaMigrationStepProgress(
                filename: item.filename,
                stage: .verifying,
                detail: "Verifying checksum on Google Drive…"
            ))
            if item.effectiveTranscode {
                let (chkCode, chkErr) = try await Self.runProcess(
                    executable: rcloneBin,
                    arguments: ["check", scratchRoot.path, config.rcloneRemoteDest, "--one-way"]
                )
                guard chkCode == 0 else { throw MediaMigrationError.checksumFailed(chkErr) }
            } else {
                let (chkCode, chkErr) = try await Self.runProcess(
                    executable: rcloneBin,
                    arguments: [
                        "check",
                        (item.sourcePath as NSString).deletingLastPathComponent,
                        config.rcloneRemoteDest,
                        "--one-way",
                        "--include", "/\(item.filename)"
                    ]
                )
                guard chkCode == 0 else { throw MediaMigrationError.checksumFailed(chkErr) }
            }
        }
        onLog("Checksum verified (0 differences) for \(remoteFilename)")

        // Step 5: Rewrite Jellyfin collection.xml paths if movie belongs to any boxset
        onProgress(MediaMigrationStepProgress(
            filename: item.filename,
            stage: .updatingCollections,
            detail: "Updating Jellyfin collections & moving local original to Migrated…"
        ))
        let newMountedPath = ((config.jellyfinMountDVDPath as NSString).expandingTildeInPath as NSString)
            .appendingPathComponent(remoteFilename)
        let collectionsUpdated = Self.updateJellyfinCollections(
            oldPath: item.sourcePath,
            newPath: newMountedPath,
            jellyfinDataDir: (config.jellyfinDataDirectory as NSString).expandingTildeInPath
        )
        if collectionsUpdated > 0 {
            onLog("Updated \(collectionsUpdated) Jellyfin collection(s) for \(remoteFilename)")
        }

        // Step 6: Move verified local original to Migrated/ (never delete!)
        let holdDir = (config.migratedHoldDirectory as NSString).expandingTildeInPath
        try fm.createDirectory(atPath: holdDir, withIntermediateDirectories: true)
        let holdDest = (holdDir as NSString).appendingPathComponent(item.filename)
        if fm.fileExists(atPath: holdDest) {
            try? fm.removeItem(atPath: holdDest)
        }
        try fm.moveItem(atPath: item.sourcePath, toPath: holdDest)
        onLog("Moved local original → \(holdDest)")

        let uploadedBytes = transcodedSize ?? item.originalSizeBytes
        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        return MediaMigrationItemResult(
            remoteFilename: remoteFilename,
            uploadedBytes: uploadedBytes,
            transcodedSizeBytes: transcodedSize,
            collectionsUpdated: collectionsUpdated,
            durationSeconds: elapsed
        )
    }

    // MARK: - Jellyfin Collection XML Updater

    /// Updates `<Path>oldPath</Path>` → `<Path>newPath</Path>` across all `collections/*/collection.xml`.
    public static func updateJellyfinCollections(
        oldPath: String,
        newPath: String,
        jellyfinDataDir: String
    ) -> Int {
        let collectionsDir = (jellyfinDataDir as NSString).appendingPathComponent("collections")
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: collectionsDir) else { return 0 }

        let target = "<Path>\(escapeXML(oldPath))</Path>"
        let replacement = "<Path>\(escapeXML(newPath))</Path>"
        var updatedCount = 0

        for entry in entries {
            let xmlPath = ((collectionsDir as NSString).appendingPathComponent(entry) as NSString)
                .appendingPathComponent("collection.xml")
            guard fm.fileExists(atPath: xmlPath),
                  let content = try? String(contentsOfFile: xmlPath, encoding: .utf8),
                  content.contains(target) else {
                continue
            }
            let updated = content.replacingOccurrences(of: target, with: replacement)
            do {
                try updated.write(toFile: xmlPath, atomically: true, encoding: .utf8)
                updatedCount += 1
            } catch {
                continue
            }
        }
        return updatedCount
    }

    // MARK: - Jellyfin NFO & Artwork Sidecar Exporter (Read-Only SQLite)

    @discardableResult
    public static func exportJellyfinSidecars(
        sourcePath: String,
        baseName: String,
        jellyfinDataDir: String,
        destinationDir: URL
    ) -> Int {
        let dbPath = (jellyfinDataDir as NSString).appendingPathComponent("jellyfin.db")
        guard FileManager.default.fileExists(atPath: dbPath) else { return 0 }

        var db: OpaquePointer?
        let uri = "file:\(dbPath)?mode=ro&immutable=1"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
              let db else {
            return 0
        }
        defer { sqlite3_close(db) }

        // Query main movie row
        let sql = """
        SELECT Id, Name, OriginalTitle, SortName, Overview, Tagline, OfficialRating,
               CommunityRating, CriticRating, ProductionYear, PremiereDate, RunTimeTicks, DateCreated
        FROM BaseItems WHERE Path = ? LIMIT 1
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, sourcePath, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }

        func colStr(_ idx: Int32) -> String? {
            guard let c = sqlite3_column_text(stmt, idx) else { return nil }
            let s = String(cString: c)
            return s.isEmpty ? nil : s
        }

        guard let itemId = colStr(0) else { return 0 }
        let title = colStr(1)
        let originalTitle = colStr(2)
        let sortTitle = colStr(3)
        let overview = colStr(4)
        let tagline = colStr(5)
        let mpaa = colStr(6)
        let communityRating = sqlite3_column_type(stmt, 7) != SQLITE_NULL ? sqlite3_column_double(stmt, 7) : nil
        let criticRating = sqlite3_column_type(stmt, 8) != SQLITE_NULL ? Int(sqlite3_column_double(stmt, 8)) : nil
        let year = sqlite3_column_type(stmt, 9) != SQLITE_NULL ? Int(sqlite3_column_int64(stmt, 9)) : nil
        let premiereDate = colStr(10).map { String($0.prefix(10)) }
        let runtimeMin = sqlite3_column_type(stmt, 11) != SQLITE_NULL ? Int(sqlite3_column_int64(stmt, 11) / 600_000_000) : nil
        let dateAdded = colStr(12).map { String($0.prefix(19)) }

        var lines: [String] = ["<?xml version=\"1.0\" encoding=\"utf-8\"?>", "<movie>"]
        func appendTag(_ tag: String, _ val: String?) {
            guard let val, !val.isEmpty else { return }
            lines.append("  <\(tag)>\(escapeXML(val))</\(tag)>")
        }

        appendTag("title", title)
        appendTag("originaltitle", originalTitle)
        appendTag("sorttitle", sortTitle)
        appendTag("plot", overview)
        appendTag("outline", overview)
        appendTag("tagline", tagline)
        appendTag("mpaa", mpaa)
        if let r = communityRating { appendTag("rating", String(format: "%.2f", r)) }
        if let cr = criticRating { appendTag("criticrating", "\(cr)") }
        if let y = year { appendTag("year", "\(y)") }
        appendTag("premiered", premiereDate)
        appendTag("releasedate", premiereDate)
        if let rt = runtimeMin, rt > 0 { appendTag("runtime", "\(rt)") }
        appendTag("dateadded", dateAdded)

        // Providers
        var pStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT ProviderId, ProviderValue FROM BaseItemProviders WHERE ItemId = ?", -1, &pStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(pStmt, 1, itemId, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            while sqlite3_step(pStmt) == SQLITE_ROW {
                if let kC = sqlite3_column_text(pStmt, 0), let vC = sqlite3_column_text(pStmt, 1) {
                    let k = String(cString: kC)
                    let v = String(cString: vC)
                    if k == "Imdb" {
                        appendTag("imdbid", v)
                        lines.append("  <uniqueid type=\"imdb\">\(escapeXML(v))</uniqueid>")
                    } else if k == "Tmdb" {
                        appendTag("tmdbid", v)
                        lines.append("  <uniqueid type=\"tmdb\" default=\"true\">\(escapeXML(v))</uniqueid>")
                    }
                }
            }
            sqlite3_finalize(pStmt)
        }

        // Genres (2), Studios (3), Tags (4)
        var vStmt: OpaquePointer?
        let valSQL = "SELECT iv.Type, iv.Value FROM ItemValuesMap m JOIN ItemValues iv ON m.ItemValueId = iv.ItemValueId WHERE m.ItemId = ?"
        if sqlite3_prepare_v2(db, valSQL, -1, &vStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(vStmt, 1, itemId, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            while sqlite3_step(vStmt) == SQLITE_ROW {
                let t = sqlite3_column_int(vStmt, 0)
                if let vC = sqlite3_column_text(vStmt, 1) {
                    let v = String(cString: vC)
                    if t == 2 { appendTag("genre", v) }
                    else if t == 3 { appendTag("studio", v) }
                    else if t == 4 { appendTag("tag", v) }
                }
            }
            sqlite3_finalize(vStmt)
        }

        // People
        var pplStmt: OpaquePointer?
        let pplSQL = """
        SELECT p.Name, p.PersonType, m.Role FROM PeopleBaseItemMap m
        JOIN Peoples p ON m.PeopleId = p.Id WHERE m.ItemId = ? ORDER BY m.SortOrder
        """
        if sqlite3_prepare_v2(db, pplSQL, -1, &pplStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(pplStmt, 1, itemId, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            while sqlite3_step(pplStmt) == SQLITE_ROW {
                guard let nameC = sqlite3_column_text(pplStmt, 0),
                      let typeC = sqlite3_column_text(pplStmt, 1) else { continue }
                let name = String(cString: nameC)
                let ptype = String(cString: typeC).lowercased()
                let role = sqlite3_column_text(pplStmt, 2).map { String(cString: $0) }
                if ptype == "director" {
                    appendTag("director", name)
                } else if ptype == "writer" {
                    appendTag("credits", name)
                } else if ptype == "actor" {
                    lines.append("  <actor>")
                    lines.append("    <name>\(escapeXML(name))</name>")
                    if let role, !role.isEmpty {
                        lines.append("    <role>\(escapeXML(role))</role>")
                    }
                    lines.append("    <type>Actor</type>")
                    lines.append("  </actor>")
                }
            }
            sqlite3_finalize(pplStmt)
        }

        lines.append("</movie>")
        var exported = 0
        let nfoURL = destinationDir.appendingPathComponent("\(baseName).nfo")
        if (try? lines.joined(separator: "\n").write(to: nfoURL, atomically: true, encoding: .utf8)) != nil {
            exported += 1
        }

        // Copy artwork sidecars
        let imgMap: [Int32: String] = [0: "poster", 2: "fanart", 4: "logo", 5: "landscape"]
        var imgStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT ImageType, Path FROM BaseItemImageInfos WHERE ItemId = ?", -1, &imgStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(imgStmt, 1, itemId, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            while sqlite3_step(imgStmt) == SQLITE_ROW {
                let kindCode = sqlite3_column_int(imgStmt, 0)
                guard let kind = imgMap[kindCode],
                      let pC = sqlite3_column_text(imgStmt, 1) else { continue }
                let src = String(cString: pC)
                guard FileManager.default.fileExists(atPath: src) else { continue }
                let ext = (src as NSString).pathExtension
                let dst = destinationDir.appendingPathComponent("\(baseName)-\(kind).\(ext)")
                if (try? FileManager.default.copyItem(at: URL(fileURLWithPath: src), to: dst)) != nil {
                    exported += 1
                }
            }
            sqlite3_finalize(imgStmt)
        }

        return exported
    }

    // MARK: - Progress Parsers

    /// Parses rclone `--stats` byte-transfer lines like:
    /// `Transferred:   576 MiB / 1.819 GiB, 31%, 905.298 KiB/s, ETA 24m15s`
    /// Strictly ignores `Checks:`, file-count lines, and duplicate per-file lines so UI updates once per stats interval.
    public static func parseRcloneProgress(from line: String) -> (fraction: Double, summary: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("%") else { return nil }
        let isByteTransferredLine = trimmed.hasPrefix("Transferred:")
            && (trimmed.contains("iB /") || trimmed.contains("B /") || trimmed.contains("iB/") || trimmed.contains("B/"))
        guard isByteTransferredLine else { return nil }

        guard let pctMatch = trimmed.range(of: #"(\d{1,3})%"#, options: .regularExpression) else { return nil }
        let pctStr = String(trimmed[pctMatch]).replacingOccurrences(of: "%", with: "")
        guard let pctVal = Double(pctStr) else { return nil }
        let fraction = min(1.0, max(0.0, pctVal / 100.0))

        var summary = trimmed
        if let range = summary.range(of: "Transferred:") {
            summary = String(summary[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        return (fraction, summary)
    }

    /// Formats a calm, non-bouncing upload status string using cumulative average speed over the file.
    /// Example: `24% · 1.2 MB/s · ~10m left`
    public static func formatSmoothUploadDetail(
        fraction: Double,
        totalBytes: Int64,
        elapsedSeconds: Double
    ) -> String {
        let pct = Int((fraction * 100).rounded())
        guard fraction >= 0.05, elapsedSeconds >= 15.0, totalBytes > 0 else {
            return "\(pct)% · Calculating speed…"
        }
        let uploaded = Double(totalBytes) * fraction
        let avgBps = uploaded / elapsedSeconds
        let speedStr = ByteCountFormatter.string(fromByteCount: Int64(avgBps), countStyle: .file) + "/s"
        let remainingBytes = Double(totalBytes) * max(0.0, 1.0 - fraction)
        let etaSec = avgBps > 0 ? remainingBytes / avgBps : 0

        let etaStr: String
        if etaSec < 60 {
            etaStr = "< 1m left"
        } else if etaSec < 3600 {
            etaStr = "~\(Int((etaSec / 60).rounded()))m left"
        } else {
            let h = Int(etaSec) / 3600
            let m = (Int(etaSec) % 3600) / 60
            etaStr = "~\(h)h \(m)m left"
        }
        return "\(pct)% · \(speedStr) · \(etaStr)"
    }

    public static func parseFFmpegTimeSeconds(from line: String) -> Double? {
        guard let range = line.range(of: #"time=(\d{2}):(\d{2}):(\d{2}(?:\.\d+)?)"#, options: .regularExpression) else {
            return nil
        }
        let token = String(line[range]).replacingOccurrences(of: "time=", with: "")
        let parts = token.split(separator: ":")
        guard parts.count == 3,
              let h = Double(parts[0]),
              let m = Double(parts[1]),
              let s = Double(parts[2]) else {
            return nil
        }
        return h * 3600 + m * 60 + s
    }

    public static func parseFFmpegSpeed(from line: String) -> String? {
        guard let range = line.range(of: #"speed=\s*([0-9.]+x)"#, options: .regularExpression) else {
            return nil
        }
        return String(line[range]).replacingOccurrences(of: "speed=", with: "").trimmingCharacters(in: .whitespaces)
    }

    private static func probeDurationSeconds(path: String) -> Double? {
        guard let ffprobe = Self.findBinary("ffprobe") else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffprobe)
        proc.arguments = [
            "-v", "error",
            "-show_entries", "format=duration",
            "-of", "default=noprint_wrappers=1:nokey=1",
            path
        ]
        let pipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return nil
        }
        return Double(raw)
    }

    // MARK: - Helpers

    /// Detects Google Drive 750 GB daily upload limit / 403 userRateLimitExceeded responses from rclone stderr.
    public static func isGoogleUploadQuotaError(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        if lower.contains("userratelimitexceeded") { return true }
        if lower.contains("upload limit") { return true }
        if lower.contains("quotaexceeded") || lower.contains("quota exceeded") { return true }
        if lower.contains("daily limit") { return true }
        if lower.contains("rate limit exceeded") && (lower.contains("403") || lower.contains("googleapi")) {
            return true
        }
        return false
    }

    private static func escapeXML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func joinRemote(_ base: String, filename: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix(":") || trimmed.hasSuffix("/") {
            return trimmed + filename
        }
        return "\(trimmed)/\(filename)"
    }

    /// Executes an idempotent network operation (rclone copy/check) with automatic offline wait
    /// and exponential backoff (15s → 45s → 120s) for transient online failures.
    /// Offline waits do not consume online retry attempts.
    private static func runWithNetworkRetry(
        stage: MediaMigrationStage,
        filename: String,
        reachability: NetworkReachabilityMonitor?,
        onProgress: @escaping @Sendable (MediaMigrationStepProgress) -> Void,
        onLog: @escaping @Sendable (String) -> Void,
        operation: @Sendable () async throws -> Void
    ) async throws {
        let onlineBackoffSeconds = [15, 45, 120]
        var onlineRetriesUsed = 0

        while true {
            try Task.checkCancellation()

            if let reachability, !reachability.isOnline {
                onProgress(MediaMigrationStepProgress(
                    filename: filename,
                    stage: stage,
                    detail: "Offline · Waiting for internet…"
                ))
                onLog("Network offline before \(stage.rawValue.lowercased()) \(filename). Waiting for internet to recover…")
                try await reachability.waitUntilOnline(stabilizationSeconds: 3.0)
                onLog("Internet restored — resuming \(stage.rawValue.lowercased()) for \(filename)")
            }

            do {
                try await operation()
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch let err as MediaMigrationError where err.isRecoverableNetworkError {
                try Task.checkCancellation()
                if let reachability, !reachability.isOnline {
                    onProgress(MediaMigrationStepProgress(
                        filename: filename,
                        stage: stage,
                        detail: "Offline · Waiting for internet…"
                    ))
                    onLog("Network dropped during \(stage.rawValue.lowercased()) \(filename). Waiting for internet to recover…")
                    try await reachability.waitUntilOnline(stabilizationSeconds: 3.0)
                    onLog("Internet restored — retrying \(stage.rawValue.lowercased()) for \(filename)")
                    continue
                }

                guard onlineRetriesUsed < onlineBackoffSeconds.count else {
                    throw err
                }
                let delay = onlineBackoffSeconds[onlineRetriesUsed]
                onlineRetriesUsed += 1
                onProgress(MediaMigrationStepProgress(
                    filename: filename,
                    stage: stage,
                    detail: "Retrying in \(delay)s (attempt \(onlineRetriesUsed)/\(onlineBackoffSeconds.count))…"
                ))
                onLog("\(stage.rawValue) interrupted for \(filename) — retrying in \(delay)s (attempt \(onlineRetriesUsed)/\(onlineBackoffSeconds.count))")
                try await Task.sleep(for: .seconds(delay))
            }
        }
    }

    private static func runProcess(
        executable: String,
        arguments: [String],
        onStderrLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> (Int32, String) {
        let cancelBox = ProcessCancelBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                if cancelBox.isCancelled || Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                    return
                }
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = FileHandle.nullDevice
                let errPipe = Pipe()
                proc.standardError = errPipe

                let collector = StderrCollector(onLine: onStderrLine)
                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                    } else {
                        collector.append(data)
                    }
                }

                proc.terminationHandler = { finished in
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    let wasCancelled = cancelBox.finish()
                    if wasCancelled {
                        cont.resume(throwing: CancellationError())
                    } else {
                        cont.resume(returning: (finished.terminationStatus, collector.tail()))
                    }
                }

                do {
                    try proc.run()
                    cancelBox.attach(proc)
                } catch {
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    _ = cancelBox.finish()
                    cont.resume(throwing: error)
                }
            }
        } onCancel: {
            cancelBox.cancel()
        }
    }
}

private final class ProcessCancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func attach(_ proc: Process) {
        lock.lock()
        process = proc
        let shouldTerminate = cancelled
        lock.unlock()
        if shouldTerminate && proc.isRunning {
            proc.terminate()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let proc = process
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    func finish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        process = nil
        return cancelled
    }
}

private final class StderrCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""
    private var recentLines: [String] = []
    private let onLine: (@Sendable (String) -> Void)?

    init(onLine: (@Sendable (String) -> Void)?) {
        self.onLine = onLine
    }

    func append(_ data: Data) {
        guard let chunk = String(data: data, encoding: .utf8) else { return }
        lock.lock()
        buffer.append(chunk)
        let normalized = buffer.replacingOccurrences(of: "\r", with: "\n")
        let parts = normalized.components(separatedBy: "\n")
        buffer = parts.last ?? ""
        let complete = Array(parts.dropLast())
        for line in complete where !line.isEmpty {
            recentLines.append(line)
            if recentLines.count > 20 { recentLines.removeFirst() }
        }
        lock.unlock()
        if let onLine {
            for line in complete where !line.isEmpty {
                onLine(line)
            }
        }
    }

    func tail() -> String {
        lock.lock()
        defer { lock.unlock() }
        return recentLines.suffix(6).joined(separator: "\n")
    }
}
