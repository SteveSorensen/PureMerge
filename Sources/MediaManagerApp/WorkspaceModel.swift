import AppKit
import MediaManagerCore
import Quartz
import SwiftUI

struct PendingMoveRequest: Identifiable {
    let id = UUID()
    let nodes: [DiffNode]
    let toRight: Bool
    let usesRclone: Bool
    let sourceDisplay: String
    let destinationDisplay: String
    let jellyfinChecked: Bool
    let affectedLibraries: [(library: JellyfinVirtualFolder, matchedLocation: String)]
    let suggestedNewJellyfinPath: String
}

@MainActor
@Observable
final class WorkspaceModel {
    enum MainSection: Equatable {
        case compare
        case externalDrives
        case mediaMigration
        case cloudEvict
        case systemCare
    }

    var activeSection: MainSection = .compare
    let externalDrives = ExternalDrivesModel()
    let mediaMigration = MediaMigrationModel()
    let cloudEvict = CloudEvictModel()
    let systemCare = SystemCareModel()
    var mediaMigrationAvailability: MediaMigrationAvailability = MediaMigrationAvailability(
        hasExternalDrives: false,
        hasGoogleDriveRclone: false,
        hasJellyfin: false
    )
    var isCloudEvictAvailable: Bool = false
    let rcloneService = RcloneService()
    var rcloneRemotes: [RcloneRemote] = []
    var remoteQuotas: [String: RcloneQuota] = [:]
    var pendingDropURL: URL?

    var sessions: [CompareSession] = []
    var globalRules: [ExclusionRule] = ExclusionRule.defaultGlobalRules
    var theme: MediaManagerTheme = .default
    var aiConfig: AIConfiguration = AIConfiguration()
    var selectedSessionID: UUID?
    var sessionDiffCounts: [UUID: Int] = [:]
    var sessionOfflineStatus: [UUID: Bool] = [:]

    var currentResult: CompareResult?
    var isComparing = false
    var isSyncing = false
    var syncProgress: (completed: Int, total: Int)?
    var toastMessage: String?

    var filterTab: FilterTab = .changes
    var searchText = ""
    var showExcluded = false
    var rulesEnabled = true
    var showSizeColumn = true
    var showDateColumn = true
    var showFolderCounts = true

