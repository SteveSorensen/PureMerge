import DiskArbitration
import Foundation

public enum ExternalDriveError: LocalizedError, Sendable {
    case diskutilFailed(String)
    case volumeBusy(mountPoint: String, blockers: [VolumeBlocker])
    case driveNotFound(String)
    case fstabUpdateFailed(String)

    public var errorDescription: String? {
        switch self {
        case .diskutilFailed(let msg):
            return msg
        case .volumeBusy(let mountPoint, let blockers):
            if blockers.isEmpty {
                return "Volume at \(mountPoint) is currently busy and could not be unmounted."
            }
            let names = blockers.prefix(4).map { "\($0.processName) (PID \($0.pid))" }.joined(separator: ", ")
            return "Volume is busy. Blocking processes: \(names)"
        case .driveNotFound(let uuid):
            return "Drive with UUID \(uuid) is not currently connected."
        case .fstabUpdateFailed(let msg):
            return msg
        }
    }
}

public protocol ExternalDriveControlling: Sendable {
    func discoverVolumes() async throws -> [DiscoveredVolume]
    func mountVolume(uuid: String) async throws
    func unmountVolume(uuid: String, force: Bool) async throws
    func ejectVolume(uuid: String) async throws
    func detectBlockers(mountPoint: String) async -> [VolumeBlocker]
}

public struct ExternalDriveService: ExternalDriveControlling {
    public init() {}

    public func discoverVolumes() async throws -> [DiscoveredVolume] {
        let listData = try await runProcess("/usr/sbin/diskutil", arguments: ["list", "-plist"])
        guard let plist = try PropertyListSerialization.propertyList(from: listData, format: nil) as? [String: Any],
              let allDisks = plist["AllDisks"] as? [String] else {
            return []
        }

        // Inspect candidate partitions / APFS volumes concurrently off the main actor
        let candidateNodes = allDisks.filter { node in
            // Skip whole-disk identifiers like disk0, disk1 (keep partitions like disk4s1, disk5s2)
            node.contains("s")
        }

        var volumes: [DiscoveredVolume] = []
        await withTaskGroup(of: DiscoveredVolume?.self) { group in
            for node in candidateNodes {
                group.addTask {
                    try? await Self.inspectVolume(deviceNode: node)
                }
            }
            for await vol in group {
                if let vol {
                    volumes.append(vol)
                }
            }
        }

        // Deduplicate by UUID and sort external drives first, then alphabetically
        var byUUID: [String: DiscoveredVolume] = [:]
        for v in volumes {
            byUUID[v.volumeUUID.uppercased()] = v
        }
        return byUUID.values.sorted { a, b in
            if a.isExternal != b.isExternal { return a.isExternal && !b.isExternal }
            return a.volumeName.localizedCaseInsensitiveCompare(b.volumeName) == .orderedAscending
        }
    }

    private static func inspectVolume(deviceNode: String) async throws -> DiscoveredVolume? {
        let data = try await runProcessStatic("/usr/sbin/diskutil", arguments: ["info", "-plist", deviceNode])
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }

