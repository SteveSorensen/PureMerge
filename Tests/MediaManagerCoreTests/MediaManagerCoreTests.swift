import Foundation
import MediaManagerCore
import Testing

/// Creates realistic nested Left/Right mock folder trees with diffs, orphans,
/// same-timestamp content differences, symlinks, and excluded files for automated testing.
struct MockWorkspaceFixture {
    let rootURL: URL
    let leftURL: URL
    let rightURL: URL

    init() throws {
        let fm = FileManager.default
        self.rootURL = fm.temporaryDirectory.appendingPathComponent("MediaManagerFixture-\(UUID().uuidString)")
        self.leftURL = rootURL.appendingPathComponent("Phoenix-Vault")
        self.rightURL = rootURL.appendingPathComponent("Sandbox-Vault")

        try fm.createDirectory(at: leftURL.appendingPathComponent("Chapters"), withIntermediateDirectories: true)
        try fm.createDirectory(at: leftURL.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        try fm.createDirectory(at: rightURL.appendingPathComponent("Chapters"), withIntermediateDirectories: true)

        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let newerDate = baseDate.addingTimeInterval(3600)

        // 1. Identical file in nested subfolder
        let sameL = leftURL.appendingPathComponent("Chapters/01-Opening.md")
        let sameR = rightURL.appendingPathComponent("Chapters/01-Opening.md")
        try "# Opening\nSame text.\n".write(to: sameL, atomically: true, encoding: .utf8)
        try "# Opening\nSame text.\n".write(to: sameR, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: baseDate], ofItemAtPath: sameL.path)
        try fm.setAttributes([.modificationDate: baseDate], ofItemAtPath: sameR.path)

        // 2. Modified file (Left newer, different size & content)
        let modL = leftURL.appendingPathComponent("Chapters/02-The-Signal.md")
        let modR = rightURL.appendingPathComponent("Chapters/02-The-Signal.md")
        try "Line 1\nLeft updated signal.\nLine 3\nAdded line.\n".write(to: modL, atomically: true, encoding: .utf8)
        try "Line 1\nRight older signal.\nLine 3\n".write(to: modR, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: newerDate], ofItemAtPath: modL.path)
        try fm.setAttributes([.modificationDate: baseDate], ofItemAtPath: modR.path)

