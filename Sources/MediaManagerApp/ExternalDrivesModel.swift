import AppKit
import MediaManagerCore
import SwiftUI

struct BusyVolumeAlert: Identifiable {
    let id = UUID()
    let drive: RegisteredDrive
    let mountPoint: String
    let blockers: [VolumeBlocker]
}

struct PendingMassDeleteConfirmation: Identifiable {
    let id = UUID()
    let profile: DriveSyncProfile
    let warning: MassDeleteWarning
}

@MainActor
@Observable
final class ExternalDrivesModel {
    var registeredDrives: [RegisteredDrive] = []
    var syncProfiles: [DriveSyncProfile] = []
    var runHistory: [DriveSyncRunLog] = []
    var jellyfinConfig: JellyfinConfiguration = JellyfinConfiguration()
    var jellyfinStatus: JellyfinServerStatus?
    var isJellyfinBusy = false
    var jellyfinValidationReport: JellyfinValidationReport?
    var jellyfinCollectionSuggestions: [JellyfinCollectionSuggestion] = []
    var showJellyfinCollectionsPanel = false
    var discoveredVolumes: [DiscoveredVolume] = []
    var liveStates: [DriveLiveState] = []
    var isRefreshing = false
    var statusMessage: String?

    var activeSyncProfileID: UUID?
    var activeSyncProgress: DriveSyncProgress?
    var busyAlert: BusyVolumeAlert?
    var pendingMassDelete: PendingMassDeleteConfirmation?
    var pendingDryRunPreview: PreparedDriveSyncPlan?
    var dryRunResultLog: DriveSyncRunLog?

    private let store = ExternalDriveStore()
    private let service = ExternalDriveService()
    private let fstabHelper = FstabHelper()
    let jellyfinService = JellyfinService()
    let jellyfinKeychain = JellyfinKeychainStore()
    private let orchestrator: DriveSyncOrchestrator
    private var daObserver: DiskArbitrationObserver?
    private var hasStartedMonitoring = false
    private var syncTask: Task<Void, Never>?
    private var busyDriveIDs: [UUID: [VolumeBlocker]] = [:]

    init() {
        self.orchestrator = DriveSyncOrchestrator(
            driveController: service,
            fileProvider: LocalFileSystemProvider(),
            store: store
        )
        let saved = store.load()
        self.registeredDrives = saved.drives
        self.syncProfiles = saved.profiles
        self.runHistory = saved.runHistory
        self.jellyfinConfig = saved.jellyfinConfig
        // Do NOT start DiskArbitration or scan disks at app launch so external HDDs stay spun down
        // until the user explicitly opens the External Drives panel.
    }

    var shouldShowJellyfinSection: Bool {
        guard jellyfinConfig.isEnabled else { return false }
        if jellyfinStatus?.isInstalledLocally == true || jellyfinStatus?.isOnline == true {
            return true
        }
        return !jellyfinKeychain.loadAPIKey().isEmpty
    }

    var linkedJellyfinDriveState: DriveLiveState? {
        liveStates.first { $0.drive.isJellyfinMediaDrive }
            ?? liveStates.first { $0.drive.role == .primary }
    }

    func startMonitoringIfNeeded() {
        guard !hasStartedMonitoring else { return }
        hasStartedMonitoring = true
        let startedAt = Date()
        self.daObserver = DiskArbitrationObserver { [weak self] in
            // Ignore the initial burst of appeared callbacks fired right when DASession starts
            guard Date().timeIntervalSince(startedAt) > 1.2 else { return }
            Task { @MainActor [weak self] in
                await self?.refreshDrives()
            }
        }
        self.daObserver?.start()
    }

    var unregisteredExternalVolumes: [DiscoveredVolume] {
        let registeredUUIDs = Set(registeredDrives.map { $0.volumeUUID.uppercased() })
        return discoveredVolumes.filter { vol in
            !registeredUUIDs.contains(vol.volumeUUID.uppercased())
        }
    }

    var mountedRegisteredCount: Int {
        liveStates.filter { $0.status == .mounted || $0.status == .busyBlocked }.count
    }

