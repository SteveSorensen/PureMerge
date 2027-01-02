import Darwin
import Foundation

// MARK: - 1. Clean (Disk Space Cleanup)

public struct CleanCategory: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let sfSymbol: String
    public let isEmptyingTrash: Bool
    public var items: [CleanCandidate]

    public var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.sizeBytes }
    }

    public init(
        id: String,
        title: String,
        subtitle: String,
        sfSymbol: String,
        isEmptyingTrash: Bool = false,
        items: [CleanCandidate] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.sfSymbol = sfSymbol
        self.isEmptyingTrash = isEmptyingTrash
        self.items = items
    }
}

public struct CleanCandidate: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let sizeBytes: Int64
    public let categoryID: String
    public let isDirectory: Bool

    public init(name: String, path: String, sizeBytes: Int64, categoryID: String, isDirectory: Bool) {
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
        self.categoryID = categoryID
        self.isDirectory = isDirectory
    }
}

public struct CleanScanResult: Sendable {
    public let categories: [CleanCategory]
    public let scannedAt: Date

    public var totalReclaimableBytes: Int64 {
        categories.reduce(0) { $0 + $1.totalBytes }
    }

    public var totalItemCount: Int {
        categories.reduce(0) { $0 + $1.items.count }
    }

    public init(categories: [CleanCategory], scannedAt: Date = Date()) {
        self.categories = categories
        self.scannedAt = scannedAt
    }
}

public struct CleanExecutionResult: Sendable {
    public let removedCount: Int
    public let freedBytes: Int64
    public let errors: [String]

    public init(removedCount: Int, freedBytes: Int64, errors: [String]) {
        self.removedCount = removedCount
        self.freedBytes = freedBytes
        self.errors = errors
    }
}

// MARK: - 2. Uninstall (Complete App Removal)

public struct InstalledApp: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let name: String
    public let bundleID: String?
    public let version: String?
    public let path: String
    public let sizeBytes: Int64
    public let modifiedDate: Date?

    public init(
        name: String,
        bundleID: String?,
        version: String?,
        path: String,
        sizeBytes: Int64,
        modifiedDate: Date?
    ) {
        self.name = name
        self.bundleID = bundleID
        self.version = version
        self.path = path
        self.sizeBytes = sizeBytes
        self.modifiedDate = modifiedDate
    }
}

public struct AppLeftover: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let kind: String
    public let name: String
    public let path: String
    public let sizeBytes: Int64

    public init(kind: String, name: String, path: String, sizeBytes: Int64) {
        self.kind = kind
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
    }
}

// MARK: - 3. Optimize (Caches & Services)

public struct OptimizeTask: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let sfSymbol: String
    public let requiresAdmin: Bool
    public let commandPreview: String

    public init(
        id: String,
        title: String,
        subtitle: String,
        sfSymbol: String,
        requiresAdmin: Bool,
        commandPreview: String
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.sfSymbol = sfSymbol
        self.requiresAdmin = requiresAdmin
        self.commandPreview = commandPreview
    }
}

public struct OptimizeExecutionResult: Sendable {
    public let taskID: String
    public let succeeded: Bool
    public let summary: String
    public let output: String

    public init(taskID: String, succeeded: Bool, summary: String, output: String) {
        self.taskID = taskID
        self.succeeded = succeeded
        self.summary = summary
        self.output = output
    }
}

// MARK: - 4. Analyze (Disk Usage Explorer)

public struct DiskUsageEntry: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let sizeBytes: Int64
    public let isDirectory: Bool
    public let itemCount: Int
    public let fractionOfParent: Double

    public init(
        name: String,
        path: String,
        sizeBytes: Int64,
        isDirectory: Bool,
        itemCount: Int,
        fractionOfParent: Double
    ) {
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
        self.isDirectory = isDirectory
        self.itemCount = itemCount
        self.fractionOfParent = fractionOfParent
    }
}

public struct DiskUsageAnalysis: Sendable {
    public let rootPath: String
    public let totalBytes: Int64
    public let entries: [DiskUsageEntry]
    public let scannedAt: Date

