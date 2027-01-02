import AppKit
import MediaManagerCore
import SwiftUI

struct SidebarView: View {
    @Bindable var model: WorkspaceModel
    @State private var renameLeftDraft = ""
    @State private var renameRightDraft = ""
    @FocusState private var focusedRenameField: RenameField?

    private enum RenameField: Hashable {
        case left(UUID), right(UUID)
    }

    var body: some View {
        let theme = model.theme
        let bg = theme.sidebarColor.swiftUIColor
        let fg = theme.sidebarPrimaryFG
        let muted = theme.sidebarMutedFG

        VStack(alignment: .leading, spacing: 0) {
            // Space for macOS traffic lights
            Spacer().frame(height: 52)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // External Drives & Conditional Modules
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Modules")
                            .font(.system(size: theme.xsFontSize, weight: .semibold))
                            .foregroundStyle(muted)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 4)

                        externalDrivesRow

                        if model.isCloudEvictAvailable {
                            cloudEvictRow
                        }

                        if model.mediaMigrationAvailability.isAvailable {
                            mediaMigrationRow
                        }

                        systemCareRow
                    }

                    if !model.savedSessions.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Saved Sessions")
                                .font(.system(size: theme.xsFontSize, weight: .semibold))
                                .foregroundStyle(muted)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 4)

                            ForEach(model.savedSessions) { session in
                                sessionRow(session, isRecent: false)
                            }
                        }
                    }

                    if !model.recentSessions.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Recent")
                                .font(.system(size: theme.xsFontSize, weight: .semibold))
                                .foregroundStyle(muted)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 4)

                            ForEach(model.recentSessions) { session in
                                sessionRow(session, isRecent: true)
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 12)
            }

            Divider().overlay(fg.opacity(0.13))

            // 52pt flush footer matching the status bar
            HStack {
                Button {
                    pickFoldersForNewSession()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: theme.uiIconSize * 0.85, weight: .semibold))
                        Text("Session")
                            .font(.system(size: theme.smallFontSize, weight: .medium))
                    }
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .background(fg.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(fg.opacity(0.13), lineWidth: 1))
                    .foregroundStyle(fg)
                }
                .buttonStyle(.purePlain)
            }
            .padding(.horizontal, 10)
            .frame(height: 52)
        }
        .background(bg)
    }

    @ViewBuilder
    private var externalDrivesRow: some View {
        let theme = model.theme
        let isSelected = model.activeSection == .externalDrives
        let mounted = model.externalDrives.mountedRegisteredCount
        let total = model.externalDrives.registeredDrives.count

        HStack(spacing: 6) {
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.system(size: theme.uiIconSize * 0.85, weight: .semibold))
                .foregroundStyle(theme.sidebarAccentIcon)
                .frame(width: theme.uiIconSize)

            if total > 0 {
                Text("\(mounted)/\(total)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(mounted > 0 ? Color.green.opacity(0.22) : theme.sidebarPrimaryFG.opacity(0.14), in: Capsule())
                    .foregroundStyle(mounted > 0 ? Color.green : theme.sidebarMutedFG)
            }

            Text("Drives")
                .font(.system(size: theme.bodyFontSize, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(theme.sidebarPrimaryFG)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? theme.sidebarSelectedBG : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? theme.sidebarSelectedBorder : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            model.activeSection = .externalDrives
            model.activeFileDiffNode = nil
        }
    }

    @ViewBuilder
    private var cloudEvictRow: some View {
        let theme = model.theme
        let isSelected = model.activeSection == .cloudEvict
        let candidateCount = model.cloudEvict.scanResult?.candidates.count ?? 0

        HStack(spacing: 6) {
            Image(systemName: "icloud.and.arrow.up")
                .font(.system(size: theme.uiIconSize * 0.85, weight: .semibold))
                .foregroundStyle(theme.sidebarAccentIcon)
                .frame(width: theme.uiIconSize)

            if candidateCount > 0 {
                Text("\(candidateCount)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(theme.sidebarPrimaryFG.opacity(0.14), in: Capsule())
                    .foregroundStyle(theme.sidebarPrimaryFG)
            }

            Text("Cloud Evict")
                .font(.system(size: theme.bodyFontSize, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(theme.sidebarPrimaryFG)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? theme.sidebarSelectedBG : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? theme.sidebarSelectedBorder : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            model.activeSection = .cloudEvict
            model.activeFileDiffNode = nil
        }
    }

    @ViewBuilder
    private var mediaMigrationRow: some View {
        let theme = model.theme
        let isSelected = model.activeSection == .mediaMigration
        let pending = model.mediaMigration.pendingCount
        let isRunning = model.mediaMigration.isRunning

        HStack(spacing: 6) {
            Image(systemName: "film.stack")
                .font(.system(size: theme.uiIconSize * 0.85, weight: .semibold))
                .foregroundStyle(isRunning ? Color.green : theme.sidebarAccentIcon)
                .frame(width: theme.uiIconSize)

            if pending > 0 {
                Text("\(pending)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(isRunning ? Color.green.opacity(0.22) : theme.sidebarPrimaryFG.opacity(0.14), in: Capsule())
                    .foregroundStyle(isRunning ? Color.green : theme.sidebarPrimaryFG)
            }

            Text("Migration")
                .font(.system(size: theme.bodyFontSize, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(theme.sidebarPrimaryFG)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? theme.sidebarSelectedBG : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? theme.sidebarSelectedBorder : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            model.activeSection = .mediaMigration
            model.activeFileDiffNode = nil
        }
    }

    @ViewBuilder
    private var systemCareRow: some View {
        let theme = model.theme
        let isSelected = model.activeSection == .systemCare
        let reclaimable = model.systemCare.totalReclaimableBytes

        HStack(spacing: 6) {
            Image(systemName: "wrench.and.screwdriver")
                .font(.system(size: theme.uiIconSize * 0.85, weight: .semibold))
                .foregroundStyle(theme.sidebarAccentIcon)
                .frame(width: theme.uiIconSize)

            if reclaimable > 0 {
                Text(ByteCountFormatter.string(fromByteCount: reclaimable, countStyle: .file))
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(theme.sidebarPrimaryFG.opacity(0.14), in: Capsule())
                    .foregroundStyle(theme.sidebarPrimaryFG)
            }

            Text("System")
                .font(.system(size: theme.bodyFontSize, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(theme.sidebarPrimaryFG)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? theme.sidebarSelectedBG : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? theme.sidebarSelectedBorder : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            model.activeSection = .systemCare
            model.activeFileDiffNode = nil
        }
    }

    @ViewBuilder
    private func sessionRow(_ session: CompareSession, isRecent: Bool) -> some View {
        let theme = model.theme
        let isSelected = model.activeSection == .compare && model.selectedSessionID == session.id
        let isOffline = model.isSessionOffline(session)
        let isRenaming = model.renamingSessionID == session.id

        HStack(spacing: 6) {
            if isOffline {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: theme.uiIconSize * 0.88, weight: .semibold))
                    .foregroundStyle(theme.sidebarOfflineColor)
                    .frame(width: theme.uiIconSize)
            } else {
                let iconName = isRecent ? "clock" : session.direction.sfSymbolName
                Image(systemName: iconName)
                    .font(.system(size: theme.uiIconSize * 0.85, weight: .semibold))
                    .foregroundStyle(theme.sidebarAccentIcon)
                    .frame(width: theme.uiIconSize)
            }

            if !isOffline, let count = model.sessionDiffCounts[session.id] {
                Text(count == 0 ? "✓" : "\(count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(badgeBackground(count: count, isSelected: isSelected), in: Capsule())
                    .foregroundStyle(badgeForeground(count: count, isSelected: isSelected))
            }

            if isRenaming {
                HStack(spacing: 4) {
                    TextField("Left", text: $renameLeftDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: theme.smallFontSize, weight: .medium))
                        .padding(.horizontal, 5)
                        .frame(height: 24)
                        .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 5))
                        .foregroundStyle(.primary)
                        .focused($focusedRenameField, equals: .left(session.id))
                        .onSubmit { commitRename(session.id) }
                        .onExitCommand { cancelRename() }

                    Text(session.direction.arrowSymbol)
                        .font(.system(size: theme.smallFontSize, weight: .medium))
                        .foregroundStyle(theme.sidebarMutedFG)

                    TextField("Right", text: $renameRightDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: theme.smallFontSize, weight: .medium))
                        .padding(.horizontal, 5)
                        .frame(height: 24)
                        .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 5))
                        .foregroundStyle(.primary)
                        .focused($focusedRenameField, equals: .right(session.id))
                        .onSubmit { commitRename(session.id) }
                        .onExitCommand { cancelRename() }

                    Button { commitRename(session.id) } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(theme.sidebarPrimaryFG)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.purePlain)
                    .help("Save Name")

                    Button { cancelRename() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(theme.sidebarMutedFG)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.purePlain)
                    .help("Cancel Rename (Esc)")
                }
            } else {
                let leftIsGDrive = model.isGoogleDrivePath(session.leftPath)
                let rightIsGDrive = model.isGoogleDrivePath(session.rightPath)
                let leftIsOtherRclone = !leftIsGDrive && RcloneEndpoint.isRemotePath(session.leftPath)
                let rightIsOtherRclone = !rightIsGDrive && RcloneEndpoint.isRemotePath(session.rightPath)

                HStack(spacing: 5) {
                    if leftIsGDrive {
                        GoogleDriveIcon(size: 13)
                    } else if leftIsOtherRclone {
                        Image(systemName: "icloud.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.sidebarAccentIcon)
                    }
                    Text(RcloneEndpoint.cleanLabel(session.leftLabel))

                    if !session.rightLabel.isEmpty {
                        Text(session.direction.arrowSymbol)
                            .opacity(0.72)
                        if rightIsGDrive {
                            GoogleDriveIcon(size: 13)
                        } else if rightIsOtherRclone {
                            Image(systemName: "icloud.fill")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(theme.sidebarAccentIcon)
                        }
                        Text(RcloneEndpoint.cleanLabel(session.rightLabel))
                    }
                }
                .font(.system(size: theme.bodyFontSize, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(isOffline ? theme.sidebarOfflineColor : theme.sidebarPrimaryFG)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? theme.sidebarSelectedBG : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? theme.sidebarSelectedBorder : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isRenaming else { return }
            model.selectSession(session.id)
        }
        .contextMenu {
            Button("Rename…") {
                renameLeftDraft = session.leftLabel
                renameRightDraft = session.rightLabel
                model.renamingSessionID = session.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    focusedRenameField = .left(session.id)
                }
            }

            if !isOffline {
                Button("Compare Now") {
                    model.selectSession(session.id)
                }

                Divider()

                Menu("Sync Mode") {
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
                }

                Divider()

                Button("Run \(session.direction.displayName)…") {
                    model.prepareSync(BulkSyncMode(direction: session.direction), forSessionID: session.id)
                }
            }

            Divider()

            if isRecent && !isOffline {
                Button("Save Session") {
                    model.updateSession(session.id) { $0.isSaved = true }
                }
            } else if !isRecent {
                Button("Duplicate") {
                    model.duplicateSession(session.id)
                }
            }

            Divider()

            Button("Delete", role: .destructive) {
                model.deleteSession(session.id)
            }
        }
    }

    private func badgeBackground(count: Int, isSelected: Bool) -> Color {
        if count == 0 { return Color.green.opacity(0.22) }
        if isSelected {
            return model.theme.isMonochromeSidebar ? model.theme.sidebarPrimaryFG : model.theme.accentColor.swiftUIColor
        }
        return model.theme.sidebarPrimaryFG.opacity(0.16)
    }

    private func badgeForeground(count: Int, isSelected: Bool) -> Color {
        if count == 0 { return Color(red: 0.29, green: 0.87, blue: 0.5) }
        if isSelected {
            return model.theme.isMonochromeSidebar ? model.theme.sidebarColor.swiftUIColor : model.theme.accentForeground
        }
        return model.theme.sidebarPrimaryFG
    }

    private func commitRename(_ id: UUID) {
        let l = renameLeftDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = renameRightDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !l.isEmpty {
            model.updateSession(id) { s in
                s.leftLabel = l
                if !r.isEmpty { s.rightLabel = r }
            }
        }
        focusedRenameField = nil
        model.renamingSessionID = nil
    }

    private func cancelRename() {
        focusedRenameField = nil
        model.renamingSessionID = nil
    }

    private func pickFoldersForNewSession() {
        guard let left = openFolderPanel(title: "Choose Left Folder"),
              let right = openFolderPanel(title: "Choose Right Folder") else { return }
        model.createSession(leftURL: left, rightURL: right, saveImmediately: true)
    }
}

@MainActor
func openFolderPanel(title: String) -> URL? {
    let panel = NSOpenPanel()
    panel.title = title
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    return panel.runModal() == .OK ? panel.url : nil
}
