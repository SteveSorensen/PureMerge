import Foundation

public struct CompareEngine: Sendable {
    private let provider: FileSystemProvider
    private let ruleEngine = ExclusionRuleEngine()

    public init(provider: FileSystemProvider = CompositeFileSystemProvider()) {
        self.provider = provider
    }

    public func compare(
        leftRoot: URL,
        rightRoot: URL,
        mode: CompareMode,
        rules: [ExclusionRule],
        allowCloudDownloads: Bool = false
    ) async throws -> CompareResult {
        let start = Date()

        async let leftList = Task.detached { [provider] in
            try provider.listEntries(under: leftRoot, treatBundlesAsFiles: true, pruneRules: rules)
        }.value
        async let rightList = Task.detached { [provider] in
            try provider.listEntries(under: rightRoot, treatBundlesAsFiles: true, pruneRules: rules)
        }.value

        let (leftEntries, rightEntries) = try await (leftList, rightList)

        let leftMap = Dictionary(uniqueKeysWithValues: leftEntries.map { ($0.relativePath, $0) })
        let rightMap = Dictionary(uniqueKeysWithValues: rightEntries.map { ($0.relativePath, $0) })
        let allPaths = Set(leftMap.keys).union(rightMap.keys).sorted()

        var statusByPath: [String: (DiffStatus, String?)] = [:]
        var modifiedCount = 0
        var leftOnlyCount = 0
        var rightOnlyCount = 0
        var sameCount = 0
        var excludedCount = 0

        for path in allPaths {
            try Task.checkCancellation()
            let l = leftMap[path]
            let r = rightMap[path]
            let isDir = l?.isDirectory ?? r?.isDirectory ?? false

            if let matched = ruleEngine.matchingPattern(relativePath: path, isDirectory: isDir, rules: rules) {
                statusByPath[path] = (.excluded, matched)
                excludedCount += 1
                continue
            }

            let status: DiffStatus
            switch (l, r) {
            case (.some, .none):
                status = .leftOnly
                if !isDir { leftOnlyCount += 1 }
            case (.none, .some):
                status = .rightOnly
                if !isDir { rightOnlyCount += 1 }
            case (.some(let le), .some(let re)):
                if le.isDirectory && re.isDirectory {
                    status = .same
                } else {
                    status = try compareFiles(le, re, mode: mode, allowCloudDownloads: allowCloudDownloads)
                    if status == .same { sameCount += 1 }
                    else { modifiedCount += 1 }
                }
            case (.none, .none):
                status = .same
            }
            statusByPath[path] = (status, nil)
        }

        let roots = buildTree(allPaths: allPaths, leftMap: leftMap, rightMap: rightMap, statusByPath: statusByPath)
        let elapsedMs = max(1, Int(Date().timeIntervalSince(start) * 1000))

        return CompareResult(
            roots: roots,
            durationMilliseconds: elapsedMs,
            modifiedCount: modifiedCount,
            leftOnlyCount: leftOnlyCount,
            rightOnlyCount: rightOnlyCount,
            sameCount: sameCount,
            excludedCount: excludedCount
        )
    }

    private func compareFiles(
        _ left: FileEntry,
        _ right: FileEntry,
        mode: CompareMode,
        allowCloudDownloads: Bool
    ) throws -> DiffStatus {
        let timeDelta = left.modifiedDate.timeIntervalSince(right.modifiedDate)
        let datesMatch = abs(timeDelta) < 2.0

        if mode == .sizeAndDate {
            if left.size == right.size && datesMatch {
                return .same
            }
            return timeDelta >= 0 ? .modifiedLeftNewer : .modifiedRightNewer
        }

        // Content (SHA-256) mode: fast-path size mismatch first
        if left.size != right.size {
            return timeDelta >= 0 ? .modifiedLeftNewer : .modifiedRightNewer
        }

        // CloudStorage dataless safety: never force-download unless opted in
        if !allowCloudDownloads && (left.isDatalessCloudFile || right.isDatalessCloudFile) {
            if datesMatch { return .same }
            return timeDelta >= 0 ? .modifiedLeftNewer : .modifiedRightNewer
        }

        let lHash = try provider.sha256Hex(of: left.fullURL)
        let rHash = try provider.sha256Hex(of: right.fullURL)
        if lHash == rHash {
            return .same
        }
        if abs(timeDelta) < 1.0 {
            return .modifiedContentOnly
        }
        return timeDelta > 0 ? .modifiedLeftNewer : .modifiedRightNewer
    }

    private func buildTree(
        allPaths: [String],
        leftMap: [String: FileEntry],
        rightMap: [String: FileEntry],
        statusByPath: [String: (DiffStatus, String?)]
    ) -> [DiffNode] {
        var childrenMap: [String: [String]] = [:]
        for path in allPaths {
            let parent = (path as NSString).deletingLastPathComponent
            childrenMap[parent, default: []].append(path)
        }

        func makeNode(_ path: String, depth: Int) -> DiffNode {
            let l = leftMap[path]
            let r = rightMap[path]
            let name = l?.name ?? r?.name ?? (path as NSString).lastPathComponent
            let isDir = l?.isDirectory ?? r?.isDirectory ?? false
            let (rawStatus, matchedRule) = statusByPath[path] ?? (.same, nil)

            let childPaths = (childrenMap[path] ?? []).sorted { a, b in
                let aDir = leftMap[a]?.isDirectory ?? rightMap[a]?.isDirectory ?? false
                let bDir = leftMap[b]?.isDirectory ?? rightMap[b]?.isDirectory ?? false
                if aDir != bDir { return aDir }
                return a.localizedStandardCompare(b) == .orderedAscending
            }
            let childNodes = childPaths.map { makeNode($0, depth: depth + 1) }

            // Bubble up modified status to parent folders so folders show differences cleanly
            var resolvedStatus = rawStatus
            if isDir && rawStatus == .same {
                if childNodes.contains(where: { $0.status.isModified || $0.status.isOrphan }) {
                    resolvedStatus = .modifiedContentOnly
                }
            }

            return DiffNode(
                relativePath: path,
                name: name,
                isDirectory: isDir,
                depth: depth,
                left: l,
                right: r,
                status: resolvedStatus,
                matchedRulePattern: matchedRule,
                children: childNodes
            )
        }

        let topPaths = (childrenMap[""] ?? []).sorted { a, b in
            let aDir = leftMap[a]?.isDirectory ?? rightMap[a]?.isDirectory ?? false
            let bDir = leftMap[b]?.isDirectory ?? rightMap[b]?.isDirectory ?? false
            if aDir != bDir { return aDir }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        return topPaths.map { makeNode($0, depth: 0) }
    }
}