    public init(rootPath: String, totalBytes: Int64, entries: [DiskUsageEntry], scannedAt: Date = Date()) {
        self.rootPath = rootPath
        self.totalBytes = totalBytes
        self.entries = entries
        self.scannedAt = scannedAt
    }
}

// MARK: - 5. Status (System Health Telemetry)

public struct ProcessUsageItem: Identifiable, Hashable, Sendable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    public let cpuPercent: Double
    public let memoryMB: Double

    public init(pid: Int32, name: String, cpuPercent: Double, memoryMB: Double) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
        self.memoryMB = memoryMB
    }
}

public struct SystemHealthSnapshot: Sendable {
    public let capturedAt: Date
    public let cpuUsagePercent: Double
    public let cpuCoreCount: Int
    public let memoryUsedBytes: Int64
    public let memoryTotalBytes: Int64
    public let memoryPressureLabel: String
    public let swapUsedBytes: Int64
    public let diskUsedBytes: Int64
    public let diskTotalBytes: Int64
    public let diskAvailableBytes: Int64
    public let thermalStateLabel: String
    public let uptimeSeconds: TimeInterval
    public let batteryPercent: Int?
    public let batteryStatus: String?
    public let topCPUProcesses: [ProcessUsageItem]
    public let topMemoryProcesses: [ProcessUsageItem]

    public var memoryUsedFraction: Double {
        guard memoryTotalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(memoryUsedBytes) / Double(memoryTotalBytes)))
    }

    public var diskUsedFraction: Double {
        guard diskTotalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(diskUsedBytes) / Double(diskTotalBytes)))
    }
}

// MARK: - System Care Core Service

public struct SystemCareService: Sendable {
    /// Protected cache prefixes that should never be offered for cleanup.
    private static let protectedCachePrefixes: [String] = [
        "com.apple.bird",
        "com.apple.cloudd",
        "com.apple.FileProvider",
        "CloudKit",
        "com.apple.nsurlsessiond",
        "com.apple.TCC",
        "com.apple.iconservices"
    ]

    public init() {}

    // MARK: - 1. Clean

