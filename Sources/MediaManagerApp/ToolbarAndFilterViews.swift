import AppKit
import MediaManagerCore
import SwiftUI
import UniformTypeIdentifiers

private final class DroppedURLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(Int, URL)] = []

    func append(index: Int, url: URL) {
        lock.lock()
        items.append((index, url))
        lock.unlock()
    }

    func sortedURLs() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return items.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

func loadDroppedFileURLs(from providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
    let group = DispatchGroup()
    let collector = DroppedURLCollector()

    for (idx, provider) in providers.enumerated() {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { continue }
        group.enter()
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            defer { group.leave() }
            var resolved: URL?
            if let data = item as? Data {
                resolved = URL(dataRepresentation: data, relativeTo: nil)
            } else if let url = item as? URL {
                resolved = url
            } else if let str = item as? String {
                resolved = URL(string: str)
            }
            if let resolved {
                collector.append(index: idx, url: resolved)
            }
        }
    }

    group.notify(queue: .main) {
        let sorted = collector.sortedURLs()
        Task { @MainActor in
            completion(sorted)
        }
    }
}

struct ToolbarView: View {
    @Bindable var model: WorkspaceModel
    @Binding var isSidebarCollapsed: Bool
    @State private var showThemePopover = false

    var body: some View {
        let theme = model.theme
        let result = model.currentResult

        HStack(spacing: 12) {
            Group {
                if let session = model.selectedSession {
                    let leftIsGDrive = model.isGoogleDrivePath(session.leftPath)
                    let rightIsGDrive = model.isGoogleDrivePath(session.rightPath)
                    let leftIsOtherRclone = !leftIsGDrive && RcloneEndpoint.isRemotePath(session.leftPath)
                    let rightIsOtherRclone = !rightIsGDrive && RcloneEndpoint.isRemotePath(session.rightPath)

                    HStack(spacing: 5) {
                        if leftIsGDrive {
                            GoogleDriveIcon(size: 14)
                        } else if leftIsOtherRclone {
                            Image(systemName: "icloud.fill")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.accentColor.swiftUIColor)
                        }
                        Text(RcloneEndpoint.cleanLabel(session.leftLabel))

                        if !session.rightLabel.isEmpty {
                            Text(session.direction.arrowSymbol)
                                .foregroundStyle(.secondary)
                            if rightIsGDrive {
                                GoogleDriveIcon(size: 14)
                            } else if rightIsOtherRclone {
                                Image(systemName: "icloud.fill")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(theme.accentColor.swiftUIColor)
                            }
                            Text(RcloneEndpoint.cleanLabel(session.rightLabel))
                        }
                    }
                    .font(.system(size: theme.bodyFontSize, weight: .semibold))
                } else {
                    Text("Media Manager")
                        .font(.system(size: theme.bodyFontSize, weight: .semibold))
                }
            }
            .foregroundStyle(theme.toolbarPrimaryFG)
            .lineLimit(1)
            .padding(.leading, isSidebarCollapsed ? 106 : 12)

            Spacer(minLength: 8)

            if model.activeFileDiffNode == nil {
                // View Filter Dropdown (32pt tall, 9pt radius — matches Compare Mode & Sync Mode)
                Menu {
                    filterMenuItem(.changes, count: result?.totalDifferences ?? 0)
                    filterMenuItem(.all, count: result?.totalActiveCount ?? 0)
                    Divider()
                    filterMenuItem(.diffs, count: result?.modifiedCount ?? 0)
                    filterMenuItem(.leftOnly, count: result?.leftOnlyCount ?? 0)
                    filterMenuItem(.rightOnly, count: result?.rightOnlyCount ?? 0)
                    filterMenuItem(.same, count: result?.sameCount ?? 0)
                } label: {
                    HStack(spacing: 6) {
                        Text(model.filterTab.label)
                            .font(.system(size: theme.smallFontSize, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .opacity(0.65)
                    }
                    .foregroundStyle(model.filterTab == .changes || model.filterTab == .all ? theme.toolbarPrimaryFG : theme.accentColor.swiftUIColor)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(
                        model.filterTab == .changes || model.filterTab == .all ? theme.toolbarTrackBG : theme.accentColor.swiftUIColor.opacity(0.11),
                        in: RoundedRectangle(cornerRadius: 9)
                    )
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()

                // Compare Mode: 2-position icon toggle (Size & Date vs. Content)
                if let session = model.selectedSession {
                    HStack(spacing: 2) {
                        compareModeButton(
                            mode: .sizeAndDate,
                            activeMode: session.compareMode,
                            sessionID: session.id,
                            icon: "clock",
                            tooltip: "Compare by Size & Date (Fast)"
                        )
                        compareModeButton(
                            mode: .contentHash,
                            activeMode: session.compareMode,
                            sessionID: session.id,
                            icon: "doc.text.magnifyingglass",
                            tooltip: "Compare by File Content (SHA-256)"
                        )
                    }
                    .padding(3)
                    .frame(height: 32)
                    .background(theme.toolbarTrackBG, in: RoundedRectangle(cornerRadius: 9))
                }

                // Split Sync Control: [Sync Mode ▾ | Sync] — clean words only, zero redundant arrows
                if let session = model.selectedSession {
                    HStack(spacing: 0) {
                        Menu {
                            ForEach(SyncDirection.allCases, id: \.self) { dir in
                                Button {
                                    model.updateSession(session.id) { $0.direction = dir }
                                } label: {
                                    if session.direction == dir {
                                        Label(dir.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(dir.displayName)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(session.direction.displayName)
                                    .font(.system(size: theme.smallFontSize, weight: .medium))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .opacity(0.65)
                            }
                            .foregroundStyle(theme.toolbarPrimaryFG)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(theme.windowBG)
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)

                        Divider().frame(height: 30)

                        Button {
                            model.prepareSyncForSelectedSession()
                        } label: {
                            Text(session.direction.isMirror ? "Mirror" : "Sync")
                                .font(.system(size: theme.smallFontSize, weight: .semibold))
                                .padding(.horizontal, 14)
                                .frame(height: 30)
                                .background(theme.accentColor.swiftUIColor)
                                .foregroundStyle(theme.accentForeground)
                        }
                        .buttonStyle(.purePlain)
                        .disabled(model.currentResult == nil)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(theme.toolbarBorder, lineWidth: 1))
                    .fixedSize()
                }
            }

            // AI Assistant Modal Launcher (neutral Brazzai header icon button)
            if model.aiConfig.isEnabled {
                Button {
                    model.showAIModal = true
                } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: theme.uiIconSize * 0.82, weight: .medium))
                        .foregroundStyle(model.showAIModal ? theme.accentColor.swiftUIColor : theme.toolbarMutedFG)
                        .frame(width: 32, height: 32)
                        .background(model.showAIModal ? theme.accentColor.swiftUIColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.purePlain)
                .help("Open AI Assistant")
            }

            // View & Tools 3-Line Menu Button
            Button {
                showThemePopover.toggle()
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: theme.uiIconSize * 0.85, weight: .medium))
                    .foregroundStyle(showThemePopover ? theme.accentColor.swiftUIColor : theme.toolbarMutedFG)
                    .frame(width: 32, height: 32)
                    .background(showThemePopover ? theme.accentColor.swiftUIColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.purePlain)
            .help("View & Tools")
            .popover(isPresented: $showThemePopover, arrowEdge: .bottom) {
                ViewAndThemePopover(model: model, isSidebarCollapsed: $isSidebarCollapsed)
                    .presentationBackground(model.theme.windowBG)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(theme.toolbarColor.swiftUIColor)
    }

    @ViewBuilder
    private func compareModeButton(
        mode: CompareMode,
        activeMode: CompareMode,
        sessionID: UUID,
        icon: String,
        tooltip: String
    ) -> some View {
        let isActive = activeMode == mode
        Button {
            guard !isActive else { return }
            model.updateSession(sessionID) { $0.compareMode = mode }
            model.triggerCompare()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? model.theme.toolbarPrimaryFG : model.theme.toolbarMutedFG)
                .frame(width: 28, height: 26)
                .background(
                    isActive ? model.theme.windowBG : .clear,
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .shadow(color: isActive ? Color.black.opacity(0.08) : .clear, radius: 2, y: 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.purePlain)
        .help(tooltip)
    }

    @ViewBuilder
    private func filterMenuItem(_ tab: WorkspaceModel.FilterTab, count: Int) -> some View {
        Button {
            model.filterTab = tab
        } label: {
            let text = "\(tab.label) · \(count.formatted())"
            if model.filterTab == tab {
                Label(text, systemImage: "checkmark")
            } else {
                Text(text)
            }
        }
    }
}

// MARK: - Path Bar & Folder Selector Popover

struct PathBarView: View {
    @Bindable var model: WorkspaceModel
    let session: CompareSession
    @State private var showLeftPicker = false
    @State private var showRightPicker = false
    @State private var isLeftDropTargeted = false
    @State private var isRightDropTargeted = false

    var body: some View {
        let theme = model.theme
        HStack(spacing: 0) {
            folderSegment(path: session.leftPath, isLeft: true, isPresented: $showLeftPicker)

            Divider().frame(height: 22).opacity(0.6)

            Button {
                model.swapSides()
            } label: {
                StaggeredChevronsIcon(size: theme.uiIconSize * 0.9)
                    .foregroundStyle(Color.secondary)
                    .frame(width: 48, height: 34)
            }
            .buttonStyle(.purePlain)
            .help("Swap Sides")

            Divider().frame(height: 22).opacity(0.6)

            folderSegment(path: session.rightPath, isLeft: false, isPresented: $showRightPicker)
        }
        .frame(height: 34)
        .background(theme.subtleBG)
    }

    @ViewBuilder
    private func folderSegment(path: String, isLeft: Bool, isPresented: Binding<Bool>) -> some View {
        let theme = model.theme
        let isRclone = RcloneEndpoint.isRemotePath(path)
        let isGDrive = model.isGoogleDrivePath(path)
        let suggestedRclone = RcloneEndpoint.suggestedRcloneSpec(forCloudStoragePath: path, remotes: model.rcloneRemotes)
        let displayText = isRclone ? RcloneEndpoint.subpathDisplay(for: path) : path

        HStack(spacing: 8) {
            Text(displayText)
                .font(.system(size: theme.smallFontSize))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { isPresented.wrappedValue.toggle() }

            if let remoteName = RcloneEndpoint.remoteName(from: path)?.lowercased(),
               let quota = model.remoteQuotas[remoteName],
               let freeBytes = quota.free {
                let freeStr = RcloneQuota.formatBytes(freeBytes)
                let totalStr = quota.total.map { RcloneQuota.formatBytes($0) }
                let usedStr = quota.totalUsed.map { RcloneQuota.formatBytes($0) }
                let tip = [
                    usedStr.map { "Used: \($0)" },
                    totalStr.map { "Total: \($0)" },
                    "Free: \(freeStr)"
                ].compactMap { $0 }.joined(separator: " · ")

                Text("\(freeStr) free")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help(tip)
            }

            if let rcloneSpec = suggestedRclone {
                Button {
                    model.setRemotePath(sideIsLeft: isLeft, remoteSpec: rcloneSpec)
                    model.showToast("Switched to Google Drive (\(RcloneEndpoint.subpathDisplay(for: rcloneSpec)))")
                } label: {
                    Text("Use rclone")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                        .background(theme.accentColor.swiftUIColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.purePlain)
                .help("Switch from Finder CloudStorage to direct Google Drive sync")
            }

            Button {
                isPresented.wrappedValue.toggle()
            } label: {
                if isGDrive {
                    GoogleDriveIcon(size: theme.uiIconSize * 1.02)
                        .frame(width: 28, height: 28)
                } else if isRclone {
                    Image(systemName: "icloud.fill")
                        .font(.system(size: theme.uiIconSize * 0.85, weight: .medium))
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                        .frame(width: 28, height: 28)
                } else {
                    Image(systemName: "folder")
                        .font(.system(size: theme.uiIconSize * 0.9, weight: .medium))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 28, height: 28)
                }
            }
            .buttonStyle(.purePlain)
            .help(isGDrive ? "Choose Google Drive or Local Folder" : "Choose Folder")
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .background(
            (isLeft ? isLeftDropTargeted : isRightDropTargeted)
                ? model.theme.accentColor.swiftUIColor.opacity(0.14)
                : .clear
        )
        .onDrop(of: [UTType.fileURL], isTargeted: isLeft ? $isLeftDropTargeted : $isRightDropTargeted) { providers in
            loadDroppedFileURLs(from: providers) { urls in
                model.handleIncomingURLs(urls, targetSideIsLeft: isLeft)
            }
            return true
        }
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            FolderSelectorPopover(model: model, currentPath: path, isLeft: isLeft) {
                isPresented.wrappedValue = false
            }
            .presentationBackground(model.theme.windowBG)
        }
    }
}

struct FolderSelectorPopover: View {
    @Bindable var model: WorkspaceModel
    let currentPath: String
    let isLeft: Bool
    let dismiss: () -> Void
    @State private var draftPath = ""
    @State private var pathError: String?
    @State private var browsingRemoteSpec: String?
    @State private var remoteSubfolders: [String] = []
    @State private var isLoadingRemote = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isLeft ? "Select Left Folder" : "Select Right Folder")
                .font(.headline)

            HStack(spacing: 6) {
                TextField("/Users/... or gdrive:Folder", text: $draftPath)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: draftPath) { _, _ in pathError = nil }
                    .onSubmit { applyDraft() }
                Button("Go") { applyDraft() }
                    .buttonStyle(.borderedProminent)
            }

            if let pathError {
                Text(pathError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Button {
                if let url = openFolderPanel(title: isLeft ? "Choose Left Folder" : "Choose Right Folder") {
                    model.setFolderPath(sideIsLeft: isLeft, url: url)
                    dismiss()
                }
            } label: {
                Label("Browse in Finder…", systemImage: "folder")
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.bordered)

            // Google Drive / rclone Remotes section
            if !model.rcloneRemotes.isEmpty {
                Divider()
                if let spec = browsingRemoteSpec {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Button {
                                navigateUpRemote(from: spec)
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Text(spec)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Spacer()

                            Button("Use Folder") {
                                model.setRemotePath(sideIsLeft: isLeft, remoteSpec: spec)
                                dismiss()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }

                        if isLoadingRemote {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Loading Google Drive folders…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 6)
                        } else if remoteSubfolders.isEmpty {
                            Text("No subfolders here.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        } else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(remoteSubfolders, id: \.self) { folder in
                                        Button {
                                            let nextSpec = spec.hasSuffix(":") ? "\(spec)\(folder)" : "\(spec)/\(folder)"
                                            loadRemoteFolders(for: nextSpec)
                                        } label: {
                                            HStack(spacing: 7) {
                                                Image(systemName: "folder.fill")
                                                    .foregroundStyle(model.theme.accentColor.swiftUIColor)
                                                Text(folder)
                                                    .font(.system(size: 12, weight: .medium))
                                                    .lineLimit(1)
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(.secondary)
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 5)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.purePlain)
                                    }
                                }
                            }
                            .frame(maxHeight: 170)
                        }
                    }
                } else {
                    Text("Google Drive / rclone Remotes")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.rcloneRemotes) { remote in
                            HStack(spacing: 8) {
                                if remote.isGoogleDrive {
                                    GoogleDriveIcon(size: 16)
                                } else {
                                    Image(systemName: "icloud")
                                        .foregroundStyle(model.theme.accentColor.swiftUIColor)
                                        .frame(width: 18)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(remote.rootSpec)
                                        .font(.system(size: 13, weight: .medium))
                                    Text(remote.isGoogleDrive ? "Google Drive (rclone)" : "rclone (\(remote.type))")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Browse") {
                                    loadRemoteFolders(for: remote.rootSpec)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("Select") {
                                    model.setRemotePath(sideIsLeft: isLeft, remoteSpec: remote.rootSpec)
                                    dismiss()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(model.theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
            }

            if !model.quickFolderPaths.isEmpty {
                Divider()
                Text("Quick Folders")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.quickFolderPaths, id: \.self) { path in
                        let isRemote = RcloneEndpoint.isRemotePath(path)
                        Button {
                            model.setFolderPath(sideIsLeft: isLeft, url: RcloneEndpoint.url(from: path))
                            dismiss()
                        } label: {
                            HStack(spacing: 8) {
                                if model.isGoogleDrivePath(path) {
                                    GoogleDriveIcon(size: 16)
                                } else if isRemote {
                                    Image(systemName: "icloud")
                                        .foregroundStyle(model.theme.accentColor.swiftUIColor)
                                        .frame(width: 18, height: 18)
                                } else {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                        .resizable()
                                        .frame(width: 18, height: 18)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(RcloneEndpoint.displayLabel(for: path))
                                        .font(.system(size: 13, weight: .medium))
                                    Text(path)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(path == currentPath ? model.theme.accentColor.swiftUIColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.purePlain)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 390)
        .onAppear {
            draftPath = currentPath
            Task { await model.refreshRcloneRemotes() }
        }
    }

    private func loadRemoteFolders(for spec: String) {
        browsingRemoteSpec = spec
        draftPath = spec
        isLoadingRemote = true
        pathError = nil
        Task {
            do {
                remoteSubfolders = try await model.rcloneService.listSubdirectories(remoteSpec: spec)
            } catch {
                pathError = error.localizedDescription
                remoteSubfolders = []
            }
            isLoadingRemote = false
        }
    }

    private func navigateUpRemote(from spec: String) {
        guard let colonIdx = spec.firstIndex(of: ":") else {
            browsingRemoteSpec = nil
            return
        }
        let subpath = String(spec[spec.index(after: colonIdx)...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if subpath.isEmpty {
            browsingRemoteSpec = nil
            return
        }
        let parent = (subpath as NSString).deletingLastPathComponent
        let remotePrefix = String(spec[...colonIdx])
        let parentSpec = parent.isEmpty || parent == "." ? remotePrefix : "\(remotePrefix)\(parent)"
        loadRemoteFolders(for: parentSpec)
    }

    private func applyDraft() {
        let trimmed = draftPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if RcloneEndpoint.isRemotePath(trimmed) {
            guard model.rcloneService.isInstalled else {
                pathError = "rclone is not installed (brew install rclone)."
                return
            }
            model.setRemotePath(sideIsLeft: isLeft, remoteSpec: trimmed)
            dismiss()
            return
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue else {
            pathError = "Folder not found: \(trimmed)"
            return
        }
        model.setFolderPath(sideIsLeft: isLeft, url: URL(fileURLWithPath: expanded))
        dismiss()
    }
}

// MARK: - Filter Strip (Expandable Search + 4 Rules + Show Excluded)

struct FilterStripView: View {
    @Bindable var model: WorkspaceModel
    @State private var isSearchExpanded = false
    @State private var showRulesPopover = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        let theme = model.theme
        let activeRuleCount = model.activeRulesForSelectedSession.filter(\.isEnabled).count

        HStack(spacing: 10) {
            // Expandable 32pt Search
            HStack(spacing: isSearchExpanded ? 7 : 0) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSearchExpanded && !model.searchText.isEmpty ? theme.accentColor.swiftUIColor : .secondary)
                if isSearchExpanded {
                    TextField("Search files and folders…", text: $model.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: theme.smallFontSize))
                        .focused($searchFocused)
                        .onExitCommand {
                            model.searchText = ""
                            withAnimation(.easeOut(duration: 0.16)) { isSearchExpanded = false }
                        }
                    if !model.searchText.isEmpty {
                        Button {
                            model.searchText = ""
                            searchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.purePlain)
                        .help("Clear Search")
                    }
                }
            }
            .padding(.horizontal, isSearchExpanded ? 10 : 0)
            .frame(width: isSearchExpanded ? 260 : 32, height: 32)
            .background(isSearchExpanded ? theme.windowBG : theme.subtleBG, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(isSearchExpanded ? theme.accentColor.swiftUIColor : Color.secondary.opacity(0.22), lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture {
                if !isSearchExpanded {
                    withAnimation(.easeOut(duration: 0.18)) { isSearchExpanded = true }
                    searchFocused = true
                }
            }
            .onAppear {
                if !model.searchText.isEmpty { isSearchExpanded = true }
            }
            .onChange(of: searchFocused) { _, focused in
                if !focused && model.searchText.isEmpty {
                    withAnimation(.easeOut(duration: 0.16)) { isSearchExpanded = false }
                }
            }

            // Collapse All / Expand All Folders (32x32, 9pt radius)
            if !model.allDirectoryIDs.isEmpty {
                let allCollapsed = model.areAllDirectoriesCollapsed
                Button {
                    model.toggleCollapseAllDirectories()
                } label: {
                    Image(systemName: allCollapsed ? "arrow.up.and.down.text.horizontal" : "rectangle.compress.vertical")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
                .help(allCollapsed ? "Expand All Folders" : "Collapse All Folders")
            }

            Spacer()

            // "4 Rules ▾" button (32pt, 9pt radius)
            Button {
                showRulesPopover.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text("\(activeRuleCount)")
                        .font(.system(size: theme.xsFontSize, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("Rules")
                        .font(.system(size: theme.smallFontSize, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .opacity(0.65)
                }
                .padding(.horizontal, 11)
                .frame(height: 32)
                .background(showRulesPopover ? theme.windowBG : theme.subtleBG, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
            }
            .buttonStyle(.purePlain)
            .popover(isPresented: $showRulesPopover, arrowEdge: .bottom) {
                RulesPopoverView(model: model)
                    .presentationBackground(model.theme.windowBG)
            }

            // "Show Excluded" / "Hide Excluded" button (32pt, 9pt radius)
            Button {
                model.showExcluded.toggle()
            } label: {
                Text(model.showExcluded ? "Hide Excluded" : "Show Excluded")
                    .font(.system(size: theme.smallFontSize, weight: .medium))
                    .foregroundStyle(model.showExcluded ? theme.accentColor.swiftUIColor : .secondary)
                    .padding(.horizontal, 11)
                    .frame(height: 32)
                    .background(model.showExcluded ? theme.accentColor.swiftUIColor.opacity(0.11) : theme.subtleBG, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(model.showExcluded ? theme.accentColor.swiftUIColor.opacity(0.35) : Color.secondary.opacity(0.22), lineWidth: 1))
            }
            .buttonStyle(.purePlain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(theme.windowBG)
    }
}

struct RulesPopoverView: View {
    @Bindable var model: WorkspaceModel
    @State private var newPattern = ""
    @State private var aiRulePrompt = ""
    @FocusState private var patternFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Master Enable/Disable Rules toggle
            HStack {
                Text("Enable Rules")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Reset") { model.resetRules() }
                    .buttonStyle(.purePlain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 6)
                CircleCheckToggle(isOn: model.rulesEnabled) {
                    model.setRulesEnabled(!model.rulesEnabled)
                }
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Global Defaults")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(model.globalRules) { rule in
                            ruleRow(rule, canDelete: false)
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        Text("This Session")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        if let sessionRules = model.selectedSession?.sessionRules, !sessionRules.isEmpty {
                            ForEach(sessionRules) { rule in
                                ruleRow(rule, canDelete: true)
                            }
                        } else {
                            Text("No session-specific rules yet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.trailing, 8)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.visible)
            .frame(maxHeight: 260)
            .overlay(alignment: .bottom) {
                LinearGradient(
                    colors: [model.theme.windowBG.opacity(0), model.theme.windowBG],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 18)
                .allowsHitTesting(false)
            }
            .opacity(model.rulesEnabled ? 1.0 : 0.45)
            .disabled(!model.rulesEnabled)

            Divider()

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    TextField("e.g. *.env or Archive/", text: $newPattern)
                        .textFieldStyle(.roundedBorder)
                        .focused($patternFieldFocused)
                        .onSubmit { addPattern() }
                    Button("Add") { addPattern() }
                        .buttonStyle(.bordered)
                        .disabled(newPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if model.aiConfig.isEnabled {
                    HStack(spacing: 6) {
                        TextField("Describe rules in plain English…", text: $aiRulePrompt)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { runAIRules() }
                        Button {
                            runAIRules()
                        } label: {
                            if model.isRunningAI {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "sparkles")
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.isRunningAI || aiRulePrompt.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                patternFieldFocused = true
            }
        }
    }

    @ViewBuilder
    private func ruleRow(_ rule: ExclusionRule, canDelete: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(rule.pattern)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(rule.hint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if canDelete {
                Button {
                    model.deleteSessionRule(rule.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.purePlain)
                .help("Remove Rule")
            }
            CircleCheckToggle(isOn: rule.isEnabled) {
                model.toggleRule(rule.id)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.toggleRule(rule.id) }
    }

    private func addPattern() {
        model.addSessionRule(pattern: newPattern)
        newPattern = ""
    }

    private func runAIRules() {
        let prompt = aiRulePrompt
        aiRulePrompt = ""
        Task { await model.generateRulesWithAI(prompt: prompt) }
    }
}

// MARK: - Pure Tasks-Style View | Theme & Colors Popover

struct ViewAndThemePopover: View {
    @Bindable var model: WorkspaceModel
    @Binding var isSidebarCollapsed: Bool
    @State private var activeTab = 0 // 0 = View, 1 = Theme & Colors

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Two-tab segmented control
            HStack(spacing: 3) {
                tabButton("View", index: 0)
                tabButton("Theme & Colors", index: 1)
            }
            .padding(3)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))

            if activeTab == 0 {
                viewTabContent
            } else {
                themeTabContent
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private func tabButton(_ title: String, index: Int) -> some View {
        Button {
            activeTab = index
        } label: {
            Text(title)
                .font(.system(size: 13, weight: activeTab == index ? .semibold : .medium))
                .foregroundStyle(activeTab == index ? .primary : .secondary)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(activeTab == index ? model.theme.windowBG : .clear, in: RoundedRectangle(cornerRadius: 7))
                .shadow(color: activeTab == index ? Color.black.opacity(0.09) : .clear, radius: 2, y: 1)
        }
        .buttonStyle(.purePlain)
    }

    private var viewTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Layout").font(.subheadline.weight(.semibold))
                toggleRow("Show Sidebar", isOn: !isSidebarCollapsed) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        isSidebarCollapsed.toggle()
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Scale").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Reset") {
                        applyCoupledScale(textSize: 14)
                    }
                    .buttonStyle(.purePlain).font(.caption).foregroundStyle(.secondary)
                }

                HStack {
                    Text("Interface Size").font(.system(size: 13))
                    Spacer()
                    HStack(spacing: 0) {
                        Button {
                            applyCoupledScale(textSize: max(11, model.theme.textSize - 1))
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 30, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.purePlain)
                        .disabled(model.theme.textSize <= 11)

                        Divider().frame(height: 28)

                        Text("\(model.theme.textSize)")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .frame(width: 32, height: 28)

                        Divider().frame(height: 28)

                        Button {
                            applyCoupledScale(textSize: min(18, model.theme.textSize + 1))
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 30, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.purePlain)
                        .disabled(model.theme.textSize >= 18)
                    }
                    .background(model.theme.subtleBG, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("Columns & Layout").font(.subheadline.weight(.semibold))
                toggleRow("Show Folder Counts", isOn: model.showFolderCounts) { model.showFolderCounts.toggle() }
                toggleRow("Show File Size", isOn: model.showSizeColumn) { model.showSizeColumn.toggle() }
                toggleRow("Show Modified Date", isOn: model.showDateColumn) { model.showDateColumn.toggle() }
                toggleRow("Show Excluded Files", isOn: model.showExcluded) { model.showExcluded.toggle() }
            }
        }
    }

    private func applyCoupledScale(textSize: Int) {
        model.theme.textSize = textSize
        model.theme.iconSize = Int(round(Double(textSize) * 1.85))
        model.persist()
    }

    private var themeTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Appearance").font(.subheadline.weight(.semibold))
                toggleRow("Dark Mode", isOn: model.theme.isDarkMode) {
                    model.theme.isDarkMode.toggle()
                    model.theme.toolbarColor = ThemeColor(model.theme.isDarkMode ? BrazzaiTheme.darkToolbarColor : BrazzaiTheme.lightToolbarColor)
                    model.persist()
                }
                toggleRow("Monochrome Mode", isOn: model.theme.isMonochromeMode) {
                    model.theme.isMonochromeMode.toggle(); model.persist()
                }
                toggleRow("Monochrome Sidebar", isOn: model.theme.isMonochromeSidebar) {
                    model.theme.isMonochromeSidebar.toggle(); model.persist()
                }
                toggleRow("Subtle Row Tints", isOn: model.theme.showSubtleRowTints) {
                    model.theme.showSubtleRowTints.toggle(); model.persist()
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Diff Colors").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Reset") {
                        model.theme.modifiedColor = MediaManagerTheme.default.modifiedColor
                        model.theme.leftOnlyColor = MediaManagerTheme.default.leftOnlyColor
                        model.theme.rightOnlyColor = MediaManagerTheme.default.rightOnlyColor
                        model.theme.dangerColor = MediaManagerTheme.default.dangerColor
                        model.theme.sameColor = MediaManagerTheme.default.sameColor
                        model.persist()
                    }
                    .buttonStyle(.purePlain).font(.caption).foregroundStyle(.secondary)
                }
                colorRow("Modified / Newer", binding: colorBinding(\.modifiedColor))
                colorRow("Left Only", binding: colorBinding(\.leftOnlyColor))
                colorRow("Right Only", binding: colorBinding(\.rightOnlyColor))
                colorRow("Delete / Conflict", binding: colorBinding(\.dangerColor))
                colorRow("Identical", binding: colorBinding(\.sameColor))
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Surfaces").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Reset") {
                        model.theme.accentColor = MediaManagerTheme.default.accentColor
                        model.theme.sidebarColor = MediaManagerTheme.default.sidebarColor
                        model.theme.toolbarColor = ThemeColor(model.theme.isDarkMode ? BrazzaiTheme.darkToolbarColor : BrazzaiTheme.lightToolbarColor)
                        model.persist()
                    }
                    .buttonStyle(.purePlain).font(.caption).foregroundStyle(.secondary)
                }
                colorRow("Accent", binding: colorBinding(\.accentColor))
                colorRow("Sidebar", binding: colorBinding(\.sidebarColor))
                colorRow("Toolbar", binding: colorBinding(\.toolbarColor))
            }
        }
    }

    private func toggleRow(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer()
            CircleCheckToggle(isOn: isOn, action: action)
        }
        .frame(minHeight: 28)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }

    private func colorRow(_ title: String, binding: Binding<Color>) -> some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer()
            CircularColorWell(selection: binding)
        }
        .frame(minHeight: 30)
    }

    private func colorBinding(_ keyPath: WritableKeyPath<MediaManagerTheme, ThemeColor>) -> Binding<Color> {
        Binding(
            get: { model.theme[keyPath: keyPath].swiftUIColor },
            set: { newColor in
                model.theme[keyPath: keyPath] = ThemeColor(nsColor: NSColor(newColor))
                model.persist()
            }
        )
    }
}

/// Pure Tasks-style 26x26 circular color well backed by macOS native ColorPicker.
struct CircularColorWell: View {
    @Binding var selection: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(selection)
                .frame(width: 26, height: 26)
                .overlay(
                    Circle()
                        .stroke(Color.gray.opacity(0.32), lineWidth: 1.5)
                )

            // Invisible native ColorPicker hit target clipped to the circle
            ColorPicker("", selection: $selection, supportsOpacity: false)
                .labelsHidden()
                .opacity(0.015)
                .frame(width: 26, height: 26)
                .clipShape(Circle())
        }
        .frame(width: 26, height: 26)
    }
}

struct CircleCheckToggle: View {
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(isOn ? Color.primary : Color.clear)
                    .frame(width: 20, height: 20)
                Circle()
                    .stroke(isOn ? Color.primary : Color.secondary.opacity(0.45), lineWidth: 1.5)
                    .frame(width: 20, height: 20)
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                }
            }
        }
        .buttonStyle(.purePlain)
    }
}