    func persist() {
        let state = PersistedExternalDrives(
            drives: registeredDrives,
            profiles: syncProfiles,
            runHistory: runHistory,
            jellyfinConfig: jellyfinConfig
        )
        try? store.save(state)
    }

    func refreshDrives() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let volumes = try await service.discoverVolumes()
            self.discoveredVolumes = volumes
            let fstabContents = fstabHelper.readFstabContents()
            let now = Date()

            var updatedDrives = registeredDrives
            var states: [DriveLiveState] = []

            for idx in updatedDrives.indices {
                let drive = updatedDrives[idx]
                let vol = volumes.first { $0.volumeUUID.caseInsensitiveCompare(drive.volumeUUID) == .orderedSame }
                if let vol {
                    updatedDrives[idx].lastSeenAt = now
                    if updatedDrives[idx].filesystemType.isEmpty {
                        updatedDrives[idx].filesystemType = vol.filesystemType
                    }
                    if !vol.isMounted {
                        busyDriveIDs.removeValue(forKey: drive.id)
                    }
                } else {
                    busyDriveIDs.removeValue(forKey: drive.id)
                }

                let blockers = busyDriveIDs[drive.id] ?? []
                let status: DriveConnectionStatus
                if !blockers.isEmpty && vol?.isMounted == true {
                    status = .busyBlocked
                } else if let vol {
                    status = vol.isMounted ? .mounted : .unmountedConnected
                } else {
                    status = .disconnected
                }

                let hasNoAuto = fstabHelper.hasNoAutoRule(volumeUUID: drive.volumeUUID, fstabContents: fstabContents)
                states.append(DriveLiveState(
                    drive: updatedDrives[idx],
                    volume: vol,
                    status: status,
                    hasNoAutoRule: hasNoAuto,
                    blockers: blockers
                ))
            }

