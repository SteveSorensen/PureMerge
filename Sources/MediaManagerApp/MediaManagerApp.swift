import AppKit
import MediaManagerCore
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let mediaManagerOpenURLs = Notification.Name("MediaManagerOpenURLs")
}

final class MediaManagerAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure foreground GUI activation & keyboard focus even when launched via `swift run`
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        NotificationCenter.default.post(name: .mediaManagerOpenURLs, object: urls)
    }
}

@main
struct MediaManagerApp: App {
    @NSApplicationDelegateAdaptor(MediaManagerAppDelegate.self) private var appDelegate
    @State private var model = WorkspaceModel()

    init() {
        if let url = Bundle.module.url(forResource: "AppIcon", withExtension: "png"),
           let icon = NSImage(contentsOf: url) {
            NSApplication.shared.applicationIconImage = icon
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .frame(minWidth: 980, minHeight: 620)
                .preferredColorScheme(model.theme.isDarkMode ? .dark : .light)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 840)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Refresh Comparison") {
                    model.triggerCompare()
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                Button("Increase Size") {
                    let next = min(18, model.theme.textSize + 1)
                    model.theme.textSize = next
                    model.theme.iconSize = Int(round(Double(next) * 1.85))
                    model.persist()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("Decrease Size") {
                    let next = max(11, model.theme.textSize - 1)
                    model.theme.textSize = next
                    model.theme.iconSize = Int(round(Double(next) * 1.85))
                    model.persist()
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("Actual Size") {
                    model.theme.textSize = 14
                    model.theme.iconSize = 26
                    model.persist()
                }
                .keyboardShortcut("0", modifiers: .command)
            }

            CommandMenu("Modules") {
                Button("Folder Compare") {
                    model.activeSection = .compare
                }
                .keyboardShortcut("1", modifiers: [.command, .option])

                Button("External Drives") {
                    model.activeSection = .externalDrives
                    model.activeFileDiffNode = nil
                }
                .keyboardShortcut("2", modifiers: [.command, .option])

                if model.isCloudEvictAvailable {
                    Button("Cloud Evict") {
                        model.activeSection = .cloudEvict
                        model.activeFileDiffNode = nil
                    }
                    .keyboardShortcut("3", modifiers: [.command, .option])
                }

                if model.mediaMigrationAvailability.isAvailable {
                    Divider()
                    Button("Migration") {
                        model.activeSection = .mediaMigration
                        model.activeFileDiffNode = nil
                    }
                    .keyboardShortcut("4", modifiers: [.command, .option])
                }

                Divider()
                Button("System") {
                    model.activeSection = .systemCare
                    model.activeFileDiffNode = nil
                }
                .keyboardShortcut("5", modifiers: [.command, .option])
            }
        }

        Settings {
            SettingsView(model: model)
        }
    }
}

struct ContentView: View {
    @Bindable var model: WorkspaceModel
    @State private var sidebarWidth: CGFloat = 260
    @State private var hasLoadedSidebarWidth = false
    @State private var isSidebarCollapsed = false
    @State private var isHoveringResizer = false
    @State private var isDraggingResizer = false
    @State private var isWindowDropTargeted = false
    @State private var keyMonitor: Any?

    private static let sidebarWidthKey = "MediaManager.sidebarWidth"

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                if !isSidebarCollapsed {
                    SidebarView(model: model)
                        .frame(width: sidebarWidth)

                    // Invisible wide hit-zone resizer (no visible grip pill, effortless to grab)
                    Rectangle()
                        .fill(isDraggingResizer ? model.theme.accentColor.swiftUIColor.opacity(0.6) : Color.secondary.opacity(0.18))
                        .frame(width: isDraggingResizer ? 2 : 1)
                        .frame(width: 14)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .padding(.horizontal, -6.5)
                        .zIndex(20)
                        .onHover { hovering in
                            isHoveringResizer = hovering
                            if hovering {
                                NSCursor.resizeLeftRight.push()
                            } else if !isDraggingResizer {
                                NSCursor.pop()
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named("mediaManagerWindow"))
                                .onChanged { value in
                                    isDraggingResizer = true
                                    sidebarWidth = min(460, max(160, value.location.x))
                                }
                                .onEnded { _ in
                                    isDraggingResizer = false
                                    UserDefaults.standard.set(Double(sidebarWidth), forKey: Self.sidebarWidthKey)
                                    if !isHoveringResizer {
                                        NSCursor.pop()
                                    }
                                }
                        )
                }

