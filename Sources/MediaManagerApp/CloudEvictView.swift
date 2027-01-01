import AppKit
import MediaManagerCore
import SwiftUI

@MainActor
@Observable
final class CloudEvictModel {
    var scope: CloudEvictScope = .iCloudOnly
    var customRootURL: URL?
    var scanResult: CloudEvictScanResult?
    var selectedIDs: Set<String> = []
    var isScanning = false
    var isEvicting = false
    var scanProgressText = ""
    var evictProgressText = ""
    var lastExecutionSummary: String?

    var searchText = ""
    var minSizeFilter: MinSizeFilter = .all
    var groupByFolder = true
    var collapsedFolders: Set<String> = []

    private let service = CloudEvictService()
    private var activeTask: Task<Void, Never>?

    enum MinSizeFilter: String, CaseIterable {
        case all = "All Sizes"
        case tenMB = ">= 10 MB"
        case hundredMB = ">= 100 MB"
        case oneGB = ">= 1 GB"

        var thresholdBytes: UInt64 {
            switch self {
            case .all: return 0
            case .tenMB: return 10_000_000
            case .hundredMB: return 100_000_000
            case .oneGB: return 1_000_000_000
            }
        }
    }

    var filteredCandidates: [CloudEvictCandidate] {
        guard let result = scanResult else { return [] }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let minBytes = minSizeFilter.thresholdBytes
        return result.candidates.filter { item in
            guard item.allocatedBytes >= minBytes else { return false }
            if q.isEmpty { return true }
            return item.relativePath.localizedCaseInsensitiveContains(q)
                || item.rootLabel.localizedCaseInsensitiveContains(q)
        }
    }

    var groupedCandidates: [(folder: String, totalBytes: UInt64, items: [CloudEvictCandidate])] {
        var map: [String: [CloudEvictCandidate]] = [:]
        for item in filteredCandidates {
            map[item.topFolder, default: []].append(item)
        }
        return map.map { key, items in
            let total = items.reduce(UInt64(0)) { $0 &+ $1.allocatedBytes }
            return (folder: key, totalBytes: total, items: items)
        }
        .sorted { $0.totalBytes > $1.totalBytes }
    }

    var selectedCandidates: [CloudEvictCandidate] {
        guard let result = scanResult else { return [] }
        return result.candidates.filter { selectedIDs.contains($0.id) }
    }

    var selectedBytes: UInt64 {
        selectedCandidates.reduce(UInt64(0)) { $0 &+ $1.allocatedBytes }
    }

