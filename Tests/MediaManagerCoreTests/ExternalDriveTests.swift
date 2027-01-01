import Foundation
import MediaManagerCore
import Testing

/// Thread-safe mock ExternalDriveControlling for deterministic unit tests without touching real disks.
final class MockDriveController: ExternalDriveControlling, @unchecked Sendable {
    private let lock = NSLock()
    var volumes: [DiscoveredVolume]
    var mountedUUIDs: [String] = []
    var unmountedUUIDs: [String] = []

    init(volumes: [DiscoveredVolume]) {
        self.volumes = volumes
    }

    func discoverVolumes() async throws -> [DiscoveredVolume] {
        lock.withLock { volumes }
    }

    func mountVolume(uuid: String) async throws {
        lock.withLock {
            mountedUUIDs.append(uuid.uppercased())
            for i in volumes.indices where volumes[i].volumeUUID.caseInsensitiveCompare(uuid) == .orderedSame {
                let v = volumes[i]
                volumes[i] = DiscoveredVolume(
                    volumeUUID: v.volumeUUID,
                    deviceNode: v.deviceNode,
                    volumeName: v.volumeName,
                    filesystemType: v.filesystemType,
                    mountPoint: v.mountPoint,
                    isMounted: true,
                    isExternal: v.isExternal,
                    totalCapacityBytes: v.totalCapacityBytes,
                    availableCapacityBytes: v.availableCapacityBytes
                )
            }
        }
    }

    func unmountVolume(uuid: String, force: Bool) async throws {
        lock.withLock {
            unmountedUUIDs.append(uuid.uppercased())
            for i in volumes.indices where volumes[i].volumeUUID.caseInsensitiveCompare(uuid) == .orderedSame {
                let v = volumes[i]
                volumes[i] = DiscoveredVolume(
                    volumeUUID: v.volumeUUID,
                    deviceNode: v.deviceNode,
                    volumeName: v.volumeName,
                    filesystemType: v.filesystemType,
                    mountPoint: v.mountPoint,
                    isMounted: false,
                    isExternal: v.isExternal,
                    totalCapacityBytes: v.totalCapacityBytes,
                    availableCapacityBytes: v.availableCapacityBytes
                )
            }
        }
    }

    func ejectVolume(uuid: String) async throws {
        try await unmountVolume(uuid: uuid, force: false)
    }

    func detectBlockers(mountPoint: String) async -> [VolumeBlocker] {
        []
    }
}

@Suite("External Drive Manager & Backup Suite")
struct ExternalDriveTests {

    @Test("Volume filter excludes internal drives, Time Machine, and virtual Simulator images while keeping external media drives")
    func volumeExclusionFilter() {
        // Internal Macintosh HD (even unmounted) -> excluded
        #expect(ExternalDriveService.shouldExcludeVolume(volumeName: "Macintosh HD", mountPoint: nil, isExternal: false) == true)
        // Xcode iOS Simulator cryptex mount -> excluded
        #expect(ExternalDriveService.shouldExcludeVolume(volumeName: "iOS 27.2 Simulator", mountPoint: "/private/var/run/com.apple.security.cryptexd/mnt", isExternal: true, busProtocol: "Disk Image", virtualOrPhysical: "Virtual") == true)
        // Time Machine by name or APFS Backup role -> excluded
        #expect(ExternalDriveService.shouldExcludeVolume(volumeName: "Time Machine", mountPoint: "/Volumes/Time Machine", isExternal: true) == true)
        #expect(ExternalDriveService.shouldExcludeVolume(volumeName: "BackupDrive", mountPoint: "/Volumes/BackupDrive", isExternal: true, apfsRoles: ["Backup"]) == true)
        // Real external physical drives -> included!
        #expect(ExternalDriveService.shouldExcludeVolume(volumeName: "Media 1", mountPoint: "/Volumes/Media 1", isExternal: true, busProtocol: "USB", virtualOrPhysical: "Physical") == false)
        #expect(ExternalDriveService.shouldExcludeVolume(volumeName: "Media 2", mountPoint: nil, isExternal: true, busProtocol: "USB", virtualOrPhysical: "Physical") == false)
    }

    @Test("FstabHelper inspects noauto rules and generates valid fstab lines")
    func fstabHelperParsingAndGeneration() {
        let helper = FstabHelper()
        let sample = """
        # Commented out drive
        # UUID=AAAA-1111 none apfs rw,noauto
        UUID=bbbb-2222 none exfat rw,noauto
        UUID=CCCC-3333 none hfs rw
        """

        #expect(helper.hasNoAutoRule(volumeUUID: "AAAA-1111", fstabContents: sample) == false)
        #expect(helper.hasNoAutoRule(volumeUUID: "BBBB-2222", fstabContents: sample) == true)
        #expect(helper.hasNoAutoRule(volumeUUID: "CCCC-3333", fstabContents: sample) == false)

        let generated = helper.generateLine(volumeUUID: "dddd-4444", filesystemType: "jhfs+")
        #expect(generated == "UUID=DDDD-4444 none hfs rw,noauto")
    }