    // General preferences (persisted in UserDefaults)
    var defaultCompareMode: CompareMode {
        didSet { UserDefaults.standard.set(defaultCompareMode.rawValue, forKey: "mediaManager.defaultCompareMode") }
    }
    var defaultFilterTab: FilterTab {
        didSet { UserDefaults.standard.set(defaultFilterTab.rawValue, forKey: "mediaManager.defaultFilterTab") }
    }
    var startFoldersCollapsed: Bool {
        didSet { UserDefaults.standard.set(startFoldersCollapsed, forKey: "mediaManager.startFoldersCollapsed") }
    }
    var autoRefreshEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoRefreshEnabled, forKey: "mediaManager.autoRefreshEnabled")
            restartWatcherForSelectedSession()
        }
    }

    var collapsedDirectories: Set<String> = []
    private var initializedCollapseSessionID: UUID?
    var selectedNodeIDs: Set<String> = []
    var pendingSyncPlan: SyncPlan?
    var pendingMoveRequest: PendingMoveRequest?
    var showAIModal = false
    var showMissingAPIKeysSheet = false
    var renamingSessionID: UUID?

    var isJellyfinKeyMissing: Bool {
        externalDrives.jellyfinConfig.isEnabled
            && JellyfinService().detectLocalInstallation().installed
            && externalDrives.jellyfinKeychain.loadAPIKey().isEmpty
    }

    var isAIKeyMissing: Bool {
        aiConfig.isEnabled
            && aiConfig.provider.requiresAPIKey
            && KeychainStore().loadAPIKey(for: aiConfig.provider).isEmpty
    }

    func checkMissingAPIKeysOnLaunch() {
        if isJellyfinKeyMissing || isAIKeyMissing {
            showMissingAPIKeysSheet = true
        }
    }

    // File-level Diff & Hunk Merge state
    var activeFileDiffNode: DiffNode?
    var activeFileHunks: [DiffHunk] = []
    var activeFileError: String?
    var textCompareOptions = TextCompareOptions()
    var hasUnsavedFileChanges = false
    private var fileUndoStack: [[DiffHunk]] = []
    private var fileRedoStack: [[DiffHunk]] = []
    private var activeLeftRawText = ""
    private var activeRightRawText = ""
    var aiDiffSummary: String?
    var aiSyncAudit: String?
    var isRunningAI = false

    var canUndoFileEdit: Bool { !fileUndoStack.isEmpty }
    var canRedoFileEdit: Bool { !fileRedoStack.isEmpty }

    private let store = SessionStore()
    private let compareEngine = CompareEngine()
    private let syncEngine = SyncEngine()
    private let lineDiffEngine = LineDiffEngine()
    private let aiService = AIService()
    private var directoryWatcher: DirectoryWatcher?
    private var compareTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    enum FilterTab: String, CaseIterable {
        case changes, all, diffs, leftOnly, rightOnly, same

        var label: String {
            switch self {
            case .changes: return "Changes Only"
            case .all: return "All Files"
            case .diffs: return "Modified"
            case .leftOnly: return "Left Only"
            case .rightOnly: return "Right Only"
            case .same: return "Same"
            }
        }
    }

    init() {
        let ud = UserDefaults.standard
        let savedCompareMode = ud.string(forKey: "mediaManager.defaultCompareMode").flatMap(CompareMode.init(rawValue:)) ?? .contentHash
        let savedFilterTab = ud.string(forKey: "mediaManager.defaultFilterTab").flatMap(FilterTab.init(rawValue:)) ?? .changes
        let savedStartCollapsed = ud.object(forKey: "mediaManager.startFoldersCollapsed") as? Bool ?? true
        let savedAutoRefresh = ud.object(forKey: "mediaManager.autoRefreshEnabled") as? Bool ?? true

        self.defaultCompareMode = savedCompareMode
        self.defaultFilterTab = savedFilterTab
        self.startFoldersCollapsed = savedStartCollapsed
        self.autoRefreshEnabled = savedAutoRefresh
        self.filterTab = savedFilterTab

        let loaded = store.load()
        self.sessions = loaded.sessions
        self.globalRules = loaded.globalRules.isEmpty ? ExclusionRule.defaultGlobalRules : loaded.globalRules
        self.theme = loaded.theme
        self.aiConfig = loaded.aiConfig
        // Prefer a fast local session at launch so startup never blocks on /Volumes/ external drives or Google Drive
        let firstFastLocal = loaded.sessions.first { s in
            !s.leftPath.hasPrefix("/Volumes/")
                && !s.rightPath.hasPrefix("/Volumes/")
                && !RcloneEndpoint.isRemotePath(s.leftPath)
                && !RcloneEndpoint.isRemotePath(s.rightPath)
                && !RcloneEndpoint.isCloudStorageGoogleDrivePath(s.leftPath)
                && !RcloneEndpoint.isCloudStorageGoogleDrivePath(s.rightPath)
        }
        self.selectedSessionID = firstFastLocal?.id ?? loaded.sessions.first?.id

        self.directoryWatcher = DirectoryWatcher(debounceInterval: 0.45) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.autoRefreshEnabled, !self.isSyncing, !self.isComparing else { return }
                self.triggerCompare()
            }
        }
        self.mediaMigrationAvailability = MediaMigrationAvailability.detect(
            registeredDriveCount: externalDrives.registeredDrives.count
        )
        self.isCloudEvictAvailable = CloudEvictService.isAvailable()
        restartWatcherForSelectedSession()
    }

    func restartWatcherForSelectedSession() {
        guard autoRefreshEnabled, let session = selectedSession else {
            directoryWatcher?.stop()
            return
        }
        let localPaths = [session.leftPath, session.rightPath].filter { !RcloneEndpoint.isRemotePath($0) }
        if localPaths.isEmpty {
            directoryWatcher?.stop()
        } else {
            directoryWatcher?.watch(paths: localPaths)
        }
    }

    func refreshRcloneRemotes() async {
        guard rcloneService.isInstalled else {
            rcloneRemotes = []
            return
        }
        rcloneRemotes = (try? await rcloneService.listRemotes()) ?? []
    }

    func refreshRemoteQuotas(for session: CompareSession) {
        let remotes = Set([session.leftPath, session.rightPath].compactMap { RcloneEndpoint.remoteName(from: $0) })
        guard !remotes.isEmpty, rcloneService.isInstalled else { return }
        for remote in remotes {
            Task { [weak self] in
                guard let self else { return }
                if let quota = try? await self.rcloneService.fetchQuota(remoteName: remote) {
                    self.remoteQuotas[remote.lowercased()] = quota
                }
            }
        }
    }

    var savedSessions: [CompareSession] {
        sessions
            .filter(\.isSaved)
            .sorted { a, b in
                let aLocal = isFastLocalSession(a)
                let bLocal = isFastLocalSession(b)
                if aLocal != bLocal { return aLocal && !bLocal }
                return false
            }
    }

    private func isFastLocalSession(_ s: CompareSession) -> Bool {
        !isExternalVolumePath(s.leftPath)
            && !isExternalVolumePath(s.rightPath)
            && !RcloneEndpoint.isRemotePath(s.leftPath)
            && !RcloneEndpoint.isRemotePath(s.rightPath)
            && !RcloneEndpoint.isCloudStorageGoogleDrivePath(s.leftPath)
            && !RcloneEndpoint.isCloudStorageGoogleDrivePath(s.rightPath)
    }

    var recentSessions: [CompareSession] {
        sessions.filter { !$0.isSaved }
    }

    var selectedSession: CompareSession? {
        sessions.first(where: { $0.id == selectedSessionID })
    }

    var activeRulesForSelectedSession: [ExclusionRule] {
        guard rulesEnabled else { return [] }
        return globalRules + (selectedSession?.sessionRules ?? [])
    }

    var quickFolderPaths: [String] {
        var seen = Set<String>()
        var paths: [String] = []
        for s in sessions {
            for p in [s.leftPath, s.rightPath] where !p.isEmpty && seen.insert(p).inserted {
                paths.append(p)
            }
        }
        return paths
    }

    var allDirectoryIDs: Set<String> {
        guard let roots = currentResult?.roots else { return [] }
        var ids = Set<String>()
        func collect(_ nodes: [DiffNode]) {
            for node in nodes where node.isDirectory {
                ids.insert(node.id)
                collect(node.children)
            }
        }
        collect(roots)
        return ids
    }

    var areAllDirectoriesCollapsed: Bool {
        let all = allDirectoryIDs
        return !all.isEmpty && all.isSubset(of: collapsedDirectories)
    }

    func toggleCollapseAllDirectories() {
        if areAllDirectoriesCollapsed {
            collapsedDirectories.removeAll()
        } else {
            collapsedDirectories = allDirectoryIDs
        }
    }

    // MARK: - Session Management

    func isGoogleDrivePath(_ path: String) -> Bool {
        if RcloneEndpoint.isCloudStorageGoogleDrivePath(path) { return true }
        guard let remote = RcloneEndpoint.remoteName(from: path) else { return false }
        if let match = rcloneRemotes.first(where: { $0.name.caseInsensitiveCompare(remote) == .orderedSame }) {
            return match.isGoogleDrive
        }
        return remote.lowercased().contains("gdrive") || remote.lowercased().contains("google")
    }

    private func preferredPathOrRclone(for url: URL) -> (storedPath: String, label: String, bookmark: Data?) {
        if url.scheme == RcloneEndpoint.scheme {
            let spec = RcloneEndpoint.rcloneSpec(from: url) ?? url.absoluteString
            return (spec, RcloneEndpoint.displayLabel(for: spec), nil)
        }
        // Default Google Drive CloudStorage folders to direct rclone when a Google Drive remote is configured
        if let rcloneSpec = RcloneEndpoint.suggestedRcloneSpec(forCloudStoragePath: url.path, remotes: rcloneRemotes) {
            return (rcloneSpec, RcloneEndpoint.displayLabel(for: rcloneSpec), nil)
        }
        // Media Manager is non-sandboxed; avoid security-scoped bookmark creation (which can probe mounted volumes)
        return (url.path, url.lastPathComponent, nil)
    }

    func createSession(leftURL: URL, rightURL: URL, saveImmediately: Bool = true) {
        let left = preferredPathOrRclone(for: leftURL)
        let right = preferredPathOrRclone(for: rightURL)

        let session = CompareSession(
            leftLabel: left.label,
            rightLabel: right.label,
            direction: .overwriteRight,
            leftPath: left.storedPath,
            rightPath: right.storedPath,
            compareMode: defaultCompareMode,
            isSaved: saveImmediately,
            leftBookmarkData: left.bookmark,
            rightBookmarkData: right.bookmark
        )
        sessions.insert(session, at: 0)
        selectedSessionID = session.id
        activeSection = .compare
        activeFileDiffNode = nil
        persist()
        restartWatcherForSelectedSession()
        triggerCompare()
    }

    func selectSession(_ id: UUID) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        selectedSessionID = id
        activeSection = .compare
        activeFileDiffNode = nil
        currentResult = nil
        isComparing = true
        selectedNodeIDs.removeAll()
        collapsedDirectories.removeAll()
        initializedCollapseSessionID = nil
        restartWatcherForSelectedSession()
        triggerCompare()
    }

    func isExternalVolumePath(_ path: String) -> Bool {
        path.hasPrefix("/Volumes/")
    }

    func isPathAvailable(_ path: String) -> Bool {
        if RcloneEndpoint.isRemotePath(path) {
            return rcloneService.isInstalled
        }
        return FileManager.default.fileExists(atPath: path)
    }

    /// Safe to call from SwiftUI `body`: NEVER touches `/Volumes/...`, `CloudStorage`, or remote endpoints synchronously,
    /// preventing external HDD spin-up and main-thread stalls at app launch.
    func isSessionOffline(_ session: CompareSession) -> Bool {
        if let cached = sessionOfflineStatus[session.id] { return cached }
        if isExternalVolumePath(session.leftPath) || isExternalVolumePath(session.rightPath) {
            return false
        }
        if RcloneEndpoint.isRemotePath(session.leftPath) || RcloneEndpoint.isRemotePath(session.rightPath) {
            return false
        }
        if RcloneEndpoint.isCloudStorageGoogleDrivePath(session.leftPath)
            || RcloneEndpoint.isCloudStorageGoogleDrivePath(session.rightPath) {
            return false
        }
        return !FileManager.default.fileExists(atPath: session.leftPath)
            || !FileManager.default.fileExists(atPath: session.rightPath)
    }

    private func verifySessionAvailableOnClick(_ session: CompareSession) -> Bool {
        let ok = isPathAvailable(session.leftPath) && isPathAvailable(session.rightPath)
        sessionOfflineStatus[session.id] = !ok
        return ok
    }

    private func offlinePath(for session: CompareSession) -> String {
        if !isPathAvailable(session.leftPath) { return session.leftPath }
        return session.rightPath
    }

    func updateSession(_ id: UUID, mutate: (inout CompareSession) -> Void) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        mutate(&sessions[idx])
        if id == selectedSessionID, let result = currentResult {
            sessionDiffCounts[id] = result.pendingCount(for: sessions[idx].direction)
        }
        persist()
    }

    func swapSides() {
        guard let id = selectedSessionID else { return }
        updateSession(id) { s in
            swap(&s.leftPath, &s.rightPath)
            swap(&s.leftLabel, &s.rightLabel)
            swap(&s.leftBookmarkData, &s.rightBookmarkData)
        }
        showToast("Swapped Left and Right folders.")
        triggerCompare()
    }

    func setFolderPath(sideIsLeft: Bool, url: URL) {
        guard let id = selectedSessionID else { return }
        let resolved = preferredPathOrRclone(for: url)
        updateSession(id) { s in
            if sideIsLeft {
                s.leftPath = resolved.storedPath
                s.leftLabel = resolved.label
                s.leftBookmarkData = resolved.bookmark
            } else {
                s.rightPath = resolved.storedPath
                s.rightLabel = resolved.label
                s.rightBookmarkData = resolved.bookmark
            }
        }
        restartWatcherForSelectedSession()
        triggerCompare()
    }

    func setRemotePath(sideIsLeft: Bool, remoteSpec: String) {
        let url = RcloneEndpoint.url(from: remoteSpec)
        setFolderPath(sideIsLeft: sideIsLeft, url: url)
    }

    func duplicateSession(_ id: UUID) {
        guard let orig = sessions.first(where: { $0.id == id }) else { return }
        let copy = CompareSession(
            leftLabel: orig.leftLabel,
            rightLabel: orig.rightLabel + " Copy",
            direction: orig.direction,
            leftPath: orig.leftPath,
            rightPath: orig.rightPath,
            compareMode: orig.compareMode,
            sessionRules: orig.sessionRules,
            isSaved: true,
            leftBookmarkData: orig.leftBookmarkData,
            rightBookmarkData: orig.rightBookmarkData
        )
        sessions.insert(copy, at: 0)
        persist()
        showToast("Duplicated \(orig.displayTitle).")
        Task { await refreshSidebarCounts() }
    }

    func deleteSession(_ id: UUID) {
        sessions.removeAll(where: { $0.id == id })
        if selectedSessionID == id {
            selectedSessionID = sessions.first?.id
            currentResult = nil
            activeFileDiffNode = nil
            triggerCompare()
        }
        persist()
    }

    // MARK: - Rules

    func toggleRule(_ ruleID: UUID) {
        if let idx = globalRules.firstIndex(where: { $0.id == ruleID }) {
            globalRules[idx].isEnabled.toggle()
        } else if let sid = selectedSessionID,
                  let sIdx = sessions.firstIndex(where: { $0.id == sid }),
                  let rIdx = sessions[sIdx].sessionRules.firstIndex(where: { $0.id == ruleID }) {
            sessions[sIdx].sessionRules[rIdx].isEnabled.toggle()
        }
        persist()
        triggerCompare()
    }

    func addSessionRule(pattern: String, hint: String = "Custom pattern") {
        addSessionRules(patterns: [(pattern, hint)])
    }

    func addSessionRules(patterns: [(String, String)]) {
        guard let sid = selectedSessionID else { return }
        var addedCount = 0
        updateSession(sid) { s in
            for (raw, hint) in patterns {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if !s.sessionRules.contains(where: { $0.pattern.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                    s.sessionRules.append(ExclusionRule(pattern: trimmed, hint: hint, isEnabled: true, scope: .session))
                    addedCount += 1
                }
            }
        }
        guard addedCount > 0 else { return }
        selectedNodeIDs.removeAll()
        if let existing = currentResult {
            let updated = applyExclusionsInMemory(to: existing, rules: activeRulesForSelectedSession)
            currentResult = updated
            if let dir = selectedSession?.direction {
                sessionDiffCounts[sid] = updated.pendingCount(for: dir)
            }
        } else {
            triggerCompare()
        }
        showToast(addedCount == 1 ? "Added exclusion rule." : "Added \(addedCount) exclusion rules.")
    }

    private func applyExclusionsInMemory(to result: CompareResult, rules: [ExclusionRule]) -> CompareResult {
        let engine = ExclusionRuleEngine()
        var modified = 0, leftOnly = 0, rightOnly = 0, same = 0, excluded = 0

        func transform(_ nodes: [DiffNode]) -> [DiffNode] {
            nodes.map { node in
                if node.status == .excluded {
                    excluded += 1
                    return DiffNode(
                        relativePath: node.relativePath, name: node.name, isDirectory: node.isDirectory,
                        depth: node.depth, left: node.left, right: node.right,
                        status: .excluded, matchedRulePattern: node.matchedRulePattern, children: []
                    )
                }
                if let matched = engine.matchingPattern(relativePath: node.relativePath, isDirectory: node.isDirectory, rules: rules) {
                    excluded += 1
                    return DiffNode(
                        relativePath: node.relativePath, name: node.name, isDirectory: node.isDirectory,
                        depth: node.depth, left: node.left, right: node.right,
                        status: .excluded, matchedRulePattern: matched, children: []
                    )
                }
                let updatedChildren = transform(node.children)
                var status = node.status
                if node.isDirectory {
                    let hasActiveDiff = updatedChildren.contains { $0.status.isModified || $0.status.isOrphan }
                    if status.isModified && !hasActiveDiff {
                        status = .same
                    }
                } else {
                    switch status {
                    case .same: same += 1
                    case .leftOnly: leftOnly += 1
                    case .rightOnly: rightOnly += 1
                    case .modifiedLeftNewer, .modifiedRightNewer, .modifiedContentOnly: modified += 1
                    case .excluded: excluded += 1
                    }
                }
                return DiffNode(
                    relativePath: node.relativePath, name: node.name, isDirectory: node.isDirectory,
                    depth: node.depth, left: node.left, right: node.right,
                    status: status, matchedRulePattern: node.matchedRulePattern, children: updatedChildren
                )
            }
        }

        let newRoots = transform(result.roots)
        return CompareResult(
            roots: newRoots,
            durationMilliseconds: result.durationMilliseconds,
            modifiedCount: modified,
            leftOnlyCount: leftOnly,
            rightOnlyCount: rightOnly,
            sameCount: same,
            excludedCount: excluded
        )
    }

    func setRulesEnabled(_ enabled: Bool) {
        rulesEnabled = enabled
        triggerCompare()
    }

    func deleteSessionRule(_ ruleID: UUID) {
        guard let sid = selectedSessionID else { return }
        updateSession(sid) { s in
            s.sessionRules.removeAll(where: { $0.id == ruleID })
        }
        triggerCompare()
    }

    func resetRules() {
        rulesEnabled = true
        globalRules = ExclusionRule.defaultGlobalRules
        if let sid = selectedSessionID {
            updateSession(sid) { s in
                for i in s.sessionRules.indices {
                    s.sessionRules[i].isEnabled = true
                }
            }
        }
        persist()
        triggerCompare()
    }

    // MARK: - Comparison & Background Startup Counts

    func refreshSidebarCounts() async {
        let snapshot = sessions
        let activeID = selectedSessionID
        let globals = globalRules
        let fm = FileManager.default

        await withTaskGroup(of: (UUID, Bool, Int?).self) { group in
            for session in snapshot {
                // Skip the already-active session (runCompare handles it directly)
                if session.id == activeID { continue }
                let hasRemote = RcloneEndpoint.isRemotePath(session.leftPath) || RcloneEndpoint.isRemotePath(session.rightPath)
                if hasRemote {
                    let offline = !rcloneService.isInstalled
                    group.addTask { (session.id, offline, nil) }
                    continue
                }
                // Never spin up external volumes or wake CloudStorage File Providers during background startup counts
                let touchesSlowStorage = session.leftPath.hasPrefix("/Volumes/")
                    || session.rightPath.hasPrefix("/Volumes/")
                    || RcloneEndpoint.isCloudStorageGoogleDrivePath(session.leftPath)
                    || RcloneEndpoint.isCloudStorageGoogleDrivePath(session.rightPath)
                if touchesSlowStorage {
                    group.addTask { (session.id, false, nil) }
                    continue
                }
                let offline = !fm.fileExists(atPath: session.leftPath) || !fm.fileExists(atPath: session.rightPath)
                if offline {
                    group.addTask { (session.id, true, nil) }
                    continue
                }
                let rules = globals + session.sessionRules
                let engine = CompareEngine()
                group.addTask {
                    let result = try? await engine.compare(
                        leftRoot: RcloneEndpoint.url(from: session.leftPath),
                        rightRoot: RcloneEndpoint.url(from: session.rightPath),
                        mode: .sizeAndDate,
                        rules: rules
                    )
                    return (session.id, false, result?.pendingCount(for: session.direction))
                }
            }

            for await (id, offline, count) in group {
                sessionOfflineStatus[id] = offline
                if let count {
                    sessionDiffCounts[id] = count
                }
            }
        }
    }

    func triggerCompare() {
        compareTask?.cancel()
        compareTask = Task { await runCompare() }
    }

    func cancelActiveOperation() {
        compareTask?.cancel()
        syncTask?.cancel()
        isComparing = false
        isSyncing = false
        syncProgress = nil
        showToast("Operation cancelled.")
    }

    func runCompare() async {
        guard let session = selectedSession else { return }
        isComparing = true
        defer { isComparing = false }

        // Check folder availability OFF the main actor so waking a sleeping external HDD
        // never freezes the UI and the full-canvas spinner displays immediately.
        let leftPath = session.leftPath
        let rightPath = session.rightPath
        let rcloneInstalled = rcloneService.isInstalled
        let availability: (leftOK: Bool, rightOK: Bool) = await Task.detached {
            let fm = FileManager.default
            let lOK = RcloneEndpoint.isRemotePath(leftPath) ? rcloneInstalled : fm.fileExists(atPath: leftPath)
            let rOK = RcloneEndpoint.isRemotePath(rightPath) ? rcloneInstalled : fm.fileExists(atPath: rightPath)
            return (lOK, rOK)
        }.value

        guard !Task.isCancelled, selectedSessionID == session.id else { return }

        if !availability.leftOK || !availability.rightOK {
            sessionOfflineStatus[session.id] = true
            currentResult = nil
            let missing = !availability.leftOK ? leftPath : rightPath
            showToast("Folder unavailable: \(missing)")
            return
        }
        sessionOfflineStatus[session.id] = false

        let leftURL = resolveURL(path: session.leftPath, bookmark: session.leftBookmarkData)
        let rightURL = resolveURL(path: session.rightPath, bookmark: session.rightBookmarkData)
        let leftScoped = leftURL.startAccessingSecurityScopedResource()
        let rightScoped = rightURL.startAccessingSecurityScopedResource()
        defer {
            if leftScoped { leftURL.stopAccessingSecurityScopedResource() }
            if rightScoped { rightURL.stopAccessingSecurityScopedResource() }
        }

        do {
            refreshRemoteQuotas(for: session)
            let result = try await compareEngine.compare(
                leftRoot: leftURL,
                rightRoot: rightURL,
                mode: session.compareMode,
                rules: activeRulesForSelectedSession
            )
            currentResult = result
            sessionDiffCounts[session.id] = result.pendingCount(for: session.direction)
            sessionOfflineStatus[session.id] = false
            if initializedCollapseSessionID != session.id {
                collapsedDirectories = startFoldersCollapsed ? allDirectoryIDs : []
                initializedCollapseSessionID = session.id
            }
            // If a file diff is currently open and has no unsaved edits, refresh its hunks too
            if let openNode = activeFileDiffNode, !hasUnsavedFileChanges {
                if let refreshed = findNode(relativePath: openNode.relativePath, in: result.roots) {
                    openFileDiff(refreshed)
                }
            }
        } catch is CancellationError {
            // Cancelled cleanly
        } catch {
            showToast("Compare failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Sync & Single-Row Operations

    func prepareSyncForSelectedSession() {
        guard let session = selectedSession else { return }
        prepareSync(BulkSyncMode(direction: session.direction))
    }

    func prepareSyncForFolder(_ folderNode: DiffNode) {
        guard let session = selectedSession else { return }
        let mode = BulkSyncMode(direction: session.direction)
        pendingSyncPlan = syncEngine.buildPlan(
            mode: mode,
            nodes: [folderNode],
            leftRoot: RcloneEndpoint.url(from: session.leftPath),
            rightRoot: RcloneEndpoint.url(from: session.rightPath)
        )
        aiSyncAudit = nil
    }

    func prepareSync(_ mode: BulkSyncMode, forSessionID: UUID? = nil) {
        if let targetID = forSessionID, targetID != selectedSessionID {
            guard let target = sessions.first(where: { $0.id == targetID }), !isSessionOffline(target) else {
                if let target = sessions.first(where: { $0.id == targetID }) {
                    showToast("Folder unavailable: \(offlinePath(for: target))")
                }
                return
            }
            selectedSessionID = targetID
            activeFileDiffNode = nil
            selectedNodeIDs.removeAll()
            collapsedDirectories.removeAll()
            initializedCollapseSessionID = nil
            currentResult = nil
            restartWatcherForSelectedSession()
            compareTask?.cancel()
            compareTask = Task {
                await runCompare()
                guard !Task.isCancelled, selectedSessionID == targetID, let session = selectedSession, let result = currentResult else { return }
                pendingSyncPlan = syncEngine.buildPlan(
                    mode: mode,
                    result: result,
                    leftRoot: RcloneEndpoint.url(from: session.leftPath),
                    rightRoot: RcloneEndpoint.url(from: session.rightPath)
                )
                aiSyncAudit = nil
            }
            return
        }
        guard let session = selectedSession, let result = currentResult else { return }
        pendingSyncPlan = syncEngine.buildPlan(
            mode: mode,
            result: result,
            leftRoot: RcloneEndpoint.url(from: session.leftPath),
            rightRoot: RcloneEndpoint.url(from: session.rightPath)
        )
        aiSyncAudit = nil
    }

    func executePendingSync() {
        guard let plan = pendingSyncPlan else { return }
        pendingSyncPlan = nil
        syncTask?.cancel()
        syncTask = Task {
            isSyncing = true
            syncProgress = (0, plan.operations.count)
            defer {
                isSyncing = false
                syncProgress = nil
            }
            do {
                try await syncEngine.execute(plan: plan) { done, total in
                    Task { @MainActor in
                        self.syncProgress = (done, total)
                    }
                }
                showToast("Completed \(plan.operations.count) sync \(plan.operations.count == 1 ? "operation" : "operations").")
                await runCompare()
            } catch is CancellationError {
                showToast("Sync cancelled.")
            } catch {
                showToast("Sync error: \(error.localizedDescription)")
            }
        }
    }

    func prepareMoveNodes(_ nodes: [DiffNode], toRight: Bool) {
        guard let session = selectedSession, !nodes.isEmpty else { return }
        let leftRoot = RcloneEndpoint.url(from: session.leftPath)
        let rightRoot = RcloneEndpoint.url(from: session.rightPath)
        let usesRclone = RcloneEndpoint.isRemotePath(session.leftPath) || RcloneEndpoint.isRemotePath(session.rightPath)

        let first = nodes[0]
        let srcURL: URL
        let dstURL: URL
        if toRight {
            srcURL = first.left?.fullURL ?? RcloneEndpoint.appending(relativePath: first.relativePath, to: leftRoot)
            dstURL = RcloneEndpoint.appending(relativePath: first.relativePath, to: rightRoot)
        } else {
            srcURL = first.right?.fullURL ?? RcloneEndpoint.appending(relativePath: first.relativePath, to: rightRoot)
            dstURL = RcloneEndpoint.appending(relativePath: first.relativePath, to: leftRoot)
        }

        let srcDisplay = nodes.count == 1
            ? (RcloneEndpoint.rcloneSpec(from: srcURL) ?? srcURL.path)
            : "\(nodes.count) items from \(toRight ? session.leftLabel : session.rightLabel)"
        let dstDisplay = nodes.count == 1
            ? (RcloneEndpoint.rcloneSpec(from: dstURL) ?? dstURL.path)
            : (toRight ? session.rightPath : session.leftPath)

        let suggestedJFPath: String
        if let dstSpec = RcloneEndpoint.rcloneSpec(from: dstURL) {
            suggestedJFPath = RcloneEndpoint.localCloudStoragePath(forRcloneSpec: dstSpec) ?? dstSpec
        } else {
            suggestedJFPath = dstURL.path
        }

        Task {
            var checked = false
            var affected: [(library: JellyfinVirtualFolder, matchedLocation: String)] = []

            let jfConfig = externalDrives.jellyfinConfig
            let jfKey = externalDrives.jellyfinKeychain.loadAPIKey()
            if jfConfig.isEnabled && !jfKey.isEmpty && RcloneEndpoint.rcloneSpec(from: srcURL) == nil {
                if let folders = try? await externalDrives.jellyfinService.fetchVirtualFolders(
                    serverURL: jfConfig.serverURL,
                    apiKey: jfKey
                ) {
                    checked = true
                    for node in nodes {
                        let nodeSrc = toRight
                            ? (node.left?.fullURL ?? RcloneEndpoint.appending(relativePath: node.relativePath, to: leftRoot))
                            : (node.right?.fullURL ?? RcloneEndpoint.appending(relativePath: node.relativePath, to: rightRoot))
                        let matches = JellyfinService.findLibrariesUsingPath(nodeSrc.path, in: folders)
                        for m in matches where !affected.contains(where: { $0.library.name == m.library.name && $0.matchedLocation == m.matchedLocation }) {
                            affected.append(m)
                        }
                    }
                }
            }

            pendingMoveRequest = PendingMoveRequest(
                nodes: nodes,
                toRight: toRight,
                usesRclone: usesRclone,
                sourceDisplay: srcDisplay,
                destinationDisplay: dstDisplay,
                jellyfinChecked: checked,
                affectedLibraries: affected,
                suggestedNewJellyfinPath: suggestedJFPath
            )
        }
    }

    func executeMove(_ request: PendingMoveRequest, updateJellyfinTo newJellyfinPath: String?) {
        guard let session = selectedSession else { return }
        pendingMoveRequest = nil
        let leftRoot = RcloneEndpoint.url(from: session.leftPath)
        let rightRoot = RcloneEndpoint.url(from: session.rightPath)
        let rclone = rcloneService
        let total = request.nodes.count

        syncTask?.cancel()
        syncTask = Task {
            isSyncing = true
            syncProgress = (0, total)
            defer {
                isSyncing = false
                syncProgress = nil
            }
            do {
                var movedCount = 0
                for (idx, node) in request.nodes.enumerated() {
                    try Task.checkCancellation()
                    let srcURL: URL?
                    let dstURL: URL
                    if request.toRight {
                        srcURL = node.left?.fullURL
                        dstURL = RcloneEndpoint.appending(relativePath: node.relativePath, to: rightRoot)
                    } else {
                        srcURL = node.right?.fullURL
                        dstURL = RcloneEndpoint.appending(relativePath: node.relativePath, to: leftRoot)
                    }
                    guard let src = srcURL else { continue }

                    if request.usesRclone {
                        try await Task.detached {
                            try rclone.moveItem(from: src, to: dstURL, isDirectory: node.isDirectory)
                        }.value
                    } else {
                        let fm = FileManager.default
                        let parent = dstURL.deletingLastPathComponent()
                        if !fm.fileExists(atPath: parent.path) {
                            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                        }
                        if fm.fileExists(atPath: dstURL.path) {
                            try fm.removeItem(at: dstURL)
                        }
                        try fm.moveItem(at: src, to: dstURL)
                    }
                    movedCount += 1
                    syncProgress = (idx + 1, total)
                }

                // Update any affected Jellyfin library paths if requested
                var jfUpdatedCount = 0
                if let newPath = newJellyfinPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !newPath.isEmpty,
                   !request.affectedLibraries.isEmpty {
                    let jfConfig = externalDrives.jellyfinConfig
                    let jfKey = externalDrives.jellyfinKeychain.loadAPIKey()
                    for match in request.affectedLibraries {
                        try await externalDrives.jellyfinService.updateLibraryPath(
                            serverURL: jfConfig.serverURL,
                            apiKey: jfKey,
                            libraryName: match.library.name,
                            oldPath: match.matchedLocation,
                            newPath: newPath
                        )
                        jfUpdatedCount += 1
                    }
                }

                let jfNote = jfUpdatedCount > 0 ? " · Updated \(jfUpdatedCount) Jellyfin \(jfUpdatedCount == 1 ? "library" : "libraries")." : ""
                showToast("Moved \(movedCount) \(movedCount == 1 ? "item" : "items").\(jfNote)")
                await runCompare()
            } catch is CancellationError {
                showToast("Move cancelled.")
            } catch {
                showToast("Move failed: \(error.localizedDescription)")
            }
        }
    }

    func copySingleNode(_ node: DiffNode, toRight: Bool) {
        copyNodes([node], toRight: toRight)
    }

    func copyNodes(_ nodes: [DiffNode], toRight: Bool) {
        guard let session = selectedSession, !nodes.isEmpty else { return }
        let leftRoot = RcloneEndpoint.url(from: session.leftPath)
        let rightRoot = RcloneEndpoint.url(from: session.rightPath)
        let provider = CompositeFileSystemProvider()

        Task {
            do {
                var count = 0
                for node in nodes {
                    if toRight, let src = node.left?.fullURL {
                        try provider.copyItem(from: src, to: RcloneEndpoint.appending(relativePath: node.relativePath, to: rightRoot))
                        count += 1
                    } else if !toRight, let src = node.right?.fullURL {
                        try provider.copyItem(from: src, to: RcloneEndpoint.appending(relativePath: node.relativePath, to: leftRoot))
                        count += 1
                    }
                }
                if count == 1, let first = nodes.first {
                    showToast("Copied \"\(first.name)\" → \(toRight ? "Right" : "Left")")
                } else if count > 1 {
                    showToast("Copied \(count) items → \(toRight ? "Right" : "Left")")
                }
                await runCompare()
            } catch {
                showToast("Copy failed: \(error.localizedDescription)")
            }
        }
    }

    enum TrashSide {
        case left, right, automatic
    }

    func trashSingleNode(_ node: DiffNode, side: TrashSide = .automatic) {
        trashNodes([node], side: side)
    }

    func trashNodes(_ nodes: [DiffNode], side: TrashSide = .automatic) {
        guard !nodes.isEmpty else { return }
        let provider = CompositeFileSystemProvider()
        Task {
            do {
                var count = 0
                for node in nodes {
                    let targetURL: URL?
                    switch side {
                    case .left: targetURL = node.left?.fullURL
                    case .right: targetURL = node.right?.fullURL
                    case .automatic: targetURL = node.right?.fullURL ?? node.left?.fullURL
                    }
                    if let url = targetURL {
                        try provider.trashItem(at: url)
                        count += 1
                    }
                }
                selectedNodeIDs.removeAll()
                if count == 1, let first = nodes.first {
                    let sideLabel = side == .left ? " (Left)" : (side == .right ? " (Right)" : "")
                    showToast("Moved \"\(first.name)\"\(sideLabel) to Trash.")
                } else if count > 1 {
                    showToast("Moved \(count) items to Trash.")
                }
                await runCompare()
            } catch {
                showToast("Trash failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - File-Level Diff & Hunk Merge

    func openDirectFileDiff(leftURL: URL, rightURL: URL) {
        let fm = FileManager.default
        let leftAttrs = try? fm.attributesOfItem(atPath: leftURL.path)
        let rightAttrs = try? fm.attributesOfItem(atPath: rightURL.path)
        let leftEntry = FileEntry(
            relativePath: leftURL.lastPathComponent,
            name: leftURL.lastPathComponent,
            fullURL: leftURL,
            isDirectory: false,
            size: (leftAttrs?[.size] as? NSNumber)?.int64Value ?? 0,
            modifiedDate: (leftAttrs?[.modificationDate] as? Date) ?? Date()
        )
        let rightEntry = FileEntry(
            relativePath: rightURL.lastPathComponent,
            name: rightURL.lastPathComponent,
            fullURL: rightURL,
            isDirectory: false,
            size: (rightAttrs?[.size] as? NSNumber)?.int64Value ?? 0,
            modifiedDate: (rightAttrs?[.modificationDate] as? Date) ?? Date()
        )
        let displayName = leftURL.lastPathComponent == rightURL.lastPathComponent
            ? leftURL.lastPathComponent
            : "\(leftURL.lastPathComponent) ↔ \(rightURL.lastPathComponent)"
        let node = DiffNode(
            relativePath: displayName,
            name: displayName,
            isDirectory: false,
            depth: 0,
            left: leftEntry,
            right: rightEntry,
            status: .modifiedContentOnly
        )
        activeSection = .compare
        openFileDiff(node)
    }

    /// Handles URLs dropped onto the window, Dock icon, or passed via CLI (`mediamanager left right`).
    func handleIncomingURLs(_ urls: [URL], targetSideIsLeft: Bool? = nil) {
        let fm = FileManager.default
        let existing = urls
            .map { $0.standardizedFileURL }
            .filter { fm.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }

        func isDir(_ url: URL) -> Bool {
            var flag: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &flag) && flag.boolValue
        }

        if existing.count >= 2 {
            pendingDropURL = nil
            let first = existing[0]
            let second = existing[1]
            if isDir(first) && isDir(second) {
                createSession(leftURL: first, rightURL: second, saveImmediately: false)
                showToast("Comparing \(first.lastPathComponent) ↔ \(second.lastPathComponent)")
            } else if !isDir(first) && !isDir(second) {
                openDirectFileDiff(leftURL: first, rightURL: second)
                showToast("Diffing \(first.lastPathComponent) ↔ \(second.lastPathComponent)")
            } else {
                // Mixed file + folder: compare parent directory of file with folder
                let leftDir = isDir(first) ? first : first.deletingLastPathComponent()
                let rightDir = isDir(second) ? second : second.deletingLastPathComponent()
                createSession(leftURL: leftDir, rightURL: rightDir, saveImmediately: false)
            }
            return
        }

        let single = existing[0]
        if let targetSideIsLeft {
            let folderURL = isDir(single) ? single : single.deletingLastPathComponent()
            if selectedSession != nil {
                activeSection = .compare
                setFolderPath(sideIsLeft: targetSideIsLeft, url: folderURL)
                showToast("Set \(targetSideIsLeft ? "Left" : "Right") folder to \(folderURL.lastPathComponent)")
            } else {
                pendingDropURL = folderURL
                showToast("Staged '\(folderURL.lastPathComponent)'. Drop a second folder to compare.")
            }
            return
        }

        if let staged = pendingDropURL {
            pendingDropURL = nil
            handleIncomingURLs([staged, single])
        } else {
            pendingDropURL = single
            showToast("Staged '\(single.lastPathComponent)'. Drop a second folder or file to compare.")
        }
    }

    func processCommandLineArguments(_ args: [String] = CommandLine.arguments) {
        // Supports: MediaManagerApp --compare <left> <right>  OR  MediaManagerApp <left> <right>
        let filtered = Array(args.dropFirst()).filter { !$0.hasPrefix("-NSDocumentRevisions") && !$0.hasPrefix("-psn_") }
        if filtered.contains("--drives") {
            activeSection = .externalDrives
            return
        }
        if filtered.contains("--start-migration") || filtered.contains("--migration") {
            if mediaMigrationAvailability.isAvailable {
                activeSection = .mediaMigration
                activeFileDiffNode = nil
                if filtered.contains("--start-migration") {
                    mediaMigration.startQueue(jellyfinConfig: externalDrives.jellyfinConfig) { [weak self] msg in
                        self?.showToast(msg)
                    }
                }
            }
            return
        }
        let pair: (String, String)?
        if let idx = filtered.firstIndex(of: "--compare"), idx + 2 < filtered.count {
            pair = (filtered[idx + 1], filtered[idx + 2])
        } else {
            let pathArgs = filtered.filter { !$0.hasPrefix("-") }
            pair = pathArgs.count >= 2 ? (pathArgs[0], pathArgs[1]) : nil
        }
        guard let (leftRaw, rightRaw) = pair else { return }

        if RcloneEndpoint.isRemotePath(leftRaw) || RcloneEndpoint.isRemotePath(rightRaw) {
            let leftURL = RcloneEndpoint.url(from: leftRaw)
            let rightURL = RcloneEndpoint.url(from: rightRaw)
            let session = CompareSession(
                leftLabel: RcloneEndpoint.displayLabel(for: leftRaw),
                rightLabel: RcloneEndpoint.displayLabel(for: rightRaw),
                direction: .overwriteRight,
                leftPath: RcloneEndpoint.isRemotePath(leftRaw) ? leftRaw : leftURL.path,
                rightPath: RcloneEndpoint.isRemotePath(rightRaw) ? rightRaw : rightURL.path,
                compareMode: defaultCompareMode,
                isSaved: false
            )
            sessions.insert(session, at: 0)
            selectedSessionID = session.id
            activeSection = .compare
            activeFileDiffNode = nil
            persist()
            restartWatcherForSelectedSession()
            triggerCompare()
            return
        }

        handleIncomingURLs([URL(fileURLWithPath: leftRaw), URL(fileURLWithPath: rightRaw)])
    }

    func openFileDiff(_ node: DiffNode) {
        guard !node.isDirectory else { return }
        activeFileDiffNode = node
        activeFileError = nil
        aiDiffSummary = nil
        hasUnsavedFileChanges = false
        fileUndoStack.removeAll()
        fileRedoStack.removeAll()

        do {
            activeLeftRawText = try node.left.map { try readText(from: $0.fullURL) } ?? ""
            activeRightRawText = try node.right.map { try readText(from: $0.fullURL) } ?? ""
            activeFileHunks = lineDiffEngine.diff(
                leftText: activeLeftRawText,
                rightText: activeRightRawText,
                options: textCompareOptions
            )
        } catch {
            activeFileHunks = []
            activeFileError = "Binary or non-UTF-8 file cannot be text-merged. Use QuickLook (Space) or Reveal in Finder."
        }
    }

    func recomputeActiveFileDiff() {
        guard activeFileDiffNode != nil, activeFileError == nil else { return }
        let left = hasUnsavedFileChanges ? lineDiffEngine.renderLeft(from: activeFileHunks) : activeLeftRawText
        let right = hasUnsavedFileChanges ? lineDiffEngine.renderRight(from: activeFileHunks) : activeRightRawText
        activeFileHunks = lineDiffEngine.diff(leftText: left, rightText: right, options: textCompareOptions)
    }

    private func pushFileUndoState() {
        fileUndoStack.append(activeFileHunks)
        if fileUndoStack.count > 40 { fileUndoStack.removeFirst() }
        fileRedoStack.removeAll()
        hasUnsavedFileChanges = true
    }

    func undoFileEdit() {
        guard let prev = fileUndoStack.popLast() else { return }
        fileRedoStack.append(activeFileHunks)
        activeFileHunks = prev
        hasUnsavedFileChanges = !fileUndoStack.isEmpty
    }

    func redoFileEdit() {
        guard let next = fileRedoStack.popLast() else { return }
        fileUndoStack.append(activeFileHunks)
        activeFileHunks = next
        hasUnsavedFileChanges = true
    }

    func applyEditedTexts(left: String, right: String) {
        let currentLeft = lineDiffEngine.renderLeft(from: activeFileHunks)
        let currentRight = lineDiffEngine.renderRight(from: activeFileHunks)
        guard left != currentLeft || right != currentRight else { return }
        pushFileUndoState()
        activeFileHunks = lineDiffEngine.diff(leftText: left, rightText: right, options: textCompareOptions)
    }

    func updateLine(hunkID: UUID, lineOffset: Int, isLeft: Bool, newValue: String) {
        guard let idx = activeFileHunks.firstIndex(where: { $0.id == hunkID }) else { return }
        let existing = isLeft
            ? (lineOffset < activeFileHunks[idx].leftLines.count ? activeFileHunks[idx].leftLines[lineOffset] : "")
            : (lineOffset < activeFileHunks[idx].rightLines.count ? activeFileHunks[idx].rightLines[lineOffset] : "")
        guard existing != newValue else { return }

        pushFileUndoState()
        if isLeft {
            while activeFileHunks[idx].leftLines.count <= lineOffset { activeFileHunks[idx].leftLines.append("") }
            activeFileHunks[idx].leftLines[lineOffset] = newValue
        } else {
            while activeFileHunks[idx].rightLines.count <= lineOffset { activeFileHunks[idx].rightLines.append("") }
            activeFileHunks[idx].rightLines[lineOffset] = newValue
        }
    }

    func mergeHunk(_ hunkID: UUID, toRight: Bool) {
        guard let idx = activeFileHunks.firstIndex(where: { $0.id == hunkID }) else { return }
        pushFileUndoState()
        if toRight {
            activeFileHunks[idx].rightLines = activeFileHunks[idx].leftLines
        } else {
            activeFileHunks[idx].leftLines = activeFileHunks[idx].rightLines
        }
        activeFileHunks[idx].kind = .merged
    }

    func applyAllHunks(toRight: Bool) {
        guard activeFileHunks.contains(where: { $0.kind != .context }) else { return }
        pushFileUndoState()
        for idx in activeFileHunks.indices where activeFileHunks[idx].kind != .context {
            if toRight {
                activeFileHunks[idx].rightLines = activeFileHunks[idx].leftLines
            } else {
                activeFileHunks[idx].leftLines = activeFileHunks[idx].rightLines
            }
            activeFileHunks[idx].kind = .merged
        }
    }

    func saveMergedFile() {
        guard let node = activeFileDiffNode, let session = selectedSession else { return }
        let leftRoot = RcloneEndpoint.url(from: session.leftPath)
        let rightRoot = RcloneEndpoint.url(from: session.rightPath)
        let leftURL = RcloneEndpoint.appending(relativePath: node.relativePath, to: leftRoot)
        let rightURL = RcloneEndpoint.appending(relativePath: node.relativePath, to: rightRoot)

        do {
            let newLeft = lineDiffEngine.renderLeft(from: activeFileHunks)
            let newRight = lineDiffEngine.renderRight(from: activeFileHunks)

            if node.left != nil || !newLeft.isEmpty {
                try writeText(newLeft, to: leftURL)
            }
            if node.right != nil || !newRight.isEmpty {
                try writeText(newRight, to: rightURL)
            }
            hasUnsavedFileChanges = false
            fileUndoStack.removeAll()
            fileRedoStack.removeAll()
            showToast("Saved merged \"\(node.name)\".")
            activeFileDiffNode = nil
            triggerCompare()
        } catch {
            showToast("Save failed: \(error.localizedDescription)")
        }
    }

    func quickLookSelectedNodes() {
        guard let result = currentResult else { return }
        var urls: [URL] = []
        func collect(_ nodes: [DiffNode]) {
            for n in nodes {
                if selectedNodeIDs.contains(n.id), let url = n.left?.fullURL ?? n.right?.fullURL {
                    urls.append(url)
                }
                if n.isDirectory { collect(n.children) }
            }
        }
        collect(result.roots)
        if !urls.isEmpty {
            QuickLookCoordinator.shared.togglePreview(for: urls)
        }
    }

    // MARK: - Optional BYOK AI Actions

    func explainActiveFileDiff() {
        guard let node = activeFileDiffNode, aiConfig.isEnabled else { return }
        isRunningAI = true
        aiDiffSummary = nil
        let leftText = lineDiffEngine.renderLeft(from: activeFileHunks)
        let rightText = lineDiffEngine.renderRight(from: activeFileHunks)
        let cfg = aiConfig
        Task {
            defer { isRunningAI = false }
            do {
                aiDiffSummary = try await aiService.explainFileDiff(
                    fileName: node.name,
                    leftText: leftText,
                    rightText: rightText,
                    config: cfg
                )
            } catch {
                showToast(error.localizedDescription)
            }
        }
    }

    func smartMergeHunk(_ hunkID: UUID) {
        guard let node = activeFileDiffNode,
              let idx = activeFileHunks.firstIndex(where: { $0.id == hunkID }),
              aiConfig.isEnabled else { return }
        let hunk = activeFileHunks[idx]
        isRunningAI = true
        let cfg = aiConfig
        Task {
            defer { isRunningAI = false }
            do {
                let merged = try await aiService.smartMergeHunk(
                    fileName: node.name,
                    leftLines: hunk.leftLines,
                    rightLines: hunk.rightLines,
                    config: cfg
                )
                if let liveIdx = activeFileHunks.firstIndex(where: { $0.id == hunkID }) {
                    activeFileHunks[liveIdx].leftLines = merged
                    activeFileHunks[liveIdx].rightLines = merged
                    activeFileHunks[liveIdx].kind = .merged
                }
                showToast("Smart-merged hunk.")
            } catch {
                showToast(error.localizedDescription)
            }
        }
    }

    func auditPendingSyncPlan() {
        guard let plan = pendingSyncPlan, aiConfig.isEnabled else { return }
        isRunningAI = true
        aiSyncAudit = nil
        let cfg = aiConfig
        Task {
            defer { isRunningAI = false }
            do {
                aiSyncAudit = try await aiService.auditSyncPlan(plan: plan, config: cfg)
            } catch {
                aiSyncAudit = error.localizedDescription
            }
        }
    }

    func generateRulesWithAI(prompt: String) async {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, aiConfig.isEnabled else { return }
        isRunningAI = true
        defer { isRunningAI = false }
        do {
            let suggested = try await aiService.suggestExclusionRules(description: trimmed, config: aiConfig)
            addSessionRules(patterns: suggested.map { ($0.pattern, $0.hint) })
        } catch {
            showToast(error.localizedDescription)
        }
    }

    // MARK: - Helpers

    func showToast(_ msg: String) {
        toastMessage = msg
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.4))
            if !Task.isCancelled { toastMessage = nil }
        }
    }

    func persist() {
        try? store.save(PersistedWorkspace(sessions: sessions, globalRules: globalRules, theme: theme, aiConfig: aiConfig))
    }

    private func findNode(relativePath: String, in nodes: [DiffNode]) -> DiffNode? {
        for node in nodes {
            if node.relativePath == relativePath { return node }
            if let found = findNode(relativePath: relativePath, in: node.children) { return found }
        }
        return nil
    }

    private func readText(from url: URL) throws -> String {
        if url.scheme == RcloneEndpoint.scheme {
            return try rcloneService.readTextFile(at: url)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func writeText(_ text: String, to url: URL) throws {
        let fm = FileManager.default
        if url.scheme == RcloneEndpoint.scheme {
            let tmp = fm.temporaryDirectory.appendingPathComponent("mediamanager-save-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: tmp) }
            try text.write(to: tmp, atomically: true, encoding: .utf8)
            try rcloneService.copyItem(from: tmp, to: url)
            return
        }
        let parent = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func resolveURL(path: String, bookmark: Data?) -> URL {
        if RcloneEndpoint.isRemotePath(path) {
            return RcloneEndpoint.url(from: path)
        }
        // Non-sandboxed macOS app: use direct file URLs instead of resolving security-scoped bookmarks
        // (URL(resolvingBookmarkData:) invokes macOS volume resolution which can wake sleeping external HDDs).
        return URL(fileURLWithPath: path)
    }
}