    func scan() {
        activeTask?.cancel()
        isScanning = true
        lastExecutionSummary = nil
        scanProgressText = "Scanning cloud folders (zero downloads)…"
        let currentScope = scope
        let custom = customRootURL

        activeTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.service.scan(scope: currentScope, customRoot: custom) { [weak self] count, bytes in
                Task { @MainActor [weak self] in
                    let fmt = ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
                    self?.scanProgressText = "Found \(count.formatted()) materialized items (\(fmt))…"
                }
            }
            guard !Task.isCancelled else { return }
            self.scanResult = result
            self.selectedIDs = Set(result.candidates.map(\.id))
            self.isScanning = false
            self.scanProgressText = ""
        }
    }

    func cancelActive() {
        activeTask?.cancel()
        isScanning = false
        isEvicting = false
    }

    func selectAllFiltered() {
        for item in filteredCandidates {
            selectedIDs.insert(item.id)
        }
    }

    func deselectAllFiltered() {
        for item in filteredCandidates {
            selectedIDs.remove(item.id)
        }
    }

    func toggleFolderSelection(_ items: [CloudEvictCandidate]) {
        let allSelected = items.allSatisfy { selectedIDs.contains($0.id) }
        if allSelected {
            for item in items { selectedIDs.remove(item.id) }
        } else {
            for item in items { selectedIDs.insert(item.id) }
        }
    }

    func evictSelected(onToast: @escaping (String) -> Void) {
        let targets = selectedCandidates
        guard !targets.isEmpty else { return }
        activeTask?.cancel()
        isEvicting = true
        evictProgressText = "Evicting 0 / \(targets.count.formatted())…"

        activeTask = Task { [weak self] in
            guard let self else { return }
            let exec = await self.service.evict(candidates: targets) { [weak self] done, total, reclaimed in
                Task { @MainActor [weak self] in
                    let fmt = ByteCountFormatter.string(fromByteCount: Int64(min(reclaimed, UInt64(Int64.max))), countStyle: .file)
                    self?.evictProgressText = "Evicted \(done.formatted()) / \(total.formatted()) (\(fmt) reclaimed)…"
                }
            }
            self.isEvicting = false
            self.evictProgressText = ""

            let fmt = ByteCountFormatter.string(fromByteCount: Int64(min(exec.reclaimedBytes, UInt64(Int64.max))), countStyle: .file)
            if exec.failedCount == 0 {
                let msg = "Evicted \(exec.evictedCount.formatted()) items — reclaimed \(fmt)"
                self.lastExecutionSummary = msg
                onToast(msg)
            } else {
                let msg = "Evicted \(exec.evictedCount.formatted()) (\(fmt) reclaimed), \(exec.failedCount) skipped/failed"
                self.lastExecutionSummary = msg
                onToast(msg)
            }

            // Prune evicted items immediately from the canvas
            if let current = self.scanResult {
                let remaining = current.candidates.filter { !exec.evictedPaths.contains($0.id) }
                let remainingBytes = remaining.reduce(UInt64(0)) { $0 &+ $1.allocatedBytes }
                self.scanResult = CloudEvictScanResult(
                    candidates: remaining,
                    scannedRoots: current.scannedRoots,
                    directoriesScanned: current.directoriesScanned,
                    datalessDirectoriesSkipped: current.datalessDirectoriesSkipped,
                    alreadyDatalessFiles: current.alreadyDatalessFiles + exec.evictedCount,
                    skippedNotUploaded: current.skippedNotUploaded,
                    skippedConflicted: current.skippedConflicted,
                    skippedNonUbiquitous: current.skippedNonUbiquitous,
                    totalReclaimableBytes: remainingBytes,
                    elapsedSeconds: current.elapsedSeconds
                )
                self.selectedIDs.subtract(exec.evictedPaths)
            }
        }
    }
}

struct CloudEvictView: View {
    @Bindable var model: WorkspaceModel
    @Bindable var evictModel: CloudEvictModel
    @State private var showConfirmSheet = false

