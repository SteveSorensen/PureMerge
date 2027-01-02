import AppKit
import MediaManagerCore
import SwiftUI

@MainActor
@Observable
final class SystemCareModel {
    enum Tab: String, CaseIterable {
        case clean = "Clean"
        case uninstall = "Uninstall"
        case optimize = "Optimize"
        case analyze = "Analyze"
        case status = "Status"

        var sfSymbol: String {
            switch self {
            case .clean: return "sparkles"
            case .uninstall: return "trash"
            case .optimize: return "bolt.circle"
            case .analyze: return "chart.pie"
            case .status: return "gauge.with.dots.needle.33percent"
            }
        }
    }

    var activeTab: Tab = .clean
    var searchText = ""
    var showLogDrawer = false
    var logLines: [String] = []

    // 1. Clean
    var cleanResult: CleanScanResult?
    var isScanningClean = false
    var isCleaning = false
    var selectedCleanPaths: Set<String> = []
    var collapsedCleanCategories: Set<String> = []

    // 2. Uninstall
    var installedApps: [InstalledApp] = []
    var isScanningApps = false
    var selectedApp: InstalledApp?
    var selectedAppLeftovers: [AppLeftover] = []
    var selectedLeftoverPaths: Set<String> = []
    var isScanningLeftovers = false
    var isUninstalling = false

    // 3. Optimize
    var optimizeTasks: [OptimizeTask] = SystemCareService.defaultOptimizeTasks()
    var runningOptimizeTaskID: String?
    var optimizeResults: [String: OptimizeExecutionResult] = [:]

    // 4. Analyze
    var analyzePath: String = NSHomeDirectory()
    var analyzeResult: DiskUsageAnalysis?
    var isAnalyzing = false

    // 5. Status
    var healthSnapshot: SystemHealthSnapshot?
    var isRefreshingHealth = false
    private var healthMonitorTask: Task<Void, Never>?

    private let service = SystemCareService()

    var selectedCleanCandidates: [CleanCandidate] {
        guard let cleanResult else { return [] }
        return cleanResult.categories
            .flatMap(\.items)
            .filter { selectedCleanPaths.contains($0.path) }
    }

    var selectedCleanBytes: Int64 {
        selectedCleanCandidates.reduce(0) { $0 + $1.sizeBytes }
    }

    var totalReclaimableBytes: Int64 {
        cleanResult?.totalReclaimableBytes ?? 0
    }

