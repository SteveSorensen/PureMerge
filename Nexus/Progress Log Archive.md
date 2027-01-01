# PureMerge — Progress Log Archive

## Session History

- **2027-01-01 — Fix Media Migration `ffmpeg` Terminal Freeze & Add `--start-migration` Launch Flag:** Fixed `MediaMigrationEngine` subprocess handling where `ffmpeg` inherited the parent terminal's stdin and got suspended (`SIGTTIN`/`SIGTTOU`) on the first `>= 3 GB` HEVC transcode (`21 Jump Street 2012.m4v`). Added `-nostdin` to `ffmpeg`, set `standardInput = FileHandle.nullDevice` and `standardOutput = FileHandle.nullDevice` in `runProcess` (and `probeDurationSeconds`), wired `ProcessCancelBox` so task cancellation terminates the active child process, and added `--migration` / `--start-migration` CLI args in `WorkspaceModel.processCommandLineArguments`. Verified `39/39` tests passing and rebuilt `PureMergeApp`.
- **2026-12-31 — Conditional Media Migration & Visual Cloud Evict Modules:** Added `MediaMigrationModels.swift`, `MediaMigrationEngine.swift`, `MediaMigrationView.swift`, `CloudEvictService.swift`, `CloudEvictView.swift`, and `MediaMigrationAndEvictTests.swift` (`39/39` tests across 6 suites passing).