    public func scanCleanableSpace(homeDirectory: String = NSHomeDirectory()) -> CleanScanResult {
        let fm = FileManager.default
        let home = (homeDirectory as NSString).expandingTildeInPath
        let lib = (home as NSString).appendingPathComponent("Library")

        var categories: [CleanCategory] = []

        // 1. User App Caches
        let userCachesDir = (lib as NSString).appendingPathComponent("Caches")
        let cacheItems = scanDirectChildren(
            in: userCachesDir,
            categoryID: "user-caches",
            minBytes: 1_000_000,
            skipPredicate: { name in
                if name == "Homebrew" || name == "org.swift.swiftpm" || name == "pip" { return true }
                if name.contains("Chrome") || name.contains("Safari") || name.contains("Firefox") || name.contains("Brave") || name.contains("Arc") {
                    return true
                }
                return Self.protectedCachePrefixes.contains { name.hasPrefix($0) }
            },
            fm: fm
        )
        categories.append(CleanCategory(
            id: "user-caches",
            title: "User Application Caches",
            subtitle: "Temporary app caches in ~/Library/Caches (safely recreated on launch)",
            sfSymbol: "archivebox",
            items: cacheItems
        ))

        // 2. Browser Caches
        let browserPaths: [(String, String)] = [
            ("Google Chrome Cache", "\(lib)/Caches/Google/Chrome"),
            ("Safari Cache", "\(lib)/Caches/com.apple.Safari"),
            ("Brave Cache", "\(lib)/Caches/BraveSoftware/Brave-Browser"),
            ("Arc Cache", "\(lib)/Caches/company.thebrowser.Browser"),
            ("Firefox Cache", "\(lib)/Caches/Firefox")
        ]
        let browserItems = scanNamedPaths(browserPaths, categoryID: "browser-caches", minBytes: 500_000, fm: fm)
        categories.append(CleanCategory(
            id: "browser-caches",
            title: "Browser Caches",
            subtitle: "Cached web assets (preserves logins, history, and bookmarks)",
            sfSymbol: "globe",
            items: browserItems
        ))

        // 3. Developer & Package Caches
        let devPaths: [(String, String)] = [
            ("Xcode DerivedData", "\(lib)/Developer/Xcode/DerivedData"),
            ("Xcode Archives (Old)", "\(lib)/Developer/Xcode/Archives"),
            ("Homebrew Download Cache", "\(lib)/Caches/Homebrew"),
            ("SwiftPM Cache", "\(lib)/Caches/org.swift.swiftpm"),
            ("npm Cache", "\(home)/.npm/_cacache"),
            ("pip Cache", "\(lib)/Caches/pip"),
            ("Cargo Registry Cache", "\(home)/.cargo/registry/cache")
        ]
        let devItems = scanNamedPaths(devPaths, categoryID: "dev-caches", minBytes: 1_000_000, fm: fm)
        categories.append(CleanCategory(
            id: "dev-caches",
            title: "Developer & Package Caches",
            subtitle: "Xcode DerivedData, Homebrew, SwiftPM, npm, pip, and Cargo caches",
            sfSymbol: "hammer",
            items: devItems
        ))

        // 4. User Logs
        let userLogsDir = (lib as NSString).appendingPathComponent("Logs")
        let logItems = scanDirectChildren(
            in: userLogsDir,
            categoryID: "user-logs",
            minBytes: 250_000,
            skipPredicate: { _ in false },
            fm: fm
        )
        categories.append(CleanCategory(
            id: "user-logs",
            title: "Application & Diagnostic Logs",
            subtitle: "Log files in ~/Library/Logs",
            sfSymbol: "doc.text",
            items: logItems
        ))

        // 5. Downloaded Installers (.dmg / .pkg)
        let downloadsDir = (home as NSString).appendingPathComponent("Downloads")
        let installerItems = scanDirectChildren(
            in: downloadsDir,
            categoryID: "installers",
            minBytes: 1_000_000,
            skipPredicate: { name in
                let ext = (name as NSString).pathExtension.lowercased()
                return ext != "dmg" && ext != "pkg"
            },
            fm: fm
        )
        categories.append(CleanCategory(
            id: "installers",
            title: "Downloaded Installers",
            subtitle: "Disk images (.dmg) and packages (.pkg) sitting in ~/Downloads",
            sfSymbol: "shippingbox",
            items: installerItems
        ))

        // 6. macOS Trash
        let trashDir = (home as NSString).appendingPathComponent(".Trash")
        let trashItems = scanDirectChildren(
            in: trashDir,
            categoryID: "trash",
            minBytes: 1,
            skipPredicate: { _ in false },
            fm: fm
        )
        categories.append(CleanCategory(
            id: "trash",
            title: "Trash",
            subtitle: "Items already in ~/.Trash (permanently removed when cleaned)",
            sfSymbol: "trash",
            isEmptyingTrash: true,
            items: trashItems
        ))

        return CleanScanResult(categories: categories, scannedAt: Date())
    }

    public func cleanSelected(candidates: [CleanCandidate]) -> CleanExecutionResult {
        let fm = FileManager.default
        var removedCount = 0
        var freedBytes: Int64 = 0
        var errors: [String] = []

        for item in candidates {
            let url = URL(fileURLWithPath: item.path)
            guard fm.fileExists(atPath: item.path) else { continue }
            do {
                if item.categoryID == "trash" {
                    // Already in ~/.Trash -> remove permanently
                    try fm.removeItem(at: url)
                } else {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                }
                removedCount += 1
                freedBytes += item.sizeBytes
            } catch {
                errors.append("\(item.name): \(error.localizedDescription)")
            }
        }
        return CleanExecutionResult(removedCount: removedCount, freedBytes: freedBytes, errors: errors)
    }

    // MARK: - 2. Uninstall

