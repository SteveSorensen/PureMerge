import AppKit
import MediaManagerCore
import SwiftUI

struct StorageUsageInfo: Sendable, Equatable {
    let usedBytes: Int64
    let totalBytes: Int64
    let availableBytes: Int64
    let useBinaryUnits: Bool

    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    var formattedUsed: String { format(usedBytes) }
    var formattedTotal: String { format(totalBytes) }
    var formattedAvailable: String { format(availableBytes) }

    /// Compact single-line summary for the status strip (e.g. "208.1 / 994.6 GB" or "210.6 GB / 5 TB").
    var compactSummary: String {
        let u = formatCompact(usedBytes)
        let t = formatCompact(totalBytes)
        let uParts = u.split(separator: " ")
        let tParts = t.split(separator: " ")
        if uParts.count == 2, tParts.count == 2, uParts[1] == tParts[1] {
            return "\(uParts[0]) / \(tParts[0]) \(tParts[1])"
        }
        return "\(u) / \(t)"
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(
            fromByteCount: bytes,
            countStyle: useBinaryUnits ? .binary : .file
        )
    }

    private func formatCompact(_ bytes: Int64) -> String {
        let base: Double = useBinaryUnits ? 1024.0 : 1000.0
        let val = Double(max(0, bytes))
        let tb = base * base * base * base
        let gb = base * base * base
        let mb = base * base
        if val >= tb {
            let n = val / tb
            return n.truncatingRemainder(dividingBy: 1) < 0.05
                ? String(format: "%.0f TB", n)
                : String(format: "%.1f TB", n)
        } else if val >= gb {
            let n = val / gb
            return n >= 100 ? String(format: "%.0f GB", n) : String(format: "%.1f GB", n)
        } else {
            return String(format: "%.0f MB", val / mb)
        }
    }

    /// Matches macOS System Settings -> Storage by querying the APFS Data volume
    /// (`homeDirectoryForCurrentUser`) using `volumeAvailableCapacityForImportantUsage`
    /// (which accounts for purgeable APFS space) and decimal base-1000 units (`.file`).
    static func readMacHD() -> StorageUsageInfo? {
        let url = FileManager.default.homeDirectoryForCurrentUser
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              let totalInt = values.volumeTotalCapacity,
              totalInt > 0 else {
            return nil
        }
        let total = Int64(totalInt)
        let availImportant = values.volumeAvailableCapacityForImportantUsage ?? 0
        let availStandard = Int64(values.volumeAvailableCapacity ?? 0)
        let rawAvailable = availImportant > 0 ? availImportant : availStandard
        let available = min(total, max(0, rawAvailable))
        let used = max(0, total - available)
        return StorageUsageInfo(
            usedBytes: used,
            totalBytes: total,
            availableBytes: available,
            useBinaryUnits: false
        )
    }

    /// Matches Google Drive / Google One by using `total - free` (Drive + Gmail + Photos)
    /// and binary base-1024 units (`.binary`), consistent with `RcloneQuota.formatBytes`.
    static func fromRcloneQuota(_ quota: RcloneQuota) -> StorageUsageInfo? {
        guard let total = quota.total, total > 0, let rawUsed = quota.totalUsed else { return nil }
        let used = min(total, max(0, rawUsed))
        let available = quota.free.map { min(total, max(0, $0)) } ?? max(0, total - used)
        return StorageUsageInfo(
            usedBytes: used,
            totalBytes: total,
            availableBytes: available,
            useBinaryUnits: true
        )
    }
}

@MainActor
@Observable
final class MediaMigrationModel {
    var state: MediaMigrationState
    var isRunning = false
    var pauseAfterCurrent = false
    var isWaitingForWindow = false
    var isWaitingForQuota = false
    var quotaPauseUntil: Date?
    var isWaitingForNetwork = false
    var isNetworkOnline = true
    var overrideBlackout = false
    var isScanning = false
    var activeProgress: MediaMigrationStepProgress?
    var logLines: [String] = []
    var filterMode: QueueFilter = .all
    var sortOrder: QueueSortOrder = .manual
    var selectedFilenames: Set<String> = []
    var activeBatchTotal: Int = 0
    var activeBatchCompleted: Int = 0
    var searchText = ""
    var showLogDrawer = false
    var networkQuality: NetworkQualitySample?
    var networkQualityHistory: [NetworkQualitySample] = []
    var isTestingNetwork = false
    var networkQualityError: String?
    var macStorage: StorageUsageInfo?
    var driveStorage: StorageUsageInfo?
    var isRefreshingStorage = false

    static let networkCheckIntervalOptions: [(label: String, minutes: Int)] = [
        ("Off", 0),
        ("5 min", 5),
        ("15 min", 15),
        ("30 min", 30),
        ("60 min", 60),
        ("2 hours", 120)
    ]

    /// Powers of 2 required by rclone's `--drive-chunk-size`.
    static let rcloneChunkSizeOptions: [Int] = [8, 16, 32, 64, 128, 256]

    private let store = MediaMigrationStore()
    private let engine = MediaMigrationEngine()
    private let networkQualityService = NetworkQualityService()
    private let reachability = NetworkReachabilityMonitor()
    private var runnerTask: Task<Void, Never>?
    private var networkTestTask: Task<Void, Never>?
    private var autoNetworkCheckTask: Task<Void, Never>?
    private var storageRefreshTask: Task<Void, Never>?

    enum QueueFilter: String, CaseIterable {
        case all = "All"
        case pending = "Pending"
        case transcode = "HEVC Queue"
        case completed = "Completed"
        case failed = "Failed"
        case metrics = "Metrics"
    }

    enum QueueSortOrder: String, CaseIterable {
        case manual = "A → Z"
        case largestFirst = "Largest First (HEVC)"
        case smallestFirst = "Smallest First"
    }

    init() {
        var loaded = store.load()
        // Reset any interrupted mid-flight items back to pending on launch
        for idx in loaded.items.indices where loaded.items[idx].stage.isActive {
            loaded.items[idx].stage = .pending
        }
        self.state = loaded
        self.reachability.setOnStatusChange { [weak self] online in
            Task { @MainActor [weak self] in
                self?.isNetworkOnline = online
            }
        }
    }

    func save() {
        state.lastUpdated = Date()
        try? store.save(state)
    }

    // MARK: - Computed Metrics

    private var normalizedSourceDirPrefix: String {
        let expanded = (state.config.sourceDirectory as NSString).expandingTildeInPath
        let trimmed = expanded.hasSuffix("/") ? String(expanded.dropLast()) : expanded
        return trimmed + "/"
    }

    /// Pending or active items that reside on the configured Source Drive folder.
    var pendingSourceItems: [MediaMigrationItem] {
        let prefix = normalizedSourceDirPrefix
        return state.items.filter { item in
            (item.stage == .pending || item.stage.isActive) && item.sourcePath.hasPrefix(prefix)
        }
    }

    var totalCount: Int { state.items.count }
    var completedCount: Int { state.items.filter { $0.stage == .completed }.count }
    var pendingCount: Int { pendingSourceItems.count }
    var failedCount: Int { state.items.filter { $0.stage == .failed }.count }

    var totalBytesSaved: Int64 {
        state.items.reduce(0) { $0 + $1.bytesSaved }
    }

    var pendingOriginalBytes: Int64 {
        pendingSourceItems.reduce(0) { $0 + $1.originalSizeBytes }
    }

    var uploadedBytesToday: Int64 {
        state.uploadedBytesToday()
    }

    var uploadedBytesLast24Hours: Int64 {
        state.uploadedBytesLast24Hours()
    }

    var inBlackoutNow: Bool {
        state.config.isInBlackoutWindow()
    }

    var completedItems: [MediaMigrationItem] {
        state.items
            .filter { $0.stage == .completed }
            .sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
    }

    var compressedItems: [MediaMigrationItem] {
        completedItems.filter { $0.bytesSaved > 0 }
    }

    var totalCompressedOriginalBytes: Int64 {
        compressedItems.reduce(0) { $0 + $1.originalSizeBytes }
    }

    var totalCompressedFinalBytes: Int64 {
        compressedItems.reduce(0) { $0 + ($1.transcodedSizeBytes ?? $1.originalSizeBytes) }
    }

