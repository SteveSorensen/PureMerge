import MediaManagerCore
import SwiftUI

/// Flat virtualized row model so 50,000+ line files only instantiate visible lines in LazyVStack.
private struct DisplayDiffLine: Identifiable {
    let id: String
    let hunkID: UUID
    let hunkKind: DiffHunkKind
    let lineOffsetInHunk: Int
    let isFirstLineOfHunk: Bool
    let leftLineNumber: Int?
    let rightLineNumber: Int?
    let leftText: String
    let rightText: String
    let leftIntra: [IntraLineSegment]?
    let rightIntra: [IntraLineSegment]?
}

struct FileDiffMergeView: View {
    @Bindable var model: WorkspaceModel
    let node: DiffNode

    @State private var isEditing = false
    @State private var leftEditBuffer = ""
    @State private var rightEditBuffer = ""
    @State private var findQuery = ""
    @State private var currentMatchCursor = -1
    @State private var showOptionsPopover = false
    @State private var currentHunkCursor = -1
    @State private var viewMode: FileViewMode = .source
    @State private var showDiscardAlert = false

    private enum FileViewMode {
        case source, rendered
    }

    private enum RenderedKind {
        case none, markdown, csv, tsv
    }

    private var renderedKind: RenderedKind {
        let ext = (node.name as NSString).pathExtension.lowercased()
        switch ext {
        case "md", "markdown": return .markdown
        case "csv": return .csv
        case "tsv": return .tsv
        default: return .none
        }
    }

    private let lineDiffEngine = LineDiffEngine()

    var body: some View {
        let theme = model.theme
        let language = SyntaxLanguage(fileName: node.name)
        let changedHunks = model.activeFileHunks.filter { $0.kind == .modified || $0.kind == .addedLeft || $0.kind == .addedRight }
        let displayLines = buildDisplayLines(from: model.activeFileHunks)
        let matchingLineIDs: [String] = findQuery.isEmpty ? [] : displayLines.compactMap {
            ($0.leftText.localizedCaseInsensitiveContains(findQuery) ||
             $0.rightText.localizedCaseInsensitiveContains(findQuery)) ? $0.id : nil
        }

        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                // File Diff Toolbar
                HStack(spacing: 8) {
                    Button {
                        if isEditing { commitEdits() }
                        if model.hasUnsavedFileChanges {
                            showDiscardAlert = true
                        } else {
                            model.activeFileDiffNode = nil
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Folder")
                                .font(.system(size: theme.smallFontSize, weight: .medium))
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 32)
                        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                    }
                    .buttonStyle(.purePlain)

                    HStack(spacing: 6) {
                        Text(node.name)
                            .font(.system(size: theme.bodyFontSize, weight: .semibold))
                        if model.hasUnsavedFileChanges {
                            Circle()
                                .fill(theme.modifiedColor.swiftUIColor)
                                .frame(width: 7, height: 7)
                                .help("Unsaved changes")
                        }
                    }

                    Text(changedHunks.isEmpty ? "All Hunks Merged" : "\(changedHunks.count) \(changedHunks.count == 1 ? "Hunk" : "Hunks")")
                        .font(.system(size: theme.smallFontSize).monospacedDigit())
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 8)

                    if model.activeFileError == nil {
                        // Source | Rendered toggle (shown for Markdown, CSV, and TSV)
                        if renderedKind != .none {
                            HStack(spacing: 2) {
                                modeSegmentButton("Source", mode: .source)
                                modeSegmentButton("Rendered", mode: .rendered)
                            }
                            .padding(3)
                            .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 9))
                        }