                VStack(spacing: 0) {
                    if model.activeSection == .externalDrives {
                        ExternalDrivesView(model: model, drivesModel: model.externalDrives)
                    } else if model.activeSection == .mediaMigration {
                        MediaMigrationView(model: model, migration: model.mediaMigration)
                    } else if model.activeSection == .cloudEvict {
                        CloudEvictView(model: model, evictModel: model.cloudEvict)
                    } else if model.activeSection == .systemCare {
                        SystemCareView(model: model, care: model.systemCare)
                    } else {
                        ToolbarView(model: model, isSidebarCollapsed: $isSidebarCollapsed)

                        if let fileNode = model.activeFileDiffNode {
                            Divider()
                            FileDiffMergeView(model: model, node: fileNode)
                        } else if let session = model.selectedSession {
                            CompareWorkspaceView(model: model, session: session)
                        } else {
                            Divider()
                            EmptySessionStage(model: model)
                        }
                    }
                }
                .background(model.theme.windowBG)
                .overlay {
                    if isWindowDropTargeted {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(model.theme.accentColor.swiftUIColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                            .background(model.theme.accentColor.swiftUIColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                            .padding(8)
                            .allowsHitTesting(false)
                    }
                }
                .onDrop(of: [UTType.fileURL], isTargeted: $isWindowDropTargeted) { providers in
                    loadDroppedFileURLs(from: providers) { urls in
                        model.handleIncomingURLs(urls)
                    }
                    return true
                }
            }
            .saturation(model.theme.isMonochromeMode ? 0 : 1)

            // Toast notification banner
            if let toast = model.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.primary, in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        .shadow(radius: 8, y: 2)
                        .padding(.bottom, 64)
                }
                .frame(maxWidth: .infinity)
                .transition(.opacity)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .coordinateSpace(name: "mediaManagerWindow")
        .sheet(isPresented: $model.showAIModal) {
            PureAIModalView(model: model) {
                model.showAIModal = false
            }
        }
        .sheet(isPresented: $model.showMissingAPIKeysSheet) {
            MissingAPIKeysSheet(model: model) {
                model.showMissingAPIKeysSheet = false
            }
        }
        .sheet(item: Binding(
            get: { model.pendingSyncPlan.map { SyncPlanSheetWrapper(plan: $0) } },
            set: { if $0 == nil { model.pendingSyncPlan = nil } }
        )) { wrapper in
            SyncPreviewSheet(model: model, plan: wrapper.plan) {
                model.pendingSyncPlan = nil
            } onConfirm: {
                model.executePendingSync()
            }
        }
        .sheet(item: $model.pendingMoveRequest) { request in
            MoveConfirmationSheet(
                theme: model.theme,
                request: request,
                onCancel: { model.pendingMoveRequest = nil },
                onConfirm: { newJFPath in
                    model.executeMove(request, updateJellyfinTo: newJFPath)
                }
            )
        }
        .task {
            model.processCommandLineArguments()
            model.checkMissingAPIKeysOnLaunch()
            // Run fast local startup tasks concurrently; never invoke rclone or probe external/cloud drives at launch
            async let countsTask: Void = model.refreshSidebarCounts()
            async let compareTask: Void = model.runCompare()
            _ = await (countsTask, compareTask)
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaManagerOpenURLs)) { note in
            if let urls = note.object as? [URL] {
                model.handleIncomingURLs(urls)
            }
        }
        .onAppear {
            if !hasLoadedSidebarWidth {
                hasLoadedSidebarWidth = true
                let saved = UserDefaults.standard.double(forKey: Self.sidebarWidthKey)
                if saved >= 160 && saved <= 460 {
                    sidebarWidth = CGFloat(saved)
                } else {
                    sidebarWidth = idealSidebarWidth()
                }
            }
            installSpacebarQuickLookMonitor()
        }
        .onDisappear {
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
                keyMonitor = nil
            }
        }
    }

    private func idealSidebarWidth() -> CGFloat {
        let font = NSFont.systemFont(ofSize: model.theme.bodyFontSize, weight: .medium)
        let maxTextWidth = model.sessions
            .map { ($0.displayTitle as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 140
        // icon + badge + gaps + inner/outer padding
        let computed = maxTextWidth + model.theme.uiIconSize + 96
        return min(360, max(230, ceil(computed)))
    }

    private func installSpacebarQuickLookMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Spacebar (keyCode 49) triggers QuickLook when not typing in a text field
            guard event.keyCode == 49,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                  model.activeFileDiffNode == nil,
                  !model.selectedNodeIDs.isEmpty else {
                return event
            }
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView {
                return event
            }
            model.quickLookSelectedNodes()
            return nil
        }
    }
}