    var averageCompressionPercent: Double {
        guard totalCompressedOriginalBytes > 0 else { return 0 }
        return (Double(totalBytesSaved) / Double(totalCompressedOriginalBytes)) * 100.0
    }

    var effectiveCompressionRatio: Double {
        averageCompressionPercent > 0 ? (averageCompressionPercent / 100.0) : 0.55
    }

    var projectedRemainingSavingsBytes: Int64 {
        let pendingHEVCBytes = pendingSourceItems
            .filter(\.effectiveTranscode)
            .reduce(Int64(0)) { $0 + $1.originalSizeBytes }
        return Int64(Double(pendingHEVCBytes) * effectiveCompressionRatio)
    }

    /// Estimated remaining upload size on the Source Drive after applying HEVC transcode settings.
    var estimatedRemainingBytes: Int64 {
        max(0, pendingOriginalBytes - projectedRemainingSavingsBytes)
    }

    var timedCompletedItems: [MediaMigrationItem] {
        completedItems.filter { ($0.durationSeconds ?? 0) > 1 }
    }

    var averageBytesPerSecond: Double? {
        let timed = timedCompletedItems
        guard !timed.isEmpty else { return nil }
        let totalBytes = timed.reduce(Int64(0)) { $0 + ($1.transcodedSizeBytes ?? $1.originalSizeBytes) }
        let totalSecs = timed.reduce(0.0) { $0 + ($1.durationSeconds ?? 0) }
        guard totalSecs > 0 else { return nil }
        return Double(totalBytes) / totalSecs
    }

    var averageDurationSeconds: Double? {
        let timed = timedCompletedItems
        guard !timed.isEmpty else { return nil }
        return timed.reduce(0.0) { $0 + ($1.durationSeconds ?? 0) } / Double(timed.count)
    }

    var dailyHistory: [(day: String, bytes: Int64)] {
        state.dailyUploadedBytes
            .map { (day: $0.key, bytes: $0.value) }
            .sorted { $0.day > $1.day }
            .prefix(14)
            .reversed()
    }

    var filteredItems: [MediaMigrationItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return state.items.filter { item in
            let matchesFilter: Bool
            switch filterMode {
            case .all, .metrics: matchesFilter = true
            case .pending: matchesFilter = (item.stage == .pending || item.stage.isActive)
            case .transcode: matchesFilter = item.effectiveTranscode && item.stage != .completed
            case .completed: matchesFilter = (item.stage == .completed)
            case .failed: matchesFilter = (item.stage == .failed)
            }
            guard matchesFilter else { return false }
            if q.isEmpty { return true }
            return item.filename.localizedCaseInsensitiveContains(q)
        }
    }

    // MARK: - Actions

    func appendLog(_ line: String) {
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm:ss"
        logLines.append("[\(tf.string(from: Date()))] \(line)")
        if logLines.count > 400 {
            logLines.removeFirst(logLines.count - 400)
        }
    }

    func scanSource(onToast: @escaping (String) -> Void) {
        guard !isScanning else { return }
        isScanning = true
        let cfg = state.config
        let existing = state.items
        Task {
            do {
                let updated = try await Task.detached(priority: .userInitiated) {
                    try self.engine.scanSourceDirectory(config: cfg, existingItems: existing)
                }.value
                self.state.items = updated
                self.save()
                self.isScanning = false
                let pending = updated.filter { $0.stage == .pending }.count
                let hevc = updated.filter { $0.stage == .pending && $0.effectiveTranscode }.count
                let msg = "Scanned \(pending.formatted()) pending movies (\(hevc.formatted()) queued for HEVC transcode)"
                self.appendLog(msg)
                onToast(msg)
            } catch {
                self.isScanning = false
                self.appendLog("Scan failed: \(error.localizedDescription)")
                onToast(error.localizedDescription)
            }
        }
    }

    func reapplyTranscodeThreshold() {
        let threshold = state.config.transcodeThresholdBytes
        for idx in state.items.indices {
            state.items[idx].autoTranscode = state.config.transcodeEnabled && (state.items[idx].originalSizeBytes >= threshold)
        }
        save()
    }

    func toggleTranscode(for filename: String) {
        guard let idx = state.items.firstIndex(where: { $0.filename == filename }) else { return }
        let next = !state.items[idx].effectiveTranscode
        state.items[idx].transcodeOverride = next
        save()
    }

    func moveToTop(_ filename: String) {
        guard let idx = state.items.firstIndex(where: { $0.filename == filename }), idx > 0 else { return }
        let item = state.items.remove(at: idx)
        state.items.insert(item, at: 0)
        save()
    }

    func retryItem(_ filename: String) {
        guard let idx = state.items.firstIndex(where: { $0.filename == filename }) else { return }
        state.items[idx].stage = .pending
        state.items[idx].errorMessage = nil
        save()
    }

    func toggleSkip(_ filename: String) {
        guard let idx = state.items.firstIndex(where: { $0.filename == filename }) else { return }
        if state.items[idx].stage == .skipped {
            state.items[idx].stage = .pending
        } else if state.items[idx].stage == .pending || state.items[idx].stage == .failed {
            state.items[idx].stage = .skipped
        }
        save()
    }

    var pendingHEVCCount: Int {
        state.items.filter { ($0.stage == .pending || $0.stage.isActive) && $0.effectiveTranscode }.count
    }

    var pendingCopyCount: Int {
        state.items.filter { ($0.stage == .pending || $0.stage.isActive) && !$0.effectiveTranscode }.count
    }

    var nextUpItems: [MediaMigrationItem] {
        Array(state.items.filter { $0.stage == .pending }.prefix(5))
    }

    var selectedPendingItems: [MediaMigrationItem] {
        state.items.filter { selectedFilenames.contains($0.filename) && ($0.stage == .pending || $0.stage == .failed) }
    }

    func toggleSelection(_ filename: String) {
        if selectedFilenames.contains(filename) {
            selectedFilenames.remove(filename)
        } else {
            selectedFilenames.insert(filename)
        }
    }

    func clearSelection() {
        selectedFilenames.removeAll()
    }

    func applySortOrder(_ order: QueueSortOrder) {
        sortOrder = order
        switch order {
        case .manual:
            state.items.sort { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }
        case .largestFirst:
            state.items.sort { $0.originalSizeBytes > $1.originalSizeBytes }
        case .smallestFirst:
            state.items.sort { $0.originalSizeBytes < $1.originalSizeBytes }
        }
        save()
    }

    func startQueue(jellyfinConfig: JellyfinConfiguration, onToast: @escaping (String) -> Void) {
        guard !isRunning else { return }
        isRunning = true
        pauseAfterCurrent = false
        isWaitingForWindow = false
        isWaitingForQuota = false
        quotaPauseUntil = nil
        isWaitingForNetwork = false
        activeBatchTotal = 0
        activeBatchCompleted = 0
        appendLog("Migration queue started (\(pendingCount) pending).")

        runnerTask = Task {
            await runLoop(targetFilenames: nil, jellyfinConfig: jellyfinConfig, onToast: onToast)
        }
    }

    func runMovies(_ filenames: [String], jellyfinConfig: JellyfinConfiguration, onToast: @escaping (String) -> Void) {
        guard !isRunning else {
            onToast("A migration is already running. Pause it first.")
            return
        }
        guard !filenames.isEmpty else { return }
        for name in filenames {
            if let idx = state.items.firstIndex(where: { $0.filename == name }),
               state.items[idx].stage == .failed || state.items[idx].stage == .skipped {
                state.items[idx].stage = .pending
                state.items[idx].errorMessage = nil
            }
        }
        save()
        isRunning = true
        pauseAfterCurrent = false
        isWaitingForWindow = false
        isWaitingForQuota = false
        quotaPauseUntil = nil
        isWaitingForNetwork = false
        activeBatchTotal = filenames.count
        activeBatchCompleted = 0
        appendLog("Starting selected batch (\(filenames.count) \(filenames.count == 1 ? "movie" : "movies")).")

        runnerTask = Task {
            await runLoop(targetFilenames: filenames, jellyfinConfig: jellyfinConfig, onToast: onToast)
        }
    }

    func runSingleMovie(_ filename: String, jellyfinConfig: JellyfinConfiguration, onToast: @escaping (String) -> Void) {
        runMovies([filename], jellyfinConfig: jellyfinConfig, onToast: onToast)
    }

