import Foundation
import MediaManagerCore

@main
struct MediaManagerCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())

        if args.isEmpty || args.contains("-h") || args.contains("--help") {
            printUsage()
            return
        }

        if args[0] == "drives" {
            let exitCode = await handleDrivesCommand(Array(args.dropFirst()))
            exit(exitCode)
        }

        if args[0] == "rclone" {
            let exitCode = await handleRcloneCommand(Array(args.dropFirst()))
            exit(exitCode)
        }

        if args[0] == "git-config" {
            let apply = args.contains("--apply")
            let exitCode = handleGitConfig(apply: apply)
            exit(exitCode)
        }

        if args[0] == "--drives" {
            let exitCode = launchGUI(arguments: ["--drives"], wait: false)
            exit(exitCode)
        }

        // Launch GUI comparison: mediamanager [--wait] <left> <right>
        let wait = args.contains("--wait") || args.contains("-w")
        let paths = args.filter { !$0.hasPrefix("-") }
        guard paths.count >= 2 else {
            fputs("Error: Expected two paths to compare.\n", stderr)
            printUsage()
            exit(2)
        }

        let left = resolveAbsolutePath(paths[0])
        let right = resolveAbsolutePath(paths[1])
        let exitCode = launchGUI(arguments: ["--compare", left, right], wait: wait)
        exit(exitCode)
    }

    private static func printUsage() {
        print("""
        mediamanager — Media Manager CLI & Headless External Drive Backup Tool

        USAGE:
          mediamanager [--wait] <left> <right>
              Open Media Manager comparing two folders or files. Use --wait for git difftool/mergetool.

          mediamanager --drives
              Open Media Manager directly to the External Drives panel.

          mediamanager drives status
              Show status, mount point, capacity, and /etc/fstab noauto state for registered drives.

          mediamanager drives mount <label-or-uuid>
          mediamanager drives unmount <label-or-uuid> [--force]
          mediamanager drives watch
              Mount all drives tagged as Primary (Watch Mode).

          mediamanager drives unmount-all
              Unmount all currently mounted registered drives.

          mediamanager drives sync <profile-name> [--dry-run] [--keep-mounted] [--allow-mass-delete]
              Run a headless backup profile with pre-flight sentinel & mass-delete safety checks.

          mediamanager rclone status
              Show installed rclone version and configured remotes (e.g. Google Drive).

          mediamanager git-config [--apply]
              Print (or apply globally with --apply) git difftool & mergetool configuration.
        """)
    }

    // MARK: - Headless Drives Commands

    private static func handleDrivesCommand(_ args: [String]) async -> Int32 {
        guard let sub = args.first else {
            printUsage()
            return 2
        }

        let store = ExternalDriveStore()
        let service = ExternalDriveService()
        let fstab = FstabHelper()
        let state = store.load()

        switch sub {
        case "status":
            do {
                let volumes = try await service.discoverVolumes()
                let fstabContents = fstab.readFstabContents()
                if state.drives.isEmpty {
                    print("No registered drives. Register drives in Media Manager → External Drives.")
                } else {
                    for drive in state.drives {
                        let vol = volumes.first { $0.volumeUUID.caseInsensitiveCompare(drive.volumeUUID) == .orderedSame }
                        let statusStr = vol == nil ? "Disconnected" : (vol!.isMounted ? "Mounted (\(vol!.mountPoint ?? ""))" : "Unmounted (Connected)")
                        let noauto = fstab.hasNoAutoRule(volumeUUID: drive.volumeUUID, fstabContents: fstabContents) ? "noauto" : "auto-mount"
                        print("[\(drive.role.rawValue)] \(drive.label) — \(statusStr) · \(noauto) · UUID=\(drive.volumeUUID)")
                    }
                }
                return 0
            } catch {
                fputs("Error: \(error.localizedDescription)\n", stderr)
                return 1
            }

        case "mount":
            guard args.count >= 2 else {
                fputs("Usage: mediamanager drives mount <label-or-uuid>\n", stderr)
                return 2
            }
            let target = args[1]
            let uuid = resolveDriveUUID(target, drives: state.drives)
            do {
                try await service.mountVolume(uuid: uuid)
                print("Mounted \(target) (\(uuid)).")
                return 0
            } catch {
                fputs("Mount failed: \(error.localizedDescription)\n", stderr)
                return 1
            }

        case "unmount":
            guard args.count >= 2 else {
                fputs("Usage: mediamanager drives unmount <label-or-uuid> [--force]\n", stderr)
                return 2
            }
            let target = args[1]
            let force = args.contains("--force")
            let uuid = resolveDriveUUID(target, drives: state.drives)
            do {
                try await service.unmountVolume(uuid: uuid, force: force)
                print("Unmounted \(target) (\(uuid)).")
                return 0
            } catch {
                fputs("Unmount failed: \(error.localizedDescription)\n", stderr)
                return 1
            }

        case "watch":
            let primaries = state.drives.filter { $0.role == .primary }
            guard !primaries.isEmpty else {
                fputs("No drives tagged with role 'Primary'.\n", stderr)
                return 1
            }
            for d in primaries {
                do {
                    try await service.mountVolume(uuid: d.volumeUUID)
                    print("Mounted Primary: \(d.label)")
                } catch {
                    fputs("Failed to mount \(d.label): \(error.localizedDescription)\n", stderr)
                    return 1
                }
            }
            return 0

        case "unmount-all":
            do {
                let volumes = try await service.discoverVolumes()
                for d in state.drives {
                    if volumes.first(where: { $0.volumeUUID.caseInsensitiveCompare(d.volumeUUID) == .orderedSame })?.isMounted == true {
                        try await service.unmountVolume(uuid: d.volumeUUID, force: false)
                        print("Unmounted: \(d.label)")
                    }
                }
                return 0
            } catch {
                fputs("Unmount failed: \(error.localizedDescription)\n", stderr)
                return 1
            }

        case "sync":
            let positional = args.dropFirst().filter { !$0.hasPrefix("-") }
            guard let profileName = positional.first else {
                fputs("Usage: mediamanager drives sync <profile-name> [--dry-run] [--keep-mounted] [--allow-mass-delete]\n", stderr)
                return 2
            }
            guard let profile = state.profiles.first(where: { $0.name.caseInsensitiveCompare(profileName) == .orderedSame }) else {
                fputs("Error: Sync profile '\(profileName)' not found.\n", stderr)
                if !state.profiles.isEmpty {
                    fputs("Available profiles: \(state.profiles.map(\.name).joined(separator: ", "))\n", stderr)
                }
                return 1
            }
            let dryRun = args.contains("--dry-run")
            let keepMounted = args.contains("--keep-mounted")
            let allowMassDelete = args.contains("--allow-mass-delete")

            let orchestrator = DriveSyncOrchestrator(
                driveController: service,
                fileProvider: LocalFileSystemProvider(),
                store: store
            )
            do {
                let log = try await orchestrator.executeBackup(
                    profile: profile,
                    drives: state.drives,
                    dryRun: dryRun,
                    keepMountedOverride: keepMounted,
                    allowMassDelete: allowMassDelete
                ) { progress in
                    if progress.totalFiles > 0 {
                        print("[\(progress.completedFiles)/\(progress.totalFiles)] \(progress.currentPath)")
                    } else {
                        print(progress.phase)
                    }
                }
                print("\(log.outcome.rawValue): \(log.summaryMessage)")
                return log.outcome == .success ? 0 : 1
            } catch {
                fputs("Sync aborted/failed: \(error.localizedDescription)\n", stderr)
                return 1
            }

        default:
            fputs("Unknown drives subcommand: \(sub)\n", stderr)
            printUsage()
            return 2
        }
    }

    private static func resolveDriveUUID(_ input: String, drives: [RegisteredDrive]) -> String {
        if let match = drives.first(where: { $0.label.caseInsensitiveCompare(input) == .orderedSame }) {
            return match.volumeUUID
        }
        return input
    }

    // MARK: - Git Difftool / Mergetool Integration

    private static func handleGitConfig(apply: Bool) -> Int32 {
        let commands: [[String]] = [
            ["config", "--global", "diff.tool", "mediamanager"],
            ["config", "--global", "difftool.mediamanager.cmd", "mediamanager --wait \"$LOCAL\" \"$REMOTE\""],
            ["config", "--global", "difftool.prompt", "false"],
            ["config", "--global", "merge.tool", "mediamanager"],
            ["config", "--global", "mergetool.mediamanager.cmd", "mediamanager --wait \"$LOCAL\" \"$REMOTE\""],
            ["config", "--global", "mergetool.mediamanager.trustExitCode", "true"]
        ]

        if !apply {
            print("# Run these commands (or pass --apply) to configure Git difftool & mergetool:")
            for cmd in commands {
                print("git " + cmd.joined(separator: " "))
            }
            return 0
        }

        for cmd in commands {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            proc.arguments = cmd
            do {
                try proc.run()
                proc.waitUntilExit()
                if proc.terminationStatus != 0 {
                    fputs("git \(cmd.joined(separator: " ")) failed.\n", stderr)
                    return 1
                }
            } catch {
                fputs("Failed to execute git: \(error.localizedDescription)\n", stderr)
                return 1
            }
        }
        print("Configured Git global difftool & mergetool to use mediamanager.")
        return 0
    }

    private static func handleRcloneCommand(_ args: [String]) async -> Int32 {
        let rclone = RcloneService()
        guard rclone.isInstalled else {
            fputs("rclone not found. Install with: brew install rclone\n", stderr)
            return 1
        }
        do {
            let ver = try await rclone.version()
            let remotes = try await rclone.listRemotes()
            print("rclone: \(ver)")
            if remotes.isEmpty {
                print("No remotes configured. Run `rclone config` to add Google Drive.")
            } else {
                for r in remotes {
                    print("  - \(r.rootSpec) (\(r.type))")
                }
            }
            return 0
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    // MARK: - GUI Launcher

    private static func resolveAbsolutePath(_ raw: String) -> String {
        if RcloneEndpoint.isRemotePath(raw) {
            return raw
        }
        let expanded = (raw as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    private static func launchGUI(arguments: [String], wait: Bool) -> Int32 {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/Applications/Media Manager.app",
            "/Applications/Media Manager.app",
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("dist/Media Manager.app").path
        ]

        let appPath = candidates.first { fm.fileExists(atPath: $0) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var openArgs: [String] = []
        if wait { openArgs.append("-W") }
        if let appPath {
            openArgs.append(contentsOf: ["-a", appPath])
        } else {
            openArgs.append(contentsOf: ["-a", "Media Manager"])
        }
        openArgs.append("--args")
        openArgs.append(contentsOf: arguments)
        proc.arguments = openArgs

        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            fputs("Failed to launch Media Manager.app: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }
}
