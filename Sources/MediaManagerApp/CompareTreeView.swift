import AppKit
import MediaManagerCore
import SwiftUI

struct CompareWorkspaceView: View {
    @Bindable var model: WorkspaceModel
    let session: CompareSession
    @State private var lastSelectedNodeID: String?
    @FocusState private var isTreeFocused: Bool

    var body: some View {
        let theme = model.theme
        VStack(spacing: 0) {
            PathBarView(model: model, session: session)
            FilterStripView(model: model)

            // Finder-style column headers
            HStack(spacing: 0) {
                columnHeaderGroup
                Text("Sync")
                    .font(.system(size: theme.xsFontSize, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 56)
                columnHeaderGroup
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(theme.windowBG)
            Divider()

            if let result = model.currentResult {
                let rows = visibleRows(from: result.roots)
                if rows.isEmpty {
                    VStack(spacing: 8) {
                        Text("No matching items")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text("Adjust your filter or search query to see other files.")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.windowBG)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 1) {
                                ForEach(Array(rows.enumerated()), id: \.element.id) { index, node in
                                    diffRow(node: node, index: index, visibleList: rows)
                                        .id(node.id)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .padding(.vertical, 6)
                        }
                        .background(theme.windowBG)
                        .focusable()
                        .focused($isTreeFocused)
                        .focusEffectDisabled()
                        .onKeyPress(.upArrow) {
                            moveSelection(by: -1, in: rows, proxy: proxy)
                            return .handled
                        }
                        .onKeyPress(.downArrow) {
                            moveSelection(by: 1, in: rows, proxy: proxy)
                            return .handled
                        }
                        .onKeyPress(.rightArrow) {
                            handleRightArrow(in: rows, proxy: proxy)
                            return .handled
                        }
                        .onKeyPress(.leftArrow) {
                            handleLeftArrow(in: rows, proxy: proxy)
                            return .handled
                        }
                        .onKeyPress(.return) {
                            handleReturnKey(in: rows)
                            return .handled
                        }
                    }
                }

                Divider()
                StatusBarView(model: model, result: result)
            } else if model.isComparing {
                let touchesSlowStorage = model.isExternalVolumePath(session.leftPath)
                    || model.isExternalVolumePath(session.rightPath)
                    || RcloneEndpoint.isRemotePath(session.leftPath)
                    || RcloneEndpoint.isRemotePath(session.rightPath)
                let label = touchesSlowStorage
                    ? "Loading \(RcloneEndpoint.cleanLabel(session.leftLabel)) & \(RcloneEndpoint.cleanLabel(session.rightLabel))…"
                    : "Comparing folders…"

                VStack(spacing: 14) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(label)
                        .font(.system(size: theme.bodyFontSize, weight: .medium))
                        .foregroundStyle(.secondary)
                    Button {
                        model.cancelActiveOperation()
                    } label: {
                        Text("Cancel")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                    }
                    .buttonStyle(.purePlain)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.windowBG)
            } else {
                VStack(spacing: 10) {
                    Text("Ready to Compare")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Button("Compare Now") { model.triggerCompare() }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.windowBG)
            }
        }
    }