        guard let uuid = (info["VolumeUUID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !uuid.isEmpty else {
            return nil
        }

        let volumeName = (info["VolumeName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let mountPointRaw = (info["MountPoint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let mountPoint = (mountPointRaw?.isEmpty == false) ? mountPointRaw : nil
        let isMounted = mountPoint != nil
        let isInternal = (info["Internal"] as? Bool) ?? true
        let isExternal = !isInternal
        let busProtocol = (info["BusProtocol"] as? String) ?? ""
        let virtualOrPhysical = (info["VirtualOrPhysical"] as? String) ?? ""
        let volumeRoles = (info["APFSVolumeRoles"] as? [String]) ?? []

        if shouldExcludeVolume(
            volumeName: volumeName,
            mountPoint: mountPoint,
            isExternal: isExternal,
            busProtocol: busProtocol,
            virtualOrPhysical: virtualOrPhysical,
            apfsRoles: volumeRoles
        ) {
            return nil
        }

        let fsRaw = (info["FilesystemType"] as? String)
            ?? (info["FilesystemName"] as? String)
            ?? "apfs"
        let fs = FstabHelper.normalizedFilesystem(fsRaw)

        let totalSize = (info["TotalSize"] as? NSNumber)?.int64Value
            ?? (info["Size"] as? NSNumber)?.int64Value
        let freeSpace = (info["APFSContainerFree"] as? NSNumber)?.int64Value
            ?? (info["VolumeFreeSpace"] as? NSNumber)?.int64Value
            ?? (info["FreeSpace"] as? NSNumber)?.int64Value

        return DiscoveredVolume(
            volumeUUID: uuid.uppercased(),
            deviceNode: "/dev/\(deviceNode)",
            volumeName: volumeName.isEmpty ? deviceNode : volumeName,
            filesystemType: fs,
            mountPoint: mountPoint,
            isMounted: isMounted,
            isExternal: isExternal,
            totalCapacityBytes: totalSize,
            availableCapacityBytes: freeSpace
        )
    }

    /// Excludes internal drives (e.g. Macintosh HD), macOS system/virtual/Simulator disk images,
    /// and Time Machine backup volumes so External Drives only shows safe physical external storage.
    public static func shouldExcludeVolume(
        volumeName: String,
        mountPoint: String?,
        isExternal: Bool,
        busProtocol: String = "",
        virtualOrPhysical: String = "",
        apfsRoles: [String] = []
    ) -> Bool {
        // 1. Never show internal drives (Macintosh HD, internal Data/Preboot/Recovery/VM)
        if !isExternal { return true }

        // 2. Skip macOS system APFS roles & hidden volumes
        let ignoredSystemNames: Set<String> = [
            "Preboot", "Recovery", "VM", "Update", "xART", "iSCPreboot", "Hardware", "EFI", "Macintosh HD"
        ]
        if ignoredSystemNames.contains(volumeName) { return true }

        // 3. Skip virtual / disk-image mounts (Xcode iOS Simulators, DMGs, cryptexes)
        if virtualOrPhysical.caseInsensitiveCompare("Virtual") == .orderedSame { return true }
        if busProtocol.localizedCaseInsensitiveContains("Disk Image") { return true }
        if volumeName.localizedCaseInsensitiveContains("Simulator") { return true }
        if let mp = mountPoint {
            if mp == "/"
                || mp.hasPrefix("/System/")
                || mp.hasPrefix("/private/")
                || mp.hasPrefix("/Library/Developer/") {
                return true
            }
        }

        // 4. Never interfere with Time Machine backup volumes
        if volumeName.localizedCaseInsensitiveContains("Time Machine") { return true }
        if apfsRoles.contains(where: { $0.caseInsensitiveCompare("Backup") == .orderedSame }) { return true }
        if let mp = mountPoint, mp.localizedCaseInsensitiveContains("Time Machine") { return true }

        return false
    }

    public func mountVolume(uuid: String) async throws {
        let cleanUUID = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await runProcess("/usr/sbin/diskutil", arguments: ["mount", cleanUUID])
    }

    public func unmountVolume(uuid: String, force: Bool = false) async throws {
        let cleanUUID = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
        let args = force ? ["unmount", "force", cleanUUID] : ["unmount", cleanUUID]
        do {
            _ = try await runProcess("/usr/sbin/diskutil", arguments: args)
        } catch {
            // If standard unmount failed, check whether the volume is still mounted and inspect blockers
            if !force,
               let volumes = try? await discoverVolumes(),
               let vol = volumes.first(where: { $0.volumeUUID.caseInsensitiveCompare(cleanUUID) == .orderedSame }),
               let mountPoint = vol.mountPoint {
                let blockers = await detectBlockers(mountPoint: mountPoint)
                throw ExternalDriveError.volumeBusy(mountPoint: mountPoint, blockers: blockers)
            }
            throw error
        }
    }

    public func ejectVolume(uuid: String) async throws {
        let cleanUUID = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await runProcess("/usr/sbin/diskutil", arguments: ["eject", cleanUUID])
        } catch {
            if let volumes = try? await discoverVolumes(),
               let vol = volumes.first(where: { $0.volumeUUID.caseInsensitiveCompare(cleanUUID) == .orderedSame }),
               let mountPoint = vol.mountPoint {
                let blockers = await detectBlockers(mountPoint: mountPoint)
                throw ExternalDriveError.volumeBusy(mountPoint: mountPoint, blockers: blockers)
            }
            throw error
        }
    }

    public func detectBlockers(mountPoint: String) async -> [VolumeBlocker] {
        guard let data = try? await runProcess("/usr/sbin/lsof", arguments: ["-F", "pcn", "+D", mountPoint], allowNonZeroExit: true),
              let output = String(data: data, encoding: .utf8) else {
            return []
        }
        return Self.parseLsofFieldOutput(output)
    }

    /// Parses `lsof -F pcn` output into deduplicated blocking processes.
    public static func parseLsofFieldOutput(_ output: String) -> [VolumeBlocker] {
        var currentPID: Int?
        var currentCmd: String?
        var seenPIDs = Set<Int>()
        var blockers: [VolumeBlocker] = []

        for line in output.components(separatedBy: .newlines) {
            guard let prefix = line.first else { continue }
            let value = String(line.dropFirst())
            switch prefix {
            case "p":
                currentPID = Int(value)
                currentCmd = nil
            case "c":
                currentCmd = value
            case "n":
                if let pid = currentPID, let cmd = currentCmd, seenPIDs.insert(pid).inserted {
                    blockers.append(VolumeBlocker(pid: pid, processName: cmd, openPath: value))
                }
            default:
                continue
            }
        }
        return blockers.sorted { $0.processName.localizedCaseInsensitiveCompare($1.processName) == .orderedAscending }
    }

    private func runProcess(_ path: String, arguments: [String], allowNonZeroExit: Bool = false) async throws -> Data {
        try await Self.runProcessStatic(path, arguments: arguments, allowNonZeroExit: allowNonZeroExit)
    }

    private static func runProcessStatic(_ path: String, arguments: [String], allowNonZeroExit: Bool = false) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: path)
                proc.arguments = arguments
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()