            self.registeredDrives = updatedDrives
            self.liveStates = states
            persist()
            await refreshJellyfinStatus()
        } catch {
            statusMessage = "Drive refresh failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Drive Registry

    func registerDrive(_ drive: RegisteredDrive) {
        if let idx = registeredDrives.firstIndex(where: { $0.id == drive.id }) {
            registeredDrives[idx] = drive
        } else {
            registeredDrives.append(drive)
        }
        persist()
        Task { await refreshDrives() }
    }

    func removeDrive(_ driveID: UUID) {
        registeredDrives.removeAll { $0.id == driveID }
        syncProfiles.removeAll { $0.primaryDriveID == driveID || $0.secondaryDriveID == driveID }
        busyDriveIDs.removeValue(forKey: driveID)
        persist()
        Task { await refreshDrives() }
    }

    func createSentinelFile(for state: DriveLiveState) {
        guard let mountPoint = state.volume?.mountPoint else {
            statusMessage = "Mount '\(state.drive.label)' first to create sentinel file."
            return
        }
        let sentinelURL = URL(fileURLWithPath: mountPoint).appendingPathComponent(state.drive.sentinelFilename)
        do {
            try "Media Manager sentinel — do not delete.\n".write(to: sentinelURL, atomically: true, encoding: .utf8)
            statusMessage = "Created \(state.drive.sentinelFilename) on \(state.drive.label)."
        } catch {
            statusMessage = "Failed to create sentinel: \(error.localizedDescription)"
        }
    }

    // MARK: - Mount / Unmount / Eject

    func mountDrive(_ drive: RegisteredDrive) {
        Task {
            do {
                try await service.mountVolume(uuid: drive.volumeUUID)
                busyDriveIDs.removeValue(forKey: drive.id)
                statusMessage = "Mounted \(drive.label)."
                await refreshDrives()
            } catch {
                statusMessage = "Mount failed for \(drive.label): \(error.localizedDescription)"
            }
        }
    }

    func unmountDrive(_ drive: RegisteredDrive, force: Bool = false) {
        Task {
            do {
                try await service.unmountVolume(uuid: drive.volumeUUID, force: force)
                busyDriveIDs.removeValue(forKey: drive.id)
                statusMessage = force ? "Force-unmounted \(drive.label)." : "Unmounted \(drive.label)."
                await refreshDrives()
            } catch let driveErr as ExternalDriveError {
                if case .volumeBusy(let mountPoint, let blockers) = driveErr {
                    busyDriveIDs[drive.id] = blockers
                    busyAlert = BusyVolumeAlert(drive: drive, mountPoint: mountPoint, blockers: blockers)
                    await refreshDrives()
                } else {
                    statusMessage = "Unmount failed for \(drive.label): \(driveErr.localizedDescription)"
                }
            } catch {
                statusMessage = "Unmount failed for \(drive.label): \(error.localizedDescription)"
            }
        }
    }

    func ejectDrive(_ drive: RegisteredDrive) {
        Task {
            do {
                try await service.ejectVolume(uuid: drive.volumeUUID)
                busyDriveIDs.removeValue(forKey: drive.id)
                statusMessage = "Ejected \(drive.label)."
                await refreshDrives()
            } catch let driveErr as ExternalDriveError {
                if case .volumeBusy(let mountPoint, let blockers) = driveErr {
                    busyDriveIDs[drive.id] = blockers
                    busyAlert = BusyVolumeAlert(drive: drive, mountPoint: mountPoint, blockers: blockers)
                    await refreshDrives()
                } else {
                    statusMessage = "Eject failed for \(drive.label): \(driveErr.localizedDescription)"
                }
            } catch {
                statusMessage = "Eject failed for \(drive.label): \(error.localizedDescription)"
            }
        }
    }

    func mountPrimaryOnlyWatchMode() {
        let primaries = registeredDrives.filter { $0.role == .primary }
        guard !primaries.isEmpty else {
            statusMessage = "No drive tagged with role 'Primary' yet."
            return
        }
        Task {
            var mountedNames: [String] = []
            for drive in primaries {
                do {
                    try await service.mountVolume(uuid: drive.volumeUUID)
                    mountedNames.append(drive.label)
                } catch {
                    statusMessage = "Watch Mode mount failed for \(drive.label): \(error.localizedDescription)"
                }
            }
            if !mountedNames.isEmpty {
                statusMessage = "Watch Mode ready: mounted \(mountedNames.joined(separator: ", "))."
            }
            await refreshDrives()
        }
    }

    func unmountAllRegistered() {
        let mounted = liveStates.filter { $0.status == .mounted || $0.status == .busyBlocked }.map(\.drive)
        guard !mounted.isEmpty else {
            statusMessage = "All registered drives are already unmounted."
            return
        }
        Task {
            for drive in mounted {
                do {
                    try await service.unmountVolume(uuid: drive.volumeUUID, force: false)
                    busyDriveIDs.removeValue(forKey: drive.id)
                } catch let driveErr as ExternalDriveError {
                    if case .volumeBusy(let mountPoint, let blockers) = driveErr {
                        busyDriveIDs[drive.id] = blockers
                        busyAlert = BusyVolumeAlert(drive: drive, mountPoint: mountPoint, blockers: blockers)
                    }
                } catch {
                    statusMessage = "Unmount failed for \(drive.label): \(error.localizedDescription)"
                }
            }
            await refreshDrives()
        }
    }

    func mountPair(for profile: DriveSyncProfile) {
        let pair = [profile.primaryDriveID, profile.secondaryDriveID].compactMap { id in
            registeredDrives.first { $0.id == id }
        }
        Task {
            for drive in pair {
                try? await service.mountVolume(uuid: drive.volumeUUID)
            }
            statusMessage = "Mounted pair for '\(profile.name)'."
            await refreshDrives()
        }
    }

    func unmountPair(for profile: DriveSyncProfile) {
        let pair = [profile.primaryDriveID, profile.secondaryDriveID].compactMap { id in
            registeredDrives.first { $0.id == id }
        }
        Task {
            for drive in pair {
                do {
                    try await service.unmountVolume(uuid: drive.volumeUUID, force: false)
                    busyDriveIDs.removeValue(forKey: drive.id)
                } catch let driveErr as ExternalDriveError {
                    if case .volumeBusy(let mountPoint, let blockers) = driveErr {
                        busyDriveIDs[drive.id] = blockers
                        busyAlert = BusyVolumeAlert(drive: drive, mountPoint: mountPoint, blockers: blockers)
                    }
                } catch {
                    statusMessage = "Unmount failed for \(drive.label): \(error.localizedDescription)"
                }
            }
            await refreshDrives()
        }
    }

    // MARK: - /etc/fstab Helper

    func fstabLine(for drive: RegisteredDrive) -> String {
        fstabHelper.generateLine(volumeUUID: drive.volumeUUID, filesystemType: drive.filesystemType)
    }

    func vifsInstructions(for drive: RegisteredDrive) -> String {
        fstabHelper.vifsInstructions(for: drive.volumeUUID, filesystemType: drive.filesystemType)
    }

    func applyNoAutoRule(for drive: RegisteredDrive) async throws {
        try await fstabHelper.applyNoAutoRuleWithAdminElevation(
            volumeUUID: drive.volumeUUID,
            filesystemType: drive.filesystemType
        )
        statusMessage = "Enabled quiet manual mount (noauto) for \(drive.label)."
        await refreshDrives()
    }

    func removeNoAutoRule(for drive: RegisteredDrive) async throws {
        try await fstabHelper.removeNoAutoRuleWithAdminElevation(volumeUUID: drive.volumeUUID)
        statusMessage = "Restored standard macOS auto-mount for \(drive.label)."
        await refreshDrives()
    }

    // MARK: - Sync Profiles & Execution

    func saveProfile(_ profile: DriveSyncProfile) {
        if let idx = syncProfiles.firstIndex(where: { $0.id == profile.id }) {
            syncProfiles[idx] = profile
        } else {
            syncProfiles.append(profile)
        }
        persist()
    }

    func deleteProfile(_ profileID: UUID) {
        syncProfiles.removeAll { $0.id == profileID }
        persist()
    }

    func logs(for profileID: UUID) -> [DriveSyncRunLog] {
        runHistory.filter { $0.profileID == profileID }
    }

    func runPrimaryBackupQuickAction() {
        guard let first = syncProfiles.first else {
            statusMessage = "Create a Sync Profile first to run a backup."
            return
        }
        runProfile(first, dryRun: first.dryRunBeforeWrite, allowMassDelete: false)
    }

    func addExclusion(_ pattern: String, to profileID: UUID) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = syncProfiles.firstIndex(where: { $0.id == profileID }) else { return }
        if !syncProfiles[idx].customExclusions.contains(trimmed) {
            syncProfiles[idx].customExclusions.append(trimmed)
            persist()
        }
        // Also prune matching operations live from any open dry-run preview
        if let preview = pendingDryRunPreview, preview.profile.id == profileID {
            let remaining = preview.plan.operations.filter { $0.relativePath != trimmed && $0.name != trimmed }
            let addedExcluded = preview.plan.operations
                .filter { $0.relativePath == trimmed || $0.name == trimmed }
                .map { ExcludedPlanItem(relativePath: $0.relativePath, rulePattern: trimmed) }
            let updatedPlan = SyncPlan(
                mode: preview.plan.mode,
                operations: remaining,
                excludedItems: preview.plan.excludedItems + addedExcluded,
                protectedCount: preview.plan.protectedCount + addedExcluded.count
            )
            pendingDryRunPreview = PreparedDriveSyncPlan(
                profile: syncProfiles[idx],
                primaryRootURL: preview.primaryRootURL,
                secondaryRootURL: preview.secondaryRootURL,
                plan: updatedPlan,
                totalTargetFileCount: preview.totalTargetFileCount,
                massDeleteWarning: preview.massDeleteWarning
            )
        }
        statusMessage = "Excluded '\(trimmed)' from \(syncProfiles[idx].name)."
    }

    func removeExclusion(_ pattern: String, from profileID: UUID) {
        guard let idx = syncProfiles.firstIndex(where: { $0.id == profileID }) else { return }
        syncProfiles[idx].customExclusions.removeAll { $0 == pattern }
        persist()
        if let preview = pendingDryRunPreview, preview.profile.id == profileID {
            pendingDryRunPreview = PreparedDriveSyncPlan(
                profile: syncProfiles[idx],
                primaryRootURL: preview.primaryRootURL,
                secondaryRootURL: preview.secondaryRootURL,
                plan: preview.plan,
                totalTargetFileCount: preview.totalTargetFileCount,
                massDeleteWarning: preview.massDeleteWarning
            )
        }
    }

    func runProfile(_ profile: DriveSyncProfile, dryRun: Bool, allowMassDelete: Bool = false) {
        syncTask?.cancel()
        activeSyncProfileID = profile.id
        activeSyncProgress = DriveSyncProgress(
            phase: dryRun ? "Preparing dry run…" : "Starting backup…",
            currentPath: "",
            completedFiles: 0,
            totalFiles: 0,
            bytesTransferred: 0,
            bytesPerSecond: 0
        )

        let drivesSnapshot = registeredDrives
        syncTask = Task { [weak self] in
            guard let self else { return }
            do {
                if dryRun {
                    let start = Date()
                    let prepared = try await self.orchestrator.preparePlan(
                        profile: profile,
                        drives: drivesSnapshot
                    ) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.activeSyncProgress = progress
                        }
                    }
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
                    try? self.store.appendRunLog(log)
                    self.runHistory = self.store.load().runHistory
                    self.dryRunResultLog = log
                    self.pendingDryRunPreview = prepared
                    self.statusMessage = "\(profile.name): \(log.summaryMessage)"
                } else {
                    let log = try await self.orchestrator.executeBackup(
                        profile: profile,
                        drives: drivesSnapshot,
                        dryRun: false,
                        keepMountedOverride: false,
                        allowMassDelete: allowMassDelete
                    ) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.activeSyncProgress = progress
                        }
                    }
                    self.runHistory = self.store.load().runHistory
                    self.statusMessage = "\(profile.name): \(log.summaryMessage)"
                }
            } catch let preflight as DriveSyncPreflightError {
                self.runHistory = self.store.load().runHistory
                if case .massDeleteConfirmationRequired(let warning) = preflight {
                    self.pendingMassDelete = PendingMassDeleteConfirmation(profile: profile, warning: warning)
                } else {
                    self.statusMessage = preflight.localizedDescription
                }
            } catch is CancellationError {
                self.runHistory = self.store.load().runHistory
                self.statusMessage = "Backup cancelled cleanly."
            } catch {
                self.runHistory = self.store.load().runHistory
                self.statusMessage = "Backup error: \(error.localizedDescription)"
            }

            self.activeSyncProfileID = nil
            self.activeSyncProgress = nil
            await self.refreshDrives()
        }
    }

    func cancelActiveSync() {
        syncTask?.cancel()
    }

    // MARK: - Jellyfin Integration

    func refreshJellyfinStatus() async {
        jellyfinStatus = await jellyfinService.checkServerStatus(serverURL: jellyfinConfig.serverURL)
    }

    func startJellyfin() {
        Task {
            isJellyfinBusy = true
            statusMessage = "Starting Jellyfin…"
            defer { isJellyfinBusy = false }
            do {
                try await jellyfinService.startLocalJellyfin()
                // Poll up to 20s for Jellyfin (.NET server) to finish booting and bind its HTTP port
                for _ in 0..<20 {
                    try? await Task.sleep(for: .seconds(1))
                    await refreshJellyfinStatus()
                    if jellyfinStatus?.isOnline == true {
                        let name = jellyfinStatus?.serverName ?? "Jellyfin"
                        let ver = jellyfinStatus?.version.map { " v\($0)" } ?? ""
                        statusMessage = "\(name)\(ver) is online."
                        return
                    }
                }
                statusMessage = "Launched Jellyfin, but it hasn't responded at \(jellyfinConfig.serverURL) yet. Click Refresh once it finishes starting."
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    func stopJellyfin() {
        Task {
            isJellyfinBusy = true
            statusMessage = "Stopping Jellyfin…"
            defer { isJellyfinBusy = false }
            do {
                try await jellyfinService.stopLocalJellyfin()
                for _ in 0..<6 {
                    await refreshJellyfinStatus()
                    if jellyfinStatus?.isOnline != true {
                        statusMessage = "Jellyfin server stopped."
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(600))
                }
                statusMessage = "Sent stop signal to Jellyfin."
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    func openJellyfinWebUI() {
        let base = jellyfinConfig.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: base) else { return }
        NSWorkspace.shared.open(url)
    }

    func showJellyfinLogsInFinder() {
        let logDir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/jellyfin/log", isDirectory: true)
        let fallbackDir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/jellyfin", isDirectory: true)
        if FileManager.default.fileExists(atPath: logDir.path) {
            NSWorkspace.shared.open(logDir)
        } else if FileManager.default.fileExists(atPath: fallbackDir.path) {
            NSWorkspace.shared.open(fallbackDir)
        } else {
            statusMessage = "Jellyfin log directory not found."
        }
    }

    func restartJellyfin() {
        Task {
            isJellyfinBusy = true
            statusMessage = "Restarting Jellyfin…"
            defer { isJellyfinBusy = false }
            do {
                try await jellyfinService.stopLocalJellyfin()
                try? await Task.sleep(for: .seconds(1))
                try await jellyfinService.startLocalJellyfin()
                for _ in 0..<20 {
                    try? await Task.sleep(for: .seconds(1))
                    await refreshJellyfinStatus()
                    if jellyfinStatus?.isOnline == true {
                        let name = jellyfinStatus?.serverName ?? "Jellyfin"
                        statusMessage = "\(name) restarted and is online."
                        return
                    }
                }
                statusMessage = "Restarted Jellyfin (still starting up…)."
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    func stopJellyfinAndRetryUnmount(for drive: RegisteredDrive) {
        Task {
            isJellyfinBusy = true
            try? await jellyfinService.stopLocalJellyfin()
            await refreshJellyfinStatus()
            isJellyfinBusy = false
            unmountDrive(drive, force: false)
        }
    }

    func triggerJellyfinScan() {
        Task {
            isJellyfinBusy = true
            defer { isJellyfinBusy = false }
            do {
                try await jellyfinService.triggerLibraryScan(
                    serverURL: jellyfinConfig.serverURL,
                    apiKey: jellyfinKeychain.loadAPIKey()
                )
                statusMessage = "Jellyfin library scan triggered."
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    func runJellyfinValidation() {
        guard let linked = linkedJellyfinDriveState, let mountPoint = linked.volume?.mountPoint else {
            statusMessage = "Mount and link your Jellyfin media drive first."
            return
        }
        let baseURL = URL(fileURLWithPath: mountPoint, isDirectory: true)
        let sub = jellyfinConfig.mediaSubpath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let mediaURL = sub.isEmpty ? baseURL : baseURL.appendingPathComponent(sub, isDirectory: true)

        Task {
            isJellyfinBusy = true
            defer { isJellyfinBusy = false }
            do {
                let report = try await jellyfinService.validateLibrary(
                    serverURL: jellyfinConfig.serverURL,
                    apiKey: jellyfinKeychain.loadAPIKey(),
                    mediaRootURL: mediaURL
                )
                jellyfinValidationReport = report
                showJellyfinCollectionsPanel = false
                statusMessage = report.isInSync
                    ? "Jellyfin library matches disk (\(report.diskCount) movies)."
                    : "Jellyfin validation: \(report.missingFromJellyfin.count) unindexed, \(report.orphanedInJellyfin.count) orphaned."
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    func auditJellyfinCollections() {
        Task {
            isJellyfinBusy = true
            defer { isJellyfinBusy = false }
            do {
                let suggestions = try await jellyfinService.auditFranchiseCollections(
                    serverURL: jellyfinConfig.serverURL,
                    apiKey: jellyfinKeychain.loadAPIKey()
                )
                jellyfinCollectionSuggestions = suggestions
                showJellyfinCollectionsPanel = true
                jellyfinValidationReport = nil
                statusMessage = suggestions.isEmpty
                    ? "All detected franchise collections are up to date."
                    : "Found \(suggestions.count) franchise collection update(s)."
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    func createJellyfinCollection(_ suggestion: JellyfinCollectionSuggestion) {
        Task {
            isJellyfinBusy = true
            defer { isJellyfinBusy = false }
            do {
                try await jellyfinService.createOrUpdateCollection(
                    serverURL: jellyfinConfig.serverURL,
                    apiKey: jellyfinKeychain.loadAPIKey(),
                    suggestion: suggestion
                )
                jellyfinCollectionSuggestions.removeAll { $0.id == suggestion.id }
                statusMessage = "Updated Jellyfin collection: \(suggestion.name)."
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}