    var filteredApps: [InstalledApp] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return installedApps }
        return installedApps.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || ($0.bundleID?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    func appendLog(_ line: String) {
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm:ss"
        logLines.append("[\(tf.string(from: Date()))] \(line)")
        if logLines.count > 300 {
            logLines.removeFirst(logLines.count - 300)
        }
    }

    // MARK: - 1. Clean Actions

    func scanClean(onToast: @escaping (String) -> Void) {
        guard !isScanningClean else { return }
        isScanningClean = true
        let svc = service
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                svc.scanCleanableSpace()
            }.value
            self.cleanResult = result
            // Pre-select safe non-trash caches by default; leave Trash and Installers opt-in
            var preselected = Set<String>()
            for cat in result.categories where !cat.isEmptyingTrash && cat.id != "installers" {
                for item in cat.items {
                    preselected.insert(item.path)
                }
            }
            self.selectedCleanPaths = preselected
            self.isScanningClean = false
            let msg = "Found \(ByteCountFormatter.string(fromByteCount: result.totalReclaimableBytes, countStyle: .file)) reclaimable across \(result.totalItemCount.formatted()) items."
            self.appendLog(msg)
            onToast(msg)
        }
    }

    func toggleCleanCategory(_ category: CleanCategory) {
        let allPaths = Set(category.items.map(\.path))
        if allPaths.isSubset(of: selectedCleanPaths) {
            selectedCleanPaths.subtract(allPaths)
        } else {
            selectedCleanPaths.formUnion(allPaths)
        }
    }

    func executeClean(onToast: @escaping (String) -> Void) {
        let targets = selectedCleanCandidates
        guard !targets.isEmpty, !isCleaning else { return }
        isCleaning = true
        let svc = service
        Task {
            let exec = await Task.detached(priority: .userInitiated) {
                svc.cleanSelected(candidates: targets)
            }.value
            self.isCleaning = false
            let freedStr = ByteCountFormatter.string(fromByteCount: exec.freedBytes, countStyle: .file)
            let msg = "Cleaned \(exec.removedCount.formatted()) items (\(freedStr))."
            self.appendLog(msg)
            for err in exec.errors {
                self.appendLog("Warning: \(err)")
            }
            onToast(exec.errors.isEmpty ? msg : "\(msg) (\(exec.errors.count) skipped)")
            self.scanClean { _ in }
            self.refreshHealthOnce()
        }
    }

    // MARK: - 2. Uninstall Actions

    func scanInstalledApps(onToast: @escaping (String) -> Void) {
        guard !isScanningApps else { return }
        isScanningApps = true
        let svc = service
        Task {
            let apps = await Task.detached(priority: .userInitiated) {
                svc.scanInstalledApps()
            }.value
            self.installedApps = apps
            self.isScanningApps = false
            self.appendLog("Indexed \(apps.count.formatted()) installed applications.")
            if let current = self.selectedApp, !apps.contains(where: { $0.path == current.path }) {
                self.selectedApp = nil
                self.selectedAppLeftovers = []
                self.selectedLeftoverPaths = []
            }
            onToast("Found \(apps.count.formatted()) installed apps.")
        }
    }

    func selectAppForUninstall(_ app: InstalledApp) {
        selectedApp = app
        selectedAppLeftovers = []
        selectedLeftoverPaths = []
        isScanningLeftovers = true
        let svc = service
        Task {
            let leftovers = await Task.detached(priority: .userInitiated) {
                svc.findLeftovers(for: app)
            }.value
            guard self.selectedApp?.path == app.path else { return }
            self.selectedAppLeftovers = leftovers
            self.selectedLeftoverPaths = Set(leftovers.map(\.path))
            self.isScanningLeftovers = false
            self.appendLog("Found \(leftovers.count) leftover \(leftovers.count == 1 ? "item" : "items") for \(app.name).")
        }
    }

    func executeUninstall(onToast: @escaping (String) -> Void) {
        guard let app = selectedApp, !isUninstalling else { return }
        let chosenLeftovers = selectedAppLeftovers.filter { selectedLeftoverPaths.contains($0.path) }
        isUninstalling = true
        let svc = service
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                svc.uninstallApp(app, leftovers: chosenLeftovers)
            }.value
            self.isUninstalling = false
            let freedStr = ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)
            let msg = "Moved \(app.name) + \(chosenLeftovers.count) leftovers to Trash (\(freedStr))."
            self.appendLog(msg)
            for err in result.errors {
                self.appendLog("Uninstall warning: \(err)")
            }
            onToast(result.errors.isEmpty ? msg : "\(msg) (\(result.errors.count) errors)")
            self.selectedApp = nil
            self.selectedAppLeftovers = []
            self.selectedLeftoverPaths = []
            self.scanInstalledApps { _ in }
        }
    }

    // MARK: - 3. Optimize Actions

    func runOptimizeTask(_ task: OptimizeTask, onToast: @escaping (String) -> Void) {
        guard runningOptimizeTaskID == nil else { return }
        runningOptimizeTaskID = task.id
        appendLog("Running \(task.title)…")
        let svc = service
        Task {
            let res = await Task.detached(priority: .userInitiated) {
                svc.runOptimizeTask(task)
            }.value
            self.optimizeResults[task.id] = res
            self.runningOptimizeTaskID = nil
            self.appendLog("\(task.title): \(res.summary)")
            if !res.output.isEmpty {
                for line in res.output.components(separatedBy: .newlines).prefix(8) {
                    self.appendLog("  \(line)")
                }
            }
            onToast(res.summary)
            self.refreshHealthOnce()
        }
    }

    // MARK: - 4. Analyze Actions

    func analyze(path: String? = nil, onToast: ((String) -> Void)? = nil) {
        guard !isAnalyzing else { return }
        let target = (path ?? analyzePath).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        analyzePath = target
        isAnalyzing = true
        let svc = service
        Task {
            let analysis = await Task.detached(priority: .userInitiated) {
                svc.analyzeDirectory(at: target)
            }.value
            self.analyzeResult = analysis
            self.isAnalyzing = false
            let totalStr = ByteCountFormatter.string(fromByteCount: analysis.totalBytes, countStyle: .file)
            self.appendLog("Analyzed \(analysis.rootPath): \(totalStr) across \(analysis.entries.count) top items.")
            onToast?("Analyzed \(analysis.entries.count) items (\(totalStr)).")
        }
    }

    func trashAnalyzedEntry(_ entry: DiskUsageEntry, onToast: @escaping (String) -> Void) {
        let url = URL(fileURLWithPath: entry.path)
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }.value
                let msg = "Moved \"\(entry.name)\" to Trash."
                self.appendLog(msg)
                onToast(msg)
                self.analyze(path: self.analyzePath)
                self.refreshHealthOnce()
            } catch {
                self.appendLog("Trash failed: \(error.localizedDescription)")
                onToast("Trash failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - 5. Status Actions

    func refreshHealthOnce() {
        guard !isRefreshingHealth else { return }
        isRefreshingHealth = true
        let svc = service
        Task {
            let snap = await Task.detached(priority: .utility) {
                svc.captureSystemHealth()
            }.value
            self.healthSnapshot = snap
            self.isRefreshingHealth = false
        }
    }

    func startLiveHealthMonitor() {
        guard healthMonitorTask == nil else { return }
        refreshHealthOnce()
        healthMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self else { break }
                if self.activeTab == .status {
                    self.refreshHealthOnce()
                }
            }
        }
    }

    func stopLiveHealthMonitor() {
        healthMonitorTask?.cancel()
        healthMonitorTask = nil
    }
}

