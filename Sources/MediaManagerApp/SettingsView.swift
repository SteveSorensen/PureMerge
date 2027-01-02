import MediaManagerCore
import SwiftUI

struct SettingsView: View {
    @Bindable var model: WorkspaceModel

    var body: some View {
        TabView {
            AISettingsTab(model: model)
                .tabItem {
                    Label("AI Assistant", systemImage: "sparkles")
                }

            IntegrationsSettingsTab(model: model)
                .tabItem {
                    Label("Integrations", systemImage: "play.tv")
                }

            GeneralSettingsTab(model: model)
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }
        }
        .frame(width: 520, height: 420)
    }
}

struct AISettingsTab: View {
    @Bindable var model: WorkspaceModel
    @State private var apiKeyDraft = ""
    @State private var revealKey = false
    @State private var availableModels: [String] = []
    @State private var testStatus: String?
    @State private var isTesting = false
    private let keychain = KeychainStore()

    var body: some View {
        Form {
            Section {
                Toggle("Enable Optional AI Assistant", isOn: Binding(
                    get: { model.aiConfig.isEnabled },
                    set: {
                        model.aiConfig.isEnabled = $0
                        model.persist()
                    }
                ))

                Picker("Provider", selection: Binding(
                    get: { model.aiConfig.provider },
                    set: { next in
                        model.aiConfig.provider = next
                        model.aiConfig.modelName = ""
                        apiKeyDraft = keychain.loadAPIKey(for: next)
                        availableModels = []
                        testStatus = nil
                        model.persist()
                    }
                )) {
                    ForEach(AIProviderKind.allCases, id: \.self) { provider in
                        Text(provider.rawValue).tag(provider)
                    }
                }
                .disabled(!model.aiConfig.isEnabled)

                if model.aiConfig.provider == .ollama {
                    LabeledContent("Ollama URL") {
                        TextField("", text: Binding(
                            get: { model.aiConfig.ollamaBaseURL },
                            set: { model.aiConfig.ollamaBaseURL = $0; model.persist() }
                        ), prompt: Text("http://localhost:11434"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .disabled(!model.aiConfig.isEnabled)
                    }
                } else {
                    LabeledContent("API Key") {
                        HStack(spacing: 6) {
                            Group {
                                if revealKey {
                                    TextField("", text: $apiKeyDraft, prompt: Text("Paste key (stored in api-keys.json)"))
                                } else {
                                    SecureField("", text: $apiKeyDraft, prompt: Text("Paste key (stored in api-keys.json)"))
                                }
                            }
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)
                            .disabled(!model.aiConfig.isEnabled)

                            Button {
                                revealKey.toggle()
                            } label: {
                                Image(systemName: revealKey ? "eye.slash" : "eye")
                                    .frame(width: 22, height: 20)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!model.aiConfig.isEnabled)
                            .help(revealKey ? "Hide API Key" : "Show API Key")
                        }
                    }
                }

                // Step 2: Save & Verify Key -> loads live models
                HStack(spacing: 10) {
                    Button {
                        saveAndLoadModels()
                    } label: {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(model.aiConfig.provider == .ollama ? "Connect & Load Models" : "Save Key & Test")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.aiConfig.isEnabled || isTesting || (model.aiConfig.provider.requiresAPIKey && apiKeyDraft.trimmingCharacters(in: .whitespaces).isEmpty))

                    if let status = testStatus {
                        let isSuccess = status.hasPrefix("Connected")
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(isSuccess ? .green : .red)
                            .lineLimit(2)
                    }
                }

                // Step 3: Model Dropdown (only appears once models are loaded or a model is already selected)
                if !availableModels.isEmpty {
                    Picker("Model", selection: Binding(
                        get: {
                            if availableModels.contains(model.aiConfig.modelName) {
                                return model.aiConfig.modelName
                            }
                            return availableModels.first ?? ""
                        },
                        set: {
                            model.aiConfig.modelName = $0
                            model.persist()
                        }
                    )) {
                        ForEach(availableModels, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                    .disabled(!model.aiConfig.isEnabled)
                } else if !model.aiConfig.modelName.isEmpty && (!model.aiConfig.provider.requiresAPIKey || !apiKeyDraft.isEmpty) {
                    LabeledContent("Model") {
                        Text(model.aiConfig.modelName)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Bring Your Own Key (BYOK)")
            } footer: {
                Text("Privacy-first: Media Manager never sends files in the background. AI only runs when you explicitly click Explain, Smart Merge, Audit, or AI Rules.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            apiKeyDraft = keychain.loadAPIKey(for: model.aiConfig.provider)
            if model.aiConfig.isEnabled && (!model.aiConfig.provider.requiresAPIKey || !apiKeyDraft.isEmpty) {
                loadModelsSilently()
            }
        }
    }

    private func saveAndLoadModels() {
        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.aiConfig.provider.requiresAPIKey {
            do {
                try keychain.saveAPIKey(trimmed, for: model.aiConfig.provider)
            } catch {
                testStatus = error.localizedDescription
                return
            }
        }
        isTesting = true
        testStatus = nil
        let cfg = model.aiConfig
        Task {
            defer { isTesting = false }
            do {
                let models = try await AIService().fetchAvailableModels(config: cfg)
                availableModels = models
                if model.aiConfig.modelName.isEmpty || !models.contains(model.aiConfig.modelName) {
                    let preferred = cfg.provider.defaultModel
                    model.aiConfig.modelName = models.contains(preferred) ? preferred : (models.first ?? "")
                    model.persist()
                }
                testStatus = "Connected · \(models.count) models available"
            } catch {
                availableModels = []
                testStatus = error.localizedDescription
            }
        }
    }

    private func loadModelsSilently() {
        let cfg = model.aiConfig
        Task {
            if let models = try? await AIService().fetchAvailableModels(config: cfg), !models.isEmpty {
                availableModels = models
            }
        }
    }
}

struct IntegrationsSettingsTab: View {
    @Bindable var model: WorkspaceModel
    @State private var apiKeyDraft = ""
    @State private var revealKey = false
    @State private var statusText: String?
    @State private var isTesting = false

    private var drivesModel: ExternalDrivesModel { model.externalDrives }

    var body: some View {
        Form {
            Section {
                Toggle("Enable Jellyfin Integration", isOn: Binding(
                    get: { drivesModel.jellyfinConfig.isEnabled },
                    set: {
                        drivesModel.jellyfinConfig.isEnabled = $0
                        drivesModel.persist()
                    }
                ))

                LabeledContent("Server URL") {
                    TextField("", text: Binding(
                        get: { drivesModel.jellyfinConfig.serverURL },
                        set: {
                            drivesModel.jellyfinConfig.serverURL = $0
                            drivesModel.persist()
                        }
                    ), prompt: Text("http://localhost:8096"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .disabled(!drivesModel.jellyfinConfig.isEnabled)
                }

                LabeledContent("API Key") {
                    HStack(spacing: 6) {
                        Group {
                            if revealKey {
                                TextField("", text: $apiKeyDraft, prompt: Text("Jellyfin API Key (api-keys.json)"))
                            } else {
                                SecureField("", text: $apiKeyDraft, prompt: Text("Jellyfin API Key (api-keys.json)"))
                            }
                        }
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 210)
                        .disabled(!drivesModel.jellyfinConfig.isEnabled)

                        Button {
                            revealKey.toggle()
                        } label: {
                            Image(systemName: revealKey ? "eye.slash" : "eye")
                                .frame(width: 22, height: 20)
                        }
                        .buttonStyle(.borderless)
                        .disabled(!drivesModel.jellyfinConfig.isEnabled)
                    }
                }

                LabeledContent("Media Subfolder") {
                    TextField("", text: Binding(
                        get: { drivesModel.jellyfinConfig.mediaSubpath },
                        set: {
                            drivesModel.jellyfinConfig.mediaSubpath = $0
                            drivesModel.persist()
                        }
                    ), prompt: Text("Optional (e.g. Movies)"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .disabled(!drivesModel.jellyfinConfig.isEnabled)
                }

                HStack {
                    Button {
                        saveAndTest()
                    } label: {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Save Key & Test Connection")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!drivesModel.jellyfinConfig.isEnabled || isTesting)

                    if let statusText {
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(statusText.hasPrefix("Connected") ? .green : .secondary)
                            .lineLimit(2)
                    }
                }
            } header: {
                Text("Jellyfin Media Server")
            } footer: {
                Text("Auto-detected when Jellyfin is installed locally. Generate an API key in Jellyfin Dashboard → API Keys. Stored locally in ~/Library/Application Support/MediaManager/api-keys.json (no Keychain prompts).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(12)
        .onAppear {
            apiKeyDraft = drivesModel.jellyfinKeychain.loadAPIKey()
        }
    }

    private func saveAndTest() {
        isTesting = true
        statusText = nil
        do {
            try drivesModel.jellyfinKeychain.saveAPIKey(apiKeyDraft)
            drivesModel.persist()
        } catch {
            statusText = error.localizedDescription
            isTesting = false
            return
        }

        Task {
            let status = await drivesModel.jellyfinService.checkServerStatus(serverURL: drivesModel.jellyfinConfig.serverURL)
            drivesModel.jellyfinStatus = status
            if status.isOnline {
                let name = status.serverName ?? "Jellyfin"
                let ver = status.version.map { " v\($0)" } ?? ""
                statusText = "Connected to \(name)\(ver)."
            } else {
                statusText = "Key saved. Server currently offline at \(drivesModel.jellyfinConfig.serverURL)."
            }
            isTesting = false
        }
    }
}

struct GeneralSettingsTab: View {
    @Bindable var model: WorkspaceModel

    var body: some View {
        Form {
            Section("Comparison & Workspace Defaults") {
                Picker("Default Compare Mode", selection: $model.defaultCompareMode) {
                    ForEach(CompareMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }

                Picker("Default Startup Filter", selection: $model.defaultFilterTab) {
                    Text("Changes Only").tag(WorkspaceModel.FilterTab.changes)
                    Text("All Files").tag(WorkspaceModel.FilterTab.all)
                }

                Toggle("Start Sessions with Folders Collapsed", isOn: $model.startFoldersCollapsed)
                Toggle("Auto-Refresh When Files Change on Disk", isOn: $model.autoRefreshEnabled)
            }

            Section("Safety Guarantees") {
                LabeledContent("Deletions") {
                    Text("Move to macOS Trash").foregroundStyle(.secondary)
                }
                LabeledContent("CloudStorage Files") {
                    Text("Skip hashing un-downloaded cloud files").foregroundStyle(.secondary)
                }
                LabeledContent("Symlinks") {
                    Text("Never follow symlinked directories").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
