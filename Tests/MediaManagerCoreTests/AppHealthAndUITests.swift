import Foundation
import MediaManagerCore
import Testing

@Suite("MediaManager Full App Health & UI Regression Suite")
struct AppHealthAndUITests {

    private static var repoRoot: URL {
        // Tests/MediaManagerCoreTests/AppHealthAndUITests.swift -> repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    // MARK: - Static SwiftUI UI-Health Guards

    @Test("All plain SwiftUI Buttons use .buttonStyle(.purePlain) so full hit targets are always clickable")
    func allPlainButtonsUseFullHitTargets() throws {
        let appDir = Self.repoRoot.appendingPathComponent("Sources/MediaManagerApp", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        #expect(!files.isEmpty)

        var violations: [String] = []
        for file in files {
            let content = try String(contentsOf: file, encoding: .utf8)
            let lines = content.components(separatedBy: .newlines)
            for (idx, line) in lines.enumerated() {
                if line.contains(".buttonStyle(.plain)") {
                    // Allowed ONLY immediately after `.menuStyle(.button)` on a SwiftUI Menu
                    let prevLine = idx > 0 ? lines[idx - 1] : ""
                    if !prevLine.contains(".menuStyle(.button)") {
                        violations.append("\(file.lastPathComponent):\(idx + 1): \(line.trimmingCharacters(in: .whitespaces))")
                    }
                }
            }
        }

        #expect(
            violations.isEmpty,
            "Found bare `.buttonStyle(.plain)` on Button(s) — use `.buttonStyle(.purePlain)` so thin icons/padding remain clickable:\n\(violations.joined(separator: "\n"))"
        )
    }

    @Test("All custom Menus with .menuIndicator(.hidden) declare an explicit .menuStyle")
    func allCustomMenusDeclareExplicitMenuStyle() throws {
        let appDir = Self.repoRoot.appendingPathComponent("Sources/MediaManagerApp", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }

        var violations: [String] = []
        for file in files {
            let content = try String(contentsOf: file, encoding: .utf8)
            let lines = content.components(separatedBy: .newlines)
            for (idx, line) in lines.enumerated() {
                if line.contains(".menuIndicator(.hidden)") {
                    let window = lines[max(0, idx - 3)...idx].joined(separator: "\n")
                    if !window.contains(".menuStyle(") {
                        violations.append("\(file.lastPathComponent):\(idx + 1)")
                    }
                }
            }
        }

        #expect(
            violations.isEmpty,
            "Menus with `.menuIndicator(.hidden)` must set `.menuStyle(.button)` or `.menuStyle(.borderlessButton)`:\n\(violations.joined(separator: "\n"))"
        )
    }

    @Test("Startup offline check never synchronously stats /Volumes/ external drives")
    func startupOfflineCheckGuardsExternalVolumes() throws {
        let wmURL = Self.repoRoot.appendingPathComponent("Sources/MediaManagerApp/WorkspaceModel.swift")
        let content = try String(contentsOf: wmURL, encoding: .utf8)
        #expect(content.contains("isExternalVolumePath(session.leftPath)"))
        #expect(content.contains("verifySessionAvailableOnClick"))
    }

    // MARK: - End-to-End Persistence & Core Feature Tests

    @Test("SessionStore persists and reloads local + Google Drive sessions, theme scale, and rules")
    func sessionStoreRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaManagerStoreTest-\(UUID().uuidString)")
            .appendingPathComponent("workspace.json")
        defer { try? FileManager.default.removeItem(at: tmp.deletingLastPathComponent()) }

        let store = SessionStore(fileURL: tmp)
        var theme = MediaManagerTheme.default
        theme.textSize = 15
        theme.iconSize = 28

        let localSession = CompareSession(
            leftLabel: "Phoenix",
            rightLabel: "Sandbox",
            direction: .mirrorRight,
            leftPath: "/Users/Steve/GitHub/Phoenix",
            rightPath: "/Users/Steve/GitHub/Sandbox",
            compareMode: .contentHash,
            isSaved: true
        )
        let gdriveSession = CompareSession(
            leftLabel: "Media 1",
            rightLabel: "Jellyfin",
            direction: .overwriteRight,
            leftPath: "/Volumes/Media 1",
            rightPath: "gdrive:Jellyfin",
            compareMode: .sizeAndDate,
            isSaved: true
        )

        try store.save(PersistedWorkspace(
            sessions: [localSession, gdriveSession],
            globalRules: ExclusionRule.defaultGlobalRules,
            theme: theme
        ))