    private func formatBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
    }

    var body: some View {
        let theme = model.theme

        VStack(spacing: 0) {
            // MARK: Top Toolbar
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "icloud.and.arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                    Text("Cloud Evict")
                        .font(.system(size: 15, weight: .semibold))
                }
                .padding(.leading, 8)

                Spacer()

                // Scope Picker
                Menu {
                    ForEach(CloudEvictScope.allCases, id: \.self) { scope in
                        Button {
                            if scope == .custom {
                                if let picked = openFolderPanel(title: "Choose Cloud Folder to Inspect") {
                                    evictModel.customRootURL = picked
                                    evictModel.scope = .custom
                                    evictModel.scan()
                                }
                            } else {
                                evictModel.scope = scope
                                evictModel.scan()
                            }
                        } label: {
                            if evictModel.scope == scope {
                                Label(scope.rawValue, systemImage: "checkmark")
                            } else {
                                Text(scope.rawValue)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                            .font(.system(size: 11, weight: .medium))
                        Text(evictModel.scope == .custom
                             ? (evictModel.customRootURL?.lastPathComponent ?? "Custom Folder")
                             : evictModel.scope.rawValue)
                            .font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                // Scan Button
                Button {
                    evictModel.scan()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                        Text(evictModel.isScanning ? "Scanning…" : "Scan")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
                .disabled(evictModel.isScanning || evictModel.isEvicting)

                // Primary Evict Selected Button
                Button {
                    showConfirmSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "icloud.slash")
                            .font(.system(size: 11, weight: .semibold))
                        Text(evictModel.selectedCandidates.isEmpty
                             ? "Evict Selected"
                             : "Evict \(formatBytes(evictModel.selectedBytes))")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(
                        evictModel.selectedCandidates.isEmpty || evictModel.isScanning || evictModel.isEvicting
                            ? Color.secondary.opacity(0.45)
                            : theme.accentColor.swiftUIColor,
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                }
                .buttonStyle(.purePlain)
                .disabled(evictModel.selectedCandidates.isEmpty || evictModel.isScanning || evictModel.isEvicting)
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            .background(theme.windowBG)

            Divider()

            // MARK: Summary Strip
            if let result = evictModel.scanResult {
                HStack(spacing: 16) {
                    metricBlock(
                        label: "Reclaimable on SSD",
                        value: formatBytes(result.totalReclaimableBytes),
                        accent: theme.accentColor.swiftUIColor
                    )
                    Divider().frame(height: 28)
                    metricBlock(
                        label: "Selected to Evict",
                        value: "\(evictModel.selectedCandidates.count.formatted()) files · \(formatBytes(evictModel.selectedBytes))",
                        accent: .primary
                    )
                    Divider().frame(height: 28)
                    metricBlock(
                        label: "Already Cloud-Only",
                        value: "\(result.alreadyDatalessFiles.formatted()) files",
                        accent: .secondary
                    )
                    if result.skippedNotUploaded > 0 || result.skippedConflicted > 0 {
                        Divider().frame(height: 28)
                        metricBlock(
                            label: "Protected (Skipped)",
                            value: "\(result.skippedNotUploaded) uploading · \(result.skippedConflicted) conflicted",
                            accent: .orange
                        )
                    }
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(theme.subtleBG)

                Divider()
            }

            // MARK: Filter & Selection Bar
            if evictModel.scanResult != nil {
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        TextField("Filter files or folders…", text: $evictModel.searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .frame(width: 190)
                        if !evictModel.searchText.isEmpty {
                            Button { evictModel.searchText = "" } label: {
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

                    // Min Size Filter
                    HStack(spacing: 4) {
                        ForEach(CloudEvictModel.MinSizeFilter.allCases, id: \.self) { f in
                            let active = evictModel.minSizeFilter == f
                            Button {
                                evictModel.minSizeFilter = f
                            } label: {
                                Text(f.rawValue)
                                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                                    .padding(.horizontal, 8)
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

                    Button("Select All") { evictModel.selectAllFiltered() }
                        .buttonStyle(.purePlain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.accentColor.swiftUIColor)

                    Button("Deselect All") { evictModel.deselectAllFiltered() }
                        .buttonStyle(.purePlain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)

                    Button {
                        evictModel.groupByFolder.toggle()
                    } label: {
                        Image(systemName: evictModel.groupByFolder ? "folder.fill" : "list.bullet")
                            .font(.system(size: 12))
                            .foregroundStyle(evictModel.groupByFolder ? theme.accentColor.swiftUIColor : .secondary)
                            .frame(width: 28, height: 28)
                            .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                    }
                    .buttonStyle(.purePlain)
                    .help(evictModel.groupByFolder ? "Show Flat List" : "Group by Folder")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(theme.windowBG)

                Divider()
            }

            // MARK: Main Canvas
            if evictModel.isScanning || evictModel.isEvicting {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(evictModel.isScanning ? evictModel.scanProgressText : evictModel.evictProgressText)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    Button("Cancel") { evictModel.cancelActive() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let result = evictModel.scanResult {
                if result.candidates.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.icloud")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(.green)
                        Text("All Uploaded Cloud Files Are Already Evicted")
                            .font(.system(size: 15, weight: .semibold))
                        Text("Zero reclaimable local copies found across \(result.scannedRoots.count) cloud root(s). \(result.alreadyDatalessFiles.formatted()) items are already cloud-only.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if evictModel.groupByFolder {
                                ForEach(evictModel.groupedCandidates, id: \.folder) { group in
                                    let isCollapsed = evictModel.collapsedFolders.contains(group.folder)
                                    let allSelected = group.items.allSatisfy { evictModel.selectedIDs.contains($0.id) }
                                    let someSelected = !allSelected && group.items.contains { evictModel.selectedIDs.contains($0.id) }

                                    HStack(spacing: 8) {
                                        Button {
                                            evictModel.toggleFolderSelection(group.items)
                                        } label: {
                                            Image(systemName: allSelected ? "checkmark.square.fill" : (someSelected ? "minus.square.fill" : "square"))
                                                .font(.system(size: 13))
                                                .foregroundStyle(allSelected || someSelected ? theme.accentColor.swiftUIColor : .secondary)
                                        }
                                        .buttonStyle(.purePlain)

                                        Button {
                                            if isCollapsed { evictModel.collapsedFolders.remove(group.folder) }
                                            else { evictModel.collapsedFolders.insert(group.folder) }
                                        } label: {
                                            HStack(spacing: 7) {
                                                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(.secondary)
                                                    .frame(width: 12)
                                                Image(systemName: "folder.fill")
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(theme.accentColor.swiftUIColor)
                                                Text(group.folder)
                                                    .font(.system(size: 13, weight: .semibold))
                                                Spacer()
                                                Text("\(group.items.count.formatted()) items")
                                                    .font(.system(size: 11.5).monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                                Text(formatBytes(group.totalBytes))
                                                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                                    .frame(width: 82, alignment: .trailing)
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.purePlain)
                                    }
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 9)
                                    .background(theme.subtleBG.opacity(0.65))

                                    Divider().opacity(0.5)

                                    if !isCollapsed {
                                        ForEach(group.items) { item in
                                            candidateRow(item, indented: true)
                                            Divider().padding(.leading, 46).opacity(0.35)
                                        }
                                    }
                                }
                            } else {
                                ForEach(evictModel.filteredCandidates) { item in
                                    candidateRow(item, indented: false)
                                    Divider().padding(.leading, 20).opacity(0.35)
                                }
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "icloud.and.arrow.up")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                    Text("Inspect Local Cloud Copies")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Scans iCloud Drive and CloudStorage using zero-download POSIX metadata to show which fully-uploaded files can be safely evicted to reclaim SSD space.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                    Button("Scan Cloud Folders") {
                        evictModel.scan()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            // MARK: Footer Status Bar
            HStack(spacing: 12) {
                if let summary = evictModel.lastExecutionSummary {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(summary)
                        .font(.system(size: 12, weight: .medium))
                } else if let result = evictModel.scanResult {
                    Text("Scanned \(result.directoriesScanned.formatted()) folders in \(String(format: "%.2fs", result.elapsedSeconds)) · Only 100% uploaded, conflict-free items are shown")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Safe Mode: Never downloads dataless files and never evicts un-uploaded or conflicted files.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(theme.windowBG)
        }
        .background(theme.windowBG)
        .sheet(isPresented: $showConfirmSheet) {
            evictConfirmSheet
        }
    }

    @ViewBuilder
    private func metricBlock(label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(accent)
        }
    }

    @ViewBuilder
    private func candidateRow(_ item: CloudEvictCandidate, indented: Bool) -> some View {
        let theme = model.theme
        let isSelected = evictModel.selectedIDs.contains(item.id)

        HStack(spacing: 10) {
            Button {
                if isSelected { evictModel.selectedIDs.remove(item.id) }
                else { evictModel.selectedIDs.insert(item.id) }
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? theme.accentColor.swiftUIColor : .secondary)
            }
            .buttonStyle(.purePlain)

            Image(systemName: item.isPackage ? "doc.zipper" : "doc")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Text(item.relativePath)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 12)

            Text(formatBytes(item.allocatedBytes))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(width: 82, alignment: .trailing)
        }
        .padding(.leading, indented ? 42 : 20)
        .padding(.trailing, 20)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelected { evictModel.selectedIDs.remove(item.id) }
            else { evictModel.selectedIDs.insert(item.id) }
        }
        .contextMenu {
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
        }
    }

    private var evictConfirmSheet: some View {
        let theme = model.theme
        let count = evictModel.selectedCandidates.count
        let bytes = evictModel.selectedBytes

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "icloud.slash")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.accentColor.swiftUIColor)
                Text("Confirm Cloud Eviction")
                    .font(.system(size: 16, weight: .semibold))
            }

            Text("Remove local SSD copies for **\(count.formatted())** fully-uploaded item(s) to reclaim **\(formatBytes(bytes))**? Your files remain safely in the cloud and can be downloaded on demand anytime.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") {
                    showConfirmSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Evict \(formatBytes(bytes))") {
                    showConfirmSheet = false
                    evictModel.evictSelected { msg in
                        model.showToast(msg)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(theme.windowBG)
    }
}
