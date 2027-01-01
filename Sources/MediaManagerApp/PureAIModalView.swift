import AppKit
import MediaManagerCore
import SwiftUI

struct PureAIModalView: View {
    @Bindable var model: WorkspaceModel
    let onClose: () -> Void

    @State private var selectedSkillID: String = PureAISkill.defaultSkills.first?.id ?? "custom"
    @State private var promptText: String = PureAISkill.defaultSkills.first?.prompt ?? ""
    @State private var isManagingSkills = false
    @State private var availableModels: [String] = []
    @State private var isRunning = false
    @State private var outputText: String?
    @State private var errorMessage: String?

    private let aiService = AIService()

    var body: some View {
        let theme = model.theme
        let skills = model.aiConfig.skills

        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.accentColor.swiftUIColor)
                Text("Media Manager AI")
                    .font(.headline)
                Spacer()
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.purePlain)
            }
            .padding(16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Context Banner
                    HStack(spacing: 8) {
                        Text("Context")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(contextLabel)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))

                    // 2-Column Controls: AI Skill (+ Edit Skills) & Live Model Picker
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("AI Skill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button(isManagingSkills ? "Done" : "Edit Skills") {
                                    isManagingSkills.toggle()
                                }
                                .buttonStyle(.purePlain)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(theme.accentColor.swiftUIColor)
                            }

                            Picker("", selection: $selectedSkillID) {
                                Text("Custom Prompt").tag("custom")
                                ForEach(skills) { sk in
                                    Text(sk.label).tag(sk.id)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                            .onChange(of: selectedSkillID) { _, newID in
                                if let chosen = model.aiConfig.skills.first(where: { $0.id == newID }) {
                                    promptText = chosen.prompt
                                } else {
                                    promptText = ""
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Model")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)

                            let modelOptions = availableModels.isEmpty
                                ? (model.aiConfig.modelName.isEmpty ? [model.aiConfig.provider.defaultModel] : [model.aiConfig.modelName])
                                : availableModels

                            Picker("", selection: Binding(
                                get: {
                                    modelOptions.contains(model.aiConfig.modelName)
                                        ? model.aiConfig.modelName
                                        : (modelOptions.first ?? "")
                                },
                                set: {
                                    model.aiConfig.modelName = $0
                                    model.persist()
                                }
                            )) {
                                ForEach(modelOptions, id: \.self) { m in
                                    Text(m).tag(m)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                        }
                        .frame(maxWidth: .infinity)
                    }

                    // Inline Skill Manager Drawer (Rename, Edit Prompt, + New Skill, Delete, Reset Defaults)
                    if isManagingSkills {
                        skillManagerDrawer
                    }

                    // Prompt Editor
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Prompt")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextEditor(text: $promptText)
                            .font(.system(size: 13))
                            .frame(minHeight: 84, maxHeight: 120)
                            .padding(6)
                            .scrollContentBackground(.hidden)
                            .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.22), lineWidth: 1))
                    }

                    if let err = errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    // Live Output Preview
                    if let output = outputText {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Result", systemImage: "sparkles")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(theme.accentColor.swiftUIColor)
                                Spacer()
                                Button("Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(output, forType: .string)
                                    model.showToast("Copied AI result.")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                let parsedRules = AIService.parseSuggestedRules(output)
                                if selectedSkillID == "suggest-rules" && !parsedRules.isEmpty {
                                    Button("Add \(parsedRules.count) Rules") {
                                        model.addSessionRules(patterns: parsedRules.map { ($0.pattern, $0.hint) })
                                        onClose()
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                            }

                            Text(output)
                                .font(.system(size: 13))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(12)
                        .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.secondary.opacity(0.18), lineWidth: 1))
                    }
                }
                .padding(16)
            }

            Divider()

            // Footer
            HStack {
                Text("⌘↵ to run")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: onClose)
                Button {
                    runSelectedSkill()
                } label: {
                    if isRunning {
                        ProgressView().controlSize(.small)
                            .frame(width: 56)
                    } else {
                        Text("Run")
                            .frame(minWidth: 56)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(isRunning || promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(14)
            .background(theme.windowBG)
        }
        .frame(
            minWidth: 540,
            idealWidth: 620,
            maxWidth: 900,
            minHeight: (isManagingSkills || outputText != nil) ? 460 : 320,
            idealHeight: (isManagingSkills || outputText != nil) ? 580 : 340,
            maxHeight: 820
        )
        .animation(.easeOut(duration: 0.18), value: isManagingSkills || outputText != nil)
        .background(theme.windowBG)
        .onAppear {
            if let chosen = model.aiConfig.skills.first(where: { $0.id == selectedSkillID }) {
                promptText = chosen.prompt
            }
            Task {
                if let fetched = try? await aiService.fetchAvailableModels(config: model.aiConfig), !fetched.isEmpty {
                    availableModels = fetched
                }
            }
        }
    }

    private var skillManagerDrawer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Manage Skills")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("+ New Skill") {
                    let newSkill = PureAISkill(label: "New Skill", prompt: "Describe what you want AI to analyze...")
                    model.aiConfig.skills.append(newSkill)
                    selectedSkillID = newSkill.id
                    promptText = newSkill.prompt
                    model.persist()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Reset Defaults") {
                    model.aiConfig.skills = PureAISkill.defaultSkills
                    selectedSkillID = PureAISkill.defaultSkills.first?.id ?? "custom"
                    promptText = PureAISkill.defaultSkills.first?.prompt ?? ""
                    model.persist()
                }
                .buttonStyle(.purePlain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            ForEach($model.aiConfig.skills) { $skill in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        TextField("Skill Name", text: $skill.label)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, weight: .medium))
                            .onChange(of: skill.label) { _, _ in model.persist() }

                        Button {
                            let idToRemove = skill.id
                            model.aiConfig.skills.removeAll(where: { $0.id == idToRemove })
                            if selectedSkillID == idToRemove {
                                selectedSkillID = "custom"
                                promptText = ""
                            }
                            model.persist()
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.purePlain)
                        .help("Delete Skill")
                    }

                    TextField("Skill Prompt", text: $skill.prompt)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                        .onChange(of: skill.prompt) { _, newVal in
                            if selectedSkillID == skill.id { promptText = newVal }
                            model.persist()
                        }
                }
                .padding(8)
                .background(model.theme.windowBG, in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .padding(10)
        .background(model.theme.subtleBG, in: RoundedRectangle(cornerRadius: 9))
    }

    private var contextLabel: String {
        if let file = model.activeFileDiffNode {
            return "File: \(file.relativePath)"
        }
        if let session = model.selectedSession {
            let pending = model.currentResult?.pendingCount(for: session.direction) ?? 0
            let excl = model.currentResult?.excludedCount ?? 0
            return "\(session.displayTitle) (\(pending.formatted()) pending · \(excl.formatted()) excluded)"
        }
        return "No active session"
    }

    private func buildContextSummary() -> String {
        if let file = model.activeFileDiffNode {
            let engine = LineDiffEngine()
            let left = engine.renderLeft(from: model.activeFileHunks)
            let right = engine.renderRight(from: model.activeFileHunks)
            return """
            File: \(file.relativePath)
            --- LEFT ---
            \(String(left.prefix(5000)))
            --- RIGHT ---
            \(String(right.prefix(5000)))
            """
        }
        guard let session = model.selectedSession, let result = model.currentResult else {
            return "No active comparison."
        }
        var lines: [String] = [
            "Session: \(session.displayTitle) (Mode: \(session.direction.displayName))",
            "Left: \(session.leftPath)",
            "Right: \(session.rightPath)",
            "Counts: \(result.modifiedCount) Modified, \(result.leftOnlyCount) Left Only, \(result.rightOnlyCount) Right Only, \(result.excludedCount) Excluded",
            "Sample differences (first 80):"
        ]
        var count = 0
        func collect(_ nodes: [DiffNode]) {
            for n in nodes where count < 80 {
                if n.status == .excluded { continue }
                if !n.isDirectory && n.status != .same {
                    lines.append("- [\(n.status.rawValue)] \(n.relativePath)")
                    count += 1
                }
                if n.isDirectory { collect(n.children) }
            }
        }
        collect(result.roots)
        return lines.joined(separator: "\n")
    }

    private func runSelectedSkill() {
        let instruction = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return }
        isRunning = true
        errorMessage = nil
        let context = buildContextSummary()
        let cfg = model.aiConfig
        Task {
            defer { isRunning = false }
            do {
                outputText = try await aiService.runSkillPrompt(
                    instruction: instruction,
                    contextSummary: context,
                    config: cfg
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