        let reloaded = store.load()
        #expect(reloaded.sessions.count == 2)
        #expect(reloaded.sessions[1].rightPath == "gdrive:Jellyfin")
        #expect(reloaded.theme.textSize == 15)
        #expect(reloaded.theme.iconSize == 28)
    }

    @Test("ExternalDriveStore persists drives, Jellyfin link, custom exclusions, post-sync hooks, and run history")
    func externalDriveStoreRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaManagerExtStore-\(UUID().uuidString)")
            .appendingPathComponent("external-drives.json")
        defer { try? FileManager.default.removeItem(at: tmp.deletingLastPathComponent()) }

        let store = ExternalDriveStore(fileURL: tmp)
        let d1 = RegisteredDrive(label: "Media 2", volumeUUID: "UUID-M2", role: .primary, isJellyfinMediaDrive: true)
        let d2 = RegisteredDrive(label: "Media 1", volumeUUID: "UUID-M1", role: .secondary)
        let profile = DriveSyncProfile(
            name: "Media Mirror",
            primaryDriveID: d1.id,
            secondaryDriveID: d2.id,
            triggerJellyfinScan: true,
            runJellyfinValidation: true,
            postSyncCommand: "echo done",
            customExclusions: ["Downloads/", ".pure_merge_ready"]
        )
        let jf = JellyfinConfiguration(isEnabled: true, serverURL: "http://localhost:8096", mediaSubpath: "Movies")

        try store.save(PersistedExternalDrives(drives: [d1, d2], profiles: [profile], runHistory: [], jellyfinConfig: jf))
        try store.appendRunLog(DriveSyncRunLog(profileID: profile.id, profileName: profile.name, outcome: .success, durationSeconds: 2.5, filesCopied: 3))

        let reloaded = store.load()
        #expect(reloaded.drives.count == 2)
        #expect(reloaded.drives[0].isJellyfinMediaDrive == true)
        #expect(reloaded.profiles[0].customExclusions == ["Downloads/", ".pure_merge_ready"])
        #expect(reloaded.profiles[0].triggerJellyfinScan == true)
        #expect(reloaded.jellyfinConfig.mediaSubpath == "Movies")
        #expect(reloaded.runHistory.count == 1)
    }

    @Test("DiffNode.totalSize recursively sums non-excluded folder sizes on Left and Right")
    func recursiveFolderSizeCalculation() async throws {
        let fixture = try MockWorkspaceFixture()
        defer { fixture.cleanup() }

        let engine = CompareEngine()
        let result = try await engine.compare(
            leftRoot: fixture.leftURL,
            rightRoot: fixture.rightURL,
            mode: .sizeAndDate,
            rules: ExclusionRule.defaultGlobalRules
        )

        let chapters = try #require(result.roots.first { $0.name == "Chapters" })
        #expect(chapters.isDirectory == true)
        #expect(chapters.totalSize(isLeft: true) > 0)
        #expect(chapters.totalSize(isLeft: false) > 0)
    }

    @Test("RcloneQuota decodes live rclone about JSON and formats binary units matching Google One")
    func rcloneQuotaAndLabels() throws {
        let json = """
        {"total": 5497558138880, "used": 59704776198, "trashed": 76270005, "other": 76435778631, "free": 5361417584051}
        """
        let quota = try JSONDecoder().decode(RcloneQuota.self, from: Data(json.utf8))
        #expect(quota.total == 5_497_558_138_880)
        #expect(quota.free == 5_361_417_584_051)
        #expect(quota.other == 76_435_778_631)
        #expect(quota.totalUsed == Int64(5_497_558_138_880 - 5_361_417_584_051))
        #expect(RcloneQuota.formatBytes(quota.total!) == "5 TB")
        #expect(RcloneQuota.formatBytes(quota.free!) == "4.88 TB")

        #expect(RcloneEndpoint.displayLabel(for: "gdrive:Jellyfin") == "Jellyfin")
        #expect(RcloneEndpoint.displayLabel(for: "gdrive:") == "My Drive")
        #expect(RcloneEndpoint.subpathDisplay(for: "gdrive:Jellyfin/Downloads") == "/My Drive/Jellyfin/Downloads")
        #expect(RcloneEndpoint.cleanLabel("gdrive:Jellyfin") == "Jellyfin")
    }

    // MARK: - Clean-System Graceful Degradation Tests (No rclone, No Jellyfin, No /etc/fstab, Fresh App Support)

    @Test("Clean system with missing config files, missing /etc/fstab, and no rclone degrades gracefully without crashing")
    func cleanSystemGracefulDegradation() async {
        let nonExistentDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaManagerCleanMac-\(UUID().uuidString)")

        // 1. Fresh SessionStore & ExternalDriveStore with zero prior files
        let sessionStore = SessionStore(fileURL: nonExistentDir.appendingPathComponent("workspace.json"))
        let loadedWS = sessionStore.load()
        #expect(loadedWS.sessions.isEmpty)
        #expect(loadedWS.aiConfig.isEnabled == false)
        #expect(!loadedWS.globalRules.isEmpty)

        let driveStore = ExternalDriveStore(fileURL: nonExistentDir.appendingPathComponent("external-drives.json"))
        let loadedDrives = driveStore.load()
        #expect(loadedDrives.drives.isEmpty)
        #expect(loadedDrives.profiles.isEmpty)
        #expect(loadedDrives.runHistory.isEmpty)

        // 2. Missing /etc/fstab (default on clean macOS)
        let fstab = FstabHelper(fstabPath: nonExistentDir.appendingPathComponent("fstab").path)
        #expect(fstab.readFstabContents().isEmpty)
        #expect(fstab.hasNoAutoRule(volumeUUID: "ANY-UUID") == false)

        // 3. Missing rclone binary & zero configured remotes
        let missingRclone = RcloneService(binaryPath: "/nonexistent/path/to/rclone")
        #expect(RcloneEndpoint.suggestedRcloneSpec(forCloudStoragePath: "/Users/test/Library/CloudStorage/GoogleDrive-a@b.com/My Drive/Docs", remotes: []) == nil)
        #expect(missingRclone.exists(at: RcloneEndpoint.url(from: "gdrive:Docs")) == false)

        // 4. Unreachable Jellyfin server on a clean system returns offline cleanly (never throws/crashes)
        let jfStatus = await JellyfinService().checkServerStatus(serverURL: "http://127.0.0.1:19999")
        #expect(jfStatus.isOnline == false)
    }
}