    public func scanInstalledApps(
        applicationDirs: [String] = ["/Applications", (NSHomeDirectory() as NSString).appendingPathComponent("Applications")]
    ) -> [InstalledApp] {
        let fm = FileManager.default
        var apps: [InstalledApp] = []
        var seenPaths = Set<String>()

        for dir in applicationDirs {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in entries where name.hasSuffix(".app") {
                let fullPath = (dir as NSString).appendingPathComponent(name)
                guard seenPaths.insert(fullPath).inserted else { continue }
                let infoPlistPath = (fullPath as NSString).appendingPathComponent("Contents/Info.plist")
                let plist = NSDictionary(contentsOfFile: infoPlistPath)
                let bundleID = plist?["CFBundleIdentifier"] as? String
                let version = (plist?["CFBundleShortVersionString"] as? String)
                    ?? (plist?["CFBundleVersion"] as? String)
                let displayName = (name as NSString).deletingPathExtension
                let size = Self.allocatedDirectorySize(atPath: fullPath)
                let attrs = try? fm.attributesOfItem(atPath: fullPath)
                let modDate = attrs?[.modificationDate] as? Date
                apps.append(InstalledApp(
                    name: displayName,
                    bundleID: bundleID,
                    version: version,
                    path: fullPath,
                    sizeBytes: size,
                    modifiedDate: modDate
                ))
            }
        }
        return apps.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    public func findLeftovers(
        for app: InstalledApp,
        homeDirectory: String = NSHomeDirectory()
    ) -> [AppLeftover] {
        let fm = FileManager.default
        let lib = ((homeDirectory as NSString).expandingTildeInPath as NSString).appendingPathComponent("Library")

        let searchLocations: [(kind: String, dir: String)] = [
            ("Application Support", "\(lib)/Application Support"),
            ("Caches", "\(lib)/Caches"),
            ("Preferences", "\(lib)/Preferences"),
            ("Containers", "\(lib)/Containers"),
            ("Group Containers", "\(lib)/Group Containers"),
            ("Saved State", "\(lib)/Saved Application State"),
            ("Logs", "\(lib)/Logs"),
            ("Launch Agents", "\(lib)/LaunchAgents"),
            ("HTTP Storages", "\(lib)/HTTPStorages"),
            ("WebKit", "\(lib)/WebKit")
        ]

        let cleanName = app.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let compactName = cleanName.replacingOccurrences(of: " ", with: "")
        let bundleID = app.bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Guard against overly short generic app names (e.g. "TV", "Go") matching unrelated files
        let allowNameMatch = cleanName.count >= 4

        var leftovers: [AppLeftover] = []
        var seen = Set<String>()

        for loc in searchLocations {
            guard let entries = try? fm.contentsOfDirectory(atPath: loc.dir) else { continue }
            for entry in entries {
                let lower = entry.lowercased()
                let entryNoExt = (lower as NSString).deletingPathExtension

                var matched = false
                if let bid = bundleID, !bid.isEmpty {
                    if lower == bid
                        || entryNoExt == bid
                        || lower.hasPrefix(bid + ".")
                        || lower.hasSuffix("." + bid)
                        || (loc.kind == "Group Containers" && lower.contains(bid)) {
                        matched = true
                    }
                }
                if !matched && allowNameMatch {
                    if lower == cleanName || lower == compactName || entryNoExt == cleanName {
                        matched = true
                    }
                }

                guard matched else { continue }
                let fullPath = (loc.dir as NSString).appendingPathComponent(entry)
                guard seen.insert(fullPath).inserted else { continue }
                let sz = Self.allocatedDirectorySize(atPath: fullPath)
                leftovers.append(AppLeftover(kind: loc.kind, name: entry, path: fullPath, sizeBytes: sz))
            }
        }

        return leftovers.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    public func uninstallApp(_ app: InstalledApp, leftovers: [AppLeftover]) -> CleanExecutionResult {
        let fm = FileManager.default
        var removedCount = 0
        var freedBytes: Int64 = 0
        var errors: [String] = []

        // Trash the .app bundle first
        if fm.fileExists(atPath: app.path) {
            do {
                try fm.trashItem(at: URL(fileURLWithPath: app.path), resultingItemURL: nil)
                removedCount += 1
                freedBytes += app.sizeBytes
            } catch {
                errors.append("\(app.name).app: \(error.localizedDescription)")
            }
        }

        // Trash selected leftovers
        for item in leftovers {
            guard fm.fileExists(atPath: item.path) else { continue }
            do {
                try fm.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                removedCount += 1
                freedBytes += item.sizeBytes
            } catch {
                errors.append("\(item.name): \(error.localizedDescription)")
            }
        }

        return CleanExecutionResult(removedCount: removedCount, freedBytes: freedBytes, errors: errors)
    }

    // MARK: - 3. Optimize

    public static func defaultOptimizeTasks() -> [OptimizeTask] {
        [
            OptimizeTask(
                id: "homebrew-cleanup",
                title: "Homebrew Cleanup & Autoremove",
                subtitle: "Removes old formula versions, stale lock files, and unused dependencies",
                sfSymbol: "mug",
                requiresAdmin: false,
                commandPreview: "brew autoremove && brew cleanup --prune=all"
            ),
            OptimizeTask(
                id: "quicklook-reset",
                title: "Reset QuickLook Thumbnail Cache",
                subtitle: "Fixes stale or broken Finder preview thumbnails",
                sfSymbol: "eye",
                requiresAdmin: false,
                commandPreview: "qlmanage -r && qlmanage -r cache"
            ),
            OptimizeTask(
                id: "launchservices-refresh",
                title: "Refresh LaunchServices & Open With Menu",
                subtitle: "Clears duplicate 'Open With' entries and stale app associations",
                sfSymbol: "arrow.triangle.2.circlepath",
                requiresAdmin: false,
                commandPreview: "lsregister -kill -r -domain local -domain system -domain user"
            ),
            OptimizeTask(
                id: "font-cache",
                title: "Clear User Font Cache",
                subtitle: "Resolves garbled or missing font rendering in apps",
                sfSymbol: "textformat",
                requiresAdmin: false,
                commandPreview: "atsutil databases -removeUser"
            ),
            OptimizeTask(
                id: "dns-flush",
                title: "Flush macOS DNS Cache",
                subtitle: "Clears stale DNS records and restarts mDNSResponder (prompts for password/Touch ID)",
                sfSymbol: "network",
                requiresAdmin: true,
                commandPreview: "dscacheutil -flushcache && killall -HUP mDNSResponder"
            ),
            OptimizeTask(
                id: "spotlight-reindex",
                title: "Rebuild Spotlight Index",
                subtitle: "Triggers a fresh Spotlight search index on startup disk (prompts for password/Touch ID)",
                sfSymbol: "magnifyingglass",
                requiresAdmin: true,
                commandPreview: "mdutil -E /"
            )
        ]
    }

    public func runOptimizeTask(_ task: OptimizeTask) -> OptimizeExecutionResult {
        switch task.id {
        case "homebrew-cleanup":
            guard let brew = Self.findBinary("brew") else {
                return OptimizeExecutionResult(
                    taskID: task.id,
                    succeeded: false,
                    summary: "Homebrew not found",
                    output: "Could not locate brew in /opt/homebrew/bin or /usr/local/bin."
                )
            }
            let (c1, o1) = Self.runShell("\(brew) autoremove && \(brew) cleanup --prune=all")
            return OptimizeExecutionResult(
                taskID: task.id,
                succeeded: c1 == 0,
                summary: c1 == 0 ? "Homebrew cleaned" : "Homebrew cleanup failed",
                output: o1.isEmpty ? "Completed with exit code \(c1)." : o1
            )

        case "quicklook-reset":
            let (code, out) = Self.runShell("/usr/bin/qlmanage -r && /usr/bin/qlmanage -r cache")
            return OptimizeExecutionResult(
                taskID: task.id,
                succeeded: code == 0,
                summary: code == 0 ? "QuickLook cache reset" : "QuickLook reset failed",
                output: out.isEmpty ? "QuickLook server and thumbnail cache refreshed." : out
            )

        case "launchservices-refresh":
            let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
            let (code, out) = Self.runShell("\(lsregister) -r -domain local -domain user")
            return OptimizeExecutionResult(
                taskID: task.id,
                succeeded: code == 0,
                summary: code == 0 ? "LaunchServices refreshed" : "LaunchServices refresh failed",
                output: out.isEmpty ? "LaunchServices registry refreshed." : out
            )

        case "font-cache":
            let (code, out) = Self.runShell("/usr/bin/atsutil databases -removeUser")
            return OptimizeExecutionResult(
                taskID: task.id,
                succeeded: code == 0,
                summary: code == 0 ? "User font cache cleared" : "Font cache clear failed",
                output: out.isEmpty ? "User font databases removed (rebuilt automatically)." : out
            )

        case "dns-flush":
            let (code, out) = Self.runAdminShell("/usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder")
            return OptimizeExecutionResult(
                taskID: task.id,
                succeeded: code == 0,
                summary: code == 0 ? "DNS cache flushed" : "DNS flush cancelled or failed",
                output: out.isEmpty ? "macOS DNS cache flushed and mDNSResponder reloaded." : out
            )

        case "spotlight-reindex":
            let (code, out) = Self.runAdminShell("/usr/bin/mdutil -E /")
            return OptimizeExecutionResult(
                taskID: task.id,
                succeeded: code == 0,
                summary: code == 0 ? "Spotlight reindex started" : "Spotlight reindex cancelled or failed",
                output: out.isEmpty ? "Spotlight index erase triggered; macOS will rebuild in the background." : out
            )

        default:
            return OptimizeExecutionResult(taskID: task.id, succeeded: false, summary: "Unknown task", output: "")
        }
    }

    // MARK: - 4. Analyze (Disk Usage Explorer — Dataless CloudStorage Safe)

    public func analyzeDirectory(at path: String, maxEntries: Int = 80) -> DiskUsageAnalysis {
        let fm = FileManager.default
        let expanded = (path as NSString).expandingTildeInPath
        guard let names = try? fm.contentsOfDirectory(atPath: expanded) else {
            return DiskUsageAnalysis(rootPath: expanded, totalBytes: 0, entries: [], scannedAt: Date())
        }

        var rawEntries: [(name: String, path: String, bytes: Int64, isDir: Bool, count: Int)] = []
        var total: Int64 = 0

        for name in names {
            let fullPath = (expanded as NSString).appendingPathComponent(name)
            var st = stat()
            guard lstat(fullPath, &st) == 0 else { continue }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK { continue } // never follow symlinks into loops

            if mode == S_IFDIR {
                let (bytes, count) = Self.allocatedDirectorySizeAndCount(atPath: fullPath)
                rawEntries.append((name, fullPath, bytes, true, count))
                total += bytes
            } else if mode == S_IFREG {
                // Use allocated disk blocks (st_blocks * 512) so dataless iCloud/Drive files report 0 without downloading
                let allocated = Int64(st.st_blocks) * 512
                let bytes = allocated > 0 ? allocated : Int64(st.st_size)
                rawEntries.append((name, fullPath, bytes, false, 1))
                total += bytes
            }
        }

        rawEntries.sort { $0.bytes > $1.bytes }
        let denom = max(Int64(1), total)
        let mapped = rawEntries.prefix(maxEntries).map { item in
            DiskUsageEntry(
                name: item.name,
                path: item.path,
                sizeBytes: item.bytes,
                isDirectory: item.isDir,
                itemCount: item.count,
                fractionOfParent: Double(item.bytes) / Double(denom)
            )
        }

        return DiskUsageAnalysis(rootPath: expanded, totalBytes: total, entries: mapped, scannedAt: Date())
    }

    // MARK: - 5. Status (System Health Telemetry)

    public func captureSystemHealth() -> SystemHealthSnapshot {
        let cpu = Self.readCPUUsagePercent()
        let cores = ProcessInfo.processInfo.processorCount
        let (memUsed, memTotal, memPressure) = Self.readMemoryStats()
        let swapUsed = Self.readSwapUsedBytes()
        let (diskUsed, diskTotal, diskAvail) = Self.readAPFSDiskStats()
        let thermal = Self.thermalLabel(ProcessInfo.processInfo.thermalState)
        let uptime = ProcessInfo.processInfo.systemUptime
        let (battPct, battStatus) = Self.readBatteryInfo()
        let (topCPU, topMem) = Self.readTopProcesses(limit: 6)

        return SystemHealthSnapshot(
            capturedAt: Date(),
            cpuUsagePercent: cpu,
            cpuCoreCount: cores,
            memoryUsedBytes: memUsed,
            memoryTotalBytes: memTotal,
            memoryPressureLabel: memPressure,
            swapUsedBytes: swapUsed,
            diskUsedBytes: diskUsed,
            diskTotalBytes: diskTotal,
            diskAvailableBytes: diskAvail,
            thermalStateLabel: thermal,
            uptimeSeconds: uptime,
            batteryPercent: battPct,
            batteryStatus: battStatus,
            topCPUProcesses: topCPU,
            topMemoryProcesses: topMem
        )
    }

    // MARK: - Helpers

    private func scanDirectChildren(
        in dir: String,
        categoryID: String,
        minBytes: Int64,
        skipPredicate: (String) -> Bool,
        fm: FileManager
    ) -> [CleanCandidate] {
        guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        var items: [CleanCandidate] = []
        for name in entries {
            if name == ".DS_Store" || skipPredicate(name) { continue }
            let full = (dir as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: full, isDirectory: &isDir) else { continue }
            let bytes = isDir.boolValue ? Self.allocatedDirectorySize(atPath: full) : Self.allocatedFileSize(atPath: full)
            guard bytes >= minBytes else { continue }
            items.append(CleanCandidate(
                name: name,
                path: full,
                sizeBytes: bytes,
                categoryID: categoryID,
                isDirectory: isDir.boolValue
            ))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private func scanNamedPaths(
        _ entries: [(name: String, path: String)],
        categoryID: String,
        minBytes: Int64,
        fm: FileManager
    ) -> [CleanCandidate] {
        var result: [CleanCandidate] = []
        for entry in entries {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: entry.path, isDirectory: &isDir) else { continue }
            let bytes = isDir.boolValue ? Self.allocatedDirectorySize(atPath: entry.path) : Self.allocatedFileSize(atPath: entry.path)
            guard bytes >= minBytes else { continue }
            result.append(CleanCandidate(
                name: entry.name,
                path: entry.path,
                sizeBytes: bytes,
                categoryID: categoryID,
                isDirectory: isDir.boolValue
            ))
        }
        return result.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    public static func allocatedFileSize(atPath path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        let allocated = Int64(st.st_blocks) * 512
        return allocated > 0 ? allocated : Int64(st.st_size)
    }

    public static func allocatedDirectorySize(atPath path: String) -> Int64 {
        allocatedDirectorySizeAndCount(atPath: path).bytes
    }

    private static func allocatedDirectorySizeAndCount(atPath path: String) -> (bytes: Int64, count: Int) {
        var st = stat()
        guard lstat(path, &st) == 0 else { return (0, 0) }
        if (st.st_mode & S_IFMT) == S_IFREG {
            let allocated = Int64(st.st_blocks) * 512
            return (allocated > 0 ? allocated : Int64(st.st_size), 1)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return (0, 0) }

        let url = URL(fileURLWithPath: path, isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else {
            return (0, 0)
        }

        // Wait: for .app bundles we DO want package descendants, so if path ends with .app, walk without skipping packages
        if path.hasSuffix(".app") {
            guard let appEnum = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: keys,
                options: [],
                errorHandler: { _, _ in true }
            ) else { return (0, 0) }
            return sumEnumerator(appEnum)
        }
        return sumEnumerator(enumerator)
    }

    private static func sumEnumerator(_ enumerator: FileManager.DirectoryEnumerator) -> (bytes: Int64, count: Int) {
        var total: Int64 = 0
        var count = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]),
                  vals.isSymbolicLink != true,
                  vals.isRegularFile == true else { continue }
            let sz = Int64(vals.totalFileAllocatedSize ?? vals.fileAllocatedSize ?? 0)
            total += max(0, sz)
            count += 1
        }
        return (total, count)
    }

    private static func findBinary(_ name: String) -> String? {
        for path in ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "/usr/bin/\(name)"] {
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    private static func runShell(_ command: String) -> (Int32, String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-c", command]
        let pipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (proc.terminationStatus, out)
        } catch {
            return (1, error.localizedDescription)
        }
    }

    private static func runAdminShell(_ command: String) -> (Int32, String) {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        let pipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (proc.terminationStatus, out)
        } catch {
            return (1, error.localizedDescription)
        }
    }

