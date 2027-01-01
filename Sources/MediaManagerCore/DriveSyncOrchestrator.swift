import Foundation

public enum DriveSyncPreflightError: LocalizedError, Sendable {
    case missingRegisteredDrive(String)
    case driveNotMounted(label: String, uuid: String)
    case missingSentinelFile(label: String, expectedPath: String)
    case primaryUnexpectedlyEmpty(path: String)
    case massDeleteConfirmationRequired(MassDeleteWarning)

    public var errorDescription: String? {
        switch self {
        case .missingRegisteredDrive(let role):
            return "\(role) drive is not registered."
        case .driveNotMounted(let label, let uuid):
            return "Drive '\(label)' (\(uuid)) is not mounted."
        case .missingSentinelFile(let label, let expectedPath):
            return "Safety halt: sentinel file missing on '\(label)' (\(expectedPath)). Zero writes or deletions were performed."
        case .primaryUnexpectedlyEmpty(let path):
            return "Safety halt: Primary folder '\(path)' is unexpectedly empty (0 files). Aborting to protect Secondary."
        case .massDeleteConfirmationRequired(let warning):
            let pct = String(format: "%.1f%%", warning.deletePercentage)
            return "Mass-delete circuit breaker triggered: \(warning.pendingDeleteCount) files (\(pct)) pending deletion."
        }
    }
}

public struct PreparedDriveSyncPlan: Sendable {
    public let profile: DriveSyncProfile
    public let primaryRootURL: URL
    public let secondaryRootURL: URL
    public let plan: SyncPlan
    public let totalTargetFileCount: Int
    public let massDeleteWarning: MassDeleteWarning?

    public init(
        profile: DriveSyncProfile,
        primaryRootURL: URL,
        secondaryRootURL: URL,
        plan: SyncPlan,
        totalTargetFileCount: Int,
        massDeleteWarning: MassDeleteWarning?
    ) {
        self.profile = profile
        self.primaryRootURL = primaryRootURL
        self.secondaryRootURL = secondaryRootURL
        self.plan = plan
        self.totalTargetFileCount = totalTargetFileCount
        self.massDeleteWarning = massDeleteWarning
    }
}

public struct DriveSyncOrchestrator: Sendable {
    /// Standard macOS volume metadata excluded on every external drive sync (parity with rsync `bum2`).
    public static let externalVolumeExclusionRules: [ExclusionRule] = [
        ExclusionRule(pattern: ".DS_Store", hint: "macOS Finder metadata", isEnabled: true, scope: .global),
        ExclusionRule(pattern: ".Trashes/", hint: "macOS volume Trash", isEnabled: true, scope: .global),
        ExclusionRule(pattern: ".Spotlight-V100/", hint: "Spotlight index", isEnabled: true, scope: .global),
        ExclusionRule(pattern: ".fseventsd/", hint: "FSEvents journal", isEnabled: true, scope: .global),
        ExclusionRule(pattern: ".TemporaryItems/", hint: "macOS temporary items", isEnabled: true, scope: .global),
        ExclusionRule(pattern: ".DocumentRevisions-V100/", hint: "macOS versions DB", isEnabled: true, scope: .global)
    ]

    private let driveController: ExternalDriveControlling
    private let fileProvider: FileSystemProvider
    private let compareEngine: CompareEngine
    private let syncEngine: SyncEngine
    private let store: ExternalDriveStore
    private let jellyfinService: JellyfinService

    public init(
        driveController: ExternalDriveControlling = ExternalDriveService(),
        fileProvider: FileSystemProvider = LocalFileSystemProvider(),
        store: ExternalDriveStore = ExternalDriveStore(),
        jellyfinService: JellyfinService = JellyfinService()
    ) {
        self.driveController = driveController
        self.fileProvider = fileProvider
        self.compareEngine = CompareEngine(provider: fileProvider)
        self.syncEngine = SyncEngine(provider: fileProvider)
        self.store = store
        self.jellyfinService = jellyfinService
    }

