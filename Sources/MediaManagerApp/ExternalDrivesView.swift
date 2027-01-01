import AppKit
import MediaManagerCore
import SwiftUI

struct ExternalDrivesView: View {
    @Bindable var model: WorkspaceModel
    @Bindable var drivesModel: ExternalDrivesModel

    @State private var editingDrive: RegisteredDrive?
    @State private var inspectingDriveID: UUID?
    @State private var showJellyfinPopover = false
    @State private var isPresentingNewDrive = false
    @State private var editingProfile: DriveSyncProfile?
    @State private var isPresentingNewProfile = false
    @State private var expandedLogProfileIDs: Set<UUID> = []
    @State private var confirmForceUnmountAlert: BusyVolumeAlert?

    var body: some View {
        let theme = model.theme

        VStack(spacing: 0) {
            // Top Summary Bar with Quick-Action Buttons
            summaryBar
            Divider()

            // Non-blocking Active Sync Progress Banner
            if let progress = drivesModel.activeSyncProgress {
                activeSyncBanner(progress)
                Divider()
            }

            // Status / feedback banner
            if let msg = drivesModel.statusMessage {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                    Text(msg)
                        .font(.system(size: theme.smallFontSize))
                        .lineLimit(2)
                    Spacer()
                    Button {
                        drivesModel.statusMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.purePlain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(theme.subtleBG)
                Divider()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    registeredDrivesSection
                    if !drivesModel.unregisteredExternalVolumes.isEmpty {
                        detectedVolumesSection
                    }
                    syncProfilesSection
                    if drivesModel.shouldShowJellyfinSection {
                        jellyfinSection
                    }
                }
                .padding(20)
            }
            .background(theme.windowBG)
        }
        .task {
            drivesModel.startMonitoringIfNeeded()
            await drivesModel.refreshDrives()
        }
        .sheet(isPresented: $isPresentingNewDrive) {
            DriveEditorSheet(
                title: "Register External Drive",
                initialDrive: RegisteredDrive(label: "", volumeUUID: "", filesystemType: "apfs", role: .primary),
                discoveredVolumes: drivesModel.discoveredVolumes
            ) { saved in
                drivesModel.registerDrive(saved)
                isPresentingNewDrive = false
            } onCancel: {
                isPresentingNewDrive = false
            }
        }
        .sheet(item: $editingDrive) { drive in
            DriveEditorSheet(
                title: "Edit Registered Drive",
                initialDrive: drive,
                discoveredVolumes: drivesModel.discoveredVolumes
            ) { saved in
                drivesModel.registerDrive(saved)
                editingDrive = nil
            } onCancel: {
                editingDrive = nil
            }
        }
        .sheet(isPresented: $isPresentingNewProfile) {
            if let first = drivesModel.registeredDrives.first {
                let second = drivesModel.registeredDrives.dropFirst().first ?? first
                ProfileEditorSheet(
                    title: "New Backup Sync Profile",
                    initialProfile: DriveSyncProfile(
                        name: "Mirror Backup",
                        primaryDriveID: first.id,
                        secondaryDriveID: second.id
                    ),
                    drives: drivesModel.registeredDrives,
                    showJellyfinOptions: drivesModel.shouldShowJellyfinSection
                ) { saved in
                    drivesModel.saveProfile(saved)
                    isPresentingNewProfile = false
                } onCancel: {
                    isPresentingNewProfile = false
                }
            }
        }
        .sheet(item: $editingProfile) { profile in
            ProfileEditorSheet(
                title: "Edit Sync Profile",
                initialProfile: profile,
                drives: drivesModel.registeredDrives,
                showJellyfinOptions: drivesModel.shouldShowJellyfinSection
            ) { saved in
                drivesModel.saveProfile(saved)
                editingProfile = nil
            } onCancel: {
                editingProfile = nil
            }
        }
        .sheet(item: $drivesModel.busyAlert) { alert in
            BusyVolumeBlockerSheet(
                alert: alert,
                onRetry: {
                    drivesModel.busyAlert = nil
                    drivesModel.unmountDrive(alert.drive, force: false)
                },
                onStopJellyfinAndRetry: {
                    drivesModel.busyAlert = nil
                    drivesModel.stopJellyfinAndRetryUnmount(for: alert.drive)
                },
                onRevealInFinder: {
                    NSWorkspace.shared.open(URL(fileURLWithPath: alert.mountPoint))
                },
                onRequestForceUnmount: {
                    drivesModel.busyAlert = nil
                    confirmForceUnmountAlert = alert
                },
                onDismiss: {
                    drivesModel.busyAlert = nil
                }
            )
        }
        .sheet(item: $drivesModel.pendingMassDelete) { confirmation in
            MassDeleteConfirmationSheet(
                confirmation: confirmation,
                onCancel: {
                    drivesModel.pendingMassDelete = nil
                },
                onProceed: {
                    let profile = confirmation.profile
                    drivesModel.pendingMassDelete = nil
                    drivesModel.runProfile(profile, dryRun: false, allowMassDelete: true)
                }
            )
        }
        .sheet(item: Binding(
            get: { drivesModel.pendingDryRunPreview.map { DriveDryRunSheetWrapper(prepared: $0) } },
            set: { if $0 == nil { drivesModel.pendingDryRunPreview = nil } }
        )) { wrapper in
            DriveDryRunPreviewSheet(
                theme: model.theme,
                drivesModel: drivesModel,
                prepared: wrapper.prepared,
                onClose: {
                    drivesModel.pendingDryRunPreview = nil
                },
                onRunSyncNow: {
                    let profile = drivesModel.syncProfiles.first { $0.id == wrapper.prepared.profile.id } ?? wrapper.prepared.profile
                    drivesModel.pendingDryRunPreview = nil
                    drivesModel.runProfile(profile, dryRun: false, allowMassDelete: false)
                }
            )
        }
        .alert(
            "Force Unmount \(confirmForceUnmountAlert?.drive.label ?? "Drive")?",
            isPresented: Binding(
                get: { confirmForceUnmountAlert != nil },
                set: { if !$0 { confirmForceUnmountAlert = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) {
                confirmForceUnmountAlert = nil
            }
            Button("Force Unmount", role: .destructive) {
                if let alert = confirmForceUnmountAlert {
                    drivesModel.unmountDrive(alert.drive, force: true)
                }
                confirmForceUnmountAlert = nil
            }
        } message: {
            Text("Forcing an unmount while processes still hold open files can cause data loss or corruption. Only proceed if you cannot quit the blocking app.")
        }
    }

    // MARK: - Top Summary Bar

    private var summaryBar: some View {
        let theme = model.theme
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("External Drives & Backup")
                    .font(.system(size: theme.bodyFontSize + 1, weight: .semibold))
                Text("\(drivesModel.mountedRegisteredCount) of \(drivesModel.registeredDrives.count) registered drives mounted")
                    .font(.system(size: theme.xsFontSize))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                drivesModel.unmountAllRegistered()
            } label: {
                Image(systemName: "eject")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 32, height: 32)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.18), lineWidth: 1))
            }
            .buttonStyle(.purePlain)
            .help("Unmount all mounted drives")

            Button {
                Task { await drivesModel.refreshDrives() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 32, height: 32)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.18), lineWidth: 1))
            }
            .buttonStyle(.purePlain)
            .disabled(drivesModel.isRefreshing)
            .help("Rescan connected external drives")
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(theme.windowBG)
    }

    // MARK: - Active Sync Progress Banner

    private func activeSyncBanner(_ progress: DriveSyncProgress) -> some View {
        let theme = model.theme
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text(progress.phase)
                    .font(.system(size: theme.smallFontSize, weight: .semibold))
                Spacer()
                if progress.totalFiles > 0 {
                    Text("\(progress.completedFiles) / \(progress.totalFiles) files · \(formatRate(progress.bytesPerSecond))")
                        .font(.system(size: theme.xsFontSize).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Button("Cancel") {
                    drivesModel.cancelActiveSync()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if progress.totalFiles > 0 {
                ProgressView(value: Double(progress.completedFiles), total: Double(max(1, progress.totalFiles)))
                    .tint(theme.accentColor.swiftUIColor)
            }

            if !progress.currentPath.isEmpty {
                Text(progress.currentPath)
                    .font(.system(size: theme.xsFontSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(theme.accentColor.swiftUIColor.opacity(0.08))
    }

    // MARK: - Registered Drives

    private var registeredDrivesSection: some View {
        let theme = model.theme
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Registered Drives")
                    .font(.system(size: theme.bodyFontSize, weight: .semibold))
                Spacer()
                if !drivesModel.unregisteredExternalVolumes.isEmpty {
                    Button {
                        isPresentingNewDrive = true
                    } label: {
                        Label("Register Drive", systemImage: "plus")
                            .font(.system(size: theme.smallFontSize, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Register a detected external drive by its persistent Volume UUID")
                }
            }

            if drivesModel.liveStates.isEmpty {
                VStack(spacing: 8) {
                    Text("No external drives registered yet.")
                        .font(.system(size: theme.bodyFontSize, weight: .medium))
                    Text("Register your Primary and Secondary drives by persistent Volume UUID so Media Manager can mount, mirror, and unmount them safely.")
                        .font(.system(size: theme.smallFontSize))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 10))
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(drivesModel.liveStates) { state in
                        driveCard(state)
                    }
                }
            }
        }
    }

    private func driveCard(_ state: DriveLiveState) -> some View {
        let theme = model.theme
        let drive = state.drive

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .fill(statusColor(state.status))
                    .frame(width: 10, height: 10)
                    .padding(.top, 5)

                VStack(alignment: .leading, spacing: 2) {
                    Text(drive.label)
                        .font(.system(size: theme.bodyFontSize, weight: .semibold))

                    HStack(spacing: 6) {
                        Text(state.status.rawValue)
                            .font(.system(size: theme.xsFontSize, weight: .medium))
                            .foregroundStyle(statusColor(state.status))
                        if drive.role != .unassigned {
                            Text("· \(drive.role.rawValue)")
                                .font(.system(size: theme.xsFontSize))
                                .foregroundStyle(.secondary)
                        }
                        if drive.isJellyfinMediaDrive {
                            Text("· Jellyfin")
                                .font(.system(size: theme.xsFontSize, weight: .medium))
                                .foregroundStyle(theme.accentColor.swiftUIColor)
                        }
                        if state.volume?.isMounted != true, let lastSeen = drive.lastSeenAt {
                            Text("· Last seen \(lastSeen.formatted(date: .abbreviated, time: .shortened))")
                                .font(.system(size: theme.xsFontSize))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                // Top-right 3-dot trigger opening Pure Tasks-style Drive Inspector Popover
                Button {
                    inspectingDriveID = (inspectingDriveID == drive.id) ? nil : drive.id
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(
                            inspectingDriveID == drive.id ? Color.secondary.opacity(0.14) : .clear,
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.purePlain)
                .help("Drive controls, settings, auto-mount, and UUID")
                .popover(
                    isPresented: Binding(
                        get: { inspectingDriveID == drive.id },
                        set: { if !$0 { inspectingDriveID = nil } }
                    ),
                    arrowEdge: .bottom
                ) {
                    DriveInspectorPopover(
                        theme: theme,
                        drivesModel: drivesModel,
                        state: state,
                        onClose: {
                            inspectingDriveID = nil
                        }
                    )
                    .presentationBackground(theme.windowBG)
                }
            }

            // Capacity bar when mounted
            if let vol = state.volume,
               vol.isMounted,
               let total = vol.totalCapacityBytes,
               total > 0,
               let used = vol.usedCapacityBytes,
               let free = vol.availableCapacityBytes {
                let ratio = min(1.0, max(0.0, Double(used) / Double(total)))
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: ratio)
                        .tint(ratio > 0.9 ? .red : theme.accentColor.swiftUIColor)
                    HStack {
                        Text("\(formatBytes(used)) used of \(formatBytes(total))")
                        Spacer()
                        Text("\(formatBytes(free)) free")
                    }
                    .font(.system(size: theme.xsFontSize).monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        )
    }

    // MARK: - Detected Unregistered Volumes

    private var detectedVolumesSection: some View {
        let theme = model.theme
        return VStack(alignment: .leading, spacing: 8) {
            Text("Detected Unregistered Volumes")
                .font(.system(size: theme.smallFontSize, weight: .semibold))
                .foregroundStyle(.secondary)

            LazyVStack(spacing: 6) {
                ForEach(drivesModel.unregisteredExternalVolumes) { vol in
                    HStack(spacing: 10) {
                        Image(systemName: vol.isExternal ? "externaldrive" : "internaldrive")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(vol.volumeName)
                                .font(.system(size: theme.smallFontSize, weight: .medium))
                            Text("\(vol.filesystemType.uppercased()) · \(vol.isMounted ? (vol.mountPoint ?? "Mounted") : "Unmounted") · \(vol.volumeUUID)")
                                .font(.system(size: theme.xsFontSize, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Register") {
                            let newDrive = RegisteredDrive(
                                label: vol.volumeName,
                                volumeUUID: vol.volumeUUID,
                                filesystemType: vol.filesystemType,
                                role: .unassigned,
                                lastSeenAt: Date()
                            )
                            editingDrive = newDrive
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(theme.subtleBG.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    // MARK: - Sync Profiles

    private var syncProfilesSection: some View {
        let theme = model.theme
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Backup Profiles")
                    .font(.system(size: theme.bodyFontSize, weight: .semibold))
                Spacer()
                Button {
                    isPresentingNewProfile = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 28, height: 28)
                        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.18), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
                .disabled(drivesModel.registeredDrives.isEmpty)
                .help("Create a new backup profile")
            }

            if drivesModel.syncProfiles.isEmpty {
                Text("Create a Sync Profile linking a Primary drive to a Secondary drive to enable one-click mirrored backups with sentinel & mass-delete protection.")
                    .font(.system(size: theme.smallFontSize))
                    .foregroundStyle(.secondary)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 10))
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(drivesModel.syncProfiles) { profile in
                        profileCard(profile)
                    }
                }
            }
        }
    }

    private func profileCard(_ profile: DriveSyncProfile) -> some View {
        let theme = model.theme
        let primaryLabel = drivesModel.registeredDrives.first { $0.id == profile.primaryDriveID }?.label ?? "Missing Primary"
        let secondaryLabel = drivesModel.registeredDrives.first { $0.id == profile.secondaryDriveID }?.label ?? "Missing Secondary"
        let logs = drivesModel.logs(for: profile.id)
        let isExpanded = expandedLogProfileIDs.contains(profile.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(profile.name)
                            .font(.system(size: theme.bodyFontSize, weight: .semibold))
                        Text(profile.direction.shortLabel)
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(theme.accentColor.swiftUIColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(theme.accentColor.swiftUIColor)
                    }
                    Text("\(primaryLabel)\(profile.primarySubpath.isEmpty ? "" : "/\(profile.primarySubpath)") → \(secondaryLabel)\(profile.secondarySubpath.isEmpty ? "" : "/\(profile.secondarySubpath)")")
                        .font(.system(size: theme.xsFontSize))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        drivesModel.runProfile(profile, dryRun: true)
                    } label: {
                        Text("Dry Run")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                    }
                    .buttonStyle(.purePlain)
                    .disabled(drivesModel.activeSyncProfileID != nil)
                    .help("Preview planned additions, updates, and deletions without modifying either drive")

                    Button {
                        drivesModel.runProfile(profile, dryRun: false)
                    } label: {
                        Text("Sync Now")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(theme.accentColor.swiftUIColor, in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.purePlain)
                    .disabled(drivesModel.activeSyncProfileID != nil)
                    .help("Mount required drives, verify safety checks, and run this backup profile")

                    Menu {
                        Button("Mount Pair") { drivesModel.mountPair(for: profile) }
                        Button("Unmount Pair") { drivesModel.unmountPair(for: profile) }
                        Divider()
                        Button("Edit Profile…") { editingProfile = profile }
                        Button("Delete Profile", role: .destructive) { drivesModel.deleteProfile(profile.id) }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Profile options (Mount Pair, Unmount Pair, Edit, Delete)")
                }
            }

            // Expandable Run Log Viewer
            if !logs.isEmpty {
                Divider()
                Button {
                    if isExpanded {
                        expandedLogProfileIDs.remove(profile.id)
                    } else {
                        expandedLogProfileIDs.insert(profile.id)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Run History (\(logs.count))")
                            .font(.system(size: theme.xsFontSize, weight: .medium))
                        if let latest = logs.first {
                            Text("· Latest: \(latest.outcome.rawValue) (\(latest.timestamp.formatted(date: .abbreviated, time: .shortened)))")
                                .font(.system(size: theme.xsFontSize))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.purePlain)

                if isExpanded {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(logs.prefix(8)) { log in
                            HStack(alignment: .top, spacing: 8) {
                                Text(log.isDryRun ? "Dry Run" : log.outcome.rawValue)
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(outcomeColor(log.outcome).opacity(0.16), in: Capsule())
                                    .foregroundStyle(outcomeColor(log.outcome))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(log.summaryMessage)
                                        .font(.system(size: theme.xsFontSize))
                                    Text("\(log.timestamp.formatted(date: .abbreviated, time: .shortened)) · \(String(format: "%.1fs", log.durationSeconds)) · \(formatBytes(log.bytesTransferred))")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(8)
                            .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        )
    }

    // MARK: - Contextual Jellyfin Section

    private var jellyfinSection: some View {
        let theme = model.theme
        let status = drivesModel.jellyfinStatus
        let isOnline = status?.isOnline == true
        let linked = drivesModel.linkedJellyfinDriveState

        return VStack(alignment: .leading, spacing: 10) {
            Text("Jellyfin Media Server")
                .font(.system(size: theme.bodyFontSize, weight: .semibold))

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(isOnline ? Color.green : Color.secondary)
                        .frame(width: 9, height: 9)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(status?.serverName ?? "Local Jellyfin")
                            .font(.system(size: theme.bodyFontSize, weight: .semibold))
                        HStack(spacing: 6) {
                            Text(isOnline ? "Online\(status?.version.map { " · v\($0)" } ?? "")" : "Offline")
                                .font(.system(size: theme.xsFontSize, weight: .medium))
                                .foregroundStyle(isOnline ? .green : .secondary)
                            if let linked {
                                Text("· Linked to \(linked.drive.label)")
                                    .font(.system(size: theme.xsFontSize))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Spacer()

                    if drivesModel.isJellyfinBusy {
                        ProgressView().controlSize(.small)
                    }

                    Button {
                        showJellyfinPopover.toggle()
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(
                                showJellyfinPopover ? Color.secondary.opacity(0.14) : .clear,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.purePlain)
                    .help("Jellyfin server controls, library scan, validation, collections, and logs")
                    .popover(isPresented: $showJellyfinPopover, arrowEdge: .bottom) {
                        JellyfinInspectorPopover(
                            theme: theme,
                            drivesModel: drivesModel,
                            isOnline: isOnline,
                            isInstalledLocally: status?.isInstalledLocally == true,
                            onClose: { showJellyfinPopover = false }
                        )
                        .presentationBackground(theme.windowBG)
                    }
                }

                // Inline Validation Report
                if let report = drivesModel.jellyfinValidationReport {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Library Validation · \(report.diskCount.formatted()) on disk · \(report.indexedCount.formatted()) indexed")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            Spacer()
                            Button {
                                drivesModel.jellyfinValidationReport = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.purePlain)
                        }

                        if report.isInSync {
                            Text("All media files on disk match Jellyfin's index.")
                                .font(.system(size: 12))
                                .foregroundStyle(.green)
                        } else {
                            if !report.missingFromJellyfin.isEmpty {
                                Text("Unindexed on disk (\(report.missingFromJellyfin.count)):")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.orange)
                                ForEach(report.missingFromJellyfin.prefix(8), id: \.self) { path in
                                    Text(path)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            if !report.orphanedInJellyfin.isEmpty {
                                Text("In Jellyfin but missing from disk (\(report.orphanedInJellyfin.count)):")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.red)
                                ForEach(report.orphanedInJellyfin.prefix(8), id: \.self) { path in
                                    Text(path)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 8))
                }

                // Inline Franchise Collections Audit
                if drivesModel.showJellyfinCollectionsPanel {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Franchise Collections Audit")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Button {
                                drivesModel.showJellyfinCollectionsPanel = false
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.purePlain)
                        }

                        if drivesModel.jellyfinCollectionSuggestions.isEmpty {
                            Text("All detected multi-film franchises are already organized into collections.")
                                .font(.system(size: 12))
                                .foregroundStyle(.green)
                        } else {
                            ForEach(drivesModel.jellyfinCollectionSuggestions) { sug in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(sug.name)
                                            .font(.system(size: 12, weight: .semibold))
                                        Text(sug.movieTitles.joined(separator: " · "))
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                    Spacer()
                                    Button {
                                        drivesModel.createJellyfinCollection(sug)
                                    } label: {
                                        Text(sug.isNewCollection ? "Create" : "Add \(sug.missingMovieIDs.count)")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 10)
                                            .frame(height: 24)
                                            .background(theme.accentColor.swiftUIColor, in: RoundedRectangle(cornerRadius: 6))
                                    }
                                    .buttonStyle(.purePlain)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                    .padding(10)
                    .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(14)
            .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
            )
        }
    }

    // MARK: - Helpers

    private func statusColor(_ status: DriveConnectionStatus) -> Color {
        switch status {
        case .mounted: return .green
        case .unmountedConnected: return .blue
        case .disconnected: return .secondary
        case .busyBlocked: return .orange
        }
    }

    private func outcomeColor(_ outcome: DriveSyncOutcome) -> Color {
        switch outcome {
        case .success: return .green
        case .aborted, .cancelled: return .orange
        case .failed: return .red
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func formatRate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "—" }
        return "\(ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file))/s"
    }
}

// MARK: - Pure Tasks-Style Jellyfin Inspector Popover

private struct JellyfinInspectorPopover: View {
    let theme: MediaManagerTheme
    @Bindable var drivesModel: ExternalDrivesModel
    let isOnline: Bool
    let isInstalledLocally: Bool
    let onClose: () -> Void
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Top segmented action tray (Launch/Open, Restart, Quit)
            VStack(alignment: .leading, spacing: 8) {
                Text("Server")
                    .font(.system(size: 13, weight: .semibold))

                HStack(spacing: 4) {
                    if isOnline {
                        serverTile(title: "Launch", icon: "safari", active: true, enabled: true) {
                            drivesModel.openJellyfinWebUI()
                            onClose()
                        }
                        serverTile(title: "Restart", icon: "arrow.clockwise", active: false, enabled: isInstalledLocally && !drivesModel.isJellyfinBusy) {
                            drivesModel.restartJellyfin()
                            onClose()
                        }
                        serverTile(title: "Quit", icon: "power", active: false, enabled: isInstalledLocally && !drivesModel.isJellyfinBusy) {
                            drivesModel.stopJellyfin()
                            onClose()
                        }
                    } else {
                        serverTile(title: "Start", icon: "play.fill", active: isInstalledLocally, enabled: isInstalledLocally && !drivesModel.isJellyfinBusy) {
                            drivesModel.startJellyfin()
                            onClose()
                        }
                        serverTile(title: "Restart", icon: "arrow.clockwise", active: false, enabled: false) {}
                        serverTile(title: "Quit", icon: "power", active: false, enabled: false) {}
                    }
                }
                .padding(4)
                .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 10))
            }

            Divider()

            // Library Actions
            VStack(alignment: .leading, spacing: 4) {
                Text("Library")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.bottom, 4)

                menuActionRow(title: "Scan Library", icon: "arrow.triangle.2.circlepath", enabled: isOnline && !drivesModel.isJellyfinBusy) {
                    drivesModel.triggerJellyfinScan()
                    onClose()
                }
                menuActionRow(title: "Validate Against Drive", icon: "checkmark.shield", enabled: isOnline && !drivesModel.isJellyfinBusy) {
                    drivesModel.runJellyfinValidation()
                    onClose()
                }
                menuActionRow(title: "Audit Franchise Collections", icon: "rectangle.stack", enabled: isOnline && !drivesModel.isJellyfinBusy) {
                    drivesModel.auditJellyfinCollections()
                    onClose()
                }
            }

            Divider()

            // Utilities (Show Logs & Preferences)
            VStack(alignment: .leading, spacing: 4) {
                menuActionRow(title: "Show Logs", icon: "doc.text.magnifyingglass", enabled: isInstalledLocally) {
                    drivesModel.showJellyfinLogsInFinder()
                    onClose()
                }
                menuActionRow(title: "Preferences…", icon: "gearshape", enabled: true) {
                    onClose()
                    openSettings()
                }
            }
        }
        .padding(16)
        .frame(width: 284)
    }

    @ViewBuilder
    private func serverTile(title: String, icon: String, active: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(enabled ? (active ? .primary : .secondary) : .tertiary)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(active ? theme.windowBG : .clear, in: RoundedRectangle(cornerRadius: 7))
            .shadow(color: active ? Color.black.opacity(0.08) : .clear, radius: 3, y: 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.purePlain)
        .disabled(!enabled)
    }

    @ViewBuilder
    private func menuActionRow(title: String, icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(enabled ? .secondary : .tertiary)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(enabled ? .primary : .tertiary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.purePlain)
        .disabled(!enabled)
    }
}

// MARK: - Pure Tasks-Style Drive Inspector Popover

private struct DriveInspectorPopover: View {
    let theme: MediaManagerTheme
    @Bindable var drivesModel: ExternalDrivesModel
    let state: DriveLiveState
    let onClose: () -> Void

    @State private var labelDraft: String
    @State private var roleDraft: DriveRole
    @State private var sentinelDraft: String
    @State private var isJellyfinDraft: Bool
    @State private var showAdvancedDrawer = false
    @State private var showRawFstabLine = false
    @State private var copiedUUID = false
    @State private var copiedFstab = false
    @State private var isUpdatingNoAuto = false
    @State private var noAutoError: String?

    init(
        theme: MediaManagerTheme,
        drivesModel: ExternalDrivesModel,
        state: DriveLiveState,
        onClose: @escaping () -> Void
    ) {
        self.theme = theme
        self.drivesModel = drivesModel
        self.state = state
        self.onClose = onClose
        self._labelDraft = State(initialValue: state.drive.label)
        self._roleDraft = State(initialValue: state.drive.role)
        self._sentinelDraft = State(initialValue: state.drive.sentinelFilename)
        self._isJellyfinDraft = State(initialValue: state.drive.isJellyfinMediaDrive)
    }

    private var isMounted: Bool {
        state.status == .mounted || state.status == .busyBlocked
    }

    private var isConnected: Bool {
        state.status != .disconnected
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Top section: Pure Tasks-style segmented action tray
            VStack(alignment: .leading, spacing: 8) {
                Text("Actions")
                    .font(.system(size: 13, weight: .semibold))

                HStack(spacing: 4) {
                    if isMounted {
                        actionTile(title: "Unmount", icon: "eject", active: false, enabled: true) {
                            drivesModel.unmountDrive(state.drive, force: false)
                            onClose()
                        }
                        actionTile(title: "Eject", icon: "externaldrive.badge.minus", active: false, enabled: true) {
                            drivesModel.ejectDrive(state.drive)
                            onClose()
                        }
                        actionTile(title: "Finder", icon: "folder", active: false, enabled: state.volume?.mountPoint != nil) {
                            if let mp = state.volume?.mountPoint {
                                NSWorkspace.shared.open(URL(fileURLWithPath: mp))
                            }
                            onClose()
                        }
                    } else {
                        actionTile(title: "Mount", icon: "externaldrive.badge.plus", active: isConnected, enabled: isConnected) {
                            drivesModel.mountDrive(state.drive)
                            onClose()
                        }
                        actionTile(title: "Eject", icon: "eject", active: false, enabled: isConnected) {
                            drivesModel.ejectDrive(state.drive)
                            onClose()
                        }
                        actionTile(title: "Finder", icon: "folder", active: false, enabled: false) {}
                    }
                }
                .padding(4)
                .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 10))
            }

            Divider()

            // Drive configuration rows (Pure Tasks two-column form style)
            VStack(alignment: .leading, spacing: 10) {
                Text("Drive")
                    .font(.system(size: 13, weight: .semibold))

                // Label row
                HStack {
                    Text("Name")
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                        .frame(width: 96, alignment: .leading)
                    TextField("Drive Name", text: $labelDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.18), lineWidth: 1))
                        .onSubmit { saveEdits() }
                        .onChange(of: labelDraft) { _, _ in saveEdits() }
                }

                // Role row (matches Pure Tasks rounded field box)
                HStack {
                    Text("Role")
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                        .frame(width: 96, alignment: .leading)
                    Menu {
                        ForEach(DriveRole.allCases, id: \.self) { role in
                            Button {
                                roleDraft = role
                                saveEdits()
                            } label: {
                                if roleDraft == role {
                                    Label(role.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(role.rawValue)
                                }
                            }
                        }
                    } label: {
                        HStack {
                            Text(roleDraft.rawValue)
                                .font(.system(size: 13))
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.18), lineWidth: 1))
                }

                // Safety Marker row
                HStack {
                    Text("Safety Marker")
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                        .frame(width: 96, alignment: .leading)
                    HStack(spacing: 6) {
                        TextField(".pure_merge_ready", text: $sentinelDraft)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .padding(.horizontal, 8)
                            .frame(height: 30)
                            .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.18), lineWidth: 1))
                            .onSubmit { saveEdits() }

                        if isMounted {
                            Button {
                                saveEdits()
                                drivesModel.createSentinelFile(for: state)
                            } label: {
                                Text("Add")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 10)
                                    .frame(height: 30)
                                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
                                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.18), lineWidth: 1))
                            }
                            .buttonStyle(.purePlain)
                            .help("Create the hidden safety marker file at the root of this drive")
                        }
                    }
                }

                if drivesModel.shouldShowJellyfinSection {
                    HStack {
                        Text("Jellyfin Drive")
                            .font(.system(size: 13))
                            .foregroundStyle(.primary)
                            .frame(width: 96, alignment: .leading)
                        Spacer()
                        Toggle("", isOn: $isJellyfinDraft)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .onChange(of: isJellyfinDraft) { _, _ in saveEdits() }
                    }
                }
            }

            Divider()

            // Pure Tasks-style footer drawer toggle ("Drive Details & Advanced ···")
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    showAdvancedDrawer.toggle()
                }
            } label: {
                HStack {
                    Text("Drive Details & Advanced")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: showAdvancedDrawer ? "chevron.up" : "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.purePlain)

            // Expandable Advanced Drawer (Native Quiet Mount Toggle, UUID, Mount Path, Filesystem, Remove)
            if showAdvancedDrawer {
                VStack(alignment: .leading, spacing: 12) {
                    // Native one-click macOS quiet-mount (noauto) toggle
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Keep Unmounted on Boot")
                                .font(.system(size: 12, weight: .semibold))
                            Text(state.hasNoAutoRule ? "Quiet mode active (/etc/fstab noauto)" : "macOS currently auto-mounts on wake")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if isUpdatingNoAuto {
                            ProgressView().controlSize(.small)
                        } else {
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { state.hasNoAutoRule },
                                    set: { enableNoAuto in
                                        toggleNoAuto(enable: enableNoAuto)
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }
                    }

                    if let noAutoError {
                        Text(noAutoError)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    }

                    Divider().opacity(0.5)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Volume UUID")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(copiedUUID ? "Copied" : "Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(state.drive.volumeUUID, forType: .string)
                                copiedUUID = true
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                        }
                        Text(state.drive.volumeUUID)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 6))
                    }

                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Filesystem")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(state.drive.filesystemType.uppercased())
                                .font(.system(size: 12, weight: .medium))
                        }
                        if let dev = state.volume?.deviceNode {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Device")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(dev)
                                    .font(.system(size: 12, design: .monospaced))
                            }
                        }
                        Spacer()
                    }

                    if let mp = state.volume?.mountPoint {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Mount Path")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(mp)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    // Optional collapsible raw /etc/fstab line for power users
                    Button {
                        showRawFstabLine.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: showRawFstabLine ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Inspect /etc/fstab entry")
                                .font(.system(size: 11))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.purePlain)

                    if showRawFstabLine {
                        let line = drivesModel.fstabLine(for: state.drive)
                        HStack(spacing: 6) {
                            Text(line)
                                .font(.system(size: 10, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button(copiedFstab ? "Copied" : "Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(line, forType: .string)
                                copiedFstab = true
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                        }
                        .padding(7)
                        .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 6))
                    }

                    Button {
                        drivesModel.removeDrive(state.drive.id)
                        onClose()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "trash")
                                .font(.system(size: 11, weight: .medium))
                            Text("Remove from Registry")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(theme.dangerColor.swiftUIColor)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(theme.dangerColor.swiftUIColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.purePlain)
                }
                .padding(10)
                .background(theme.subtleBG.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(16)
        .frame(width: 316)
    }

    @ViewBuilder
    private func actionTile(title: String, icon: String, active: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(enabled ? (active ? .primary : .secondary) : .tertiary)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(
                active ? theme.windowBG : .clear,
                in: RoundedRectangle(cornerRadius: 7)
            )
            .shadow(color: active ? Color.black.opacity(0.08) : .clear, radius: 3, y: 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.purePlain)
        .disabled(!enabled)
    }

    private func toggleNoAuto(enable: Bool) {
        isUpdatingNoAuto = true
        noAutoError = nil
        Task {
            do {
                if enable {
                    try await drivesModel.applyNoAutoRule(for: state.drive)
                } else {
                    try await drivesModel.removeNoAutoRule(for: state.drive)
                }
            } catch {
                noAutoError = error.localizedDescription
            }
            isUpdatingNoAuto = false
        }
    }

    private func saveEdits() {
        let trimmedLabel = labelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLabel.isEmpty else { return }
        var updated = state.drive
        updated.label = trimmedLabel
        updated.role = roleDraft
        updated.isJellyfinMediaDrive = isJellyfinDraft
        let trimmedSentinel = sentinelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSentinel.isEmpty {
            updated.sentinelFilename = trimmedSentinel
        }
        if updated != state.drive {
            drivesModel.registerDrive(updated)
        }
    }
}