    @Test("lsof field output parser extracts deduplicated blocking processes")
    func lsofBlockerParsing() {
        let sample = """
        p1234
        cJellyfin
        n/Volumes/Movies/film.mkv
        n/Volumes/Movies/other.mkv
        p5678
        cmds_stores
        n/Volumes/Movies/.Spotlight-V100
        """
        let blockers = ExternalDriveService.parseLsofFieldOutput(sample)
        #expect(blockers.count == 2)
        #expect(blockers.contains(where: { $0.pid == 1234 && $0.processName == "Jellyfin" }))
        #expect(blockers.contains(where: { $0.pid == 5678 && $0.processName == "mds_stores" }))
    }

    @Test("Sentinel protection halts Mirror mode with zero writes or deletions when sentinel is missing")
    func sentinelProtectionHaltsSync() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("MediaManagerDriveTest-\(UUID().uuidString)")
        let primaryDir = root.appendingPathComponent("Primary")
        let secondaryDir = root.appendingPathComponent("Secondary")
        let storeURL = root.appendingPathComponent("external-drives.json")
        defer { try? fm.removeItem(at: root) }

        try fm.createDirectory(at: primaryDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: secondaryDir, withIntermediateDirectories: true)

        // Primary intentionally has NO .pure_merge_ready sentinel file
        try "important movie".write(to: secondaryDir.appendingPathComponent("Movie.mkv"), atomically: true, encoding: .utf8)

        let primaryDrive = RegisteredDrive(label: "Movies Primary", volumeUUID: "UUID-PRI-1", filesystemType: "apfs", role: .primary)
        let secondaryDrive = RegisteredDrive(label: "Movies Mirror", volumeUUID: "UUID-SEC-2", filesystemType: "apfs", role: .secondary)
        let profile = DriveSyncProfile(name: "Movies Mirror", primaryDriveID: primaryDrive.id, secondaryDriveID: secondaryDrive.id, direction: .mirror)

        let mock = MockDriveController(volumes: [
            DiscoveredVolume(volumeUUID: "UUID-PRI-1", deviceNode: "/dev/disk9s1", volumeName: "Primary", filesystemType: "apfs", mountPoint: primaryDir.path, isMounted: true, isExternal: true),
            DiscoveredVolume(volumeUUID: "UUID-SEC-2", deviceNode: "/dev/disk10s1", volumeName: "Secondary", filesystemType: "apfs", mountPoint: secondaryDir.path, isMounted: true, isExternal: true)
        ])

        let orchestrator = DriveSyncOrchestrator(driveController: mock, store: ExternalDriveStore(fileURL: storeURL))

        var threwSentinelError = false
        do {
            _ = try await orchestrator.executeBackup(profile: profile, drives: [primaryDrive, secondaryDrive])
        } catch let err as DriveSyncPreflightError {
            if case .missingSentinelFile = err {
                threwSentinelError = true
            }
        }

