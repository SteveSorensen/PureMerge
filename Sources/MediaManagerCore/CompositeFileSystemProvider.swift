import Foundation

/// Transparently routes local `file://` URLs to `LocalFileSystemProvider` and
/// `rclone://` URLs (Google Drive, etc.) to `RcloneService`.
public struct CompositeFileSystemProvider: FileSystemProvider {
    private let local: LocalFileSystemProvider
    private let rclone: RcloneService

    public init(
        local: LocalFileSystemProvider = LocalFileSystemProvider(),
        rclone: RcloneService = RcloneService()
    ) {
        self.local = local
        self.rclone = rclone
    }

    private func isRemote(_ url: URL) -> Bool {
        url.scheme == RcloneEndpoint.scheme
    }

    public func exists(at url: URL) -> Bool {
        isRemote(url) ? rclone.exists(at: url) : local.exists(at: url)
    }

    public func listEntries(
        under root: URL,
        treatBundlesAsFiles: Bool = true,
        pruneRules: [ExclusionRule] = []
    ) throws -> [FileEntry] {
        if isRemote(root) {
            return try rclone.listEntries(under: root, pruneRules: pruneRules)
        }
        return try local.listEntries(under: root, treatBundlesAsFiles: treatBundlesAsFiles, pruneRules: pruneRules)
    }

    public func sha256Hex(of url: URL) throws -> String {
        if isRemote(url) {
            return try rclone.sha256Hex(of: url)
        }
        return try local.sha256Hex(of: url)
    }

    public func copyItem(from source: URL, to destination: URL) throws {
        if isRemote(source) || isRemote(destination) {
            try rclone.copyItem(from: source, to: destination)
        } else {
            try local.copyItem(from: source, to: destination)
        }
    }

    public func trashItem(at url: URL) throws {
        if isRemote(url) {
            try rclone.trashItem(at: url)
        } else {
            try local.trashItem(at: url)
        }
    }
}
