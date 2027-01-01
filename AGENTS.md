# MediaManager — Agent Instructions

## Overview

MediaManager is a native macOS Swift 6 application (SwiftUI + AppKit hybrid) for folder comparison, directional sync/mirroring, and file-level hunk merging.

## Architecture & Key Paths

- `Package.swift` — SwiftPM manifest (`MediaManagerCore` library, `MediaManagerApp` executable, `MediaManagerCoreTests` test target).
- `SPEC.md` — Product specification, UI design rules, and phased roadmap.
- `Sources/MediaManagerCore/` — Core engine (`FileSystemProvider`, `CompareEngine`, `ExclusionRuleEngine`, `SyncEngine`, `LineDiffEngine`, `SessionStore`, `ThemeModel`). Keep UI-independent and well-tested.
- `Sources/MediaManagerApp/` — Native macOS SwiftUI + AppKit interface.
- `Tests/MediaManagerCoreTests/` — Swift Testing unit tests.
- `Nexus/Progress Log.md` — Living session hand-off (read at startup, update before finishing).

## Conventions

- **No Git writes:** Never run `git add`, `git commit`, or `git push` unless explicitly requested by the author.
- **Safety first:** All mirror/delete operations default to macOS Trash (`FileManager.trashItem`). Never auto-download dataless CloudStorage/iCloud files during hashing unless explicitly opted in.
- **Build & Test:** Verify changes with `swift test` and `swift build` before wrapping up.
- **Design fidelity:** Preserve the Pure family's crisp macOS native craft—neutral Light/Dark surfaces, dark sidebar default (`#0b0c0e`), auto-contrast luminance for custom surfaces, `32px` / `9px` toolbar & filter controls, and whole-interface Icon & Text scaling.