    /// Graceful pause: finishes the active movie cleanly (upload + checksum + Migrated move) before stopping.
    func requestGracefulPause(onToast: @escaping (String) -> Void) {
        guard isRunning else { return }
        if activeProgress == nil || isWaitingForWindow || isWaitingForQuota || isWaitingForNetwork {
            stopImmediately()
            onToast("Migration queue paused.")
            return
        }
        pauseAfterCurrent = true
        appendLog("Pause requested — will finish current movie and stop cleanly.")
        onToast("Will stop cleanly after current movie finishes.")
    }

    /// Immediate cancellation if the user explicitly aborts mid-movie.
    func stopImmediately() {
        isRunning = false
        pauseAfterCurrent = false
        isWaitingForWindow = false
        isWaitingForQuota = false
        quotaPauseUntil = nil
        isWaitingForNetwork = false
        activeBatchTotal = 0
        activeBatchCompleted = 0
        runnerTask?.cancel()
        runnerTask = nil
        activeProgress = nil
        for idx in state.items.indices where state.items[idx].stage.isActive {
            state.items[idx].stage = .pending
        }
        save()
        appendLog("Migration stopped immediately.")
    }

    private func runLoop(
        targetFilenames: [String]?,
        jellyfinConfig: JellyfinConfiguration,
        onToast: @escaping (String) -> Void
    ) async {
        var remainingTargets = targetFilenames ?? []
        let isTargetedBatch = (targetFilenames != nil)

        while isRunning && !Task.isCancelled {
            if pauseAfterCurrent {
                appendLog("Paused cleanly after finishing previous movie.")
                onToast("Migration queue paused cleanly.")
                break
            }

            // 1. Blackout Window Guard (applies to both full queues and manual selected queues;
            // finishes any in-progress movie before pausing at blackout start unless Run Now Override is enabled)
            if state.config.isInBlackoutWindow() && !overrideBlackout {
                isWaitingForWindow = true
                activeProgress = nil
                appendLog("Inside no-run window (\(formatHour(state.config.blackoutStartHour))–\(formatHour(state.config.blackoutEndHour))). Waiting until \(formatHour(state.config.blackoutEndHour))…")
                while isRunning && !pauseAfterCurrent && !Task.isCancelled && state.config.isInBlackoutWindow() && !overrideBlackout {
                    try? await Task.sleep(for: .seconds(30))
                }
                isWaitingForWindow = false
                if !isRunning || pauseAfterCurrent || Task.isCancelled { break }
            }

            // 2. Rolling 24-Hour Quota Guard (for full queue runs)
            if !isTargetedBatch && state.uploadedBytesLast24Hours() >= state.config.dailyQuotaCapBytes {
                isWaitingForQuota = true
                activeProgress = nil
                let nextSlot = state.nextQuotaAvailabilityDate(capBytes: state.config.dailyQuotaCapBytes)
                quotaPauseUntil = nextSlot
                let resumeNote = nextSlot.map { " Next slot opens around \(formatResumeDateTime($0))." } ?? ""
                appendLog("Rolling 24h upload cap (\(Int(state.config.dailyQuotaCapGB)) GB) reached.\(resumeNote) Auto-resuming when quota frees…")
                while isRunning && !pauseAfterCurrent && !Task.isCancelled && state.uploadedBytesLast24Hours() >= state.config.dailyQuotaCapBytes {
                    quotaPauseUntil = state.nextQuotaAvailabilityDate(capBytes: state.config.dailyQuotaCapBytes)
                    try? await Task.sleep(for: .seconds(60))
                }
                isWaitingForQuota = false
                quotaPauseUntil = nil
                if !isRunning || pauseAfterCurrent || Task.isCancelled { break }
                appendLog("Rolling 24h quota available — resuming migration queue.")
            }

            // 2b. Internet Connectivity Guard (pauses cleanly while offline, auto-resumes when back)
            if !isNetworkOnline {
                isWaitingForNetwork = true
                activeProgress = nil
                appendLog("Internet connection offline. Waiting for network to recover…")
                while isRunning && !pauseAfterCurrent && !Task.isCancelled && !isNetworkOnline {
                    try? await Task.sleep(for: .seconds(2))
                }
                if !isRunning || pauseAfterCurrent || Task.isCancelled {
                    isWaitingForNetwork = false
                    break
                }
                try? await Task.sleep(for: .seconds(3))
                isWaitingForNetwork = false
                appendLog("Internet restored — resuming migration queue.")
            }

            // 3. Pick target item
            let nextIdx: Int?
            if isTargetedBatch {
                if remainingTargets.isEmpty {
                    nextIdx = nil
                } else {
                    let targetName = remainingTargets.removeFirst()
                    nextIdx = state.items.firstIndex(where: { $0.filename == targetName && $0.stage == .pending })
                }
            } else {
                nextIdx = state.items.firstIndex(where: { $0.stage == .pending })
            }

            guard let idx = nextIdx else {
                if isTargetedBatch {
                    let count = activeBatchCompleted
                    appendLog("Finished selected batch (\(count) \(count == 1 ? "movie" : "movies")).")
                    onToast("Completed \(count) selected \(count == 1 ? "movie" : "movies").")
                } else {
                    appendLog("All queued movies are complete!")
                    onToast("Migration queue complete.")
                }
                break
            }

            let item = state.items[idx]
            let cfg = state.config
            state.items[idx].stage = item.effectiveTranscode ? .transcoding : .exportingMetadata
            state.items[idx].errorMessage = nil
            save()

            do {
                let result = try await engine.migrateItem(
                    item,
                    config: cfg,
                    reachability: reachability,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.isWaitingForNetwork = progress.detail.contains("Waiting for internet")
                            // Keep progress monotonic within the same file+stage to avoid visual jitter
                            if let prev = self.activeProgress,
                               prev.filename == progress.filename,
                               prev.stage == progress.stage,
                               let prevFrac = prev.fraction,
                               let newFrac = progress.fraction,
                               newFrac < prevFrac {
                                self.activeProgress = MediaMigrationStepProgress(
                                    filename: progress.filename,
                                    stage: progress.stage,
                                    detail: progress.detail,
                                    fraction: prevFrac
                                )
                            } else {
                                self.activeProgress = progress
                            }
                            if let i = self.state.items.firstIndex(where: { $0.filename == progress.filename }) {
                                self.state.items[i].stage = progress.stage
                            }
                        }
                    },
                    onLog: { [weak self] line in
                        Task { @MainActor [weak self] in
                            self?.appendLog(line)
                        }
                    }
                )

                if let i = self.state.items.firstIndex(where: { $0.filename == item.filename }) {
                    state.items[i].stage = .completed
                    state.items[i].remoteFilename = result.remoteFilename
                    state.items[i].transcodedSizeBytes = result.transcodedSizeBytes
                    state.items[i].completedAt = Date()
                    state.items[i].durationSeconds = result.durationSeconds
                }
                selectedFilenames.remove(item.filename)
                if isTargetedBatch {
                    activeBatchCompleted += 1
                }
                state.recordUpload(bytes: result.uploadedBytes)
                save()
                refreshStorageUsage()

                if cfg.autoTriggerJellyfinScan && jellyfinConfig.isEnabled {
                    let apiKey = JellyfinKeychainStore().loadAPIKey()
                    if !apiKey.isEmpty {
                        let jfService = JellyfinService()
                        try? await jfService.triggerLibraryScan(serverURL: jellyfinConfig.serverURL, apiKey: apiKey)
                    }
                }
            } catch is CancellationError {
                if let i = state.items.firstIndex(where: { $0.filename == item.filename }) {
                    state.items[i].stage = .pending
                }
                save()
                break
            } catch MediaMigrationError.googleQuotaExceeded {
                // Keep movie pending (not failed) and pause cleanly before auto-resuming
                if let i = state.items.firstIndex(where: { $0.filename == item.filename }) {
                    state.items[i].stage = .pending
                    state.items[i].errorMessage = nil
                }
                if isTargetedBatch {
                    remainingTargets.insert(item.filename, at: 0)
                }
                save()

                // Probe every 60 min (or sooner if rolling ledger predicts an earlier slot >= 5 min away)
                let now = Date()
                let defaultResume = now.addingTimeInterval(3600)
                let resumeAt: Date = {
                    if let predicted = state.nextQuotaAvailabilityDate(capBytes: state.config.dailyQuotaCapBytes, at: now),
                       predicted > now.addingTimeInterval(300),
                       predicted < defaultResume {
                        return predicted
                    }
                    return defaultResume
                }()
                isWaitingForQuota = true
                quotaPauseUntil = resumeAt
                activeProgress = nil
                appendLog("Google Drive 750 GB limit hit on \(item.filename). Kept pending — pausing until \(formatResumeDateTime(resumeAt)) before auto-retrying…")
                while isRunning && !pauseAfterCurrent && !Task.isCancelled && Date() < resumeAt {
                    try? await Task.sleep(for: .seconds(30))
                }
                isWaitingForQuota = false
                quotaPauseUntil = nil
                if !isRunning || pauseAfterCurrent || Task.isCancelled { break }
                appendLog("Quota cooldown finished — auto-resuming migration queue.")
            } catch {
                if let i = state.items.firstIndex(where: { $0.filename == item.filename }) {
                    state.items[i].stage = .failed
                    state.items[i].errorMessage = error.localizedDescription
                }
                save()
                appendLog("Failed \(item.filename): \(error.localizedDescription)")
            }
        }
        isRunning = false
        pauseAfterCurrent = false
        isWaitingForWindow = false
        isWaitingForQuota = false
        quotaPauseUntil = nil
        isWaitingForNetwork = false
        activeBatchTotal = 0
        activeBatchCompleted = 0
        activeProgress = nil
    }

    // MARK: - Native macOS networkQuality Monitor

    func runNetworkQualityTest(manual: Bool = true) {
        guard !isTestingNetwork else { return }
        isTestingNetwork = true
        networkQualityError = nil
        let service = networkQualityService

        networkTestTask = Task { [weak self] in
            do {
                let sample = try await service.runTest(maxRuntimeSeconds: 12)
                guard let self else { return }
                self.networkQuality = sample
                self.networkQualityHistory.insert(sample, at: 0)
                if self.networkQualityHistory.count > 10 {
                    self.networkQualityHistory.removeLast(self.networkQualityHistory.count - 10)
                }
                self.isTestingNetwork = false
                let trigger = manual ? "Manual" : "Auto"
                self.appendLog(
                    String(
                        format: "Network Quality (%@): ↓ %.0f Mbps / ↑ %.0f Mbps · %d RPM (%@)",
                        trigger,
                        sample.downloadMbps,
                        sample.uploadMbps,
                        sample.responsivenessRPM,
                        sample.rating.rawValue
                    )
                )
            } catch is CancellationError {
                self?.isTestingNetwork = false
            } catch {
                guard let self else { return }
                self.isTestingNetwork = false
                self.networkQualityError = error.localizedDescription
                self.appendLog("Network Quality check failed: \(error.localizedDescription)")
            }
        }
    }

    func startAutoNetworkChecksIfNeeded() {
        let minutes = state.config.networkCheckIntervalMinutes
        guard minutes > 0 else {
            autoNetworkCheckTask?.cancel()
            autoNetworkCheckTask = nil
            return
        }
        guard autoNetworkCheckTask == nil else { return }
        autoNetworkCheckTask = Task { [weak self] in
            while !Task.isCancelled {
                let intervalMinutes = self?.state.config.networkCheckIntervalMinutes ?? 0
                guard intervalMinutes > 0 else { break }
                try? await Task.sleep(for: .seconds(intervalMinutes * 60))
                guard !Task.isCancelled, let self, self.state.config.networkCheckIntervalMinutes > 0 else { break }
                self.runNetworkQualityTest(manual: false)
            }
        }
    }

    func setNetworkCheckInterval(minutes: Int) {
        state.config.networkCheckIntervalMinutes = max(0, minutes)
        save()
        autoNetworkCheckTask?.cancel()
        autoNetworkCheckTask = nil
        if state.config.networkCheckIntervalMinutes > 0 {
            startAutoNetworkChecksIfNeeded()
        }
    }

    // MARK: - Disk & Cloud Storage Monitor

    func refreshStorageUsage() {
        guard !isRefreshingStorage else { return }
        isRefreshingStorage = true
        let remoteName = RcloneEndpoint.remoteName(from: state.config.rcloneRemoteDest) ?? "gdrive"

        storageRefreshTask = Task { [weak self] in
            let macInfo = await Task.detached(priority: .utility) {
                StorageUsageInfo.readMacHD()
            }.value
            if let self, let macInfo {
                self.macStorage = macInfo
            }

            let quota = await Task.detached(priority: .utility) {
                try? await RcloneService().fetchQuota(remoteName: remoteName)
            }.value
            guard let self else { return }
            if let quota, let driveInfo = StorageUsageInfo.fromRcloneQuota(quota) {
                self.driveStorage = driveInfo
            }
            self.isRefreshingStorage = false
        }
    }

    func formatHour(_ hour: Int) -> String {
        let h = ((hour % 24) + 24) % 24
        if h == 0 { return "12:00 AM" }
        if h < 12 { return "\(h):00 AM" }
        if h == 12 { return "12:00 PM" }
        return "\(h - 12):00 PM"
    }

    func formatResumeDateTime(_ date: Date) -> String {
        let f = DateFormatter()
        if Calendar.current.isDateInToday(date) {
            f.dateStyle = .none
            f.timeStyle = .short
        } else {
            f.dateFormat = "EEE h:mm a"
        }
        return f.string(from: date)
    }
}