// MARK: - Main System Care View

struct SystemCareView: View {
    @Bindable var model: WorkspaceModel
    @Bindable var care: SystemCareModel
    @State private var showCleanConfirmSheet = false
    @State private var showUninstallConfirmSheet = false

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func formatUptime(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let d = total / 86400
        let h = (total % 86400) / 3600
        let m = (total % 3600) / 60
        if d > 0 { return "\(d)d \(h)h \(m)m" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    var body: some View {
        let theme = model.theme

        VStack(spacing: 0) {
            // MARK: Unified 52pt Top Toolbar (Brazzai Standard)
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                    Text("System")
                        .font(.system(size: 15, weight: .semibold))
                    statusPill
                }
                .padding(.leading, 8)

                Spacer()

                // Contextual Refresh / Scan Button
                Button {
                    triggerCurrentTabRefresh()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                        Text(refreshButtonLabel)
                            .font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
                .disabled(isBusy)

                // Contextual Primary Action Button
                if care.activeTab == .clean {
                    Button {
                        showCleanConfirmSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11, weight: .semibold))
                            Text(care.selectedCleanBytes > 0
                                 ? "Clean \(formatBytes(care.selectedCleanBytes))"
                                 : "Clean Selected")
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                        }
                        .foregroundStyle(theme.accentForeground)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(
                            care.selectedCleanCandidates.isEmpty
                                ? Color.secondary.opacity(0.35)
                                : theme.accentColor.swiftUIColor,
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                    }
                    .buttonStyle(.purePlain)
                    .disabled(care.selectedCleanCandidates.isEmpty || care.isCleaning)
                } else if care.activeTab == .uninstall, let app = care.selectedApp {
                    Button {
                        showUninstallConfirmSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "trash")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Uninstall \(app.name)")
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(theme.dangerColor.swiftUIColor, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.purePlain)
                    .disabled(care.isUninstalling)
                } else if care.activeTab == .analyze {
                    Button {
                        if let picked = openFolderPanel(title: "Choose Folder to Analyze") {
                            care.analyze(path: picked.path) { msg in model.showToast(msg) }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Choose Folder…")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(theme.accentForeground)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(theme.accentColor.swiftUIColor, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.purePlain)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            .background(theme.windowBG)

            Divider()

            // MARK: Summary Metrics Strip
            HStack(spacing: 14) {
                metricCell(
                    title: "Reclaimable",
                    value: care.cleanResult != nil ? formatBytes(care.totalReclaimableBytes) : "Not Scanned",
                    accent: care.totalReclaimableBytes > 0 ? .green : .secondary
                )
                Divider().frame(height: 28)
                metricCell(
                    title: "Mac HD",
                    value: care.healthSnapshot.map {
                        "\(formatBytes($0.diskUsedBytes)) / \(formatBytes($0.diskTotalBytes))"
                    } ?? "—",
                    accent: .primary
                )
                Divider().frame(height: 28)
                metricCell(
                    title: "CPU",
                    value: care.healthSnapshot.map {
                        String(format: "%.0f%% · %d cores", $0.cpuUsagePercent, $0.cpuCoreCount)
                    } ?? "—",
                    accent: .primary
                )
                Divider().frame(height: 28)
                metricCell(
                    title: "Memory",
                    value: care.healthSnapshot.map {
                        "\(formatBytes($0.memoryUsedBytes)) / \(formatBytes($0.memoryTotalBytes)) (\($0.memoryPressureLabel))"
                    } ?? "—",
                    accent: care.healthSnapshot?.memoryPressureLabel == "High" ? theme.dangerColor.swiftUIColor : .primary
                )
                Divider().frame(height: 28)
                metricCell(
                    title: "Thermal · Uptime",
                    value: care.healthSnapshot.map {
                        "\($0.thermalStateLabel) · \(formatUptime($0.uptimeSeconds))"
                    } ?? "—",
                    accent: .secondary
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(theme.subtleBG)

            Divider()

            // MARK: 5-Tab Segmented Bar + Search + Log
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(SystemCareModel.Tab.allCases, id: \.self) { tab in
                        let active = care.activeTab == tab
                        Button {
                            care.activeTab = tab
                            onTabSelected(tab)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: tab.sfSymbol)
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(tab.rawValue)
                                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(
                                active ? theme.accentColor.swiftUIColor.opacity(0.14) : Color.clear,
                                in: RoundedRectangle(cornerRadius: BrazzaiMetrics.radiusSm)
                            )
                            .foregroundStyle(active ? theme.accentColor.swiftUIColor : .secondary)
                        }
                        .buttonStyle(.purePlain)
                    }
                }

                Spacer()

                if care.activeTab == .clean || care.activeTab == .uninstall || care.activeTab == .analyze {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        TextField("Filter…", text: $care.searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .frame(width: 165)
                        if !care.searchText.isEmpty {
                            Button { care.searchText = "" } label: {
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
                }

                Button {
                    care.showLogDrawer.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "terminal")
                            .font(.system(size: 11))
                        Text("Log")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(
                        care.showLogDrawer ? theme.accentColor.swiftUIColor.opacity(0.14) : theme.windowBG,
                        in: RoundedRectangle(cornerRadius: BrazzaiMetrics.radiusSm)
                    )
                    .overlay(RoundedRectangle(cornerRadius: BrazzaiMetrics.radiusSm).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)

            Divider()

            // MARK: Active Tab Body
            Group {
                switch care.activeTab {
                case .clean: cleanTabView
                case .uninstall: uninstallTabView
                case .optimize: optimizeTabView
                case .analyze: analyzeTabView
                case .status: statusTabView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // MARK: Optional Collapsible Activity Log
            if care.showLogDrawer {
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(care.logLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 120)
                .background(theme.subtleBG)
            }

            Divider()

            // MARK: Flush Footer
            HStack(spacing: 12) {
                Text("Safety: All Clean, Uninstall, and Analyze removals move to macOS Trash (except emptying Trash).")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if let snap = care.healthSnapshot {
                    Text("Available: \(formatBytes(snap.diskAvailableBytes))")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(theme.windowBG)
        }
        .background(theme.windowBG)
        .onAppear {
            care.startLiveHealthMonitor()
        }
        .onDisappear {
            care.stopLiveHealthMonitor()
        }
        .sheet(isPresented: $showCleanConfirmSheet) {
            cleanConfirmationSheet
        }
        .sheet(isPresented: $showUninstallConfirmSheet) {
            uninstallConfirmationSheet
        }
    }

    // MARK: - 1. Clean Tab

    @ViewBuilder
    private var cleanTabView: some View {
        let theme = model.theme
        if care.isScanningClean {
            VStack(spacing: 10) {
                ProgressView()
                Text("Scanning user caches, developer caches, logs, installers, and Trash…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let result = care.cleanResult {
            let q = care.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(result.categories) { cat in
                        let filteredItems = q.isEmpty
                            ? cat.items
                            : cat.items.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.path.localizedCaseInsensitiveContains(q) }
                        if !filteredItems.isEmpty || q.isEmpty {
                            cleanCategoryCard(cat, visibleItems: filteredItems)
                        }
                    }
                }
                .padding(20)
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(theme.accentColor.swiftUIColor)
                Text("Free Up Disk Space Safely")
                    .font(.system(size: 16, weight: .semibold))
                Text("Scans user app caches, browser caches, Xcode DerivedData, Homebrew/SwiftPM/npm/pip caches, logs, old .dmg/.pkg installers, and Trash. Every removal is Trash-safe.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                Button("Scan System") {
                    care.scanClean { msg in model.showToast(msg) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func cleanCategoryCard(_ cat: CleanCategory, visibleItems: [CleanCandidate]) -> some View {
        let theme = model.theme
        let isCollapsed = care.collapsedCleanCategories.contains(cat.id)
        let catPaths = Set(cat.items.map(\.path))
        let allSelected = !catPaths.isEmpty && catPaths.isSubset(of: care.selectedCleanPaths)
        let someSelected = !catPaths.isDisjoint(with: care.selectedCleanPaths)

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    care.toggleCleanCategory(cat)
                } label: {
                    Image(systemName: allSelected ? "checkmark.square.fill" : (someSelected ? "minus.square.fill" : "square"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(someSelected ? theme.accentColor.swiftUIColor : .secondary)
                }
                .buttonStyle(.purePlain)
                .disabled(cat.items.isEmpty)

                Button {
                    if isCollapsed { care.collapsedCleanCategories.remove(cat.id) }
                    else { care.collapsedCleanCategories.insert(cat.id) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                        Image(systemName: cat.sfSymbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(cat.isEmptyingTrash ? theme.dangerColor.swiftUIColor : theme.accentColor.swiftUIColor)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(cat.title)
                                .font(.system(size: 13, weight: .semibold))
                            Text(cat.subtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(cat.items.count) \(cat.items.count == 1 ? "item" : "items")")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(formatBytes(cat.totalBytes))
                            .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(cat.totalBytes > 0 ? .primary : .secondary)
                            .frame(width: 78, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.purePlain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            if !isCollapsed && !visibleItems.isEmpty {
                Divider().opacity(0.5)
                ForEach(visibleItems) { item in
                    let checked = care.selectedCleanPaths.contains(item.path)
                    HStack(spacing: 10) {
                        Button {
                            if checked { care.selectedCleanPaths.remove(item.path) }
                            else { care.selectedCleanPaths.insert(item.path) }
                        } label: {
                            Image(systemName: checked ? "checkmark.square.fill" : "square")
                                .font(.system(size: 12.5))
                                .foregroundStyle(checked ? theme.accentColor.swiftUIColor : .secondary.opacity(0.75))
                        }
                        .buttonStyle(.purePlain)

                        Image(systemName: item.isDirectory ? "folder.fill" : "doc")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text(item.path)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer()

                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                        } label: {
                            Image(systemName: "arrow.up.forward.square")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.purePlain)
                        .help("Reveal in Finder")

                        Text(formatBytes(item.sizeBytes))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .trailing)
                    }
                    .padding(.leading, 36)
                    .padding(.trailing, 14)
                    .padding(.vertical, 6)
                    Divider().padding(.leading, 36).opacity(0.3)
                }
            }
        }
        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: BrazzaiMetrics.radiusMd))
    }

    // MARK: - 2. Uninstall Tab

    @ViewBuilder
    private var uninstallTabView: some View {
        let theme = model.theme
        if care.isScanningApps {
            VStack(spacing: 10) {
                ProgressView()
                Text("Scanning /Applications and ~/Applications…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if care.installedApps.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "app.dashed")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(theme.accentColor.swiftUIColor)
                Text("Complete App Uninstaller")
                    .font(.system(size: 16, weight: .semibold))
                Text("Lists installed applications and finds all matching leftovers in ~/Library (Application Support, Caches, Preferences, Containers, LaunchAgents) before trashing.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                Button("Scan Applications") {
                    care.scanInstalledApps { msg in model.showToast(msg) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 0) {
                // Left column: Installed apps
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(care.filteredApps) { app in
                            let isSelected = care.selectedApp?.path == app.path
                            HStack(spacing: 10) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                                    .resizable()
                                    .frame(width: 24, height: 24)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(app.name)
                                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                        .lineLimit(1)
                                    Text(app.bundleID ?? app.path)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Text(formatBytes(app.sizeBytes))
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(isSelected ? theme.accentColor.swiftUIColor.opacity(0.12) : Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                care.selectAppForUninstall(app)
                            }
                            Divider().padding(.leading, 48).opacity(0.35)
                        }
                    }
                }
                .frame(minWidth: 320, idealWidth: 380, maxWidth: 440)

                Divider()

                // Right column: Selected app & leftovers inspector
                if let app = care.selectedApp {
                    let chosenLeftoverBytes = care.selectedAppLeftovers
                        .filter { care.selectedLeftoverPaths.contains($0.path) }
                        .reduce(Int64(0)) { $0 + $1.sizeBytes }
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 12) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                                .resizable()
                                .frame(width: 36, height: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name + (app.version.map { " \($0)" } ?? ""))
                                    .font(.system(size: 14.5, weight: .semibold))
                                Text(app.path)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("Total to Trash")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(formatBytes(app.sizeBytes + chosenLeftoverBytes))
                                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(theme.dangerColor.swiftUIColor)
                            }
                        }
                        .padding(16)
                        .background(theme.subtleBG)

                        Divider()

                        if care.isScanningLeftovers {
                            VStack(spacing: 8) {
                                ProgressView()
                                Text("Searching ~/Library for related files…")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if care.selectedAppLeftovers.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "checkmark.circle")
                                    .font(.system(size: 28, weight: .light))
                                    .foregroundStyle(.secondary)
                                Text("No ~/Library leftovers found for \(app.name).")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                                Text("Uninstalling will move only the .app bundle to Trash.")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    ForEach(care.selectedAppLeftovers) { item in
                                        let checked = care.selectedLeftoverPaths.contains(item.path)
                                        HStack(spacing: 10) {
                                            Button {
                                                if checked { care.selectedLeftoverPaths.remove(item.path) }
                                                else { care.selectedLeftoverPaths.insert(item.path) }
                                            } label: {
                                                Image(systemName: checked ? "checkmark.square.fill" : "square")
                                                    .font(.system(size: 13))
                                                    .foregroundStyle(checked ? theme.accentColor.swiftUIColor : .secondary)
                                            }
                                            .buttonStyle(.purePlain)

                                            VStack(alignment: .leading, spacing: 1) {
                                                HStack(spacing: 6) {
                                                    Text(item.kind)
                                                        .font(.system(size: 10, weight: .semibold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(theme.subtleBG, in: Capsule())
                                                        .foregroundStyle(.secondary)
                                                    Text(item.name)
                                                        .font(.system(size: 12, weight: .medium))
                                                        .lineLimit(1)
                                                }
                                                Text(item.path)
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                            }
                                            Spacer()
                                            Text(formatBytes(item.sizeBytes))
                                                .font(.system(size: 11.5).monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        Divider().padding(.leading, 40).opacity(0.35)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.left.circle")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("Select an application on the left to inspect its leftovers.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    // MARK: - 3. Optimize Tab

    private var optimizeTabView: some View {
        let theme = model.theme
        let standardTasks = care.optimizeTasks.filter { !$0.requiresAdmin }
        let adminTasks = care.optimizeTasks.filter { $0.requiresAdmin }

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Standard Maintenance (No Admin Required)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(standardTasks) { task in
                        optimizeTaskRow(task)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("System Services (Touch ID / Admin Prompt)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(adminTasks) { task in
                        optimizeTaskRow(task)
                    }
                }
            }
            .padding(20)
            .background(theme.windowBG)
        }
    }

    @ViewBuilder
    private func optimizeTaskRow(_ task: OptimizeTask) -> some View {
        let theme = model.theme
        let isRunning = care.runningOptimizeTaskID == task.id
        let lastResult = care.optimizeResults[task.id]

        HStack(spacing: 12) {
            Image(systemName: task.sfSymbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.accentColor.swiftUIColor)
                .frame(width: 28, height: 28)
                .background(theme.accentColor.swiftUIColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(task.title)
                        .font(.system(size: 13, weight: .semibold))
                    if task.requiresAdmin {
                        Text("Admin")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.16), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text(task.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text(task.commandPreview)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.85))
            }

            Spacer()

            if let res = lastResult {
                Label(res.summary, systemImage: res.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(res.succeeded ? Color.green : theme.dangerColor.swiftUIColor)
            }

            Button {
                care.runOptimizeTask(task) { msg in model.showToast(msg) }
            } label: {
                HStack(spacing: 5) {
                    if isRunning {
                        ProgressView().controlSize(.mini)
                        Text("Running…")
                    } else {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10))
                        Text("Run")
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
            }
            .buttonStyle(.purePlain)
            .disabled(care.runningOptimizeTaskID != nil)
        }
        .padding(14)
        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: BrazzaiMetrics.radiusMd))
    }

    // MARK: - 4. Analyze Tab

    private var analyzeTabView: some View {
        let theme = model.theme
        let quickRoots: [(label: String, path: String)] = [
            ("Home", NSHomeDirectory()),
            ("Library", (NSHomeDirectory() as NSString).appendingPathComponent("Library")),
            ("Downloads", (NSHomeDirectory() as NSString).appendingPathComponent("Downloads")),
            ("Applications", "/Applications")
        ]

        return VStack(spacing: 0) {
            // Path & Quick Root bar
            HStack(spacing: 8) {
                Button {
                    let parent = (care.analyzePath as NSString).deletingLastPathComponent
                    if !parent.isEmpty && parent != care.analyzePath {
                        care.analyze(path: parent)
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
                .disabled(care.analyzePath == "/" || care.isAnalyzing)
                .help("Up One Folder")

                Text(care.analyzePath)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)

                Spacer()

                ForEach(quickRoots, id: \.path) { root in
                    Button {
                        care.analyze(path: root.path)
                    } label: {
                        Text(root.label)
                            .font(.system(size: 11, weight: care.analyzePath == root.path ? .semibold : .medium))
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(
                                care.analyzePath == root.path ? theme.accentColor.swiftUIColor.opacity(0.14) : theme.windowBG,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .foregroundStyle(care.analyzePath == root.path ? theme.accentColor.swiftUIColor : .secondary)
                    }
                    .buttonStyle(.purePlain)
                    .disabled(care.isAnalyzing)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(theme.subtleBG.opacity(0.65))

            Divider()

            if care.isAnalyzing {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Calculating allocated disk usage for \(care.analyzePath)…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let analysis = care.analyzeResult {
                let q = care.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                let rows = q.isEmpty
                    ? analysis.entries
                    : analysis.entries.filter { $0.name.localizedCaseInsensitiveContains(q) }
                if rows.isEmpty {
                    Text("No entries found.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { entry in
                                HStack(spacing: 10) {
                                    Image(systemName: entry.isDirectory ? "folder.fill" : "doc.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(entry.isDirectory ? theme.accentColor.swiftUIColor : .secondary)
                                        .frame(width: 16)

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(entry.name)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .lineLimit(1)
                                            if entry.isDirectory {
                                                Text("\(entry.itemCount.formatted()) files")
                                                    .font(.system(size: 10.5).monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        GeometryReader { geo in
                                            let w = max(3, geo.size.width * min(1.0, max(0.0, entry.fractionOfParent)))
                                            ZStack(alignment: .leading) {
                                                Capsule().fill(Color.secondary.opacity(0.14))
                                                Capsule()
                                                    .fill(theme.accentColor.swiftUIColor.opacity(0.85))
                                                    .frame(width: w)
                                            }
                                        }
                                        .frame(height: 5)
                                    }

                                    Text(String(format: "%.1f%%", entry.fractionOfParent * 100))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 44, alignment: .trailing)

                                    Text(formatBytes(entry.sizeBytes))
                                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                        .frame(width: 78, alignment: .trailing)

                                    Button {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
                                    } label: {
                                        Image(systemName: "arrow.up.forward.square")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.purePlain)
                                    .help("Reveal in Finder")

                                    Button {
                                        care.trashAnalyzedEntry(entry) { msg in model.showToast(msg) }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(theme.dangerColor.swiftUIColor.opacity(0.85))
                                    }
                                    .buttonStyle(.purePlain)
                                    .help("Move to Trash")
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 9)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if entry.isDirectory {
                                        care.analyze(path: entry.path)
                                    }
                                }
                                Divider().padding(.leading, 46).opacity(0.35)
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "chart.pie")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                    Text("Explore Disk Usage")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Drill down into folders sorted largest-first using allocated disk blocks—safe for iCloud and Google Drive dataless files.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                    Button("Analyze Home Folder") {
                        care.analyze(path: NSHomeDirectory())
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - 5. Status Tab

    @ViewBuilder
    private var statusTabView: some View {
        let theme = model.theme
        if let snap = care.healthSnapshot {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 3-column primary telemetry cards
                    HStack(spacing: 14) {
                        healthGaugeCard(
                            title: "CPU Load",
                            symbol: "cpu",
                            primaryValue: String(format: "%.1f%%", snap.cpuUsagePercent),
                            subtitle: "\(snap.cpuCoreCount) logical cores · Thermal: \(snap.thermalStateLabel)",
                            fraction: snap.cpuUsagePercent / 100.0,
                            tint: snap.cpuUsagePercent > 80 ? theme.dangerColor.swiftUIColor : theme.accentColor.swiftUIColor
                        )
                        healthGaugeCard(
                            title: "Memory",
                            symbol: "memorychip",
                            primaryValue: "\(formatBytes(snap.memoryUsedBytes)) / \(formatBytes(snap.memoryTotalBytes))",
                            subtitle: "Pressure: \(snap.memoryPressureLabel) · Swap: \(formatBytes(snap.swapUsedBytes))",
                            fraction: snap.memoryUsedFraction,
                            tint: snap.memoryPressureLabel == "High" ? theme.dangerColor.swiftUIColor : theme.accentColor.swiftUIColor
                        )
                        healthGaugeCard(
                            title: "Startup Disk (APFS)",
                            symbol: "internaldrive",
                            primaryValue: "\(formatBytes(snap.diskUsedBytes)) / \(formatBytes(snap.diskTotalBytes))",
                            subtitle: "\(formatBytes(snap.diskAvailableBytes)) available · Uptime \(formatUptime(snap.uptimeSeconds))",
                            fraction: snap.diskUsedFraction,
                            tint: snap.diskUsedFraction > 0.9 ? theme.dangerColor.swiftUIColor : theme.accentColor.swiftUIColor
                        )
                    }

                    // Power / Battery pill strip
                    if let status = snap.batteryStatus {
                        HStack(spacing: 12) {
                            Label(
                                snap.batteryPercent.map { "Power: \($0)% (\(status))" } ?? "Power: \(status)",
                                systemImage: snap.batteryPercent != nil ? "battery.75" : "powerplug"
                            )
                            .font(.system(size: 12, weight: .medium))
                            Spacer()
                            Text("Auto-refreshing every 3s")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: BrazzaiMetrics.radiusMd))
                    }

                    // Top Processes side-by-side
                    HStack(alignment: .top, spacing: 14) {
                        processCard(title: "Top CPU Processes", symbol: "flame", items: snap.topCPUProcesses, showCPU: true)
                        processCard(title: "Top Memory Processes", symbol: "memorychip", items: snap.topMemoryProcesses, showCPU: false)
                    }
                }
                .padding(20)
            }
        } else {
            VStack(spacing: 10) {
                ProgressView()
                Text("Reading macOS system telemetry…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func healthGaugeCard(
        title: String,
        symbol: String,
        primaryValue: String,
        subtitle: String,
        fraction: Double,
        tint: Color
    ) -> some View {
        let theme = model.theme
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(primaryValue)
                .font(.system(size: 16, weight: .bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            ProgressView(value: min(1.0, max(0.0, fraction)), total: 1.0)
                .progressViewStyle(.linear)
                .tint(tint)
            Text(subtitle)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: BrazzaiMetrics.radiusMd))
    }

    @ViewBuilder
    private func processCard(title: String, symbol: String, items: [ProcessUsageItem], showCPU: Bool) -> some View {
        let theme = model.theme
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Divider().opacity(0.5)
            ForEach(items) { proc in
                HStack(spacing: 8) {
                    Text(proc.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    Text("PID \(proc.pid)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(showCPU
                         ? String(format: "%.1f%%", proc.cpuPercent)
                         : String(format: "%.0f MB", proc.memoryMB))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .frame(width: 68, alignment: .trailing)
                }
                .padding(.vertical, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: BrazzaiMetrics.radiusMd))
    }

    // MARK: - Confirmation Sheets

    private var cleanConfirmationSheet: some View {
        let theme = model.theme
        let items = care.selectedCleanCandidates
        let hasTrash = items.contains { $0.categoryID == "trash" }

        return VStack(alignment: .leading, spacing: 14) {
            Label("Confirm System Cleanup", systemImage: "sparkles")
                .font(.system(size: 16, weight: .semibold))
            Text("Ready to clean \(items.count.formatted()) selected items totaling \(formatBytes(care.selectedCleanBytes)).")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            if hasTrash {
                Text("Items in Trash will be permanently deleted. All other selected caches and files will be moved safely to macOS Trash.")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.dangerColor.swiftUIColor)
            } else {
                Text("All selected caches and files will be moved safely to macOS Trash so you can restore them if needed.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { showCleanConfirmSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("Clean Now") {
                    showCleanConfirmSheet = false
                    care.executeClean { msg in model.showToast(msg) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(theme.windowBG)
    }

    private var uninstallConfirmationSheet: some View {
        let theme = model.theme
        let appName = care.selectedApp?.name ?? "App"
        let leftoverCount = care.selectedAppLeftovers.filter { care.selectedLeftoverPaths.contains($0.path) }.count

        return VStack(alignment: .leading, spacing: 14) {
            Label("Uninstall \(appName)?", systemImage: "trash")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.dangerColor.swiftUIColor)
            Text("This will move \(appName).app and \(leftoverCount) selected leftover \(leftoverCount == 1 ? "item" : "items") to macOS Trash.")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { showUninstallConfirmSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("Move to Trash", role: .destructive) {
                    showUninstallConfirmSheet = false
                    care.executeUninstall { msg in model.showToast(msg) }
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.dangerColor.swiftUIColor)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(theme.windowBG)
    }

    // MARK: - Helpers

    private var isBusy: Bool {
        care.isScanningClean || care.isCleaning || care.isScanningApps || care.isUninstalling || care.isAnalyzing || care.runningOptimizeTaskID != nil
    }

    private var refreshButtonLabel: String {
        switch care.activeTab {
        case .clean: return care.isScanningClean ? "Scanning…" : "Scan System"
        case .uninstall: return care.isScanningApps ? "Scanning…" : "Scan Apps"
        case .optimize: return "Refresh Status"
        case .analyze: return care.isAnalyzing ? "Analyzing…" : "Re-Analyze"
        case .status: return "Refresh Now"
        }
    }

    private func triggerCurrentTabRefresh() {
        switch care.activeTab {
        case .clean: care.scanClean { msg in model.showToast(msg) }
        case .uninstall: care.scanInstalledApps { msg in model.showToast(msg) }
        case .optimize: care.refreshHealthOnce()
        case .analyze: care.analyze(path: care.analyzePath) { msg in model.showToast(msg) }
        case .status: care.refreshHealthOnce()
        }
    }

    private func onTabSelected(_ tab: SystemCareModel.Tab) {
        switch tab {
        case .uninstall where care.installedApps.isEmpty && !care.isScanningApps:
            care.scanInstalledApps { _ in }
        case .analyze where care.analyzeResult == nil && !care.isAnalyzing:
            care.analyze(path: care.analyzePath)
        case .status:
            care.refreshHealthOnce()
        default:
            break
        }
    }

    @ViewBuilder
    private var statusPill: some View {
        let (text, color): (String, Color) = {
            if care.isCleaning { return ("Cleaning…", .orange) }
            if care.isUninstalling { return ("Uninstalling…", .orange) }
            if care.runningOptimizeTaskID != nil { return ("Optimizing…", .orange) }
            if care.isScanningClean || care.isScanningApps || care.isAnalyzing { return ("Scanning…", model.theme.accentColor.swiftUIColor) }
            return ("Ready", .secondary)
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
}