// MARK: - Sheets

private struct DriveDryRunSheetWrapper: Identifiable {
    let id = UUID()
    let prepared: PreparedDriveSyncPlan
}

private struct DriveDryRunPreviewSheet: View {
    let theme: MediaManagerTheme
    @Bindable var drivesModel: ExternalDrivesModel
    let prepared: PreparedDriveSyncPlan
    let onClose: () -> Void
    let onRunSyncNow: () -> Void

    private enum ActionFilter: String, CaseIterable {
        case all = "All"
        case copy = "Copy"
        case update = "Update"
        case delete = "Trash"
    }

    @State private var activeTab = 0 // 0 = Operations, 1 = Excluded
    @State private var actionFilter: ActionFilter = .all
    @State private var searchText = ""

    private var plan: SyncPlan { prepared.plan }

    private var copyCount: Int {
        plan.operations.filter { $0.kind == .copyRight || $0.kind == .copyLeft }.count
    }
    private var updateCount: Int {
        plan.operations.filter { $0.kind == .updateRight || $0.kind == .updateLeft }.count
    }
    private var deleteCount: Int {
        plan.operations.filter { $0.kind == .trashRight || $0.kind == .trashLeft }.count
    }

    private var filteredOps: [SyncOperation] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return plan.operations.filter { op in
            let matchKind: Bool
            switch actionFilter {
            case .all: matchKind = true
            case .copy: matchKind = (op.kind == .copyRight || op.kind == .copyLeft)
            case .update: matchKind = (op.kind == .updateRight || op.kind == .updateLeft)
            case .delete: matchKind = (op.kind == .trashRight || op.kind == .trashLeft)
            }
            guard matchKind else { return false }
            return q.isEmpty || op.relativePath.localizedCaseInsensitiveContains(q)
        }
    }

    private var currentProfile: DriveSyncProfile {
        drivesModel.syncProfiles.first { $0.id == prepared.profile.id } ?? prepared.profile
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dry Run Preview — \(prepared.profile.name)")
                        .font(.system(size: 16, weight: .semibold))
                    Text("\(prepared.primaryRootURL.lastPathComponent) → \(prepared.secondaryRootURL.lastPathComponent)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 2) {
                    tabBtn("\(plan.operations.count.formatted()) Planned", idx: 0)
                    tabBtn("\(plan.excludedItems.count.formatted()) Excluded", idx: 1)
                }
                .padding(3)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            // Filter & Search bar
            HStack(spacing: 8) {
                if activeTab == 0 {
                    filterPill(.all, count: plan.operations.count, dot: nil)
                    if copyCount > 0 { filterPill(.copy, count: copyCount, dot: theme.leftOnlyColor.swiftUIColor) }
                    if updateCount > 0 { filterPill(.update, count: updateCount, dot: theme.modifiedColor.swiftUIColor) }
                    if deleteCount > 0 { filterPill(.delete, count: deleteCount, dot: theme.dangerColor.swiftUIColor) }
                } else {
                    Text("Built-in macOS volume rules + \(currentProfile.customExclusions.count) custom profile exclusion(s)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Filter paths…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .frame(width: 145)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(theme.subtleBG)

            Divider()

            // Content list
            if activeTab == 0 {
                if filteredOps.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(.secondary)
                        Text(plan.operations.isEmpty ? "Drives are completely in sync." : "No matching operations.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(filteredOps) { op in
                                HStack(spacing: 10) {
                                    Image(systemName: iconFor(op.kind))
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(colorFor(op.kind))
                                        .frame(width: 14)

                                    pathLabel(op.relativePath)

                                    Spacer(minLength: 10)

                                    Text(labelFor(op.kind))
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(colorFor(op.kind))

                                    Button {
                                        drivesModel.addExclusion(op.relativePath, to: prepared.profile.id)
                                    } label: {
                                        Image(systemName: "eye.slash")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 24, height: 24)
                                            .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 6))
                                    }
                                    .buttonStyle(.purePlain)
                                    .help("Exclude '\(op.relativePath)' from this backup profile")
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 8)
                                Divider().padding(.leading, 20).opacity(0.45)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !currentProfile.customExclusions.isEmpty {
                            Text("Custom Profile Exclusions")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 20)
                                .padding(.top, 10)
                                .padding(.bottom, 6)

                            ForEach(currentProfile.customExclusions, id: \.self) { pattern in
                                HStack {
                                    Text(pattern)
                                        .font(.system(size: 12, design: .monospaced))
                                    Spacer()
                                    Button {
                                        drivesModel.removeExclusion(pattern, from: prepared.profile.id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.purePlain)
                                    .help("Remove exclusion")
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 7)
                                Divider().padding(.leading, 20).opacity(0.45)
                            }
                        }

                        if !plan.excludedItems.isEmpty {
                            Text("Skipped Items in This Dry Run")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 20)
                                .padding(.top, 12)
                                .padding(.bottom, 6)

                            ForEach(plan.excludedItems) { item in
                                HStack {
                                    Text(item.relativePath)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Text(item.rulePattern)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 7)
                                Divider().padding(.leading, 20).opacity(0.45)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            // Footer
            HStack(spacing: 8) {
                Text("\(plan.operations.count.formatted()) planned · \(plan.excludedItems.count.formatted()) excluded · No files modified")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: onClose) {
                    Text("Close")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.purePlain)
                .keyboardShortcut(.cancelAction)

                Button(action: onRunSyncNow) {
                    Text(deleteCount > 0 ? "Run Sync & Trash \(deleteCount.formatted())" : "Run Sync Now")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(
                            (plan.operations.isEmpty ? Color.secondary.opacity(0.35) : (deleteCount > 0 ? theme.dangerColor.swiftUIColor : theme.accentColor.swiftUIColor)),
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                }
                .buttonStyle(.purePlain)
                .disabled(plan.operations.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
        }
        .frame(width: 680, height: 500)
        .background(theme.windowBG)
    }

    @ViewBuilder
    private func pathLabel(_ relativePath: String) -> some View {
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
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder
    private func filterPill(_ filter: ActionFilter, count: Int, dot: Color?) -> some View {
        let selected = actionFilter == filter
        Button {
            actionFilter = filter
        } label: {
            HStack(spacing: 5) {
                if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
                Text("\(filter.rawValue) \(count.formatted())")
                    .font(.system(size: 12, weight: selected ? .semibold : .medium).monospacedDigit())
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(selected ? theme.windowBG : .clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Color.secondary.opacity(0.28) : .clear, lineWidth: 1))
        }
        .buttonStyle(.purePlain)
    }

    private func tabBtn(_ title: String, idx: Int) -> some View {
        Button {
            activeTab = idx
        } label: {
            Text(title)
                .font(.system(size: 12, weight: activeTab == idx ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(activeTab == idx ? .primary : .secondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(activeTab == idx ? theme.windowBG : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.purePlain)
    }

    private func iconFor(_ kind: SyncActionKind) -> String {
        switch kind {
        case .copyRight, .copyLeft: return "arrow.right"
        case .updateRight, .updateLeft: return "arrow.triangle.2.circlepath"
        case .trashRight, .trashLeft: return "trash"
        }
    }

    private func labelFor(_ kind: SyncActionKind) -> String {
        switch kind {
        case .copyRight, .copyLeft: return "Copy"
        case .updateRight, .updateLeft: return "Update"
        case .trashRight, .trashLeft: return "Trash"
        }
    }

    private func colorFor(_ kind: SyncActionKind) -> Color {
        switch kind {
        case .trashRight, .trashLeft: return theme.dangerColor.swiftUIColor
        case .updateRight, .updateLeft: return theme.modifiedColor.swiftUIColor
        case .copyRight, .copyLeft: return theme.leftOnlyColor.swiftUIColor
        }
    }
}

private struct DriveEditorSheet: View {
    let title: String
    @State var draft: RegisteredDrive
    let discoveredVolumes: [DiscoveredVolume]
    let onSave: (RegisteredDrive) -> Void
    let onCancel: () -> Void

    init(
        title: String,
        initialDrive: RegisteredDrive,
        discoveredVolumes: [DiscoveredVolume],
        onSave: @escaping (RegisteredDrive) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self._draft = State(initialValue: initialDrive)
        self.discoveredVolumes = discoveredVolumes
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)

            Form {
                TextField("Display Label (e.g. Movies Primary)", text: $draft.label)
                TextField("Persistent Volume UUID", text: $draft.volumeUUID)
                    .font(.system(.body, design: .monospaced))
                TextField("Filesystem (apfs, exfat, hfs)", text: $draft.filesystemType)
                Picker("Role", selection: $draft.role) {
                    ForEach(DriveRole.allCases, id: \.self) { role in
                        Text(role.rawValue).tag(role)
                    }
                }
                TextField("Sentinel Filename", text: $draft.sentinelFilename)
            }
            .formStyle(.grouped)

            if !discoveredVolumes.isEmpty {
                Menu("Fill from Connected Volume…") {
                    ForEach(discoveredVolumes) { vol in
                        Button("\(vol.volumeName) (\(vol.filesystemType)) — \(vol.volumeUUID)") {
                            if draft.label.isEmpty { draft.label = vol.volumeName }
                            draft.volumeUUID = vol.volumeUUID
                            draft.filesystemType = vol.filesystemType
                        }
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save") { onSave(draft) }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.label.trimmingCharacters(in: .whitespaces).isEmpty || draft.volumeUUID.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 460)
    }
}

private struct BusyVolumeBlockerSheet: View {
    let alert: BusyVolumeAlert
    let onRetry: () -> Void
    let onStopJellyfinAndRetry: () -> Void
    let onRevealInFinder: () -> Void
    let onRequestForceUnmount: () -> Void
    let onDismiss: () -> Void

    private var hasJellyfinBlocker: Bool {
        alert.blockers.contains { $0.processName.localizedCaseInsensitiveContains("jellyfin") }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Unmount Blocked: \(alert.drive.label)", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)

            Text("The volume at \(alert.mountPoint) is currently in use. Quit the blocking process(es) below or retry.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if alert.blockers.isEmpty {
                Text("No specific user-level process was reported by lsof (a system daemon or Spotlight indexer may still be flushing).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(alert.blockers) { blocker in
                            HStack {
                                Text(blocker.processName)
                                    .font(.system(size: 13, weight: .semibold))
                                Text("PID \(blocker.pid)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if let path = blocker.openPath {
                                    Text(path)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            .padding(8)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .frame(maxHeight: 180)
            }

            HStack {
                Button("Force Unmount…", role: .destructive, action: onRequestForceUnmount)
                    .buttonStyle(.bordered)
                Spacer()
                Button("Reveal in Finder", action: onRevealInFinder)
                    .buttonStyle(.bordered)
                if hasJellyfinBlocker {
                    Button("Stop Jellyfin & Retry", action: onStopJellyfinAndRetry)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Retry Unmount", action: onRetry)
                        .buttonStyle(.borderedProminent)
                }
                Button("Close", action: onDismiss)
            }
        }
        .padding(18)
        .frame(width: 520)
    }
}

private struct MassDeleteConfirmationSheet: View {
    let confirmation: PendingMassDeleteConfirmation
    let onCancel: () -> Void
    let onProceed: () -> Void

    var body: some View {
        let w = confirmation.warning
        VStack(alignment: .leading, spacing: 14) {
            Label("Mass-Delete Circuit Breaker Triggered", systemImage: "hand.raised.fill")
                .font(.headline)
                .foregroundStyle(.red)

            Text("Mirroring '\(confirmation.profile.name)' would move \(w.pendingDeleteCount) files (\(String(format: "%.1f%%", w.deletePercentage)) of \(w.totalTargetFileCount) target files) to Trash, exceeding your safety threshold (>\(w.thresholdCount) files or >\(String(format: "%.0f%%", w.thresholdPercent))).")
                .font(.subheadline)

            if !w.samplePaths.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sample Paths Pending Deletion:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(w.samplePaths, id: \.self) { path in
                                Text(path)
                                    .font(.system(size: 12, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 160)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            HStack {
                Spacer()
                Button("Abort Backup", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
                Button("Confirm & Proceed", role: .destructive, action: onProceed)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 520)
    }
}

private struct ProfileEditorSheet: View {
    let title: String
    @State var draft: DriveSyncProfile
    let drives: [RegisteredDrive]
    let showJellyfinOptions: Bool
    let onSave: (DriveSyncProfile) -> Void
    let onCancel: () -> Void

    init(
        title: String,
        initialProfile: DriveSyncProfile,
        drives: [RegisteredDrive],
        showJellyfinOptions: Bool = false,
        onSave: @escaping (DriveSyncProfile) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self._draft = State(initialValue: initialProfile)
        self.drives = drives
        self.showJellyfinOptions = showJellyfinOptions
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)

            Form {
                TextField("Profile Name", text: $draft.name)
                Picker("Primary Drive", selection: $draft.primaryDriveID) {
                    ForEach(drives) { d in Text(d.label).tag(d.id) }
                }
                TextField("Primary Subfolder (optional)", text: $draft.primarySubpath)
                Picker("Secondary Drive", selection: $draft.secondaryDriveID) {
                    ForEach(drives) { d in Text(d.label).tag(d.id) }
                }
                TextField("Secondary Subfolder (optional)", text: $draft.secondarySubpath)
                Picker("Direction", selection: $draft.direction) {
                    ForEach(DriveBackupDirection.allCases, id: \.self) { dir in
                        Text(dir.rawValue).tag(dir)
                    }
                }
                Toggle("Auto-Mount Before Sync", isOn: $draft.autoMountBeforeSync)
                Toggle("Auto-Unmount After Sync", isOn: $draft.autoUnmountAfterSync)
                Toggle("Dry-Run Preview Before Applying Writes", isOn: $draft.dryRunBeforeWrite)
                Toggle("Require Sentinel File on Secondary Too", isOn: $draft.requireSecondarySentinel)
                Stepper("Mass-Delete Count Limit: \(draft.maxDeleteCountThreshold)", value: $draft.maxDeleteCountThreshold, in: 5...1000, step: 5)
                Section("Post-Sync Actions") {
                    if showJellyfinOptions {
                        Toggle("Trigger Jellyfin Library Scan", isOn: $draft.triggerJellyfinScan)
                        Toggle("Validate Jellyfin Library After Sync", isOn: $draft.runJellyfinValidation)
                    }
                    TextField("Post-Sync Command (optional)", text: $draft.postSyncCommand)
                        .font(.system(.body, design: .monospaced))
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save Profile") { onSave(draft) }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 480)
    }
}