struct MediaMigrationView: View {
    @Bindable var model: WorkspaceModel
    @Bindable var migration: MediaMigrationModel
    @State private var showSettingsPopover = false
    @State private var showStartQueueSheet = false
    @State private var showNetworkPopover = false

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        let theme = model.theme

        VStack(spacing: 0) {
            // MARK: Top Toolbar
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                    Text("Migration")
                        .font(.system(size: 15, weight: .semibold))
                    statusPill
                }
                .padding(.leading, 8)

                Spacer()

                // Scan Source Folder
                Button {
                    migration.scanSource { msg in model.showToast(msg) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                        Text(migration.isScanning ? "Scanning…" : "Scan Library")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
                .disabled(migration.isScanning)

                // Settings Popover
                Button {
                    showSettingsPopover.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11.5, weight: .medium))
                        Text("Rules & Schedule")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
                .popover(isPresented: $showSettingsPopover, arrowEdge: .bottom) {
                    settingsPopover
                        .presentationBackground(theme.windowBG)
                }

                // Single Context-Aware Start / Pause / Stop Control
                if migration.isRunning {
                    if migration.pauseAfterCurrent {
                        Button {
                            migration.stopImmediately()
                            model.showToast("Migration stopped immediately.")
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Stop Now")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(Color.red, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.purePlain)
                        .help("Abort the active movie immediately instead of waiting for it to finish")
                    } else {
                        Button {
                            migration.requestGracefulPause { msg in model.showToast(msg) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "pause.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Pause After Current")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(Color.orange, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.purePlain)
                        .help("Finishes the movie currently uploading, then stops cleanly")
                    }
                } else {
                    let selectedCount = migration.selectedPendingItems.count
                    if selectedCount > 0 {
                        Button {
                            migration.clearSelection()
                        } label: {
                            Text("Clear")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .frame(height: 30)
                        }
                        .buttonStyle(.purePlain)
                    }

                    Button {
                        if migration.state.config.autoTriggerJellyfinScan
                            && model.externalDrives.jellyfinConfig.isEnabled
                            && JellyfinKeychainStore().loadAPIKey().isEmpty {
                            model.showMissingAPIKeysSheet = true
                        } else {
                            showStartQueueSheet = true
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text(selectedCount > 0 ? "Start Queue (\(selectedCount))" : "Start Queue")
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(theme.accentColor.swiftUIColor, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.purePlain)
                    .disabled(migration.pendingCount == 0)
                    .help(selectedCount > 0
                          ? "Migrate only the \(selectedCount) selected movie(s) in order and stop"
                          : "Start migrating all pending movies")
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            .background(theme.windowBG)

            Divider()

            // MARK: Summary Metrics Strip
            HStack(spacing: 14) {
                metricCell(
                    title: "Migrated",
                    value: "\(migration.completedCount.formatted()) / \(migration.totalCount.formatted())",
                    accent: theme.accentColor.swiftUIColor
                )
                Divider().frame(height: 28)
                metricCell(
                    title: "HEVC Saved",
                    value: formatBytes(migration.totalBytesSaved),
                    accent: .green
                )
                Divider().frame(height: 28)
                metricCell(
                    title: "24h Upload",
                    value: "\(formatBytes(migration.uploadedBytesLast24Hours)) / \(Int(migration.state.config.dailyQuotaCapGB)) GB",
                    accent: migration.isWaitingForQuota ? .orange : .primary
                )
                .help(
                    "Rolling 24-hour upload usage: \(formatBytes(migration.uploadedBytesLast24Hours)) / \(Int(migration.state.config.dailyQuotaCapGB)) GB (Google Drive cap is 750 GB / 24h)\n"
                    + "Calendar today: \(formatBytes(migration.uploadedBytesToday))"
                    + (migration.quotaPauseUntil.map { "\nNext auto-resume: \(migration.formatResumeDateTime($0))" } ?? "")
                )
                Divider().frame(height: 28)
                metricCell(
                    title: "Remaining",
                    value: "\(migration.pendingCount.formatted()) · \(migration.projectedRemainingSavingsBytes > 0 ? "~" : "")\(formatBytes(migration.estimatedRemainingBytes))",
                    accent: .secondary
                )
                .help(
                    "Source: \(migration.state.config.sourceDirectory)\n"
                    + "Physical on source: \(formatBytes(migration.pendingOriginalBytes))\n"
                    + (migration.projectedRemainingSavingsBytes > 0
                       ? "Est. after HEVC (\(Int((migration.effectiveCompressionRatio * 100).rounded()))% avg reduction): ~\(formatBytes(migration.estimatedRemainingBytes))"
                       : "HEVC transcode disabled or 0 movies queued for HEVC")
                )
                Divider().frame(height: 28)
                networkQualityCell
                Divider().frame(height: 28)
                storageUsageCell(
                    title: "Mac HD",
                    info: migration.macStorage,
                    accent: theme.accentColor.swiftUIColor
                )
                Divider().frame(height: 28)
                storageUsageCell(
                    title: "Drive",
                    info: migration.driveStorage,
                    accent: theme.accentColor.swiftUIColor
                )
                Spacer(minLength: 0)

                if migration.inBlackoutNow && migration.state.config.blackoutEnabled {
                    Toggle("Run Now (Override)", isOn: $migration.overrideBlackout)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 11.5, weight: .medium))
                        .fixedSize()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(theme.subtleBG)

            Divider()

            // MARK: Queue Filter Bar
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(MediaMigrationModel.QueueFilter.allCases, id: \.self) { f in
                        let active = migration.filterMode == f
                        Button {
                            migration.filterMode = f
                        } label: {
                            Text(f.rawValue)
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                .padding(.horizontal, 9)
                                .frame(height: 26)
                                .background(
                                    active ? theme.accentColor.swiftUIColor.opacity(0.14) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                                .foregroundStyle(active ? theme.accentColor.swiftUIColor : .secondary)
                        }
                        .buttonStyle(.purePlain)
                    }
                }

                Spacer()

                // Queue Sort Order Menu
                Menu {
                    ForEach(MediaMigrationModel.QueueSortOrder.allCases, id: \.self) { order in
                        Button {
                            migration.applySortOrder(order)
                        } label: {
                            if migration.sortOrder == order {
                                Label(order.rawValue, systemImage: "checkmark")
                            } else {
                                Text(order.rawValue)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 10.5))
                        Text(migration.sortOrder.rawValue)
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(migration.isRunning)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Search movies…", text: $migration.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .frame(width: 180)
                    if !migration.searchText.isEmpty {
                        Button { migration.searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.purePlain)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.22), lineWidth: 1))

                Button {
                    migration.showLogDrawer.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "terminal")
                            .font(.system(size: 11))
                        Text("Log")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(migration.showLogDrawer ? theme.accentColor.swiftUIColor.opacity(0.14) : theme.windowBG, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)

            Divider()

            // MARK: Queue List or Metrics Dashboard
            if migration.filterMode == .metrics {
                metricsDashboardView
            } else if migration.state.items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                    Text("Ready to Migrate DVD Library to Google Drive")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Scans \(migration.state.config.sourceDirectory), queues 1080p rips (>= \(String(format: "%.0f", migration.state.config.transcodeMinSizeGB)) GB) for HEVC transcode, exports Jellyfin metadata & artwork, verifies every upload with rclone check, and respects your no-run window.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                    Button("Scan Library") {
                        migration.scanSource { msg in model.showToast(msg) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(migration.filteredItems) { item in
                            queueRow(item)
                            Divider().padding(.leading, 20).opacity(0.35)
                        }
                    }
                }
            }

            // MARK: Optional Collapsible Activity Log
            if migration.showLogDrawer {
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(migration.logLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 130)
                .background(theme.subtleBG)
            }

            Divider()

            // MARK: Footer
            HStack(spacing: 12) {
                Text("Source: \(migration.state.config.sourceDirectory)  →  \(migration.state.config.rcloneRemoteDest)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if migration.state.config.blackoutEnabled {
                    Text("No-Run Window: \(migration.formatHour(migration.state.config.blackoutStartHour)) – \(migration.formatHour(migration.state.config.blackoutEndHour))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(theme.windowBG)
        }
        .background(theme.windowBG)
        .onAppear {
            migration.startAutoNetworkChecksIfNeeded()
            migration.refreshStorageUsage()
        }
        .sheet(isPresented: $showStartQueueSheet) {
            startQueuePlanSheet
        }
    }

    @ViewBuilder
    private var statusPill: some View {
        let (text, color): (String, Color) = {
            if migration.pauseAfterCurrent {
                return ("Stopping After Current", .orange)
            }
            if migration.isWaitingForNetwork {
                return ("Waiting for Internet", .orange)
            }
            if migration.isWaitingForQuota {
                if let until = migration.quotaPauseUntil {
                    return ("Paused (Quota · \(migration.formatResumeDateTime(until)))", .orange)
                }
                return ("Paused (24h Quota)", .orange)
            }
            if migration.isWaitingForWindow {
                return ("Paused (No-Run Window)", .orange)
            }
            if migration.isRunning {
                if migration.activeBatchTotal > 0 {
                    let current = min(migration.activeBatchTotal, migration.activeBatchCompleted + 1)
                    return ("Running (\(current) of \(migration.activeBatchTotal))", .green)
                }
                return ("Running", .green)
            }
            if migration.inBlackoutNow && migration.state.config.blackoutEnabled {
                return ("No-Run Window", .orange)
            }
            return ("Idle", .secondary)
        }()
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    @ViewBuilder
    private func metricCell(title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(accent)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func storageBarColor(fraction: Double, accent: Color) -> Color {
        if fraction >= 0.95 { return .red }
        if fraction >= 0.85 { return .orange }
        return accent
    }

    @ViewBuilder
    private func storageUsageCell(title: String, info: StorageUsageInfo?, accent: Color) -> some View {
        Button {
            migration.refreshStorageUsage()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let info {
                        Text(info.compactSummary)
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } else if migration.isRefreshingStorage {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Text("—")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                GeometryReader { geo in
                    let fraction = info?.usedFraction ?? 0
                    let fillWidth = fraction > 0 ? max(4, geo.size.width * fraction) : 0
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.secondary.opacity(0.18))
                        if fillWidth > 0 {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(storageBarColor(fraction: fraction, accent: accent))
                                .frame(width: fillWidth)
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.secondary.opacity(0.16), lineWidth: 0.5)
                    )
                }
                .frame(height: 11)
            }
            .frame(minWidth: 104, idealWidth: 138, maxWidth: 176)
            .contentShape(Rectangle())
        }
        .buttonStyle(.purePlain)
        .layoutPriority(-1)
        .help(
            info.map {
                "\(title): \($0.formattedUsed) of \($0.formattedTotal) used (\($0.formattedAvailable) available) · Click to refresh"
            } ?? "\(title) storage usage · Click to refresh"
        )
    }

    private func ratingColor(_ rating: NetworkQualityRating) -> Color {
        switch rating {
        case .high: return .green
        case .medium: return .orange
        case .low: return .red
        }
    }

    private func formatShortTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        return f.string(from: date)
    }

    @ViewBuilder
    private var networkQualityCell: some View {
        let theme = model.theme
        Button {
            if migration.networkQuality == nil && !migration.isTestingNetwork {
                migration.runNetworkQualityTest(manual: true)
            } else {
                showNetworkPopover.toggle()
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Network")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if migration.isTestingNetwork {
                    HStack(spacing: 5) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Testing…")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.accentColor.swiftUIColor)
                            .lineLimit(1)
                    }
                } else if let sample = migration.networkQuality {
                    Text(String(format: "↓ %.0f · ↑ %.0f Mbps", sample.downloadMbps, sample.uploadMbps))
                        .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                } else if migration.networkQualityError != nil {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                        Text("Retry Test")
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.orange)
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "speedometer")
                            .font(.system(size: 11.5))
                        Text("Test Speed")
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(theme.accentColor.swiftUIColor)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.purePlain)
        .help(
            migration.state.config.networkCheckIntervalMinutes > 0
                ? "Runs macOS networkQuality to check download, upload, and responsiveness under load (auto-runs every \(migration.state.config.networkCheckIntervalMinutes) min)"
                : "Runs macOS networkQuality to check download, upload, and responsiveness under load (manual only)"
        )
        .popover(isPresented: $showNetworkPopover, arrowEdge: .bottom) {
            networkQualityPopover
                .presentationBackground(theme.windowBG)
        }
    }

    private var networkQualityPopover: some View {
        let theme = model.theme
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Network Quality", systemImage: "speedometer")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if let sample = migration.networkQuality {
                    Text(sample.rating.rawValue)
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(ratingColor(sample.rating).opacity(0.14), in: Capsule())
                        .foregroundStyle(ratingColor(sample.rating))
                }
            }

            Divider()

            if let sample = migration.networkQuality {
                VStack(spacing: 6) {
                    HStack {
                        Text("Download")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.1f Mbps", sample.downloadMbps))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                    HStack {
                        Text("Upload")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.1f Mbps", sample.uploadMbps))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                    HStack {
                        Text("Responsiveness")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(sample.responsivenessRPM) RPM")
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(ratingColor(sample.rating))
                    }
                    if let rtt = sample.baseRTTms {
                        HStack {
                            Text("Idle Latency")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.0f ms", rtt))
                                .monospacedDigit()
                        }
                    }
                    HStack {
                        Text("Measured")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(formatShortTime(sample.measuredAt) + (sample.interfaceName.map { " · \($0)" } ?? ""))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .font(.system(size: 12))
            } else if let err = migration.networkQualityError {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
            } else {
                Text("Click Run Test Now to measure throughput and responsiveness using macOS networkQuality.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            if migration.networkQualityHistory.count > 1 {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recent Checks")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(migration.networkQualityHistory.prefix(5)) { entry in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(ratingColor(entry.rating))
                                .frame(width: 6, height: 6)
                            Text(formatShortTime(entry.measuredAt))
                                .foregroundStyle(.secondary)
                                .frame(width: 58, alignment: .leading)
                            Spacer()
                            Text(String(format: "↓%.0f / ↑%.0f", entry.downloadMbps, entry.uploadMbps))
                            Text("· \(entry.responsivenessRPM) RPM")
                                .foregroundStyle(.secondary)
                        }
                        .font(.system(size: 11).monospacedDigit())
                    }
                }
            }

            Divider()

            HStack {
                Text("Auto-Check")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: Binding(
                    get: { migration.state.config.networkCheckIntervalMinutes },
                    set: { migration.setNetworkCheckInterval(minutes: $0) }
                )) {
                    ForEach(MediaMigrationModel.networkCheckIntervalOptions, id: \.minutes) { opt in
                        Text(opt.label).tag(opt.minutes)
                    }
                }
                .labelsHidden()
                .frame(width: 96)
            }

            Button {
                migration.runNetworkQualityTest(manual: true)
            } label: {
                HStack(spacing: 6) {
                    if migration.isTestingNetwork {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Running networkQuality…")
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Run Test Now")
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .foregroundStyle(.white)
                .background(theme.accentColor.swiftUIColor, in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.purePlain)
            .disabled(migration.isTestingNetwork)
        }
        .padding(14)
        .frame(width: 270)
    }

    @ViewBuilder
    private func queueRow(_ item: MediaMigrationItem) -> some View {
        let theme = model.theme
        let rowProgress: MediaMigrationStepProgress? = (migration.activeProgress?.filename == item.filename) ? migration.activeProgress : nil
        let isSelected = migration.selectedFilenames.contains(item.filename)
        let isSelectable = (item.stage == .pending || item.stage == .failed)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if isSelectable && !migration.isRunning {
                    Button {
                        migration.toggleSelection(item.filename)
                    } label: {
                        Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                            .font(.system(size: 13))
                            .foregroundStyle(isSelected ? theme.accentColor.swiftUIColor : .secondary.opacity(0.75))
                            .frame(width: 16)
                    }
                    .buttonStyle(.purePlain)
                } else {
                    stageIcon(item.stage)
                        .frame(width: 16)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.filename)
                        .font(.system(size: 12.5, weight: rowProgress != nil ? .semibold : .medium))
                        .lineLimit(1)
                    if let err = item.errorMessage {
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                            .lineLimit(1)
                    } else if item.stage == .completed {
                        Text(completedSubtitle(for: item))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(item.bytesSaved > 0 ? Color.green : Color.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 12)

                // Quick single-movie play button (when idle & pending/failed)
                if !migration.isRunning && isSelectable {
                    Button {
                        migration.runSingleMovie(item.filename, jellyfinConfig: model.externalDrives.jellyfinConfig) { msg in
                            model.showToast(msg)
                        }
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(isSelected ? theme.accentColor.swiftUIColor : .secondary)
                            .frame(width: 22, height: 22)
                            .background(
                                isSelected ? theme.accentColor.swiftUIColor.opacity(0.14) : Color.secondary.opacity(0.10),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.purePlain)
                    .help("Migrate only \(item.filename) and stop")
                }

                // Transcode toggle badge
                Button {
                    migration.toggleTranscode(for: item.filename)
                } label: {
                    Text(item.effectiveTranscode ? "HEVC" : "Copy")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            item.effectiveTranscode
                                ? theme.accentColor.swiftUIColor.opacity(0.14)
                                : Color.secondary.opacity(0.12),
                            in: Capsule()
                        )
                        .foregroundStyle(item.effectiveTranscode ? theme.accentColor.swiftUIColor : .secondary)
                }
                .buttonStyle(.purePlain)
                .disabled(item.stage == .completed || item.stage.isActive)
                .help("Click to toggle HEVC transcode vs direct copy")

                Text(formatBytes(item.originalSizeBytes))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 74, alignment: .trailing)

                Text(item.stage.rawValue)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(stageColor(item.stage))
                    .frame(width: 96, alignment: .trailing)
            }

            // Single, smooth inline per-file upload / transcode progress bar
            if let prog = rowProgress {
                HStack(alignment: .center, spacing: 12) {
                    if let frac = prog.fraction {
                        let clamped = min(1.0, max(0.0, frac))
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.secondary.opacity(0.18))
                                Capsule()
                                    .fill(theme.accentColor.swiftUIColor)
                                    .frame(width: clamped > 0 ? max(4, geo.size.width * clamped) : 0)
                                    .animation(.linear(duration: 0.25), value: clamped)
                            }
                        }
                        .frame(height: 5)
                        .frame(maxWidth: .infinity)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                            .tint(theme.accentColor.swiftUIColor)
                            .frame(maxWidth: .infinity)
                    }
                    Text(prog.detail)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
                .padding(.leading, 26)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(
            rowProgress != nil
                ? theme.accentColor.swiftUIColor.opacity(0.06)
                : (isSelected ? theme.accentColor.swiftUIColor.opacity(0.08) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard isSelectable && !migration.isRunning else { return }
            migration.toggleSelection(item.filename)
        }
        .contextMenu {
            if !migration.isRunning && (item.stage == .pending || item.stage == .failed) {
                Button("Migrate Only This Movie") {
                    migration.runSingleMovie(item.filename, jellyfinConfig: model.externalDrives.jellyfinConfig) { msg in
                        model.showToast(msg)
                    }
                }
                Divider()
            }
            if item.stage == .pending {
                Button("Move to Top of Queue") { migration.moveToTop(item.filename) }
            }
            if item.stage != .completed && !item.stage.isActive {
                Button(item.effectiveTranscode ? "Switch to Direct Copy" : "Switch to HEVC Transcode") {
                    migration.toggleTranscode(for: item.filename)
                }
            }
            if item.stage == .failed {
                Button("Retry Movie") { migration.retryItem(item.filename) }
            }
            if item.stage == .pending || item.stage == .failed || item.stage == .skipped {
                Button(item.stage == .skipped ? "Unskip" : "Skip Movie") {
                    migration.toggleSkip(item.filename)
                }
            }
        }
    }

    private func formatCompletedDate(_ date: Date?) -> String {
        guard let date else { return "—" }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: date)
    }

