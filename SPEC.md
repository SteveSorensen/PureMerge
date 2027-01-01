# Media Manager — Product & Architecture Specification

## 1. Vision

Media Manager is a clean-room, open-source (MIT) native macOS application for folder comparison, directional sync/mirroring, and file-level hunk merging. It pairs Beyond Compare–class power with a crisp, modern macOS Finder-native UX and the Pure app family's tunable theme & scale craft.

## 2. Architecture

### Package Layout (SwiftPM)
- **`Sources/MediaManagerCore/`** — Platform-independent Swift 6 engine (fully unit-tested):
  - `FileSystemProvider.swift` — Protocol abstraction for filesystem operations (`LocalFileSystemProvider` in v1; clean seam for SFTP, FTP, WebDAV, and S3 in v2).
  - `Models.swift` — `CompareSession`, `SyncDirection`, `CompareMode`, `ExclusionRule`, `DiffNode`, `DiffStatus`, `SyncOperation`, `SyncPlan`.
  - `ExclusionRuleEngine.swift` — Glob & path-suffix matching separating Global Default Rules from Per-Session Overrides.
  - `CompareEngine.swift` — Parallel directory walker (`TaskGroup`), metadata comparison (Size + Modified Date), SHA-256 streaming content hashing (`CryptoKit`), symlink safety, macOS bundle handling, and CloudStorage dataless-file detection.
  - `SyncEngine.swift` — Dry-run `SyncPlan` builder (`syncRight`, `syncLeft`, `mirrorRight`, single-item & multi-select) and safe executor (`FileManager.trashItem` for deletions, atomic copy/overwrite, progress & cancellation).
  - `LineDiffEngine.swift` — LCS/Myers line-level diff and hunk model supporting per-hunk left↔right merge and save.
  - `AIService.swift` — Optional BYOK AI assistant (`Google Gemini`, `OpenAI`, `Anthropic Claude`, `Local Ollama`) with macOS Keychain API key storage (`KeychainStore`), powering `Explain Diff`, `Smart Merge`, `Audit Risks`, and natural-language exclusion rules (strictly opt-in, zero background transmission).
  - `SessionStore.swift` — JSON persistence for Saved Sessions, Recent Comparisons, Global Rules, and Security-Scoped Bookmarks.
  - `ThemeModel.swift` — Tunable colors (Diff Colors + Surfaces), relative-luminance auto-contrast helper, Monochrome Mode, Monochrome Sidebar, Subtle Row Tints, and whole-interface Icon & Text scaling.
- **`Sources/MediaManagerApp/`** — Native macOS SwiftUI + AppKit UI:
  - Full-height resizable dark sidebar (`190px`–`420px`) with floating circular `<` / `>` edge toggle, single-line session rows (`[icon] [count] Left → Right`), inline dual-label rename (directional arrow locked to `SyncDirection`), right-click context menu, and `+ Session` button.
  - Unified `52px` toolbar with matching `9px` / `32px` controls: `[9 | ≠ 4 | ◧ 3 | = 2]` segmented view filter, `Content (SHA-256) ▾` comparison mode picker, `Sync Left | Sync Right | Mirror` divided action bar, and Sliders (`View | Theme & Colors`) popover.
  - Path bar (clickable path + `19×19` folder picker popover with Quick Folders & `NSOpenPanel` + staggered-chevron Swap Sides button).
  - Filter strip (`32px` expandable magnifying-glass Search, `4 Rules ▾` popover with Global Defaults + This Session, and `Show Excluded` toggle).
  - Synchronized dual-pane Finder-style tree (`NSWorkspace.shared.icon(forFile:)`, inset rounded rows, alternating striping, center action gutter, multi-select, row right-click menu, QuickLook `Space`, and double-click to File Diff & Hunk Merge).
  - Flush `52px` status bar (`● 4 Modified · ● 2 Left · ● 1 Right · ● 3 Excluded` + timing/progress + Cancel).

## 3. Milestones

- **Phase 1 (Foundation & Core Engine):** Package scaffold, `MediaManagerCore` models, `LocalFileSystemProvider`, `ExclusionRuleEngine`, `CompareEngine` (Fast + SHA-256 + dataless detection), `SyncEngine` (Dry-Run + Trash-safe execution), `LineDiffEngine`, unit tests.
- **Phase 2 (macOS Shell & Folder Compare UI):** Main window, resizable dark sidebar with live startup diff counts, toolbar, path pickers, Rules popover, View/Theme & Colors popover, synchronized dual-pane folder list, Dry-Run Sync sheet.
- **Phase 3 (File Diff & Hunk Merge + macOS Polish):** Double-click side-by-side file diff & hunk merge view, QuickLook (`Space`), row multi-select & context menu, Security-Scoped Bookmarks, progress bar & cancellation, app icon bundling.
- **Phase 4 (v2 Beyond Compare Parity):** Remote `FileSystemProvider`s (SFTP / FTP / WebDAV / S3), 3-way merge, archive inspection (`.zip`), image/hex diff, CLI (`mediamanager`) & `git difftool`/`mergetool`.
