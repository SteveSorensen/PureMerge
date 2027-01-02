import Foundation
import MediaManagerCore
import Testing

@Suite("System Care (Clean, Uninstall, Optimize, Analyze, Status)")
struct SystemCareTests {
    @Test("Disk usage analyzer sorts largest-first and computes accurate fractions")
    func analyzeDirectorySorting() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("MediaManagerAnalyze-\(UUID().uuidString)")
        let bigDir = tmp.appendingPathComponent("BigFolder")
        let smallDir = tmp.appendingPathComponent("SmallFolder")
        try FileManager.default.createDirectory(at: bigDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: smallDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try Data(repeating: 0xAA, count: 16_384).write(to: bigDir.appendingPathComponent("large.bin"))
        try Data(repeating: 0xBB, count: 4_096).write(to: smallDir.appendingPathComponent("small.bin"))

        let analysis = SystemCareService().analyzeDirectory(at: tmp.path)
        #expect(analysis.entries.count == 2)
        #expect(analysis.entries[0].name == "BigFolder")
        #expect(analysis.entries[1].name == "SmallFolder")
        #expect(analysis.entries[0].sizeBytes > analysis.entries[1].sizeBytes)
        #expect(analysis.entries[0].fractionOfParent > 0.5)
    }

    @Test("App leftover finder matches bundle ID and app name without false positives")
    func appLeftoverDiscovery() throws {
        let fakeHome = FileManager.default.temporaryDirectory.appendingPathComponent("MediaManagerLeftovers-\(UUID().uuidString)")
        let cachesDir = fakeHome.appendingPathComponent("Library/Caches")
        let prefsDir = fakeHome.appendingPathComponent("Library/Preferences")
        let supportDir = fakeHome.appendingPathComponent("Library/Application Support")
        try FileManager.default.createDirectory(at: cachesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: prefsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        try Data(repeating: 1, count: 4096).write(to: cachesDir.appendingPathComponent("com.example.MoleReplacement"))
        try Data(repeating: 1, count: 4096).write(to: prefsDir.appendingPathComponent("com.example.MoleReplacement.plist"))
        try Data(repeating: 1, count: 4096).write(to: supportDir.appendingPathComponent("MoleReplacement"))
        try Data(repeating: 1, count: 4096).write(to: prefsDir.appendingPathComponent("com.other.UnrelatedApp.plist"))

        let app = InstalledApp(
            name: "MoleReplacement",
            bundleID: "com.example.MoleReplacement",
            version: "1.0",
            path: "/Applications/MoleReplacement.app",
            sizeBytes: 10_000,
            modifiedDate: Date()
        )
        let leftovers = SystemCareService().findLeftovers(for: app, homeDirectory: fakeHome.path)
        let names = Set(leftovers.map(\.name))
        #expect(names.contains("com.example.MoleReplacement"))
        #expect(names.contains("com.example.MoleReplacement.plist"))
        #expect(names.contains("MoleReplacement"))
        #expect(!names.contains("com.other.UnrelatedApp.plist"))
    }

    @Test("Default optimize tasks include both standard and admin-gated maintenance actions")
    func optimizeTaskList() {
        let tasks = SystemCareService.defaultOptimizeTasks()
        #expect(tasks.count >= 5)
        #expect(tasks.contains { !$0.requiresAdmin })
        #expect(tasks.contains { $0.requiresAdmin })
    }

    @Test("System health snapshot returns valid core, memory, disk, and uptime telemetry")
    func systemHealthTelemetry() {
        let snap = SystemCareService().captureSystemHealth()
        #expect(snap.cpuCoreCount > 0)
        #expect(snap.memoryTotalBytes > 0)
        #expect(snap.diskTotalBytes > 0)
        #expect(snap.uptimeSeconds > 0)
    }

    @Test("LocalAPIKeyStore round-trips Jellyfin and AI keys in JSON without Keychain")
    func localAPIKeyStoreRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MediaManagerKeys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fileURL = tmpDir.appendingPathComponent("api-keys.json")
        let store = LocalAPIKeyStore(fileURL: fileURL)

        #expect(store.loadJellyfinAPIKey().isEmpty)
        #expect(store.loadAIAPIKey(for: .gemini).isEmpty)

        try store.saveJellyfinAPIKey("jf-secret-123")
        try store.saveAIAPIKey("gemini-secret-456", for: .gemini)

        #expect(store.loadJellyfinAPIKey() == "jf-secret-123")
        #expect(store.loadAIAPIKey(for: .gemini) == "gemini-secret-456")
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
    }
}