    // MARK: - Telemetry Readers

    private static func readCPUUsagePercent() -> Double {
        // Compute instantaneous CPU usage via short delta of Mach host_cpu_load_info
        func sample() -> (user: UInt32, sys: UInt32, idle: UInt32, nice: UInt32)? {
            var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
            var info = host_cpu_load_info_data_t()
            let kr = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                    host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, intPtr, &count)
                }
            }
            guard kr == KERN_SUCCESS else { return nil }
            return (info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3)
        }
        guard let a = sample() else { return 0 }
        usleep(120_000)
        guard let b = sample() else { return 0 }
        let dUser = Double(b.user &- a.user)
        let dSys = Double(b.sys &- a.sys)
        let dIdle = Double(b.idle &- a.idle)
        let dNice = Double(b.nice &- a.nice)
        let total = dUser + dSys + dIdle + dNice
        guard total > 0 else { return 0 }
        return min(100.0, max(0.0, ((dUser + dSys + dNice) / total) * 100.0))
    }

    private static func readMemoryStats() -> (used: Int64, total: Int64, pressure: String) {
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, total, "Unknown") }
        let pageSize = Int64(sysconf(_SC_PAGESIZE))
        let active = Int64(stats.active_count) * pageSize
        let wired = Int64(stats.wire_count) * pageSize
        let compressed = Int64(stats.compressor_page_count) * pageSize
        let used = min(total, active + wired + compressed)
        let frac = total > 0 ? Double(used) / Double(total) : 0
        let pressure: String = frac >= 0.88 ? "High" : (frac >= 0.72 ? "Moderate" : "Normal")
        return (used, total, pressure)
    }

    private static func readSwapUsedBytes() -> Int64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return Int64(usage.xsu_used)
    }

    private static func readAPFSDiskStats() -> (used: Int64, total: Int64, available: Int64) {
        let url = FileManager.default.homeDirectoryForCurrentUser
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        guard let vals = try? url.resourceValues(forKeys: keys),
              let totalInt = vals.volumeTotalCapacity,
              totalInt > 0 else {
            return (0, 0, 0)
        }
        let total = Int64(totalInt)
        let availImp = vals.volumeAvailableCapacityForImportantUsage ?? 0
        let availStd = Int64(vals.volumeAvailableCapacity ?? 0)
        let avail = min(total, max(0, availImp > 0 ? availImp : availStd))
        return (max(0, total - avail), total, avail)
    }

    private static func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Nominal"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Critical"
        @unknown default: return "Nominal"
        }
    }

    private static func readBatteryInfo() -> (percent: Int?, status: String?) {
        let (code, out) = Self.runShell("/usr/bin/pmset -g batt")
        guard code == 0, !out.isEmpty else { return (nil, nil) }
        guard let pctRange = out.range(of: #"(\d{1,3})%"#, options: .regularExpression) else {
            return (nil, "AC Power")
        }
        let pct = Int(out[pctRange].replacingOccurrences(of: "%", with: ""))
        let lower = out.lowercased()
        let status: String
        if lower.contains("charged") { status = "Charged" }
        else if lower.contains("discharging") { status = "On Battery" }
        else if lower.contains("charging") { status = "Charging" }
        else { status = "AC Power" }
        return (pct, status)
    }

    private static func readTopProcesses(limit: Int) -> (cpu: [ProcessUsageItem], mem: [ProcessUsageItem]) {
        let (code, out) = Self.runShell("/bin/ps -axo pid=,pcpu=,rss=,comm=")
        guard code == 0, !out.isEmpty else { return ([], []) }

        var all: [ProcessUsageItem] = []
        for line in out.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count == 4,
                  let pid = Int32(parts[0]),
                  let cpu = Double(parts[1]),
                  let rssKB = Double(parts[2]) else { continue }
            let rawCmd = String(parts[3])
            let name = (rawCmd as NSString).lastPathComponent
            all.append(ProcessUsageItem(pid: pid, name: name, cpuPercent: cpu, memoryMB: rssKB / 1024.0))
        }

        let topCPU = Array(all.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(limit))
        let topMem = Array(all.sorted { $0.memoryMB > $1.memoryMB }.prefix(limit))
        return (topCPU, topMem)
    }
}
