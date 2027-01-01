import Foundation

public struct FstabHelper: Sendable {
    public let fstabPath: String

    public init(fstabPath: String = "/etc/fstab") {
        self.fstabPath = fstabPath
    }

    /// Reads `/etc/fstab` (read-only). Returns empty string if the file does not yet exist.
    public func readFstabContents() -> String {
        (try? String(contentsOfFile: fstabPath, encoding: .utf8)) ?? ""
    }

    /// Checks whether a given volume UUID has a `noauto` rule configured in the given fstab contents.
    public func hasNoAutoRule(volumeUUID: String, fstabContents: String? = nil) -> Bool {
        let content = fstabContents ?? readFstabContents()
        let targetUUID = volumeUUID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !targetUUID.isEmpty else { return false }

        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 4 else { continue }
            let spec = fields[0].uppercased()
            guard spec == "UUID=\(targetUUID)" else { continue }
            let options = fields[3].lowercased().split(separator: ",")
            if options.contains("noauto") {
                return true
            }
        }
        return false
    }

    /// Normalizes filesystem identifiers reported by `diskutil` for `/etc/fstab`.
    public static func normalizedFilesystem(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "apfs": return "apfs"
        case "exfat": return "exfat"
        case "hfs", "hfs+", "jhfs+", "case-sensitive jhfs+": return "hfs"
        case "msdos", "fat32", "fat": return "msdos"
        case "ntfs": return "ntfs"
        default: return lower.isEmpty ? "apfs" : lower
        }
    }

    /// Generates the exact copy-ready `/etc/fstab` line for a registered drive.
    public func generateLine(volumeUUID: String, filesystemType: String) -> String {
        let cleanUUID = volumeUUID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let fs = Self.normalizedFilesystem(filesystemType)
        return "UUID=\(cleanUUID) none \(fs) rw,noauto"
    }

    /// Brief `sudo vifs` instructions for manual configuration.
    public func vifsInstructions(for volumeUUID: String, filesystemType: String) -> String {
        let line = generateLine(volumeUUID: volumeUUID, filesystemType: filesystemType)
        return """
        1. Open Terminal and run: sudo vifs
        2. Press 'G' then 'o' to add a new line at the bottom.
        3. Paste:
           \(line)
        4. Press Esc, then type :wq and press Return to save safely.
        """
    }

    /// Applies the `noauto` line to `/etc/fstab` via macOS standard admin elevation (`osascript`),
    /// preserving existing lines and backing up `/etc/fstab` first. Never call without explicit user confirmation.
    public func applyNoAutoRuleWithAdminElevation(volumeUUID: String, filesystemType: String) async throws {
        let line = generateLine(volumeUUID: volumeUUID, filesystemType: filesystemType)
        if hasNoAutoRule(volumeUUID: volumeUUID) {
            return
        }

        let timestamp = Int(Date().timeIntervalSince1970)
        let backupPath = "/etc/fstab.mediamanager.bak.\(timestamp)"
        let shellCmd = """
        if [ -f /etc/fstab ]; then cp /etc/fstab '\(backupPath)'; fi; \
        grep -qi 'UUID=\(volumeUUID.uppercased())' /etc/fstab 2>/dev/null || printf '%s\\n' '\(line)' >> /etc/fstab
        """
        try await runAdminShellScript(shellCmd)
    }

    /// Removes the `noauto` rule for this UUID from `/etc/fstab` via macOS standard admin elevation,
    /// backing up `/etc/fstab` first and preserving all other entries.
    public func removeNoAutoRuleWithAdminElevation(volumeUUID: String) async throws {
        if !hasNoAutoRule(volumeUUID: volumeUUID) {
            return
        }

        let cleanUUID = volumeUUID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let timestamp = Int(Date().timeIntervalSince1970)
        let backupPath = "/etc/fstab.mediamanager.bak.\(timestamp)"
        let shellCmd = """
        if [ -f /etc/fstab ]; then cp /etc/fstab '\(backupPath)'; \
        grep -vi 'UUID=\(cleanUUID)' /etc/fstab > /etc/fstab.mediamanager.tmp && mv /etc/fstab.mediamanager.tmp /etc/fstab; fi
        """
        try await runAdminShellScript(shellCmd)
    }

    private func runAdminShellScript(_ shellCmd: String) async throws {
        let escapedShell = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = "do shell script \"\(escapedShell)\" with administrator privileges"

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                proc.arguments = ["-e", appleScript]
                let errPipe = Pipe()
                proc.standardError = errPipe
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(throwing: ExternalDriveError.fstabUpdateFailed(errMsg?.isEmpty == false ? errMsg! : "Admin elevation cancelled or failed."))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