        // 3. Same size & same timestamp, different content (only caught by SHA-256!)
        let hashL = leftURL.appendingPathComponent("Chapters/checksum.txt")
        let hashR = rightURL.appendingPathComponent("Chapters/checksum.txt")
        try "AAAA-1111".write(to: hashL, atomically: true, encoding: .utf8)
        try "BBBB-2222".write(to: hashR, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: baseDate], ofItemAtPath: hashL.path)
        try fm.setAttributes([.modificationDate: baseDate], ofItemAtPath: hashR.path)

        // 4. Left-only orphan
        try "New chapter 3".write(to: leftURL.appendingPathComponent("Chapters/03-Threshold.md"), atomically: true, encoding: .utf8)

        // 5. Right-only orphan
        try "Scratch note".write(to: rightURL.appendingPathComponent("Chapters/04-Test-Scratch.md"), atomically: true, encoding: .utf8)

        // 6. Excluded files (.DS_Store, *.env, Archive/)
        try "ds".write(to: leftURL.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        try "API_KEY=sandbox".write(to: rightURL.appendingPathComponent("sandbox.env"), atomically: true, encoding: .utf8)
        try "old draft".write(to: leftURL.appendingPathComponent("Archive/2024.md"), atomically: true, encoding: .utf8)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

@Suite("MediaManagerCore Automated Suite")
struct MediaManagerCoreTests {

    @Test("Exclusion rules match globs, comma-lists, and directory suffixes")
    func exclusionRulesMatching() {
        let engine = ExclusionRuleEngine()
        let rules = [
            ExclusionRule(pattern: ".DS_Store", isEnabled: true, scope: .global),
            ExclusionRule(pattern: "*.env, *.local", isEnabled: true, scope: .session),
            ExclusionRule(pattern: "Archive/", isEnabled: true, scope: .session),
            ExclusionRule(pattern: "*.draft.md", isEnabled: false, scope: .session)
        ]

        #expect(engine.matchingPattern(relativePath: "Chapters/.DS_Store", isDirectory: false, rules: rules) == ".DS_Store")
        #expect(engine.matchingPattern(relativePath: "sandbox.env", isDirectory: false, rules: rules) == "*.env, *.local")
        #expect(engine.matchingPattern(relativePath: "Archive/2024.md", isDirectory: false, rules: rules) == "Archive/")
        #expect(engine.matchingPattern(relativePath: "outline.draft.md", isDirectory: false, rules: rules) == nil)
    }

    @Test("Size & Date mode skips same-size/same-date content diff, while SHA-256 catches it")
    func compareModesFastVsContentHash() async throws {
        let fixture = try MockWorkspaceFixture()
        defer { fixture.cleanup() }

        let rules = [
            ExclusionRule(pattern: ".DS_Store", isEnabled: true, scope: .global),
            ExclusionRule(pattern: "*.env", isEnabled: true, scope: .session),
            ExclusionRule(pattern: "Archive/", isEnabled: true, scope: .session)
        ]
        let engine = CompareEngine()

        let fastResult = try await engine.compare(leftRoot: fixture.leftURL, rightRoot: fixture.rightURL, mode: .sizeAndDate, rules: rules)
        #expect(fastResult.sameCount == 2)      // 01-Opening.md + checksum.txt
        #expect(fastResult.modifiedCount == 1)  // 02-The-Signal.md
        #expect(fastResult.leftOnlyCount == 1)  // 03-Threshold.md
        #expect(fastResult.rightOnlyCount == 1) // 04-Test-Scratch.md
        #expect(fastResult.excludedCount == 3)  // .DS_Store, sandbox.env, Archive/2024.md

        let hashResult = try await engine.compare(leftRoot: fixture.leftURL, rightRoot: fixture.rightURL, mode: .contentHash, rules: rules)
        #expect(hashResult.sameCount == 1)      // 01-Opening.md only
        #expect(hashResult.modifiedCount == 2)  // 02-The-Signal.md + checksum.txt
        #expect(hashResult.totalDifferences == 4)
    }

    @Test("Sync Right updates modified & left-only files without deleting right-only or excluded files")
    func syncRightPreservesOrphansAndProtectedFiles() async throws {
        let fixture = try MockWorkspaceFixture()
        defer { fixture.cleanup() }

        let rules = [
            ExclusionRule(pattern: ".DS_Store", isEnabled: true, scope: .global),
            ExclusionRule(pattern: "*.env", isEnabled: true, scope: .session),
            ExclusionRule(pattern: "Archive/", isEnabled: true, scope: .session)
        ]
        let compareEngine = CompareEngine()
        let syncEngine = SyncEngine()

        let initial = try await compareEngine.compare(leftRoot: fixture.leftURL, rightRoot: fixture.rightURL, mode: .contentHash, rules: rules)
        let plan = syncEngine.buildPlan(mode: .overwriteRight, result: initial, leftRoot: fixture.leftURL, rightRoot: fixture.rightURL)

        #expect(plan.operations.count == 3) // 2 modified + 1 left-only
        #expect(plan.protectedCount == 3)

        try await syncEngine.execute(plan: plan)

        let fm = FileManager.default
        #expect(fm.fileExists(atPath: fixture.rightURL.appendingPathComponent("Chapters/03-Threshold.md").path))
        #expect(fm.fileExists(atPath: fixture.rightURL.appendingPathComponent("Chapters/04-Test-Scratch.md").path))
        #expect(fm.fileExists(atPath: fixture.rightURL.appendingPathComponent("sandbox.env").path))
        #expect(!fm.fileExists(atPath: fixture.rightURL.appendingPathComponent("Archive/2024.md").path))

        let post = try await compareEngine.compare(leftRoot: fixture.leftURL, rightRoot: fixture.rightURL, mode: .contentHash, rules: rules)
        #expect(post.modifiedCount == 0)
        #expect(post.leftOnlyCount == 0)
        #expect(post.rightOnlyCount == 1)
    }

    @Test("Mirror Left -> Right trashes right-only files while protecting excluded files like *.env")
    func mirrorRightProtectsExcludedFiles() async throws {
        let fixture = try MockWorkspaceFixture()
        defer { fixture.cleanup() }

        let rules = [
            ExclusionRule(pattern: ".DS_Store", isEnabled: true, scope: .global),
            ExclusionRule(pattern: "*.env", isEnabled: true, scope: .session),
            ExclusionRule(pattern: "Archive/", isEnabled: true, scope: .session)
        ]
        let compareEngine = CompareEngine()
        let syncEngine = SyncEngine()

        let initial = try await compareEngine.compare(leftRoot: fixture.leftURL, rightRoot: fixture.rightURL, mode: .contentHash, rules: rules)
        let plan = syncEngine.buildPlan(mode: .mirrorRight, result: initial, leftRoot: fixture.leftURL, rightRoot: fixture.rightURL)

        #expect(plan.operations.count == 4) // 2 modified + 1 left-only + 1 right-only trash
        #expect(plan.operations.contains(where: { $0.kind == .trashRight && $0.name == "04-Test-Scratch.md" }))

        try await syncEngine.execute(plan: plan)

        let fm = FileManager.default
        #expect(!fm.fileExists(atPath: fixture.rightURL.appendingPathComponent("Chapters/04-Test-Scratch.md").path))
        // Protected sandbox.env MUST survive mirror!
        #expect(fm.fileExists(atPath: fixture.rightURL.appendingPathComponent("sandbox.env").path))

        let post = try await compareEngine.compare(leftRoot: fixture.leftURL, rightRoot: fixture.rightURL, mode: .contentHash, rules: rules)
        #expect(post.totalDifferences == 0)
    }

    @Test("Mirror Right removes orphaned right-only folders (including empty nested folders) while keeping folders with excluded files")
    func mirrorRightRemovesOrphanEmptyFolders() async throws {
        let fixture = try MockWorkspaceFixture()
        defer { fixture.cleanup() }
        let fm = FileManager.default

        // Create right-only folder tree with a file + an already-empty subfolder
        let orphanNested = fixture.rightURL.appendingPathComponent("Pure Tasks/Brazzai", isDirectory: true)
        let orphanEmpty = fixture.rightURL.appendingPathComponent("Pure Tasks/Finance", isDirectory: true)
        try fm.createDirectory(at: orphanNested, withIntermediateDirectories: true)
        try fm.createDirectory(at: orphanEmpty, withIntermediateDirectories: true)
        try "task".write(to: orphanNested.appendingPathComponent("001.md"), atomically: true, encoding: .utf8)

        // Create a right-only folder that contains an excluded *.env file (must be preserved!)
        let protectedDir = fixture.rightURL.appendingPathComponent("ProtectedFolder", isDirectory: true)
        try fm.createDirectory(at: protectedDir, withIntermediateDirectories: true)
        try "SECRET=1".write(to: protectedDir.appendingPathComponent("local.env"), atomically: true, encoding: .utf8)
        try "temp".write(to: protectedDir.appendingPathComponent("temp.txt"), atomically: true, encoding: .utf8)

        let rules = [
            ExclusionRule(pattern: ".DS_Store", isEnabled: true, scope: .global),
            ExclusionRule(pattern: "*.env", isEnabled: true, scope: .session),
            ExclusionRule(pattern: "Archive/", isEnabled: true, scope: .session)
        ]
        let compareEngine = CompareEngine()
        let syncEngine = SyncEngine()

        let initial = try await compareEngine.compare(leftRoot: fixture.leftURL, rightRoot: fixture.rightURL, mode: .contentHash, rules: rules)
        let plan = syncEngine.buildPlan(mode: .mirrorRight, result: initial, leftRoot: fixture.leftURL, rightRoot: fixture.rightURL)
        try await syncEngine.execute(plan: plan)

        // Pure Tasks and all its subfolders must be completely gone
        #expect(!fm.fileExists(atPath: fixture.rightURL.appendingPathComponent("Pure Tasks").path))
        // ProtectedFolder's non-excluded file is trashed, but folder + local.env survive
        #expect(!fm.fileExists(atPath: protectedDir.appendingPathComponent("temp.txt").path))
        #expect(fm.fileExists(atPath: protectedDir.appendingPathComponent("local.env").path))
    }

    @Test("Two-Way Sync copies orphans and newer files in both directions while protecting excluded files")
    func twoWaySyncBothDirections() async throws {
        let fixture = try MockWorkspaceFixture()
        defer { fixture.cleanup() }

        let rules = [
            ExclusionRule(pattern: ".DS_Store", isEnabled: true, scope: .global),
            ExclusionRule(pattern: "*.env", isEnabled: true, scope: .session),
            ExclusionRule(pattern: "Archive/", isEnabled: true, scope: .session)
        ]
        let compareEngine = CompareEngine()
        let syncEngine = SyncEngine()

        let initial = try await compareEngine.compare(leftRoot: fixture.leftURL, rightRoot: fixture.rightURL, mode: .contentHash, rules: rules)
        let plan = syncEngine.buildPlan(mode: .twoWay, result: initial, leftRoot: fixture.leftURL, rightRoot: fixture.rightURL)

        #expect(plan.operations.contains(where: { $0.kind == .copyRight && $0.name == "03-Threshold.md" }))
        #expect(plan.operations.contains(where: { $0.kind == .copyLeft && $0.name == "04-Test-Scratch.md" }))

        try await syncEngine.execute(plan: plan)

        let post = try await compareEngine.compare(leftRoot: fixture.leftURL, rightRoot: fixture.rightURL, mode: .contentHash, rules: rules)
        #expect(post.totalDifferences == 0)
        #expect(FileManager.default.fileExists(atPath: fixture.leftURL.appendingPathComponent("Chapters/04-Test-Scratch.md").path))
        #expect(FileManager.default.fileExists(atPath: fixture.rightURL.appendingPathComponent("Chapters/03-Threshold.md").path))
    }

    @Test("LineDiffEngine produces hunks and supports merging individual hunks")
    func lineDiffAndHunkMerge() {
        let engine = LineDiffEngine()
        let left = "line 1\nleft change\nline 3\nnew line 4"
        let right = "line 1\nright change\nline 3"

        var hunks = engine.diff(leftText: left, rightText: right)
        let nonContext = hunks.filter { $0.kind != .context }
        #expect(nonContext.count == 2)

        for idx in hunks.indices where hunks[idx].kind != .context {
            hunks[idx].rightLines = hunks[idx].leftLines
            hunks[idx].kind = .merged
        }
        #expect(engine.renderRight(from: hunks) == left)
    }

    @Test("LineDiffEngine supports intra-line token highlights and ignore options")
    func intraLineDiffAndCompareOptions() {
        let engine = LineDiffEngine()

        // Intra-line highlights isolate only the changed tokens
        let (leftSegs, rightSegs) = engine.intraLineDiff(
            left: "let timeout = 5",
            right: "let timeout = 15"
        )
        #expect(leftSegs.contains(where: { $0.isChanged && $0.text == "5" }))
        #expect(rightSegs.contains(where: { $0.isChanged && $0.text == "15" }))
        #expect(leftSegs.contains(where: { !$0.isChanged && $0.text.contains("timeout") }))

        // Ignore whitespace & case treats formatting/casing-only diffs as context
        let opts = TextCompareOptions(ignoreWhitespace: true, ignoreCase: true, ignoreLineEndings: true)
        let hunks = engine.diff(leftText: "  Hello   World\r\n", rightText: "hello world\n", options: opts)
        #expect(hunks.allSatisfy { $0.kind == .context })
    }

    @Test("Update Right skips newer Right files while Overwrite Right overwrites them")
    func updateRightVsOverwriteRight() {
        #expect(SyncEngine.plannedAction(for: .modifiedRightNewer, mode: .updateRight) == nil)
        #expect(SyncEngine.plannedAction(for: .modifiedLeftNewer, mode: .updateRight) == .updateRight)
        #expect(SyncEngine.plannedAction(for: .modifiedRightNewer, mode: .overwriteRight) == .updateRight)
        #expect(SyncEngine.plannedAction(for: .rightOnly, mode: .mirrorRight) == .trashRight)
        #expect(SyncEngine.plannedAction(for: .leftOnly, mode: .mirrorLeft) == .trashLeft)
    }

    @Test("CSVDiffEngine parses quoted commas/quotes and diffs cells accurately")
    func csvTableParsingAndCellDiff() {
        let engine = CSVDiffEngine()
        let left = "Name,Budget,Note\n\"Alpha, Inc\",1000,\"He said \"\"go\"\"\"\nBeta,500,Same"
        let right = "Name,Budget,Note\n\"Alpha, Inc\",1250,\"He said \"\"go\"\"\"\nBeta,500,Same\nGamma,200,New"

        let result = engine.diff(leftText: left, rightText: right)
        #expect(result.columnCount == 3)
        #expect(result.rows.count == 4)
        #expect(result.rows[1].leftCells[0] == "Alpha, Inc")
        #expect(result.rows[1].leftCells[2] == "He said \"go\"")
        #expect(result.rows[1].cellStatuses == [.same, .modified, .same])
        #expect(result.rows[2].hasDifference == false)
        #expect(result.rows[3].cellStatuses == [.rightOnly, .rightOnly, .rightOnly])
    }

    @Test("ThemeColor computes WCAG dark surface luminance correctly")
    func luminanceAutoContrast() {
        #expect(ThemeColor(hex: "#0b0c0e").isDarkSurface == true)
        #expect(ThemeColor(hex: "#ffffff").isDarkSurface == false)
        #expect(ThemeColor(hex: "#2563eb").isDarkSurface == true)
    }

    @Test("AIService parses suggested rules and strips markdown code fences cleanly")
    func aiRuleParsingAndFenceStripping() {
        let fenced = """
        ```
        - `node_modules/` | Node packages
        * *.env | Environment secrets
        DerivedData/ | Xcode builds
        ```
        """
        let rules = AIService.parseSuggestedRules(fenced)
        #expect(rules.count == 3)
        #expect(rules[0].pattern == "node_modules/")
        #expect(rules[0].hint == "Node packages")
        #expect(rules[1].pattern == "*.env")
        #expect(rules[2].pattern == "DerivedData/")
    }
}