struct MoveConfirmationSheet: View {
    let theme: MediaManagerTheme
    let request: PendingMoveRequest
    let onCancel: () -> Void
    let onConfirm: (String?) -> Void

    @State private var shouldUpdateJellyfin = true
    @State private var jellyfinNewPath: String

    init(
        theme: MediaManagerTheme,
        request: PendingMoveRequest,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping (String?) -> Void
    ) {
        self.theme = theme
        self.request = request
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        self._jellyfinNewPath = State(initialValue: request.suggestedNewJellyfinPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if request.usesRclone {
                    GoogleDriveIcon(size: 18)
                } else {
                    Image(systemName: "arrow.right.doc.on.clipboard")
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                }
                Text("Move Items")
                    .font(.system(size: 16, weight: .semibold))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Source (removed after verified upload)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(request.sourceDisplay)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))

                Text("Destination")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                Text(request.destinationDisplay)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
            }

            // Jellyfin Library Check
            if !request.affectedLibraries.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        "Jellyfin Library Found (\(request.affectedLibraries.map(\.library.name).joined(separator: ", ")))",
                        systemImage: "play.tv"
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.accentColor.swiftUIColor)

                    Text("Moving this folder will break the Jellyfin library unless its path is updated.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

                    Toggle("Update Jellyfin library path & refresh after move", isOn: $shouldUpdateJellyfin)
                        .font(.system(size: 12, weight: .medium))

                    if shouldUpdateJellyfin {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("New Local Path for Jellyfin (Google Drive CloudStorage / Mount)")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            TextField("/Users/.../My Drive/...", text: $jellyfinNewPath)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                        }
                    }
                }
                .padding(12)
                .background(theme.accentColor.swiftUIColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            } else if request.jellyfinChecked {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(.green)
                    Text("Verified: No Jellyfin library currently points to this folder.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Spacer()
                Button(action: onCancel) {
                    Text("Cancel")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
                .keyboardShortcut(.cancelAction)

                Button {
                    let jfPath = (!request.affectedLibraries.isEmpty && shouldUpdateJellyfin) ? jellyfinNewPath : nil
                    onConfirm(jfPath)
                } label: {
                    Text("Move")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(theme.accentColor.swiftUIColor, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.purePlain)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 520)
        .background(theme.windowBG)
    }
}

private struct SyncPlanSheetWrapper: Identifiable {
    let id = UUID()
    let plan: SyncPlan
}

struct EmptySessionStage: View {
    @Bindable var model: WorkspaceModel

    var body: some View {
        VStack(spacing: 16) {
            Text("Start a Folder Comparison")
                .font(.title2.weight(.semibold))
            Text("Choose two local or CloudStorage folders to compare, filter, and sync.")
                .foregroundStyle(.secondary)
            Button("Choose Folders…") {
                guard let left = openFolderPanel(title: "Choose Left Folder"),
                      let right = openFolderPanel(title: "Choose Right Folder") else { return }
                model.createSession(leftURL: left, rightURL: right, saveImmediately: true)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(model.theme.windowBG)
    }
}

struct SyncPreviewSheet: View {
    @Bindable var model: WorkspaceModel
    let plan: SyncPlan
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private enum ActionFilter: String, CaseIterable {
        case all = "All"
        case copy = "Copy"
        case overwrite = "Overwrite"
        case trash = "Trash"
    }

    @State private var activeTab = 0 // 0 = Operations, 1 = Excluded
    @State private var actionFilter: ActionFilter = .all
    @State private var searchText = ""
    @State private var groupByFolder = false
    @State private var collapsedGroups: Set<String> = []

    private var copyCount: Int {
        plan.operations.filter { $0.kind == .copyRight || $0.kind == .copyLeft }.count
    }

    private var overwriteCount: Int {
        plan.operations.filter { $0.kind == .updateRight || $0.kind == .updateLeft }.count
    }

    private var trashCount: Int {
        plan.operations.filter { $0.kind == .trashRight || $0.kind == .trashLeft }.count
    }

    private var filteredOperations: [SyncOperation] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return plan.operations.filter { op in
            let matchesKind: Bool
            switch actionFilter {
            case .all: matchesKind = true
            case .copy: matchesKind = (op.kind == .copyRight || op.kind == .copyLeft)
            case .overwrite: matchesKind = (op.kind == .updateRight || op.kind == .updateLeft)
            case .trash: matchesKind = (op.kind == .trashRight || op.kind == .trashLeft)
            }
            guard matchesKind else { return false }
            if q.isEmpty { return true }
            return op.relativePath.localizedCaseInsensitiveContains(q)
        }
    }

    private var filteredExcluded: [ExcludedPlanItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return plan.excludedItems }
        return plan.excludedItems.filter {
            $0.relativePath.localizedCaseInsensitiveContains(q) ||
            $0.rulePattern.localizedCaseInsensitiveContains(q)
        }
    }

    private var groupedOperations: [(folder: String, ops: [SyncOperation])] {
        var map: [String: [SyncOperation]] = [:]
        for op in filteredOperations {
            let parts = op.relativePath.split(separator: "/", maxSplits: 1)
            let top = parts.count > 1 ? String(parts[0]) : "(Root)"
            map[top, default: []].append(op)
        }
        return map.keys.sorted { a, b in
            if a == "(Root)" { return true }
            if b == "(Root)" { return false }
            return a.localizedStandardCompare(b) == .orderedAscending
        }.map { ($0, map[$0] ?? []) }
    }

    private var directionSubtitle: String? {
        guard let s = model.selectedSession else { return nil }
        let base = "\(s.leftLabel)  \(s.direction.arrowSymbol)  \(s.rightLabel)"
        if let remote = RcloneEndpoint.remoteName(from: s.leftPath) ?? RcloneEndpoint.remoteName(from: s.rightPath) {
            return "\(base)  ·  Transfer via rclone (\(remote))"
        }
        if RcloneEndpoint.isCloudStorageGoogleDrivePath(s.leftPath) || RcloneEndpoint.isCloudStorageGoogleDrivePath(s.rightPath) {
            return "\(base)  ·  Google Drive (CloudStorage)"
        }
        return base
    }

    var body: some View {
        let theme = model.theme

        VStack(alignment: .leading, spacing: 0) {
            // MARK: Header
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(plan.mode.rawValue)
                        .font(.system(size: 16, weight: .semibold))
                    if let s = model.selectedSession {
                        let leftGDrive = model.isGoogleDrivePath(s.leftPath)
                        let rightGDrive = model.isGoogleDrivePath(s.rightPath)
                        HStack(spacing: 5) {
                            if leftGDrive { GoogleDriveIcon(size: 12) }
                            Text(RcloneEndpoint.cleanLabel(s.leftLabel))
                            Text(s.direction.arrowSymbol)
                            if rightGDrive { GoogleDriveIcon(size: 12) }
                            Text(RcloneEndpoint.cleanLabel(s.rightLabel))
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                }

                Spacer()

                // Connected segmented tab switcher
                HStack(spacing: 2) {
                    sheetTabButton("\(plan.operations.count.formatted()) \(plan.operations.count == 1 ? "Operation" : "Operations")", index: 0)
                    sheetTabButton("\(plan.excludedItems.count.formatted()) Excluded", index: 1)
                }
                .padding(3)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                if model.aiConfig.isEnabled && !plan.operations.isEmpty {
                    Button {
                        model.auditPendingSyncPlan()
                    } label: {
                        if model.isRunningAI {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Audit", systemImage: "sparkles")
                                .font(.system(size: 12, weight: .medium))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isRunningAI)
                    .help("Run AI pre-sync risk audit")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            // MARK: Optional AI Safety Audit Callout
            if let audit = model.aiSyncAudit {
                VStack(alignment: .leading, spacing: 4) {
                    Label("AI Safety Audit", systemImage: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                    Text(audit)
                        .font(.system(size: 13))
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.accentColor.swiftUIColor.opacity(0.08))
                Divider()
            }

            // MARK: Interactive Filter + Search + Grouping Bar
            HStack(spacing: 10) {
                if activeTab == 0 && !plan.operations.isEmpty {
                    HStack(spacing: 4) {
                        filterPill(.all, count: plan.operations.count, dotColor: nil)
                        if copyCount > 0 {
                            filterPill(.copy, count: copyCount, dotColor: theme.leftOnlyColor.swiftUIColor)
                        }
                        if overwriteCount > 0 {
                            filterPill(.overwrite, count: overwriteCount, dotColor: theme.modifiedColor.swiftUIColor)
                        }
                        if trashCount > 0 {
                            filterPill(.trash, count: trashCount, dotColor: theme.dangerColor.swiftUIColor)
                        }
                    }
                } else if activeTab == 1 {
                    Text("Protected by active exclusion rules")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                // Compact inline search
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("Filter paths…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .frame(width: 145)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.purePlain)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.22), lineWidth: 1))

                if activeTab == 0 && !plan.operations.isEmpty {
                    Button {
                        groupByFolder.toggle()
                    } label: {
                        Image(systemName: groupByFolder ? "folder.fill" : "list.bullet")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(groupByFolder ? theme.accentColor.swiftUIColor : .secondary)
                            .frame(width: 26, height: 26)
                            .background(
                                groupByFolder ? theme.accentColor.swiftUIColor.opacity(0.12) : theme.windowBG,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(groupByFolder ? theme.accentColor.swiftUIColor.opacity(0.4) : Color.secondary.opacity(0.22), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.purePlain)
                    .help(groupByFolder ? "Switch to Flat List" : "Group by Top-Level Folder")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(theme.subtleBG)

            Divider()

            // MARK: Operations / Excluded Table Body
            if activeTab == 0 {
                if plan.operations.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("Folders are already in sync.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredOperations.isEmpty {
                    VStack(spacing: 6) {
                        Text("No matching operations.")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                        Button("Clear Filters") {
                            actionFilter = .all
                            searchText = ""
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if groupByFolder {
                                ForEach(groupedOperations, id: \.folder) { group in
                                    let isCollapsed = collapsedGroups.contains(group.folder)
                                    Button {
                                        if isCollapsed { collapsedGroups.remove(group.folder) }
                                        else { collapsedGroups.insert(group.folder) }
                                    } label: {
                                        HStack(spacing: 8) {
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
                                            Text("\(group.ops.count.formatted()) \(group.ops.count == 1 ? "file" : "files")")
                                                .font(.system(size: 12).monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(.horizontal, 20)
                                        .padding(.vertical, 8)
                                        .background(theme.subtleBG.opacity(0.7))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.purePlain)
                                    Divider().opacity(0.5)

                                    if !isCollapsed {
                                        ForEach(group.ops) { op in
                                            operationRow(op, indented: true)
                                            Divider().padding(.leading, 40).opacity(0.45)
                                        }
                                    }
                                }
                            } else {
                                ForEach(filteredOperations) { op in
                                    operationRow(op, indented: false)
                                    Divider().padding(.leading, 20).opacity(0.45)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                if filteredExcluded.isEmpty {
                    Text(plan.excludedItems.isEmpty ? "No items excluded by rules." : "No matching excluded items.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(filteredExcluded) { item in
                                HStack(spacing: 10) {
                                    Image(systemName: "eye.slash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 14)
                                    pathLabel(item.relativePath, mutedFilename: true)
                                    Spacer(minLength: 12)
                                    Text(item.rulePattern)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 8)
                                Divider().padding(.leading, 20).opacity(0.45)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            Divider()

            // MARK: Contextual Footer
            HStack(spacing: 12) {
                if trashCount > 0 {
                    HStack(spacing: 6) {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.dangerColor.swiftUIColor)
                        Text("\(trashCount.formatted()) \(trashCount == 1 ? "file" : "files") will move to macOS Trash")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(theme.dangerColor.swiftUIColor)
                    }
                } else {
                    Text("\(plan.operations.count.formatted()) \(plan.operations.count == 1 ? "Operation" : "Operations") · \(plan.excludedItems.count.formatted()) Excluded")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button(action: onCancel) {
                    Text("Cancel")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
                .keyboardShortcut(.cancelAction)

                Button(action: onConfirm) {
                    Text(trashCount > 0 ? "Run Sync & Trash \(trashCount.formatted())" : "Run Sync")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(
                            (plan.operations.isEmpty ? Color.secondary.opacity(0.35) : (trashCount > 0 ? theme.dangerColor.swiftUIColor : theme.accentColor.swiftUIColor)),
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                }
                .buttonStyle(.purePlain)
                .keyboardShortcut(.defaultAction)
                .disabled(plan.operations.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
            .background(theme.windowBG)
        }
        .frame(width: 680, height: 540)
        .background(theme.windowBG)
    }

    @ViewBuilder
    private func operationRow(_ op: SyncOperation, indented: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: iconFor(op.kind))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(colorFor(op.kind))
                .frame(width: 14)

            pathLabel(op.relativePath, mutedFilename: false)

            Spacer(minLength: 14)

            Text(shortLabelFor(op.kind))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(colorFor(op.kind))
        }
        .padding(.leading, indented ? 38 : 20)
        .padding(.trailing, 20)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func pathLabel(_ relativePath: String, mutedFilename: Bool) -> some View {
        let ns = relativePath as NSString
        let dir = ns.deletingLastPathComponent
        let file = ns.lastPathComponent

        HStack(spacing: 0) {
            if !dir.isEmpty {
                Text("\(dir)/")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text(file)
                .font(.system(size: 13, weight: mutedFilename ? .regular : .medium))
                .foregroundStyle(mutedFilename ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder
    private func filterPill(_ filter: ActionFilter, count: Int, dotColor: Color?) -> some View {
        let isSelected = actionFilter == filter
        Button {
            actionFilter = filter
        } label: {
            HStack(spacing: 5) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                }
                Text("\(filter.rawValue) \(count.formatted())")
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium).monospacedDigit())
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                isSelected ? model.theme.windowBG : .clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isSelected ? Color.secondary.opacity(0.28) : .clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.purePlain)
    }

    private func sheetTabButton(_ title: String, index: Int) -> some View {
        Button {
            activeTab = index
        } label: {
            Text(title)
                .font(.system(size: 12, weight: activeTab == index ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(activeTab == index ? .primary : .secondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(activeTab == index ? model.theme.windowBG : .clear, in: RoundedRectangle(cornerRadius: 6))
                .shadow(color: activeTab == index ? Color.black.opacity(0.08) : .clear, radius: 2, y: 1)
        }
        .buttonStyle(.purePlain)
    }

    private func iconFor(_ kind: SyncActionKind) -> String {
        switch kind {
        case .copyRight: return "arrow.right"
        case .copyLeft: return "arrow.left"
        case .updateRight, .updateLeft: return "arrow.triangle.2.circlepath"
        case .trashRight, .trashLeft: return "trash"
        }
    }

    private func shortLabelFor(_ kind: SyncActionKind) -> String {
        switch kind {
        case .copyRight: return "Copy → Right"
        case .copyLeft: return "Copy → Left"
        case .updateRight: return "Overwrite → Right"
        case .updateLeft: return "Overwrite → Left"
        case .trashRight: return "Trash (Right)"
        case .trashLeft: return "Trash (Left)"
        }
    }

    private func colorFor(_ kind: SyncActionKind) -> Color {
        switch kind {
        case .trashRight, .trashLeft: return model.theme.dangerColor.swiftUIColor
        case .updateRight, .updateLeft: return model.theme.modifiedColor.swiftUIColor
        case .copyRight, .copyLeft: return model.theme.leftOnlyColor.swiftUIColor
        }
    }
}

struct MissingAPIKeysSheet: View {
    @Bindable var model: WorkspaceModel
    let onDismiss: () -> Void

    @State private var jellyfinKey: String = ""
    @State private var aiKey: String = ""
    @State private var showJellyfinKey = false
    @State private var showAIKey = false
    @State private var isTesting = false
    @State private var jellyfinTestResult: (ok: Bool, message: String)?
    @State private var aiTestResult: (ok: Bool, message: String)?

    private var needsJellyfin: Bool { model.isJellyfinKeyMissing }
    private var needsAI: Bool { model.isAIKeyMissing }

    private var canSave: Bool {
        !jellyfinKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !aiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let theme = model.theme

        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "key.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.accentColor.swiftUIColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("API Keys Required")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Enter your missing API keys before starting transfers so unattended runs never stall.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                // Jellyfin API Key
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("Jellyfin API Key")
                            .font(.system(size: 12, weight: .semibold))
                        Text(needsJellyfin ? "Missing" : "Saved")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(needsJellyfin ? theme.dangerColor.swiftUIColor : .green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (needsJellyfin ? theme.dangerColor.swiftUIColor : Color.green).opacity(0.14),
                                in: Capsule()
                            )
                        Spacer()
                        Text(model.externalDrives.jellyfinConfig.serverURL)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        Group {
                            if showJellyfinKey {
                                TextField("Paste Jellyfin API key…", text: $jellyfinKey)
                            } else {
                                SecureField("Paste Jellyfin API key…", text: $jellyfinKey)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .onChange(of: jellyfinKey) { _, _ in jellyfinTestResult = nil }

                        Button {
                            showJellyfinKey.toggle()
                        } label: {
                            Image(systemName: showJellyfinKey ? "eye.slash" : "eye")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 24)
                        }
                        .buttonStyle(.purePlain)
                        .help(showJellyfinKey ? "Hide key" : "Show key")
                    }

                    if let res = jellyfinTestResult {
                        Label(res.message, systemImage: res.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(res.ok ? .green : theme.dangerColor.swiftUIColor)
                    } else {
                        Text("Find it in Jellyfin Dashboard → API Keys.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))

                // Gemini / Active AI Provider API Key
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("\(model.aiConfig.provider.rawValue) API Key")
                            .font(.system(size: 12, weight: .semibold))
                        Text(needsAI ? "Missing" : "Saved")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(needsAI ? theme.dangerColor.swiftUIColor : .green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (needsAI ? theme.dangerColor.swiftUIColor : Color.green).opacity(0.14),
                                in: Capsule()
                            )
                        Spacer()
                    }

                    HStack(spacing: 6) {
                        Group {
                            if showAIKey {
                                TextField("Paste \(model.aiConfig.provider.rawValue) API key…", text: $aiKey)
                            } else {
                                SecureField("Paste \(model.aiConfig.provider.rawValue) API key…", text: $aiKey)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .onChange(of: aiKey) { _, _ in aiTestResult = nil }

                        Button {
                            showAIKey.toggle()
                        } label: {
                            Image(systemName: showAIKey ? "eye.slash" : "eye")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 24)
                        }
                        .buttonStyle(.purePlain)
                        .help(showAIKey ? "Hide key" : "Show key")
                    }

                    if let res = aiTestResult {
                        Label(res.message, systemImage: res.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(res.ok ? .green : theme.dangerColor.swiftUIColor)
                    } else {
                        Text("Used for Pure AI metadata lookups and sync audits.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 6) {
                Image(systemName: "lock.doc")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("Saved locally to ~/Library/Application Support/MediaManager/api-keys.json (0600, no Keychain prompts).")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    testBothKeys()
                } label: {
                    HStack(spacing: 6) {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.shield")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(isTesting ? "Testing…" : "Test Keys")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
                .disabled(!canSave || isTesting)

                Spacer()

                Button(action: onDismiss) {
                    Text("Skip for Now")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
                .keyboardShortcut(.cancelAction)

                Button {
                    saveKeys()
                } label: {
                    Text("Save Keys")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.accentForeground)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(
                            canSave ? theme.accentColor.swiftUIColor : Color.secondary.opacity(0.35),
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                }
                .buttonStyle(.purePlain)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave || isTesting)
            }
        }
        .padding(20)
        .frame(width: 500)
        .background(theme.windowBG)
        .onAppear {
            jellyfinKey = JellyfinKeychainStore().loadAPIKey()
            aiKey = KeychainStore().loadAPIKey(for: model.aiConfig.provider)
        }
    }

    private func testBothKeys() {
        let trimmedJF = jellyfinKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAI = aiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let serverURL = model.externalDrives.jellyfinConfig.serverURL
        let aiConfig = model.aiConfig

        // Persist entered keys first so AIService and JellyfinService test against them cleanly.
        do {
            if !trimmedJF.isEmpty {
                try JellyfinKeychainStore().saveAPIKey(trimmedJF)
            }
            if !trimmedAI.isEmpty {
                try KeychainStore().saveAPIKey(trimmedAI, for: aiConfig.provider)
            }
        } catch {
            model.showToast("Failed to save API keys: \(error.localizedDescription)")
            return
        }

        isTesting = true
        jellyfinTestResult = nil
        aiTestResult = nil

        Task {
            defer { isTesting = false }

            async let jfCheck: (Bool, String) = {
                guard !trimmedJF.isEmpty else { return (false, "No Jellyfin API key entered.") }
                do {
                    let folders = try await JellyfinService().fetchVirtualFolders(serverURL: serverURL, apiKey: trimmedJF)
                    return (true, "Connected · \(folders.count) \(folders.count == 1 ? "library" : "libraries") accessible")
                } catch {
                    return (false, error.localizedDescription)
                }
            }()

            async let aiCheck: (Bool, String) = {
                guard !trimmedAI.isEmpty else { return (false, "No \(aiConfig.provider.rawValue) API key entered.") }
                do {
                    let models = try await AIService().fetchAvailableModels(config: aiConfig)
                    return (true, "Connected · \(models.count) models available")
                } catch {
                    return (false, error.localizedDescription)
                }
            }()

            let (jfRes, aiRes) = await (jfCheck, aiCheck)
            jellyfinTestResult = jfRes
            aiTestResult = aiRes
        }
    }

    private func saveKeys() {
        let trimmedJF = jellyfinKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAI = aiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if !trimmedJF.isEmpty {
                try JellyfinKeychainStore().saveAPIKey(trimmedJF)
            }
            if !trimmedAI.isEmpty {
                try KeychainStore().saveAPIKey(trimmedAI, for: model.aiConfig.provider)
            }
            model.showToast("API keys saved to api-keys.json")
            onDismiss()
        } catch {
            model.showToast("Failed to save API keys: \(error.localizedDescription)")
        }
    }
}