    private func formatDuration(_ seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return "—" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m \(s)s" }
        return "\(s)s"
    }

    private func completedSubtitle(for item: MediaMigrationItem) -> String {
        var parts: [String] = []
        if let dt = item.completedAt {
            parts.append(formatCompletedDate(dt))
        }
        if let dur = item.durationSeconds, dur > 0 {
            parts.append(formatDuration(dur))
        }
        if let transcoded = item.transcodedSizeBytes, item.bytesSaved > 0 {
            let pct = Int(item.savingsPercent.rounded())
            parts.append("\(formatBytes(item.originalSizeBytes)) → \(formatBytes(transcoded)) (saved \(formatBytes(item.bytesSaved)), \(pct)%)")
        } else {
            parts.append("Direct Copy")
        }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: - Migration Metrics Dashboard

    private var metricsDashboardView: some View {
        let theme = model.theme
        let total = max(1, migration.totalCount)
        let pctDone = Double(migration.completedCount) / Double(total)
        let avgBps = migration.averageBytesPerSecond
        let gbPerHour: Double? = avgBps.map { ($0 * 3600.0) / 1_000_000_000.0 }
        let estHoursLeft: Double? = {
            guard let gph = gbPerHour, gph > 0 else { return nil }
            let netRemainingGB = Double(migration.estimatedRemainingBytes) / 1_000_000_000.0
            return netRemainingGB / gph
        }()
        let activeHoursPerDay: Double = {
            let cfg = migration.state.config
            guard cfg.blackoutEnabled else { return 24.0 }
            let start = ((cfg.blackoutStartHour % 24) + 24) % 24
            let end = ((cfg.blackoutEndHour % 24) + 24) % 24
            let blocked = start < end ? (end - start) : (24 - start + end)
            return max(1.0, Double(24 - blocked))
        }()

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Overall Progress Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Overall Library Progress")
                            .font(.system(size: 13.5, weight: .semibold))
                        Spacer()
                        Text("\(migration.completedCount.formatted()) / \(migration.totalCount.formatted()) movies (\(String(format: "%.1f%%", pctDone * 100)))")
                            .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(theme.accentColor.swiftUIColor)
                    }
                    ProgressView(value: pctDone, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(theme.accentColor.swiftUIColor)

                    HStack(spacing: 20) {
                        if let gph = gbPerHour {
                            Label(String(format: "Avg Throughput: %.2f GB/hr", gph), systemImage: "speedometer")
                        } else {
                            Label("Avg Throughput: Waiting for timed MediaManager run", systemImage: "speedometer")
                        }
                        if let avgDur = migration.averageDurationSeconds {
                            Label("Avg Time / Movie: \(formatDuration(avgDur))", systemImage: "timer")
                        }
                        if let hrs = estHoursLeft {
                            let days = hrs / activeHoursPerDay
                            Label(String(format: "Est. Remaining: %.1f days (%.0f hrs/day)", days, activeHoursPerDay), systemImage: "calendar")
                        }
                    }
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .padding(16)
                .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 10))

