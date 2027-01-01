# Media Manager

Native macOS folder compare, sync, and file-level merge utility—built in Swift with a clean, Finder-native UX and Beyond Compare–class power.

## Highlights

- **Fast Dual-Pane Folder Compare:** Compare by Size & Modified Date or verified Content (SHA-256), with CloudStorage dataless-file safety (no accidental iCloud / Google Drive downloads).
- **Saved & Recent Sessions:** Single-line sidebar with live difference counts loaded on open, structured `Left → Right` / `Right → Left` / `Two-Way ↔` labels, and unmounted volume alerts.
- **Global & Per-Session Exclusion Rules:** Protect `.DS_Store`, `.git/`, `*.env`, `Archive/`, or custom glob patterns from sync and mirror operations.
- **Safe Directional Sync & Mirror:** Dry-run preview sheet before every bulk operation, with deletions routed to macOS Trash by default.
- **File-Level Diff & Git-Style Hunk Merge:** Double-click any modified text/code/markdown file to inspect line diffs and merge individual hunks left or right.
- **Pure-Style Theme & Scale Engine:** Neutral crisp macOS Light/Dark modes, dark sidebar default, user-tunable diff & surface colors with automatic WCAG luminance contrast, Monochrome Mode, and whole-interface Icon & Text scaling.

## Requirements

- macOS 15.0+ (Apple Silicon or Intel)
- Swift 6 / Xcode

## Building & Running

```bash
swift build
swift test
swift run MediaManagerApp
```

Or open `Package.swift` directly in Xcode and press `⌘R`.

## License

MIT — see [LICENSE](LICENSE).