        #expect(threwSentinelError == true)
        // Secondary file MUST still be untouched
        #expect(fm.fileExists(atPath: secondaryDir.appendingPathComponent("Movie.mkv").path) == true)
    }

    @Test("Mass-delete circuit breaker pauses when >5% of Secondary files would be deleted")
    func massDeleteCircuitBreaker() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("MediaManagerDeleteGate-\(UUID().uuidString)")
        let primaryDir = root.appendingPathComponent("Primary")
        let secondaryDir = root.appendingPathComponent("Secondary")
        let storeURL = root.appendingPathComponent("external-drives.json")
        defer { try? fm.removeItem(at: root) }

        try fm.createDirectory(at: primaryDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: secondaryDir, withIntermediateDirectories: true)

        try "ok".write(to: primaryDir.appendingPathComponent(".pure_merge_ready"), atomically: true, encoding: .utf8)
        try "keep".write(to: primaryDir.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        try "keep".write(to: secondaryDir.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        // 2 extra files on Secondary -> 2/3 = 66.7% > 5% threshold
        try "old1".write(to: secondaryDir.appendingPathComponent("old1.txt"), atomically: true, encoding: .utf8)
        try "old2".write(to: secondaryDir.appendingPathComponent("old2.txt"), atomically: true, encoding: .utf8)

        let primaryDrive = RegisteredDrive(label: "Primary", volumeUUID: "UUID-P", role: .primary)
        let secondaryDrive = RegisteredDrive(label: "Secondary", volumeUUID: "UUID-S", role: .secondary)
        let profile = DriveSyncProfile(name: "Strict Mirror", primaryDriveID: primaryDrive.id, secondaryDriveID: secondaryDrive.id, direction: .mirror, autoUnmountAfterSync: false)

        let mock = MockDriveController(volumes: [
            DiscoveredVolume(volumeUUID: "UUID-P", deviceNode: "/dev/disk4s1", volumeName: "P", filesystemType: "apfs", mountPoint: primaryDir.path, isMounted: true, isExternal: true),
            DiscoveredVolume(volumeUUID: "UUID-S", deviceNode: "/dev/disk5s1", volumeName: "S", filesystemType: "apfs", mountPoint: secondaryDir.path, isMounted: true, isExternal: true)
        ])

        let orchestrator = DriveSyncOrchestrator(driveController: mock, store: ExternalDriveStore(fileURL: storeURL))

        var capturedWarning: MassDeleteWarning?
        do {
            _ = try await orchestrator.executeBackup(profile: profile, drives: [primaryDrive, secondaryDrive], allowMassDelete: false)
        } catch let err as DriveSyncPreflightError {
            if case .massDeleteConfirmationRequired(let warning) = err {
                capturedWarning = warning
            }
        }

        #expect(capturedWarning != nil)
        #expect(capturedWarning?.pendingDeleteCount == 2)
        // Secondary files must remain untouched until confirmed
        #expect(fm.fileExists(atPath: secondaryDir.appendingPathComponent("old1.txt").path) == true)

        // Now confirm mass delete and verify completion
        let log = try await orchestrator.executeBackup(profile: profile, drives: [primaryDrive, secondaryDrive], allowMassDelete: true)
        #expect(log.outcome == .success)
        #expect(log.filesDeleted == 2)
        #expect(fm.fileExists(atPath: secondaryDir.appendingPathComponent("old1.txt").path) == false)
    }

    @Test("Dry run lists exact planned operations without modifying either drive, and full run auto-mounts & auto-unmounts by UUID")
    func dryRunAndAutoMountUnmountLifecycle() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("MediaManagerDryRun-\(UUID().uuidString)")
        let primaryDir = root.appendingPathComponent("Primary")
        let secondaryDir = root.appendingPathComponent("Secondary")
        let storeURL = root.appendingPathComponent("external-drives.json")
        defer { try? fm.removeItem(at: root) }

        try fm.createDirectory(at: primaryDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: secondaryDir, withIntermediateDirectories: true)

        try "ok".write(to: primaryDir.appendingPathComponent(".pure_merge_ready"), atomically: true, encoding: .utf8)
        try "new movie".write(to: primaryDir.appendingPathComponent("NewFilm.mkv"), atomically: true, encoding: .utf8)

        let primaryDrive = RegisteredDrive(label: "Primary", volumeUUID: "UUID-LIVE-1", role: .primary)
        let secondaryDrive = RegisteredDrive(label: "Secondary", volumeUUID: "UUID-LIVE-2", role: .secondary)
        let profile = DriveSyncProfile(
            name: "Auto Backup",
            primaryDriveID: primaryDrive.id,
            secondaryDriveID: secondaryDrive.id,
            direction: .mirror,
            autoMountBeforeSync: true,
            autoUnmountAfterSync: true
        )

        // Start unmounted with different device node IDs to test UUID-based auto-mount
        let mock = MockDriveController(volumes: [
            DiscoveredVolume(volumeUUID: "UUID-LIVE-1", deviceNode: "/dev/disk12s2", volumeName: "P", filesystemType: "apfs", mountPoint: primaryDir.path, isMounted: false, isExternal: true),
            DiscoveredVolume(volumeUUID: "UUID-LIVE-2", deviceNode: "/dev/disk14s3", volumeName: "S", filesystemType: "apfs", mountPoint: secondaryDir.path, isMounted: false, isExternal: true)
        ])

        let orchestrator = DriveSyncOrchestrator(driveController: mock, store: ExternalDriveStore(fileURL: storeURL))

        // 1. Dry run must not write NewFilm.mkv
        let dryLog = try await orchestrator.executeBackup(profile: profile, drives: [primaryDrive, secondaryDrive], dryRun: true)
        #expect(dryLog.isDryRun == true)
        #expect(dryLog.filesCopied == 2) // .pure_merge_ready + NewFilm.mkv
        #expect(fm.fileExists(atPath: secondaryDir.appendingPathComponent("NewFilm.mkv").path) == false)

        // 2. Full run copies file and auto-unmounts both UUIDs
        let fullLog = try await orchestrator.executeBackup(profile: profile, drives: [primaryDrive, secondaryDrive], dryRun: false)
        #expect(fullLog.outcome == .success)
        #expect(fm.fileExists(atPath: secondaryDir.appendingPathComponent("NewFilm.mkv").path) == true)
        #expect(mock.mountedUUIDs.contains("UUID-LIVE-1"))
        #expect(mock.mountedUUIDs.contains("UUID-LIVE-2"))
        #expect(mock.unmountedUUIDs.contains("UUID-LIVE-1"))
        #expect(mock.unmountedUUIDs.contains("UUID-LIVE-2"))
    }
}
