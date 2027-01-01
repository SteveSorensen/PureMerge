import AppKit
@preconcurrency import Quartz

/// Native macOS QuickLook preview coordinator backed by `QLPreviewPanel`.
@MainActor
final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookCoordinator()

    private var previewURLs: [URL] = []

    func togglePreview(for urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard let panel = QLPreviewPanel.shared() else { return }

        if panel.isVisible && previewURLs == urls {
            panel.orderOut(nil)
            return
        }

        previewURLs = urls
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func updatePreviewIfVisible(for urls: [URL]) {
        guard let panel = QLPreviewPanel.shared(), panel.isVisible, !urls.isEmpty else { return }
        previewURLs = urls
        panel.dataSource = self
        panel.reloadData()
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { previewURLs.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let url: URL? = MainActor.assumeIsolated {
            guard index >= 0 && index < previewURLs.count else { return nil }
            return previewURLs[index]
        }
        return url as NSURL?
    }
}

/// High-speed NSImage icon cache avoiding repeated NSWorkspace lookups across 50,000+ rows.
@MainActor
final class IconCache {
    static let shared = IconCache()
    private var byExtension: [String: NSImage] = [:]
    private var folderIcon: NSImage?

    func icon(for path: String, isDirectory: Bool) -> NSImage {
        if isDirectory {
            if let cached = folderIcon { return cached }
            let img = NSWorkspace.shared.icon(forFile: path)
            folderIcon = img
            return img
        }
        let ext = (path as NSString).pathExtension.lowercased()
        let key = ext.isEmpty ? "__no_ext__" : ext
        if let cached = byExtension[key] { return cached }
        let img = NSWorkspace.shared.icon(forFile: path)
        byExtension[key] = img
        return img
    }
}