    private var columnHeaderGroup: some View {
        let theme = model.theme
        return HStack(spacing: 8) {
            Text("Name")
                .frame(maxWidth: .infinity, alignment: .leading)
            if model.showSizeColumn {
                Text("Size")
                    .frame(width: 78, alignment: .trailing)
            }
            if model.showDateColumn {
                Text("Modified")
                    .frame(width: 136, alignment: .trailing)
            }
        }
        .font(.system(size: theme.xsFontSize, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func diffRow(node: DiffNode, index: Int, visibleList: [DiffNode]) -> some View {
        let theme = model.theme
        let isSelected = model.selectedNodeIDs.contains(node.id)
        let isEven = index % 2 == 1

        HStack(spacing: 0) {
            paneCell(entry: node.left, node: node, isLeft: true)
                .background(paneTint(for: node, isLeft: true))

            // Center Sync Action Gutter
            HStack(spacing: 2) {
                gutterContent(for: node)
            }
            .frame(width: 56)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .leading) { Divider().opacity(0.6) }
            .overlay(alignment: .trailing) { Divider().opacity(0.6) }

            paneCell(entry: node.right, node: node, isLeft: false)
                .background(paneTint(for: node, isLeft: false))
        }
        .frame(minHeight: theme.rowHeight)
        .background(
            isSelected
                ? theme.accentColor.swiftUIColor.opacity(0.14)
                : (isEven ? theme.rowAltBG : .clear)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .opacity(node.status == .excluded ? 0.5 : 1.0)
        .contentShape(Rectangle())
        .onTapGesture {
            isTreeFocused = true
            let clickCount = NSApp.currentEvent?.clickCount ?? 1
            if clickCount >= 2 {
                if !node.isDirectory {
                    model.openFileDiff(node)
                } else {
                    toggleDirectory(node.id)
                }
                return
            }

            let flags = NSEvent.modifierFlags
            if flags.contains(.shift),
               let anchorID = lastSelectedNodeID,
               let anchorIdx = visibleList.firstIndex(where: { $0.id == anchorID }) {
                let low = min(anchorIdx, index)
                let high = max(anchorIdx, index)
                for i in low...high {
                    model.selectedNodeIDs.insert(visibleList[i].id)
                }
            } else if flags.contains(.command) {
                if model.selectedNodeIDs.contains(node.id) {
                    model.selectedNodeIDs.remove(node.id)
                } else {
                    model.selectedNodeIDs.insert(node.id)
                }
                lastSelectedNodeID = node.id
            } else {
                model.selectedNodeIDs = [node.id]
                lastSelectedNodeID = node.id
            }
        }
        .contextMenu {
            rowContextMenu(for: node, visibleList: visibleList)
        }
    }

    @ViewBuilder
    private func paneCell(entry: FileEntry?, node: DiffNode, isLeft: Bool) -> some View {
        let theme = model.theme
        if let entry {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    if node.isDirectory {
                        let isSearching = !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        let isExpanded = isSearching || !model.collapsedDirectories.contains(node.id)
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                            .highPriorityGesture(
                                TapGesture().onEnded {
                                    toggleDirectory(node.id)
                                }
                            )
                    } else {
                        Spacer().frame(width: 22)
                    }

                    Image(nsImage: IconCache.shared.icon(for: entry.fullURL.path, isDirectory: entry.isDirectory))
                        .resizable()
                        .frame(width: theme.rowIconSize, height: theme.rowIconSize)

                    Text(entry.name)
                        .font(.system(size: theme.bodyFontSize, weight: node.status == .same ? .regular : .medium))
                        .foregroundStyle(filenameColor(for: node.status))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if node.isDirectory && model.showFolderCounts && (isLeft || node.left == nil),
                       let dir = model.selectedSession?.direction {
                        let count = node.pendingFileCount(for: dir)
                        if count > 0 {
                            Text("\(count)")
                                .font(.system(size: theme.xsFontSize, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                                .help("\(count) pending \(count == 1 ? "file" : "files") in \(entry.name)")
                        }
                    }

                    if entry.isDatalessCloudFile {
                        Image(systemName: "icloud.and.arrow.down")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .help("Cloud-only file (not downloaded)")
                    }
                }
                .padding(.leading, CGFloat(node.depth * 18))
                .frame(maxWidth: .infinity, alignment: .leading)

                if model.showSizeColumn {
                    let displayBytes: Int64 = entry.isDirectory ? node.totalSize(isLeft: isLeft) : entry.size
                    let sizeLabel = (entry.isDirectory && displayBytes == 0)
                        ? "—"
                        : ByteCountFormatter.string(fromByteCount: displayBytes, countStyle: .file)
                    Text(sizeLabel)
                        .font(.system(size: theme.smallFontSize).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 78, alignment: .trailing)
                }

                if model.showDateColumn {
                    let isNewer = (isLeft && node.status == .modifiedLeftNewer) || (!isLeft && node.status == .modifiedRightNewer)
                    Text(Self.formatDate(entry.modifiedDate))
                        .font(.system(size: theme.smallFontSize, weight: isNewer ? .medium : .regular).monospacedDigit())
                        .foregroundStyle(isNewer ? theme.modifiedColor.swiftUIColor : .secondary)
                        .lineLimit(1)
                        .frame(width: 136, alignment: .trailing)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // Subtle diagonal hatched empty-side placeholder matching mockup
            DiagonalHatchView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func gutterContent(for node: DiffNode) -> some View {
        let theme = model.theme
        let iconSize = theme.uiIconSize * 0.85
        let direction = model.selectedSession?.direction ?? .overwriteRight
        let mode = BulkSyncMode(direction: direction)

        if node.status == .excluded {
            Image(systemName: "nosign")
                .font(.system(size: iconSize))
                .foregroundStyle(.secondary)
                .help("Excluded by rule: \(node.matchedRulePattern ?? "")")
        } else if node.status == .same {
            Image(systemName: "equal")
                .font(.system(size: iconSize * 0.9, weight: .semibold))
                .foregroundStyle(theme.sameColor.swiftUIColor)
        } else if node.isDirectory {
            let pending = node.pendingFileCount(for: direction)
            let hasProtectedExcluded = SyncEngine.hasProtectedExcludedDescendant(node)
            let isOrphanMirrorDir = ((mode == .mirrorRight && node.status == .rightOnly)
                || (mode == .mirrorLeft && node.status == .leftOnly)) && !hasProtectedExcluded
            if pending > 0 {
                let dirArrowColor: Color = switch node.status {
                case .leftOnly: theme.leftOnlyColor.swiftUIColor
                case .rightOnly: theme.rightOnlyColor.swiftUIColor
                default: theme.modifiedColor.swiftUIColor
                }
                Button {
                    model.prepareSyncForFolder(node)
                } label: {
                    Image(systemName: direction.sfSymbolName)
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(dirArrowColor)
                        .frame(width: 28, height: 24)
                }
                .buttonStyle(.purePlain)
                .help("Preview \(direction.displayName) for \(node.name) (\(pending) files)")
            } else if isOrphanMirrorDir {
                Button {
                    model.prepareSyncForFolder(node)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: iconSize * 0.85, weight: .medium))
                        .foregroundStyle(theme.dangerColor.swiftUIColor)
                        .frame(width: 28, height: 24)
                }
                .buttonStyle(.purePlain)
                .help("Move empty folder \(node.name) to Trash")
            } else {
                Image(systemName: "minus")
                    .font(.system(size: iconSize * 0.8))
                    .foregroundStyle(.tertiary)
                    .help(hasProtectedExcluded
                        ? "Kept — contains excluded items (enable Show Excluded to view)"
                        : "No pending actions in \(direction.displayName) mode")
            }
        } else if let action = SyncEngine.plannedAction(for: node.status, mode: mode) {
            switch action {
            case .copyRight:
                Button { model.copySingleNode(node, toRight: true) } label: {
                    Image(systemName: "arrow.right")
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(theme.leftOnlyColor.swiftUIColor)
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.purePlain)
                .help("Copy Left → Right")
            case .updateRight:
                Button { model.copySingleNode(node, toRight: true) } label: {
                    Image(systemName: "arrow.right")
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(theme.modifiedColor.swiftUIColor)
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.purePlain)
                .help("Overwrite Right with Left")
            case .copyLeft:
                Button { model.copySingleNode(node, toRight: false) } label: {
                    Image(systemName: "arrow.left")
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(theme.rightOnlyColor.swiftUIColor)
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.purePlain)
                .help("Copy Right → Left")
            case .updateLeft:
                Button { model.copySingleNode(node, toRight: false) } label: {
                    Image(systemName: "arrow.left")
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(theme.modifiedColor.swiftUIColor)
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.purePlain)
                .help("Overwrite Left with Right")
            case .trashRight:
                Button { model.trashSingleNode(node, side: .right) } label: {
                    Image(systemName: "trash")
                        .font(.system(size: iconSize * 0.85, weight: .medium))
                        .foregroundStyle(theme.dangerColor.swiftUIColor)
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.purePlain)
                .help(action.rawValue)
            case .trashLeft:
                Button { model.trashSingleNode(node, side: .left) } label: {
                    Image(systemName: "trash")
                        .font(.system(size: iconSize * 0.85, weight: .medium))
                        .foregroundStyle(theme.dangerColor.swiftUIColor)
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.purePlain)
                .help(action.rawValue)
            }
        } else {
            // Skipped in the current sync mode (e.g. Right is newer in Update Right mode)
            Image(systemName: "minus")
                .font(.system(size: iconSize * 0.8))
                .foregroundStyle(.tertiary)
                .help("Skipped in \(direction.displayName) mode")
        }
    }

    @ViewBuilder
    private func rowContextMenu(for node: DiffNode, visibleList: [DiffNode]) -> some View {
        let isBatch = model.selectedNodeIDs.contains(node.id) && model.selectedNodeIDs.count > 1
        let targets = isBatch ? visibleList.filter { model.selectedNodeIDs.contains($0.id) } : [node]

        if isBatch {
            let count = targets.count
            Button("Exclude \(count) Items") {
                let patterns = targets.map { item -> (String, String) in
                    let pat = item.isDirectory ? "\(item.name)/" : item.name
                    return (pat, "Excluded in batch")
                }
                model.addSessionRules(patterns: patterns)
            }
            Divider()
            if targets.contains(where: { $0.left != nil }) {
                Button("Copy \(count) Right") { model.copyNodes(targets, toRight: true) }
                Button("Move \(count) Right…") { model.prepareMoveNodes(targets, toRight: true) }
            }
            if targets.contains(where: { $0.right != nil }) {
                Button("Copy \(count) Left") { model.copyNodes(targets, toRight: false) }
                Button("Move \(count) Left…") { model.prepareMoveNodes(targets, toRight: false) }
            }
            Divider()
            Button("Move \(count) to Trash", role: .destructive) {
                model.trashNodes(targets)
            }
        } else {
            if !node.isDirectory {
                Button("Compare File…") { model.openFileDiff(node) }
                Button("QuickLook") {
                    if let url = node.left?.fullURL ?? node.right?.fullURL {
                        QuickLookCoordinator.shared.togglePreview(for: [url])
                    }
                }
                Divider()
            }
            if node.left != nil {
                Button("Copy Right") { model.copySingleNode(node, toRight: true) }
                Button("Move Right…") { model.prepareMoveNodes([node], toRight: true) }
            }
            if node.right != nil {
                Button("Copy Left") { model.copySingleNode(node, toRight: false) }
                Button("Move Left…") { model.prepareMoveNodes([node], toRight: false) }
            }
            Divider()
            let exactPattern = node.isDirectory ? "\(node.name)/" : node.name
            Button("Exclude \(node.name)") {
                model.addSessionRule(pattern: exactPattern, hint: "Added from row")
            }
            if !node.isDirectory, node.name.contains(".") {
                let extPattern = "*.\((node.name as NSString).pathExtension)"
                Button("Exclude All \(extPattern)") {
                    model.addSessionRule(pattern: extPattern, hint: "File type rule")
                }
            }
            if let url = node.left?.fullURL ?? node.right?.fullURL {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            Divider()
            if node.left != nil && node.right != nil {
                Button("Move Left to Trash", role: .destructive) {
                    model.trashSingleNode(node, side: .left)
                }
                Button("Move Right to Trash", role: .destructive) {
                    model.trashSingleNode(node, side: .right)
                }
            } else if node.left != nil {
                Button("Move to Trash (Left)", role: .destructive) {
                    model.trashSingleNode(node, side: .left)
                }
            } else if node.right != nil {
                Button("Move to Trash (Right)", role: .destructive) {
                    model.trashSingleNode(node, side: .right)
                }
            }
        }
    }

    private func toggleDirectory(_ id: String) {
        if model.collapsedDirectories.contains(id) {
            model.collapsedDirectories.remove(id)
        } else {
            model.collapsedDirectories.insert(id)
        }
    }

    private func activeSelectedIndex(in rows: [DiffNode]) -> Int? {
        if let anchor = lastSelectedNodeID,
           model.selectedNodeIDs.contains(anchor),
           let idx = rows.firstIndex(where: { $0.id == anchor }) {
            return idx
        }
        return rows.firstIndex(where: { model.selectedNodeIDs.contains($0.id) })
    }

    private func selectRow(_ node: DiffNode, proxy: ScrollViewProxy) {
        model.selectedNodeIDs = [node.id]
        lastSelectedNodeID = node.id
        withAnimation(.easeOut(duration: 0.12)) {
            proxy.scrollTo(node.id, anchor: nil)
        }
    }

    private func moveSelection(by delta: Int, in rows: [DiffNode], proxy: ScrollViewProxy) {
        guard !rows.isEmpty else { return }
        let targetIndex: Int
        if let current = activeSelectedIndex(in: rows) {
            targetIndex = min(max(0, current + delta), rows.count - 1)
        } else {
            targetIndex = delta >= 0 ? 0 : rows.count - 1
        }
        selectRow(rows[targetIndex], proxy: proxy)
    }

    private func handleRightArrow(in rows: [DiffNode], proxy: ScrollViewProxy) {
        guard let idx = activeSelectedIndex(in: rows) else { return }
        let node = rows[idx]
        guard node.isDirectory else { return }
        if model.collapsedDirectories.contains(node.id) {
            model.collapsedDirectories.remove(node.id)
        } else if idx + 1 < rows.count && rows[idx + 1].depth > node.depth {
            selectRow(rows[idx + 1], proxy: proxy)
        }
    }

    private func handleLeftArrow(in rows: [DiffNode], proxy: ScrollViewProxy) {
        guard let idx = activeSelectedIndex(in: rows) else { return }
        let node = rows[idx]
        if node.isDirectory && !model.collapsedDirectories.contains(node.id) {
            model.collapsedDirectories.insert(node.id)
        } else if node.depth > 0 {
            // Jump to parent directory
            for prevIdx in stride(from: idx - 1, through: 0, by: -1) {
                if rows[prevIdx].isDirectory && rows[prevIdx].depth == node.depth - 1 {
                    selectRow(rows[prevIdx], proxy: proxy)
                    break
                }
            }
        }
    }

    private func handleReturnKey(in rows: [DiffNode]) {
        guard let idx = activeSelectedIndex(in: rows) else { return }
        let node = rows[idx]
        if node.isDirectory {
            toggleDirectory(node.id)
        } else {
            model.openFileDiff(node)
        }
    }

    private func filenameColor(for status: DiffStatus) -> Color {
        let theme = model.theme
        switch status {
        case .same, .excluded: return theme.sameColor.swiftUIColor
        case .modifiedLeftNewer, .modifiedRightNewer, .modifiedContentOnly: return theme.modifiedColor.swiftUIColor
        case .leftOnly: return theme.leftOnlyColor.swiftUIColor
        case .rightOnly: return theme.rightOnlyColor.swiftUIColor
        }
    }

    private func paneTint(for node: DiffNode, isLeft: Bool) -> Color {
        let theme = model.theme
        guard theme.showSubtleRowTints else { return .clear }
        let opacity = theme.isDarkMode ? 0.13 : 0.09
        switch node.status {
        case .modifiedLeftNewer, .modifiedRightNewer, .modifiedContentOnly:
            return theme.modifiedColor.swiftUIColor.opacity(opacity)
        case .leftOnly where isLeft:
            return theme.leftOnlyColor.swiftUIColor.opacity(opacity)
        case .rightOnly where !isLeft:
            return theme.rightOnlyColor.swiftUIColor.opacity(opacity)
        default:
            return .clear
        }
    }

    private func visibleRows(from nodes: [DiffNode]) -> [DiffNode] {
        var result: [DiffNode] = []
        let query = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isSearching = !query.isEmpty

        func nodeMatchesFilter(_ node: DiffNode) -> Bool {
            switch model.filterTab {
            case .changes: return node.status.isModified || node.status.isOrphan || node.status == .excluded
            case .all: return true
            case .diffs: return node.status.isModified
            case .leftOnly: return node.status == .leftOnly
            case .rightOnly: return node.status == .rightOnly
            case .same: return node.status == .same
            }
        }

        func hasMatchingDescendant(_ node: DiffNode) -> Bool {
            for child in node.children {
                if child.status == .excluded && !model.showExcluded { continue }
                let matchesSelf = nodeMatchesFilter(child) && (!isSearching || child.name.lowercased().contains(query))
                if matchesSelf { return true }
                if child.isDirectory && hasMatchingDescendant(child) { return true }
            }
            return false
        }

        func visit(_ list: [DiffNode]) {
            for node in list {
                if node.status == .excluded && !model.showExcluded { continue }

                let matchesSelf = nodeMatchesFilter(node) && (!isSearching || node.name.lowercased().contains(query))
                let descendantMatches = node.isDirectory && hasMatchingDescendant(node)

                if matchesSelf || descendantMatches {
                    result.append(node)
                }

                // Auto-expand directories while searching so nested matches are never hidden
                if node.isDirectory && (isSearching || !model.collapsedDirectories.contains(node.id)) {
                    visit(node.children)
                }
            }
        }
        visit(nodes)
        return result
    }

    private static func formatDate(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return "Today, " + timeOnlyFormatter.string(from: date)
        } else if Calendar.current.isDateInYesterday(date) {
            return "Yesterday, " + timeOnlyFormatter.string(from: date)
        }
        return shortDateFormatter.string(from: date)
    }

    private static let timeOnlyFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .none
        df.timeStyle = .short
        return df
    }()

    private static let shortDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MMM d, h:mm a"
        return df
    }()
}

// MARK: - Flush 52pt Status Bar

struct StatusBarView: View {
    @Bindable var model: WorkspaceModel
    let result: CompareResult

    var body: some View {
        let theme = model.theme
        HStack(spacing: 14) {
            statusFilterButton(color: theme.modifiedColor.swiftUIColor, label: "\(result.modifiedCount.formatted()) Modified", tab: .diffs)
            statusFilterButton(color: theme.leftOnlyColor.swiftUIColor, label: "\(result.leftOnlyCount.formatted()) Left", tab: .leftOnly)
            statusFilterButton(color: theme.rightOnlyColor.swiftUIColor, label: "\(result.rightOnlyCount.formatted()) Right", tab: .rightOnly)
            Button {
                model.showExcluded.toggle()
            } label: {
                statusItem(color: theme.sameColor.swiftUIColor, label: "\(result.excludedCount.formatted()) Excluded", isActive: model.showExcluded)
            }
            .buttonStyle(.purePlain)

            Spacer()

            if let prog = model.syncProgress {
                let usesRclone = model.selectedSession.map { RcloneEndpoint.isRemotePath($0.leftPath) || RcloneEndpoint.isRemotePath($0.rightPath) } ?? false
                HStack(spacing: 10) {
                    ProgressView(value: Double(prog.completed), total: Double(max(1, prog.total)))
                        .frame(width: 110)
                    Text(usesRclone ? "Syncing via rclone (\(prog.completed)/\(prog.total))…" : "Syncing \(prog.completed) of \(prog.total)…")
                        .font(.system(size: theme.smallFontSize).monospacedDigit())
                    Button("Cancel") { model.cancelActiveOperation() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            } else {
                let method = model.selectedSession?.compareMode == .contentHash ? "SHA-256 Verified" : "Size & Modified Date"
                let transportLabel: String = {
                    guard let s = model.selectedSession else { return "" }
                    if let r = RcloneEndpoint.remoteName(from: s.leftPath) ?? RcloneEndpoint.remoteName(from: s.rightPath) {
                        return " · rclone (\(r))"
                    }
                    if RcloneEndpoint.isCloudStorageGoogleDrivePath(s.leftPath) || RcloneEndpoint.isCloudStorageGoogleDrivePath(s.rightPath) {
                        return " · Google Drive (CloudStorage)"
                    }
                    return ""
                }()
                Text("Compared in \(result.durationMilliseconds) ms · \(method)\(transportLabel)")
                    .font(.system(size: theme.bodyFontSize).monospacedDigit())
                    .foregroundStyle(theme.toolbarMutedFG)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(theme.toolbarColor.swiftUIColor)
    }

    private func statusFilterButton(color: Color, label: String, tab: WorkspaceModel.FilterTab) -> some View {
        let isActive = model.filterTab == tab
        return Button {
            model.filterTab = isActive ? .changes : tab
        } label: {
            statusItem(color: color, label: label, isActive: isActive)
        }
        .buttonStyle(.purePlain)
    }

    private func statusItem(color: Color, label: String, isActive: Bool) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(color)
                .frame(width: 9, height: 9)
            Text(label)
                .font(.system(size: model.theme.bodyFontSize, weight: isActive ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(isActive ? model.theme.toolbarPrimaryFG : model.theme.toolbarMutedFG)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(isActive ? model.theme.toolbarTrackBG : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}