                    if proc.terminationStatus == 0 || allowNonZeroExit {
                        continuation.resume(returning: outData)
                    } else {
                        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let outText = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let detail = (errText?.isEmpty == false ? errText : outText) ?? "Command exited with status \(proc.terminationStatus)"
                        continuation.resume(throwing: ExternalDriveError.diskutilFailed(detail))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

/// Real-time DiskArbitration watcher so mounts/unmounts from Finder or Disk Utility refresh UI immediately.
public final class DiskArbitrationObserver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.stevesorensen.MediaManager.diskArbitration")
    private var session: DASession?
    private let onChange: @Sendable () -> Void
    private var debounceWorkItem: DispatchWorkItem?

    public init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    public func start() {
        guard session == nil else { return }
        guard let daSession = DASessionCreate(kCFAllocatorDefault) else { return }
        self.session = daSession

        let context = Unmanaged.passUnretained(self).toOpaque()
        let appeared: DADiskAppearedCallback = { _, ctx in
            guard let ctx else { return }
            let observer = Unmanaged<DiskArbitrationObserver>.fromOpaque(ctx).takeUnretainedValue()
            observer.scheduleNotify()
        }
        let disappeared: DADiskDisappearedCallback = { _, ctx in
            guard let ctx else { return }
            let observer = Unmanaged<DiskArbitrationObserver>.fromOpaque(ctx).takeUnretainedValue()
            observer.scheduleNotify()
        }
        let changed: DADiskDescriptionChangedCallback = { _, _, ctx in
            guard let ctx else { return }
            let observer = Unmanaged<DiskArbitrationObserver>.fromOpaque(ctx).takeUnretainedValue()
            observer.scheduleNotify()
        }

        DARegisterDiskAppearedCallback(daSession, nil, appeared, context)
        DARegisterDiskDisappearedCallback(daSession, nil, disappeared, context)
        DARegisterDiskDescriptionChangedCallback(daSession, nil, nil, changed, context)
        DASessionSetDispatchQueue(daSession, queue)
    }

    public func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        if let daSession = session {
            DASessionSetDispatchQueue(daSession, nil)
            session = nil
        }
    }

    private func scheduleNotify() {
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.onChange()
        }
        debounceWorkItem = item
        queue.asyncAfter(deadline: .now() + 0.35, execute: item)
    }
}