                        // In-pane Find with match jumping (Source mode, non-editing)
                        if viewMode == .source && !isEditing {
                            HStack(spacing: 4) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                TextField("Find…", text: $findQuery)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: theme.smallFontSize))
                                    .frame(width: 96)
                                    .onSubmit {
                                        jumpMatch(delta: 1, matchingIDs: matchingLineIDs, proxy: proxy)
                                    }
                                    .onChange(of: findQuery) { _, newValue in
                                        let nextIDs = newValue.isEmpty ? [] : displayLines.compactMap {
                                            ($0.leftText.localizedCaseInsensitiveContains(newValue) ||
                                             $0.rightText.localizedCaseInsensitiveContains(newValue)) ? $0.id : nil
                                        }
                                        if let first = nextIDs.first {
                                            currentMatchCursor = 0
                                            withAnimation(.easeOut(duration: 0.16)) {
                                                proxy.scrollTo(first, anchor: .center)
                                            }
                                        } else {
                                            currentMatchCursor = -1
                                        }
                                    }
                                if !findQuery.isEmpty {
                                    let displayPos = matchingLineIDs.isEmpty ? 0 : (min(max(0, currentMatchCursor), matchingLineIDs.count - 1) + 1)
                                    Text("\(displayPos)/\(matchingLineIDs.count)")
                                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(.secondary)

                                    Button {
                                        jumpMatch(delta: -1, matchingIDs: matchingLineIDs, proxy: proxy)
                                    } label: {
                                        Image(systemName: "chevron.up")
                                            .font(.system(size: 10, weight: .semibold))
                                            .frame(width: 16, height: 18)
                                    }
                                    .buttonStyle(.purePlain)
                                    .disabled(matchingLineIDs.isEmpty)
                                    .keyboardShortcut("g", modifiers: [.command, .shift])
                                    .help("Previous Match (⇧⌘G)")

                                    Button {
                                        jumpMatch(delta: 1, matchingIDs: matchingLineIDs, proxy: proxy)
                                    } label: {
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 10, weight: .semibold))
                                            .frame(width: 16, height: 18)
                                    }
                                    .buttonStyle(.purePlain)
                                    .disabled(matchingLineIDs.isEmpty)
                                    .keyboardShortcut("g", modifiers: .command)
                                    .help("Next Match (⌘G)")

                                    Button {
                                        findQuery = ""
                                        currentMatchCursor = -1
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.purePlain)
                                    .help("Clear Find")
                                }
                            }
                            .padding(.horizontal, 9)
                            .frame(height: 30)
                            .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
                        }

                        // Options Popover (Ignore Whitespace / Case / Line Endings)
                        Button {
                            showOptionsPopover.toggle()
                        } label: {
                            Image(systemName: "text.badge.checkmark")
                                .font(.system(size: 13))
                                .frame(width: 30, height: 30)
                                .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.purePlain)
                        .help("Comparison Rules")
                        .popover(isPresented: $showOptionsPopover, arrowEdge: .bottom) {
                            textOptionsPopover
                                .presentationBackground(theme.windowBG)
                        }

                        // Multi-line Edit Mode Toggle + Undo/Redo
                        Button {
                            if isEditing {
                                commitEdits()
                                isEditing = false
                            } else {
                                leftEditBuffer = lineDiffEngine.renderLeft(from: model.activeFileHunks)
                                rightEditBuffer = lineDiffEngine.renderRight(from: model.activeFileHunks)
                                viewMode = .source
                                isEditing = true
                            }
                        } label: {
                            Text(isEditing ? "Done" : "Edit")
                                .font(.system(size: theme.smallFontSize, weight: .medium))
                                .foregroundStyle(isEditing ? theme.accentForeground : .primary)
                                .padding(.horizontal, 10)
                                .frame(height: 30)
                                .background(isEditing ? theme.accentColor.swiftUIColor : theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.purePlain)

                        if model.canUndoFileEdit || model.canRedoFileEdit {
                            HStack(spacing: 2) {
                                Button { model.undoFileEdit() } label: {
                                    Image(systemName: "arrow.uturn.backward").frame(width: 26, height: 28)
                                }
                                .buttonStyle(.purePlain)
                                .disabled(!model.canUndoFileEdit)
                                .help("Undo")

                                Button { model.redoFileEdit() } label: {
                                    Image(systemName: "arrow.uturn.forward").frame(width: 26, height: 28)
                                }
                                .buttonStyle(.purePlain)
                                .disabled(!model.canRedoFileEdit)
                                .help("Redo")
                            }
                        }

                        if model.aiConfig.isEnabled {
                            Button {
                                if isEditing { commitEdits() }
                                model.explainActiveFileDiff()
                            } label: {
                                if model.isRunningAI {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Label("Explain", systemImage: "sparkles")
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(model.isRunningAI)
                        }

                        if !isEditing {
                            Button("Apply All →") { model.applyAllHunks(toRight: true) }
                                .buttonStyle(.bordered)
                            Button("← Apply All") { model.applyAllHunks(toRight: false) }
                                .buttonStyle(.bordered)
                        }
                        Button("Save Merge") {
                            if isEditing {
                                commitEdits()
                                isEditing = false
                            }
                            model.saveMergedFile()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(theme.windowBG)

                Divider()

                if let summary = model.aiDiffSummary {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(theme.accentColor.swiftUIColor)
                            .padding(.top, 2)
                        Text(summary)
                            .font(.system(size: theme.smallFontSize))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            model.aiDiffSummary = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.purePlain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(theme.accentColor.swiftUIColor.opacity(0.08))
                    Divider()
                }

                if let err = model.activeFileError {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.questionmark")
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)
                        Text(err)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                        if let url = node.left?.fullURL ?? node.right?.fullURL {
                            Button("QuickLook Preview") {
                                QuickLookCoordinator.shared.togglePreview(for: [url])
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.windowBG)
                } else if isEditing {
                    multiLineEditWorkspace
                } else if viewMode == .rendered && renderedKind != .none {
                    let leftRendered = lineDiffEngine.renderLeft(from: model.activeFileHunks)
                    let rightRendered = lineDiffEngine.renderRight(from: model.activeFileHunks)
                    switch renderedKind {
                    case .markdown:
                        RenderedMarkdownDiffView(leftText: leftRendered, rightText: rightRendered, theme: theme)
                    case .csv:
                        RenderedCSVTableDiffView(leftText: leftRendered, rightText: rightRendered, isTSV: false, theme: theme)
                    case .tsv:
                        RenderedCSVTableDiffView(leftText: leftRendered, rightText: rightRendered, isTSV: true, theme: theme)
                    case .none:
                        EmptyView()
                    }
                } else {
                    HStack(spacing: 0) {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(displayLines) { line in
                                    let isActiveMatch = currentMatchCursor >= 0
                                        && currentMatchCursor < matchingLineIDs.count
                                        && matchingLineIDs[currentMatchCursor] == line.id
                                    diffLineRow(line, language: language, isActiveMatch: isActiveMatch)
                                        .id(line.id)
                                }
                            }
                        }
                        .background(theme.windowBG)

                        // Vertical Change-Region Overview Minimap (12pt)
                        if !displayLines.isEmpty {
                            changeMinimap(lines: displayLines) { targetLineID in
                                withAnimation(.easeOut(duration: 0.18)) {
                                    proxy.scrollTo(targetLineID, anchor: .center)
                                }
                            }
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !changedHunks.isEmpty {
                            HStack(spacing: 4) {
                                Button {
                                    jumpHunk(delta: -1, changedHunks: changedHunks, lines: displayLines, proxy: proxy)
                                } label: {
                                    Image(systemName: "chevron.up").frame(width: 26, height: 26)
                                }
                                .buttonStyle(.purePlain)
                                .help("Previous Hunk")

                                Button {
                                    jumpHunk(delta: 1, changedHunks: changedHunks, lines: displayLines, proxy: proxy)
                                } label: {
                                    Image(systemName: "chevron.down").frame(width: 26, height: 26)
                                }
                                .buttonStyle(.purePlain)
                                .help("Next Hunk")
                            }
                            .padding(3)
                            .background(theme.windowBG, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                            .shadow(color: Color.black.opacity(0.1), radius: 6, y: 2)
                            .padding(.trailing, 24)
                            .padding(.bottom, 12)
                        }
                    }
                }

                Divider()

                HStack(spacing: 18) {
                    HStack(spacing: 7) {
                        Circle().fill(theme.leftOnlyColor.swiftUIColor).frame(width: 9, height: 9)
                        Text("Left Version")
                    }
                    HStack(spacing: 7) {
                        Circle().fill(theme.modifiedColor.swiftUIColor).frame(width: 9, height: 9)
                        Text("Right Version")
                    }
                    Text("\(displayLines.count) Lines")
                        .monospacedDigit()
                    Spacer()
                    Text(isEditing ? "Multi-Line Edit Mode · Click Done to Re-Diff" : (model.hasUnsavedFileChanges ? "Unsaved Changes · UTF-8" : "UTF-8"))
                }
                .font(.system(size: theme.bodyFontSize))
                .foregroundStyle(theme.toolbarMutedFG)
                .padding(.horizontal, 16)
                .frame(height: 52)
                .background(theme.toolbarColor.swiftUIColor)
            }
        }
        .alert("Unsaved Changes", isPresented: $showDiscardAlert) {
            Button("Save Merge") {
                model.saveMergedFile()
            }
            Button("Discard Changes", role: .destructive) {
                model.hasUnsavedFileChanges = false
                model.activeFileDiffNode = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You have unsaved edits to \"\(node.name)\". Save before returning to the folder view?")
        }
    }

    private var multiLineEditWorkspace: some View {
        let theme = model.theme
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Circle().fill(theme.leftOnlyColor.swiftUIColor).frame(width: 7, height: 7)
                    Text("Left — \(node.name)")
                        .font(.system(size: theme.xsFontSize, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(theme.subtleBG)
                Divider()
                TextEditor(text: $leftEditBuffer)
                    .font(.system(size: 12.5, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(theme.windowBG)
                    .onChange(of: leftEditBuffer) { _, _ in
                        model.hasUnsavedFileChanges = true
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            VStack(spacing: 0) {
                HStack {
                    Circle().fill(theme.modifiedColor.swiftUIColor).frame(width: 7, height: 7)
                    Text("Right — \(node.name)")
                        .font(.system(size: theme.xsFontSize, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(theme.subtleBG)
                Divider()
                TextEditor(text: $rightEditBuffer)
                    .font(.system(size: 12.5, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(theme.windowBG)
                    .onChange(of: rightEditBuffer) { _, _ in
                        model.hasUnsavedFileChanges = true
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func commitEdits() {
        model.applyEditedTexts(left: leftEditBuffer, right: rightEditBuffer)
    }

    private func jumpMatch(delta: Int, matchingIDs: [String], proxy: ScrollViewProxy) {
        guard !matchingIDs.isEmpty else { return }
        if currentMatchCursor < 0 {
            currentMatchCursor = delta >= 0 ? 0 : matchingIDs.count - 1
        } else {
            currentMatchCursor = (currentMatchCursor + delta + matchingIDs.count) % matchingIDs.count
        }
        withAnimation(.easeOut(duration: 0.16)) {
            proxy.scrollTo(matchingIDs[currentMatchCursor], anchor: .center)
        }
    }

    private func modeSegmentButton(_ title: String, mode: FileViewMode) -> some View {
        let isActive = viewMode == mode
        return Button {
            viewMode = mode
        } label: {
            Text(title)
                .font(.system(size: model.theme.smallFontSize, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? .primary : .secondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(isActive ? model.theme.windowBG : .clear, in: RoundedRectangle(cornerRadius: 7))
                .shadow(color: isActive ? Color.black.opacity(0.08) : .clear, radius: 2, y: 1)
        }
        .buttonStyle(.purePlain)
    }

    private var textOptionsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Comparison Rules").font(.subheadline.weight(.semibold))
            optionToggle("Ignore Whitespace", isOn: model.textCompareOptions.ignoreWhitespace) {
                model.textCompareOptions.ignoreWhitespace.toggle()
                model.recomputeActiveFileDiff()
            }
            optionToggle("Ignore Case", isOn: model.textCompareOptions.ignoreCase) {
                model.textCompareOptions.ignoreCase.toggle()
                model.recomputeActiveFileDiff()
            }
            optionToggle("Ignore Line Endings (LF/CRLF)", isOn: model.textCompareOptions.ignoreLineEndings) {
                model.textCompareOptions.ignoreLineEndings.toggle()
                model.recomputeActiveFileDiff()
            }
        }
        .padding(14)
        .frame(width: 260)
    }

    private func optionToggle(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer()
            CircleCheckToggle(isOn: isOn, action: action)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }

    @ViewBuilder
    private func diffLineRow(_ line: DisplayDiffLine, language: SyntaxLanguage, isActiveMatch: Bool) -> some View {
        let theme = model.theme
        HStack(alignment: .top, spacing: 0) {
            // Left side
            HStack(alignment: .top, spacing: 0) {
                Text(line.leftLineNumber.map(String.init) ?? "")
                    .font(.system(size: 11, design: .monospaced).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
                    .padding(.trailing, 8)
                    .padding(.vertical, 2)
                    .background(theme.subtleBG)

                Text(SyntaxHighlighter.attributedLine(
                    line.leftText,
                    language: language,
                    intraSegments: line.leftIntra,
                    changeHighlightColor: theme.leftOnlyColor.swiftUIColor,
                    searchQuery: findQuery,
                    isDark: theme.isDarkMode
                ))
                .font(.system(size: 12.5, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity)
            .background(leftBlockBG(line.hunkKind))

            // Center Gutter (controls shown on the first line of each hunk)
            HStack(spacing: 2) {
                if line.isFirstLineOfHunk {
                    hunkGutterControls(hunkID: line.hunkID, kind: line.hunkKind)
                }
            }
            .frame(width: model.aiConfig.isEnabled ? 72 : 60)
            .frame(maxHeight: .infinity)
            .background(theme.subtleBG)
            .overlay(alignment: .leading) { Divider() }
            .overlay(alignment: .trailing) { Divider() }

            // Right side
            HStack(alignment: .top, spacing: 0) {
                Text(line.rightLineNumber.map(String.init) ?? "")
                    .font(.system(size: 11, design: .monospaced).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
                    .padding(.trailing, 8)
                    .padding(.vertical, 2)
                    .background(theme.subtleBG)

                Text(SyntaxHighlighter.attributedLine(
                    line.rightText,
                    language: language,
                    intraSegments: line.rightIntra,
                    changeHighlightColor: theme.modifiedColor.swiftUIColor,
                    searchQuery: findQuery,
                    isDark: theme.isDarkMode
                ))
                .font(.system(size: 12.5, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity)
            .background(rightBlockBG(line.hunkKind))
        }
        .overlay {
            if isActiveMatch {
                RoundedRectangle(cornerRadius: 2)
                    .stroke(theme.accentColor.swiftUIColor, lineWidth: 1.5)
            }
        }
        .overlay(alignment: .bottom) { Divider().opacity(0.25) }
    }

    @ViewBuilder
    private func hunkGutterControls(hunkID: UUID, kind: DiffHunkKind) -> some View {
        let theme = model.theme
        if kind == .modified {
            Button { model.mergeHunk(hunkID, toRight: true) } label: {
                Image(systemName: "arrow.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.leftOnlyColor.swiftUIColor)
                    .frame(width: 18, height: 20)
            }
            .buttonStyle(.purePlain)
            .help("Apply Left Hunk → Right")

            Button { model.mergeHunk(hunkID, toRight: false) } label: {
                Image(systemName: "arrow.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.modifiedColor.swiftUIColor)
                    .frame(width: 18, height: 20)
            }
            .buttonStyle(.purePlain)
            .help("Apply Right Hunk → Left")

            if model.aiConfig.isEnabled {
                Button { model.smartMergeHunk(hunkID) } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.accentColor.swiftUIColor)
                        .frame(width: 16, height: 20)
                }
                .buttonStyle(.purePlain)
                .disabled(model.isRunningAI)
                .help("Smart Merge with AI")
            }
        } else if kind == .addedLeft {
            Button { model.mergeHunk(hunkID, toRight: true) } label: {
                Image(systemName: "arrow.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.leftOnlyColor.swiftUIColor)
                    .frame(width: 22, height: 20)
            }
            .buttonStyle(.purePlain)
        } else if kind == .addedRight {
            Button { model.mergeHunk(hunkID, toRight: false) } label: {
                Image(systemName: "arrow.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.rightOnlyColor.swiftUIColor)
                    .frame(width: 22, height: 20)
            }
            .buttonStyle(.purePlain)
        } else if kind == .merged {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.green)
        }
    }

    private func changeMinimap(lines: [DisplayDiffLine], onSelectLine: @escaping (String) -> Void) -> some View {
        let theme = model.theme
        return GeometryReader { geo in
            let total = max(1, lines.count)
            ZStack(alignment: .topLeading) {
                theme.subtleBG
                ForEach(Array(lines.enumerated()), id: \.element.id) { idx, line in
                    if line.hunkKind != .context {
                        let y = (CGFloat(idx) / CGFloat(total)) * geo.size.height
                        let h = max(3, geo.size.height / CGFloat(total))
                        Rectangle()
                            .fill(minimapColor(line.hunkKind))
                            .frame(width: 8, height: h)
                            .offset(x: 2, y: y)
                            .onTapGesture { onSelectLine(line.id) }
                    }
                }
            }
        }
        .frame(width: 12)
        .overlay(alignment: .leading) { Divider() }
    }

    private func minimapColor(_ kind: DiffHunkKind) -> Color {
        switch kind {
        case .modified: return model.theme.modifiedColor.swiftUIColor
        case .addedLeft: return model.theme.leftOnlyColor.swiftUIColor
        case .addedRight: return model.theme.rightOnlyColor.swiftUIColor
        case .merged: return .green
        case .context: return .clear
        }
    }

    private func jumpHunk(delta: Int, changedHunks: [DiffHunk], lines: [DisplayDiffLine], proxy: ScrollViewProxy) {
        guard !changedHunks.isEmpty else { return }
        if currentHunkCursor < 0 {
            currentHunkCursor = delta >= 0 ? 0 : changedHunks.count - 1
        } else {
            currentHunkCursor = (currentHunkCursor + delta + changedHunks.count) % changedHunks.count
        }
        let targetHunkID = changedHunks[currentHunkCursor].id
        if let firstLine = lines.first(where: { $0.hunkID == targetHunkID }) {
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo(firstLine.id, anchor: .center)
            }
        }
    }

    private func buildDisplayLines(from hunks: [DiffHunk]) -> [DisplayDiffLine] {
        var out: [DisplayDiffLine] = []
        for hunk in hunks {
            let count = max(hunk.leftLines.count, hunk.rightLines.count)
            for i in 0..<count {
                let lText = i < hunk.leftLines.count ? hunk.leftLines[i] : ""
                let rText = i < hunk.rightLines.count ? hunk.rightLines[i] : ""
                var lIntra: [IntraLineSegment]?
                var rIntra: [IntraLineSegment]?
                if hunk.kind == .modified && i < hunk.leftLines.count && i < hunk.rightLines.count {
                    let pair = lineDiffEngine.intraLineDiff(left: lText, right: rText)
                    lIntra = pair.left
                    rIntra = pair.right
                }
                out.append(DisplayDiffLine(
                    id: "\(hunk.id.uuidString)-\(i)",
                    hunkID: hunk.id,
                    hunkKind: hunk.kind,
                    lineOffsetInHunk: i,
                    isFirstLineOfHunk: i == 0,
                    leftLineNumber: i < hunk.leftLines.count ? hunk.leftStartLine + i : nil,
                    rightLineNumber: i < hunk.rightLines.count ? hunk.rightStartLine + i : nil,
                    leftText: lText,
                    rightText: rText,
                    leftIntra: lIntra,
                    rightIntra: rIntra
                ))
            }
        }
        return out
    }

    private func leftBlockBG(_ kind: DiffHunkKind) -> Color {
        switch kind {
        case .modified: return model.theme.leftOnlyColor.swiftUIColor.opacity(0.08)
        case .addedLeft: return Color.green.opacity(0.1)
        case .merged: return Color.green.opacity(0.05)
        default: return .clear
        }
    }

    private func rightBlockBG(_ kind: DiffHunkKind) -> Color {
        switch kind {
        case .modified: return model.theme.modifiedColor.swiftUIColor.opacity(0.09)
        case .addedRight: return model.theme.rightOnlyColor.swiftUIColor.opacity(0.1)
        case .merged: return Color.green.opacity(0.05)
        default: return .clear
        }
    }
}