    /// Mounts required drives (if configured), executes mandatory pre-flight safety checks,
    /// compares Primary vs. Secondary, and returns the exact SyncPlan + any MassDeleteWarning.
    public func preparePlan(
        profile: DriveSyncProfile,
        drives: [RegisteredDrive],
        onProgress: (@Sendable (DriveSyncProgress) -> Void)? = nil
    ) async throws -> PreparedDriveSyncPlan {
        guard let primaryDrive = drives.first(where: { $0.id == profile.primaryDriveID }) else {
            throw DriveSyncPreflightError.missingRegisteredDrive("Primary")
        }
        guard let secondaryDrive = drives.first(where: { $0.id == profile.secondaryDriveID }) else {
            throw DriveSyncPreflightError.missingRegisteredDrive("Secondary")
        }

        // 1. Auto-mount drives if requested
        var volumes = try await driveController.discoverVolumes()
        func findVolume(_ uuid: String) -> DiscoveredVolume? {
            volumes.first { $0.volumeUUID.caseInsensitiveCompare(uuid) == .orderedSame }
        }

        if profile.autoMountBeforeSync {
            if findVolume(primaryDrive.volumeUUID)?.isMounted != true {
                onProgress?(DriveSyncProgress(phase: "Mounting \(primaryDrive.label)…", currentPath: "", completedFiles: 0, totalFiles: 0, bytesTransferred: 0, bytesPerSecond: 0))
                try await driveController.mountVolume(uuid: primaryDrive.volumeUUID)
            }
            if findVolume(secondaryDrive.volumeUUID)?.isMounted != true {
                onProgress?(DriveSyncProgress(phase: "Mounting \(secondaryDrive.label)…", currentPath: "", completedFiles: 0, totalFiles: 0, bytesTransferred: 0, bytesPerSecond: 0))
                try await driveController.mountVolume(uuid: secondaryDrive.volumeUUID)
            }
            volumes = try await driveController.discoverVolumes()
        }

        // 2. Pre-flight check #1: Both UUIDs actively mounted at expected paths
        guard let primaryVol = findVolume(primaryDrive.volumeUUID),
              primaryVol.isMounted,
              let primaryMount = primaryVol.mountPoint else {
            throw DriveSyncPreflightError.driveNotMounted(label: primaryDrive.label, uuid: primaryDrive.volumeUUID)
        }
        guard let secondaryVol = findVolume(secondaryDrive.volumeUUID),
              secondaryVol.isMounted,
              let secondaryMount = secondaryVol.mountPoint else {
            throw DriveSyncPreflightError.driveNotMounted(label: secondaryDrive.label, uuid: secondaryDrive.volumeUUID)
        }

        // 3. Pre-flight check #2: Sentinel file exists on Primary root (and optionally Secondary)
        let fm = FileManager.default
        let primarySentinel = URL(fileURLWithPath: primaryMount).appendingPathComponent(primaryDrive.sentinelFilename)
        guard fm.fileExists(atPath: primarySentinel.path) else {
            throw DriveSyncPreflightError.missingSentinelFile(label: primaryDrive.label, expectedPath: primarySentinel.path)
        }
        if profile.requireSecondarySentinel {
            let secondarySentinel = URL(fileURLWithPath: secondaryMount).appendingPathComponent(secondaryDrive.sentinelFilename)
            guard fm.fileExists(atPath: secondarySentinel.path) else {
                throw DriveSyncPreflightError.missingSentinelFile(label: secondaryDrive.label, expectedPath: secondarySentinel.path)
            }
        }

        let primaryURL = resolveSubpath(mountPoint: primaryMount, subpath: profile.primarySubpath)
        let secondaryURL = resolveSubpath(mountPoint: secondaryMount, subpath: profile.secondarySubpath)

        // Ensure secondary target subpath exists when mirroring a subfolder
        if !fm.fileExists(atPath: secondaryURL.path) {
            try fm.createDirectory(at: secondaryURL, withIntermediateDirectories: true)
        }

        // 4. Compare Primary vs. Secondary (fast Size & Date mode with macOS external-volume + profile exclusions)
        onProgress?(DriveSyncProgress(phase: "Comparing drives…", currentPath: "", completedFiles: 0, totalFiles: 0, bytesTransferred: 0, bytesPerSecond: 0))
        let customRules = profile.customExclusions
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { ExclusionRule(pattern: $0, hint: "Profile exclusion", isEnabled: true, scope: .session) }
        let result = try await compareEngine.compare(
            leftRoot: primaryURL,
            rightRoot: secondaryURL,
            mode: .sizeAndDate,
            rules: Self.externalVolumeExclusionRules + customRules
        )

        // 5. Pre-flight check #3: Primary is not unexpectedly empty (file count > 0)
        let counts = countFiles(in: result.roots)
        if counts.primaryFiles == 0 {
            throw DriveSyncPreflightError.primaryUnexpectedlyEmpty(path: primaryURL.path)
        }

        // 6. Build sync plan
        let bulkMode: BulkSyncMode = (profile.direction == .mirror) ? .mirrorRight : .updateRight
        var plan = syncEngine.buildPlan(mode: bulkMode, result: result, leftRoot: primaryURL, rightRoot: secondaryURL)
        if profile.direction == .copyNewOnly {
            // Copy-New-Only is strictly non-destructive: keep only brand-new copies
            let copyOnlyOps = plan.operations.filter { $0.kind == .copyRight }
            plan = SyncPlan(mode: .updateRight, operations: copyOnlyOps, excludedItems: plan.excludedItems, protectedCount: plan.protectedCount)
        }

        // 7. Mass-delete circuit breaker calculation
        let deleteOps = plan.operations.filter { $0.kind == .trashRight || $0.kind == .trashLeft }
        var massDeleteWarning: MassDeleteWarning?
        if !deleteOps.isEmpty {
            let denominator = max(1, counts.secondaryFiles)
            let pct = (Double(deleteOps.count) / Double(denominator)) * 100.0
            if deleteOps.count > profile.maxDeleteCountThreshold || pct > profile.maxDeletePercentThreshold {
                massDeleteWarning = MassDeleteWarning(
                    pendingDeleteCount: deleteOps.count,
                    totalTargetFileCount: counts.secondaryFiles,
                    deletePercentage: pct,
                    samplePaths: Array(deleteOps.prefix(10).map(\.relativePath)),
                    thresholdCount: profile.maxDeleteCountThreshold,
                    thresholdPercent: profile.maxDeletePercentThreshold
                )
            }
        }

        return PreparedDriveSyncPlan(
            profile: profile,
            primaryRootURL: primaryURL,
            secondaryRootURL: secondaryURL,
            plan: plan,
            totalTargetFileCount: counts.secondaryFiles,
            massDeleteWarning: massDeleteWarning
        )
    }