                // 2-Column Compression + Daily Upload Cards
                HStack(alignment: .top, spacing: 14) {
                    // HEVC Compression Savings Card
                    VStack(alignment: .leading, spacing: 10) {
                        Label("HEVC Space Savings", systemImage: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.green)

                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Saved So Far")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(formatBytes(migration.totalBytesSaved))
                                    .font(.system(size: 18, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.green)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("Avg Reduction")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(migration.averageCompressionPercent > 0
                                     ? String(format: "%.0f%%", migration.averageCompressionPercent)
                                     : "—")
                                    .font(.system(size: 18, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.primary)
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Compressed Movies")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(migration.compressedItems.count.formatted())")
                                    .monospacedDigit()
                            }
                            HStack {
                                Text("Original → Compressed")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(formatBytes(migration.totalCompressedOriginalBytes)) → \(formatBytes(migration.totalCompressedFinalBytes))")
                                    .monospacedDigit()
                            }
                            HStack {
                                Text("Projected Total Savings (Remaining HEVC)")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("~\(formatBytes(migration.projectedRemainingSavingsBytes))")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.green)
                                    .monospacedDigit()
                            }
                        }
                        .font(.system(size: 11.5))
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 10))

                    // Daily Upload History Card
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Daily Upload History", systemImage: "chart.bar.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.accentColor.swiftUIColor)

                        if migration.dailyHistory.isEmpty {
                            Text("No daily upload totals recorded yet. Completed runs will chart here.")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 12)
                        } else {
                            let maxDayBytes = max(1, migration.dailyHistory.map(\.bytes).max() ?? 1)
                            VStack(spacing: 6) {
                                ForEach(migration.dailyHistory, id: \.day) { entry in
                                    HStack(spacing: 8) {
                                        Text(entry.day)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 82, alignment: .leading)
                                        GeometryReader { geo in
                                            let frac = min(1.0, Double(entry.bytes) / Double(maxDayBytes))
                                            RoundedRectangle(cornerRadius: 4)
                                                .fill(theme.accentColor.swiftUIColor.opacity(0.8))
                                                .frame(width: max(4, geo.size.width * frac), height: 10)
                                                .frame(maxHeight: .infinity, alignment: .center)
                                        }
                                        .frame(height: 14)
                                        Text(formatBytes(entry.bytes))
                                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                                            .frame(width: 68, alignment: .trailing)
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 10))
                }

                // Completed History Table
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Migrated Movies (\(migration.completedItems.count.formatted()))")
                            .font(.system(size: 13.5, weight: .semibold))
                        Spacer()
                        Text("Synced from \(migration.state.config.migratedHoldDirectory)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    if migration.completedItems.isEmpty {
                        Text("Click \"Scan Library\" to reconcile movies already in your Migrated folder.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(migration.completedItems) { item in
                                HStack(spacing: 10) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.green)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.filename)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(1)
                                        Text(formatCompletedDate(item.completedAt))
                                            .font(.system(size: 11).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if item.bytesSaved > 0, let transcoded = item.transcodedSizeBytes {
                                        Text("HEVC · \(formatBytes(item.originalSizeBytes)) → \(formatBytes(transcoded))")
                                            .font(.system(size: 11.5).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Text("-\(formatBytes(item.bytesSaved)) (\(Int(item.savingsPercent.rounded()))%)")
                                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(.green)
                                            .frame(width: 115, alignment: .trailing)
                                    } else {
                                        Text("Copy · \(formatBytes(item.originalSizeBytes))")
                                            .font(.system(size: 11.5).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Text("—")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 115, alignment: .trailing)
                                    }
                                    Text(formatDuration(item.durationSeconds))
                                        .font(.system(size: 11.5).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 64, alignment: .trailing)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                Divider().opacity(0.4)
                            }
                        }
                        .background(theme.subtleBG.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Start Queue Plan Sheet

    private var startQueuePlanSheet: some View {
        let theme = model.theme
        let cfg = migration.state.config
        let selected = migration.selectedPendingItems
        let usesSelection = !selected.isEmpty
        let targetItems: [MediaMigrationItem] = usesSelection
            ? selected
            : migration.state.items.filter { $0.stage == .pending }
        let targetBytes = targetItems.reduce(Int64(0)) { $0 + $1.originalSizeBytes }
        let hevcCount = targetItems.filter(\.effectiveTranscode).count
        let copyCount = targetItems.count - hevcCount
        let previewItems = Array(targetItems.prefix(6))

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "film.stack")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.accentColor.swiftUIColor)
                Text(usesSelection
                     ? "Start Selected Queue (\(targetItems.count) \(targetItems.count == 1 ? "Movie" : "Movies"))"
                     : "Start Migration Queue")
                    .font(.system(size: 16, weight: .semibold))
            }

            // Breakdown strip
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(usesSelection ? "Selected Movies" : "Pending Movies")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("\(targetItems.count.formatted()) (\(formatBytes(targetBytes)))")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                }
                Divider().frame(height: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text("HEVC Transcode")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("\(hevcCount.formatted()) movies (>= \(String(format: "%.0f", cfg.transcodeMinSizeGB)) GB)")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                }
                Divider().frame(height: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Direct Copy")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("\(copyCount.formatted()) movies")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))

            // Next movies in order
            VStack(alignment: .leading, spacing: 6) {
                Text(usesSelection
                     ? "Selected Movies to Migrate (Stops After Last One)"
                     : "Next Up in Queue (\(migration.sortOrder.rawValue))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                VStack(spacing: 4) {
                    ForEach(Array(previewItems.enumerated()), id: \.element.id) { idx, item in
                        HStack(spacing: 8) {
                            Text("\(idx + 1).")
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 18, alignment: .trailing)
                            Text(item.filename)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Spacer()
                            Text(item.effectiveTranscode ? "HEVC" : "Copy")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    item.effectiveTranscode
                                        ? theme.accentColor.swiftUIColor.opacity(0.14)
                                        : Color.secondary.opacity(0.12),
                                    in: Capsule()
                                )
                                .foregroundStyle(item.effectiveTranscode ? theme.accentColor.swiftUIColor : .secondary)
                            Text(formatBytes(item.originalSizeBytes))
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 68, alignment: .trailing)
                        }
                    }
                    if targetItems.count > previewItems.count {
                        Text("+ \((targetItems.count - previewItems.count).formatted()) more…")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 26)
                    }
                }
                .padding(10)
                .background(theme.subtleBG.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }

            // Safeguards list
            VStack(alignment: .leading, spacing: 5) {
                Label("Processes one movie at a time: Transcode (if HEVC) → Export Jellyfin NFO/Art → Upload → rclone check → Update Collections → Move local file to Migrated/.", systemImage: "checkmark.shield")
                Label(
                    cfg.blackoutEnabled
                        ? "Auto-pauses between movies during \(migration.formatHour(cfg.blackoutStartHour)) – \(migration.formatHour(cfg.blackoutEndHour)) (finishes the active movie first) and resumes at \(migration.formatHour(cfg.blackoutEndHour))."
                        : "No-run window is disabled (will run continuously up to \(Int(cfg.dailyQuotaCapGB)) GB/day).",
                    systemImage: "clock"
                )
                Label("Clicking \"Pause After Current\" finishes the active movie cleanly before stopping.", systemImage: "pause.circle")
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") {
                    showStartQueueSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button(usesSelection
                       ? "Start Queue (\(targetItems.count))"
                       : "Start Queue") {
                    showStartQueueSheet = false
                    if usesSelection {
                        migration.runMovies(targetItems.map(\.filename), jellyfinConfig: model.externalDrives.jellyfinConfig) { msg in
                            model.showToast(msg)
                        }
                    } else {
                        migration.startQueue(jellyfinConfig: model.externalDrives.jellyfinConfig) { msg in
                            model.showToast(msg)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(theme.windowBG)
    }

    @ViewBuilder
    private func stageIcon(_ stage: MediaMigrationStage) -> some View {
        switch stage {
        case .completed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .skipped:
            Image(systemName: "minus.circle").foregroundStyle(.secondary)
        case .pending:
            Image(systemName: "clock").foregroundStyle(.secondary)
        default:
            ProgressView().controlSize(.mini)
        }
    }

    private func stageColor(_ stage: MediaMigrationStage) -> Color {
        switch stage {
        case .completed: return .green
        case .failed: return .red
        case .skipped, .pending: return .secondary
        default: return model.theme.accentColor.swiftUIColor
        }
    }

    // MARK: - Rules & Schedule Popover (Brazzai Standard)

    private var settingsPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Migration Rules & Schedule")
                .font(.system(size: 13.5, weight: .semibold))

            Divider()

            // Transcode Rules
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Transcode Large Movies to HEVC (hvc1)", isOn: $migration.state.config.transcodeEnabled)
                    .font(.system(size: 12, weight: .medium))
                    .onChange(of: migration.state.config.transcodeEnabled) { _, _ in
                        migration.reapplyTranscodeThreshold()
                    }

                if migration.state.config.transcodeEnabled {
                    HStack {
                        Text("Min Size (GB)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        TextField("3.0", value: $migration.state.config.transcodeMinSizeGB, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 64)
                            .font(.system(size: 12).monospacedDigit())
                            .onChange(of: migration.state.config.transcodeMinSizeGB) { _, _ in
                                migration.reapplyTranscodeThreshold()
                            }
                    }
                    HStack {
                        Text("VideoToolbox Quality (-q:v)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Stepper("\(migration.state.config.hevcQuality)", value: $migration.state.config.hevcQuality, in: 50...80)
                            .font(.system(size: 12).monospacedDigit())
                            .onChange(of: migration.state.config.hevcQuality) { _, _ in migration.save() }
                    }
                }
            }

            Divider()

            // No-Run Window
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Pause During No-Run Window", isOn: $migration.state.config.blackoutEnabled)
                    .font(.system(size: 12, weight: .medium))
                    .onChange(of: migration.state.config.blackoutEnabled) { _, _ in migration.save() }

                if migration.state.config.blackoutEnabled {
                    HStack {
                        Text("Start")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $migration.state.config.blackoutStartHour) {
                            ForEach(0..<24, id: \.self) { h in
                                Text(migration.formatHour(h)).tag(h)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 96)
                        .onChange(of: migration.state.config.blackoutStartHour) { _, _ in migration.save() }

                        Text("End")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $migration.state.config.blackoutEndHour) {
                            ForEach(0..<24, id: \.self) { h in
                                Text(migration.formatHour(h)).tag(h)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 96)
                        .onChange(of: migration.state.config.blackoutEndHour) { _, _ in migration.save() }
                    }
                }
            }

            Divider()

            // Quota & Bandwidth
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Bandwidth Limit (KB/s, 0 = Max)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    TextField("0", value: $migration.state.config.bwLimitKBps, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 72)
                        .font(.system(size: 12).monospacedDigit())
                        .onChange(of: migration.state.config.bwLimitKBps) { _, _ in migration.save() }
                }
                HStack {
                    Text("Daily Upload Cap (GB)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    TextField("680", value: $migration.state.config.dailyQuotaCapGB, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 72)
                        .font(.system(size: 12).monospacedDigit())
                        .onChange(of: migration.state.config.dailyQuotaCapGB) { _, _ in migration.save() }
                }
                HStack {
                    Text("Drive Chunk Size")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $migration.state.config.rcloneChunkSizeMB) {
                        ForEach(MediaMigrationModel.rcloneChunkSizeOptions, id: \.self) { mb in
                            Text("\(mb) MB").tag(mb)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 96)
                    .onChange(of: migration.state.config.rcloneChunkSizeMB) { _, _ in migration.save() }
                }
                .help("rclone --drive-chunk-size (higher = faster uploads, uses that much RAM per upload; takes effect on next movie)")
                HStack {
                    Text("Network Quality Check")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { migration.state.config.networkCheckIntervalMinutes },
                        set: { migration.setNetworkCheckInterval(minutes: $0) }
                    )) {
                        ForEach(MediaMigrationModel.networkCheckIntervalOptions, id: \.minutes) { opt in
                            Text(opt.label).tag(opt.minutes)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 96)
                }
            }

            Divider()

            // Paths
            VStack(alignment: .leading, spacing: 5) {
                Text("Source Folder")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField("/Volumes/Media 2/DVD", text: $migration.state.config.sourceDirectory)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .onChange(of: migration.state.config.sourceDirectory) { _, _ in migration.save() }

                Text("Google Drive Remote Destination")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField("gdrive:Jellyfin/DVD", text: $migration.state.config.rcloneRemoteDest)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .onChange(of: migration.state.config.rcloneRemoteDest) { _, _ in migration.save() }

                Text("Local Migrated Hold Folder")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField("/Volumes/Media 2/Migrated", text: $migration.state.config.migratedHoldDirectory)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .onChange(of: migration.state.config.migratedHoldDirectory) { _, _ in migration.save() }
            }
        }
        .padding(14)
        .frame(width: 310)
    }
}