    /// Executes the full workflow: Mount -> Pre-Flight -> Diff/Sync -> Log -> Optional Auto-Unmount.
    public func executeBackup(
        profile: DriveSyncProfile,
        drives: [RegisteredDrive],
        dryRun: Bool = false,
        keepMountedOverride: Bool = false,
        allowMassDelete: Bool = false,
        onProgress: (@Sendable (DriveSyncProgress) -> Void)? = nil
    ) async throws -> DriveSyncRunLog {
        let start = Date()

        do {
            let prepared = try await preparePlan(profile: profile, drives: drives, onProgress: onProgress)

            if dryRun {
                let copyCount = prepared.plan.operations.filter { $0.kind == .copyRight }.count
                let updateCount = prepared.plan.operations.filter { $0.kind == .updateRight }.count
                let deleteCount = prepared.plan.operations.filter { $0.kind == .trashRight }.count
                let log = DriveSyncRunLog(
                    profileID: profile.id,
                    profileName: profile.name,
                    outcome: .success,
                    isDryRun: true,
                    durationSeconds: Date().timeIntervalSince(start),
                    filesCopied: copyCount,
                    filesUpdated: updateCount,
                    filesDeleted: deleteCount,
                    bytesTransferred: 0,
                    summaryMessage: "Dry run: \(copyCount) to copy, \(updateCount) to update, \(deleteCount) to delete."
                )
                try? store.appendRunLog(log)
                return log
            }

            if let warning = prepared.massDeleteWarning, !allowMassDelete {
                let abortedLog = DriveSyncRunLog(
                    profileID: profile.id,
                    profileName: profile.name,
                    outcome: .aborted,
                    durationSeconds: Date().timeIntervalSince(start),
                    summaryMessage: "Aborted by mass-delete circuit breaker (\(warning.pendingDeleteCount) files)."
                )
                try? store.appendRunLog(abortedLog)
                throw DriveSyncPreflightError.massDeleteConfirmationRequired(warning)
            }

            var copied = 0
            var updated = 0
            var deleted = 0
            var bytesTransferred: Int64 = 0
            var errors: [String] = []
            let totalOps = prepared.plan.operations.count

            for (idx, op) in prepared.plan.operations.enumerated() {
                try Task.checkCancellation()

                // Verify both roots are still mounted before each operation (graceful unplug protection)
                let fm = FileManager.default
                guard fm.fileExists(atPath: prepared.primaryRootURL.path),
                      fm.fileExists(atPath: prepared.secondaryRootURL.path) else {
                    throw ExternalDriveError.diskutilFailed("Drive disconnected mid-sync at \(op.relativePath).")
                }

                let elapsed = max(0.001, Date().timeIntervalSince(start))
                onProgress?(DriveSyncProgress(
                    phase: "Syncing \(profile.name)…",
                    currentPath: op.relativePath,
                    completedFiles: idx,
                    totalFiles: totalOps,
                    bytesTransferred: bytesTransferred,
                    bytesPerSecond: Double(bytesTransferred) / elapsed
                ))

                do {
                    switch op.kind {
                    case .copyRight, .updateRight, .copyLeft, .updateLeft:
                        if let src = op.sourceURL {
                            let fileSize = (try? src.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                            try atomicCopyFile(from: src, to: op.targetURL)
                            bytesTransferred += fileSize
                            if op.kind == .copyRight || op.kind == .copyLeft {
                                copied += 1
                            } else {
                                updated += 1
                            }
                        }
                    case .trashRight, .trashLeft:
                        try fileProvider.trashItem(at: op.targetURL)
                        deleted += 1
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    errors.append("\(op.relativePath): \(error.localizedDescription)")
                }
            }

            let elapsed = max(0.001, Date().timeIntervalSince(start))
            onProgress?(DriveSyncProgress(
                phase: "Finalizing…",
                currentPath: "",
                completedFiles: totalOps,
                totalFiles: totalOps,
                bytesTransferred: bytesTransferred,
                bytesPerSecond: Double(bytesTransferred) / elapsed
            ))

            // Optional Post-Sync Jellyfin Scan, Validation & Custom Command (runs while drives are still mounted)
            var postSyncNotes: [String] = []
            let savedConfig = store.load().jellyfinConfig
            let jfAPIKey = JellyfinKeychainStore().loadAPIKey()

            if profile.triggerJellyfinScan && savedConfig.isEnabled && !jfAPIKey.isEmpty {
                onProgress?(DriveSyncProgress(phase: "Triggering Jellyfin library scan…", currentPath: "", completedFiles: totalOps, totalFiles: totalOps, bytesTransferred: bytesTransferred, bytesPerSecond: Double(bytesTransferred) / elapsed))
                do {
                    try await jellyfinService.triggerLibraryScan(serverURL: savedConfig.serverURL, apiKey: jfAPIKey)
                    postSyncNotes.append("Jellyfin scan triggered")
                } catch {
                    errors.append("Jellyfin scan: \(error.localizedDescription)")
                }
            }

            if profile.runJellyfinValidation && savedConfig.isEnabled && !jfAPIKey.isEmpty {
                onProgress?(DriveSyncProgress(phase: "Validating Jellyfin library…", currentPath: "", completedFiles: totalOps, totalFiles: totalOps, bytesTransferred: bytesTransferred, bytesPerSecond: Double(bytesTransferred) / elapsed))
                do {
                    let report = try await jellyfinService.validateLibrary(
                        serverURL: savedConfig.serverURL,
                        apiKey: jfAPIKey,
                        mediaRootURL: prepared.primaryRootURL
                    )
                    postSyncNotes.append("Jellyfin: \(report.diskCount) on disk, \(report.indexedCount) indexed")
                } catch {
                    errors.append("Jellyfin validation: \(error.localizedDescription)")
                }
            }

            let trimmedHook = profile.postSyncCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedHook.isEmpty {
                onProgress?(DriveSyncProgress(phase: "Running post-sync command…", currentPath: trimmedHook, completedFiles: totalOps, totalFiles: totalOps, bytesTransferred: bytesTransferred, bytesPerSecond: Double(bytesTransferred) / elapsed))
                do {
                    try await runPostSyncCommand(trimmedHook)
                    postSyncNotes.append("Post-sync hook succeeded")
                } catch {
                    errors.append("Post-sync hook: \(error.localizedDescription)")
                }
            }

            if profile.autoUnmountAfterSync && !keepMountedOverride {
                if let primaryDrive = drives.first(where: { $0.id == profile.primaryDriveID }) {
                    try? await driveController.unmountVolume(uuid: primaryDrive.volumeUUID, force: false)
                }
                if let secondaryDrive = drives.first(where: { $0.id == profile.secondaryDriveID }) {
                    try? await driveController.unmountVolume(uuid: secondaryDrive.volumeUUID, force: false)
                }
            }

            let postSuffix = postSyncNotes.isEmpty ? "" : " · " + postSyncNotes.joined(separator: " · ")
            let outcome: DriveSyncOutcome = errors.isEmpty ? .success : .failed
            let log = DriveSyncRunLog(
                profileID: profile.id,
                profileName: profile.name,
                outcome: outcome,
                durationSeconds: Date().timeIntervalSince(start),
                filesCopied: copied,
                filesUpdated: updated,
                filesDeleted: deleted,
                bytesTransferred: bytesTransferred,
                skippedOrErrorPaths: errors,
                summaryMessage: errors.isEmpty
                    ? "Copied \(copied), updated \(updated), deleted \(deleted).\(postSuffix)"
                    : "Completed with \(errors.count) error(s). Copied \(copied), updated \(updated), deleted \(deleted).\(postSuffix)"
            )
            try? store.appendRunLog(log)
            return log
        } catch is CancellationError {
            let log = DriveSyncRunLog(
                profileID: profile.id,
                profileName: profile.name,
                outcome: .cancelled,
                durationSeconds: Date().timeIntervalSince(start),
                summaryMessage: "Backup cancelled by user."
            )
            try? store.appendRunLog(log)
            throw CancellationError()
        } catch let preflight as DriveSyncPreflightError {
            if case .massDeleteConfirmationRequired = preflight {
                throw preflight
            }
            let log = DriveSyncRunLog(
                profileID: profile.id,
                profileName: profile.name,
                outcome: .aborted,
                durationSeconds: Date().timeIntervalSince(start),
                summaryMessage: preflight.localizedDescription
            )
            try? store.appendRunLog(log)
            throw preflight
        } catch {
            let log = DriveSyncRunLog(
                profileID: profile.id,
                profileName: profile.name,
                outcome: .failed,
                durationSeconds: Date().timeIntervalSince(start),
                summaryMessage: error.localizedDescription
            )
            try? store.appendRunLog(log)
            throw error
        }
    }

    private func runPostSyncCommand(_ command: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
                proc.arguments = ["-lc", command]
                let errPipe = Pipe()
                proc.standardError = errPipe
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let msg = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(throwing: ExternalDriveError.diskutilFailed(msg?.isEmpty == false ? msg! : "Post-sync command exited with status \(proc.terminationStatus)"))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Copies via a temporary sibling file and atomically replaces destination so cancellation never leaves a partial/corrupted file.
    private func atomicCopyFile(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        let parent = dst.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        let tempURL = parent.appendingPathComponent(".mediamanager-tmp-\(UUID().uuidString)")
        defer {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
        }
        try fm.copyItem(at: src, to: tempURL)
        try Task.checkCancellation()
        if fm.fileExists(atPath: dst.path) {
            _ = try fm.replaceItemAt(dst, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: dst)
        }
    }

    private func resolveSubpath(mountPoint: String, subpath: String) -> URL {
        let base = URL(fileURLWithPath: mountPoint, isDirectory: true)
        let trimmed = subpath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return trimmed.isEmpty ? base : base.appendingPathComponent(trimmed, isDirectory: true)
    }

    private func countFiles(in nodes: [DiffNode]) -> (primaryFiles: Int, secondaryFiles: Int) {
        var primary = 0
        var secondary = 0
        func visit(_ list: [DiffNode]) {
            for node in list {
                if node.status == .excluded { continue }
                if node.isDirectory {
                    visit(node.children)
                } else {
                    if node.left != nil { primary += 1 }
                    if node.right != nil { secondary += 1 }
                }
            }
        }
        visit(nodes)
        return (primary, secondary)
    }
}
