import Foundation
import Security

public enum AIProviderKind: String, Codable, CaseIterable, Sendable {
    case gemini = "Google Gemini"
    case openai = "OpenAI"
    case anthropic = "Anthropic Claude"
    case ollama = "Local Ollama"

    public var defaultModel: String {
        switch self {
        case .gemini: return "gemini-2.5-flash"
        case .openai: return "gpt-4o-mini"
        case .anthropic: return "claude-sonnet-4-20250514"
        case .ollama: return "llama3.2"
        }
    }

    public var requiresAPIKey: Bool {
        self != .ollama
    }
}

public struct PureAISkill: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var prompt: String

    public init(id: String = UUID().uuidString, label: String, prompt: String) {
        self.id = id
        self.label = label
        self.prompt = prompt
    }

    public static let defaultSkills: [PureAISkill] = [
        PureAISkill(
            id: "summarize-changes",
            label: "Summarize Changes",
            prompt: "Summarize what is changing in this comparison in 4-6 concise bullets grouped by folder and type of change."
        ),
        PureAISkill(
            id: "risk-audit",
            label: "Pre-Sync Risk Audit",
            prompt: "Audit the pending sync operations for risks: secrets (.env, keys, tokens), config overwrites, destructive deletions, or build artifacts. Flag concerns concisely or confirm it looks safe."
        ),
        PureAISkill(
            id: "suggest-rules",
            label: "Suggest Exclusion Rules",
            prompt: "Inspect these paths and suggest exclusion patterns for build artifacts, caches, temp files, or secrets. Return one per line in format: pattern | short hint (use trailing / for folders)."
        ),
        PureAISkill(
            id: "explain-file",
            label: "Explain File Diff",
            prompt: "Explain the differences between the Left and Right versions of the open file in 3-5 clear, concrete bullet points."
        )
    ]
}

public struct AIConfiguration: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var provider: AIProviderKind
    public var modelName: String
    public var ollamaBaseURL: String
    public var skills: [PureAISkill]

    public init(
        isEnabled: Bool = false,
        provider: AIProviderKind = .gemini,
        modelName: String = "",
        ollamaBaseURL: String = "http://localhost:11434",
        skills: [PureAISkill] = PureAISkill.defaultSkills
    ) {
        self.isEnabled = isEnabled
        self.provider = provider
        self.modelName = modelName
        self.ollamaBaseURL = ollamaBaseURL
        self.skills = skills
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        self.provider = try c.decodeIfPresent(AIProviderKind.self, forKey: .provider) ?? .gemini
        self.modelName = try c.decodeIfPresent(String.self, forKey: .modelName) ?? ""
        self.ollamaBaseURL = try c.decodeIfPresent(String.self, forKey: .ollamaBaseURL) ?? "http://localhost:11434"
        let decodedSkills = try c.decodeIfPresent([PureAISkill].self, forKey: .skills) ?? []
        self.skills = decodedSkills.isEmpty ? PureAISkill.defaultSkills : decodedSkills
    }
}

public struct KeychainStore: Sendable {
    private let service = "com.stevesorensen.MediaManager.ai"
    private let legacyService = "com.stevesorensen.PureMerge.ai"

    public init() {}

    public func saveAPIKey(_ key: String, for provider: AIProviderKind) throws {
        let account = provider.rawValue
        let data = Data(key.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard !key.isEmpty else { return }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw AIServiceError.keychainError(status)
        }
    }

    public func loadAPIKey(for provider: AIProviderKind) -> String {
        if let current = readKey(forService: service, account: provider.rawValue), !current.isEmpty {
            return current
        }
        if let legacy = readKey(forService: legacyService, account: provider.rawValue), !legacy.isEmpty {
            try? saveAPIKey(legacy, for: provider)
            return legacy
        }
        return ""
    }

    private func readKey(forService serviceName: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data, let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return str
    }
}

public enum AIServiceError: LocalizedError, Sendable {
    case notConfigured
    case missingAPIKey(AIProviderKind)
    case invalidURL
    case httpError(Int, String)
    case emptyResponse
    case keychainError(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "AI Assistant is disabled. Enable it in Media Manager → Settings (⌘,)."
        case .missingAPIKey(let p): return "No API key saved for \(p.rawValue). Add one in Settings (⌘,)."
        case .invalidURL: return "Invalid AI endpoint URL."
        case .httpError(let code, let msg): return "AI request failed (HTTP \(code)): \(msg)"
        case .emptyResponse: return "AI returned an empty response."
        case .keychainError(let s): return "Keychain error (\(s))."
        }
    }
}

public struct AIService: Sendable {
    private let keychain = KeychainStore()

    public init() {}

    public func explainFileDiff(
        fileName: String,
        leftText: String,
        rightText: String,
        config: AIConfiguration
    ) async throws -> String {
        let prompt = """
        Summarize the differences between the Left and Right versions of "\(fileName)" in 2-4 crisp bullet points.
        Be concrete and concise. Do not include preamble.

        --- LEFT ---
        \(String(leftText.prefix(8000)))

        --- RIGHT ---
        \(String(rightText.prefix(8000)))
        """
        return try await complete(prompt: prompt, config: config)
    }

    public func smartMergeHunk(
        fileName: String,
        leftLines: [String],
        rightLines: [String],
        config: AIConfiguration
    ) async throws -> [String] {
        let prompt = """
        Merge these two conflicting versions of a hunk in "\(fileName)" cleanly, preserving the intent of both sides where possible.
        Return ONLY the merged lines with no markdown code fences and no explanation.

        --- LEFT ---
        \(leftLines.joined(separator: "\n"))

        --- RIGHT ---
        \(rightLines.joined(separator: "\n"))
        """
        let raw = try await complete(prompt: prompt, config: config)
        return Self.stripCodeFences(raw).components(separatedBy: "\n")
    }

    public func auditSyncPlan(plan: SyncPlan, config: AIConfiguration) async throws -> String {
        let lines = plan.operations.prefix(80).map { "- \($0.kind.rawValue): \($0.relativePath)" }.joined(separator: "\n")
        let prompt = """
        Review this planned folder sync (\(plan.mode.rawValue), \(plan.operations.count) operations, \(plan.protectedCount) protected by rules).
        Flag any potential risks (secrets like .env/keys, config overwrites, destructive deletions, build artifacts) in 2-4 concise bullet points, or confirm it looks safe.

        Operations:
        \(lines)
        """
        return try await complete(prompt: prompt, config: config)
    }

    public func suggestExclusionRules(description: String, config: AIConfiguration) async throws -> [ExclusionRule] {
        let prompt = """
        Convert this exclusion request into file/folder glob patterns for a macOS folder sync app.
        Return ONLY one pattern per line in the format: pattern | short hint
        Use trailing `/` for directories (e.g. `node_modules/ | Node packages`) and `*` for globs (e.g. `*.env | Environment secrets`).

        Request: \(description)
        """
        let raw = try await complete(prompt: prompt, config: config)
        return Self.parseSuggestedRules(raw)
    }

    public func testConnection(config: AIConfiguration) async throws -> String {
        let models = try await fetchAvailableModels(config: config)
        return "Connected (\(models.count) models)"
    }

    public func runSkillPrompt(
        instruction: String,
        contextSummary: String,
        config: AIConfiguration
    ) async throws -> String {
        let fullPrompt = """
        \(instruction)

        --- MEDIA MANAGER CONTEXT ---
        \(String(contextSummary.prefix(12000)))
        """
        return try await complete(prompt: fullPrompt, config: config)
    }

    /// Queries the selected provider's live Models API to validate the key and populate the model dropdown.
    public func fetchAvailableModels(config: AIConfiguration) async throws -> [String] {
        let apiKey = keychain.loadAPIKey(for: config.provider)
        if config.provider.requiresAPIKey && apiKey.isEmpty {
            throw AIServiceError.missingAPIKey(config.provider)
        }

        switch config.provider {
        case .gemini:
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?key=\(apiKey)") else {
                throw AIServiceError.invalidURL
            }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            let data = try await send(req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]] else {
                throw AIServiceError.emptyResponse
            }
            let names: [String] = models.compactMap { m in
                guard let methods = m["supportedGenerationMethods"] as? [String],
                      methods.contains("generateContent"),
                      let rawName = m["name"] as? String else { return nil }
                let clean = rawName.replacingOccurrences(of: "models/", with: "")
                return clean.contains("gemini") ? clean : nil
            }
            return Array(Set(names)).sorted().reversed()

        case .openai:
            guard let url = URL(string: "https://api.openai.com/v1/models") else {
                throw AIServiceError.invalidURL
            }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            let data = try await send(req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = json["data"] as? [[String: Any]] else {
                throw AIServiceError.emptyResponse
            }
            let names = items.compactMap { $0["id"] as? String }
                .filter { $0.hasPrefix("gpt-") || $0.hasPrefix("o1") || $0.hasPrefix("o3") || $0.hasPrefix("o4") }
            return Array(Set(names)).sorted()

        case .anthropic:
            guard let url = URL(string: "https://api.anthropic.com/v1/models") else {
                throw AIServiceError.invalidURL
            }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let data = try await send(req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = json["data"] as? [[String: Any]] else {
                throw AIServiceError.emptyResponse
            }
            let names = items.compactMap { $0["id"] as? String }
            return Array(Set(names)).sorted().reversed()

        case .ollama:
            let base = config.ollamaBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let url = URL(string: "\(base)/api/tags") else {
                throw AIServiceError.invalidURL
            }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            let data = try await send(req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = json["models"] as? [[String: Any]] else {
                throw AIServiceError.emptyResponse
            }
            let names = items.compactMap { $0["name"] as? String }
            return Array(Set(names)).sorted()
        }
    }

    // MARK: - Parsing Helpers (Testable)

    public static func stripCodeFences(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: "\n")
        if !lines.isEmpty { lines.removeFirst() }
        if lines.last?.trimmingCharacters(in: .whitespaces) == "```" {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    public static func parseSuggestedRules(_ text: String) -> [ExclusionRule] {
        stripCodeFences(text)
            .components(separatedBy: "\n")
            .compactMap { line in
                let clean = line
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "^[-*•]\\s*", with: "", options: .regularExpression)
                guard !clean.isEmpty else { return nil }
                let parts = clean.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let pattern = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "`"))
                guard !pattern.isEmpty else { return nil }
                let hint = parts.count > 1 ? parts[1] : "AI suggested"
                return ExclusionRule(pattern: pattern, hint: hint, isEnabled: true, scope: .session)
            }
    }

    // MARK: - Provider Transport

    private func complete(prompt: String, config: AIConfiguration) async throws -> String {
        guard config.isEnabled else { throw AIServiceError.notConfigured }
        let apiKey = keychain.loadAPIKey(for: config.provider)
        if config.provider.requiresAPIKey && apiKey.isEmpty {
            throw AIServiceError.missingAPIKey(config.provider)
        }

        switch config.provider {
        case .gemini:
            return try await callGemini(prompt: prompt, model: config.modelName, apiKey: apiKey)
        case .openai:
            return try await callOpenAI(prompt: prompt, model: config.modelName, apiKey: apiKey)
        case .anthropic:
            return try await callAnthropic(prompt: prompt, model: config.modelName, apiKey: apiKey)
        case .ollama:
            return try await callOllama(prompt: prompt, model: config.modelName, baseURL: config.ollamaBaseURL)
        }
    }

    private func callGemini(prompt: String, model: String, apiKey: String) async throws -> String {
        let modelID = model.isEmpty ? AIProviderKind.gemini.defaultModel : model
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(modelID):generateContent?key=\(apiKey)") else {
            throw AIServiceError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["contents": [["parts": [["text": prompt]]]]]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data = try await send(req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let text = parts.first?["text"] as? String else {
            throw AIServiceError.emptyResponse
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func callOpenAI(prompt: String, model: String, apiKey: String) async throws -> String {
        guard let url = URL(string: "https://api.openai.com/v1/chat/completions") else {
            throw AIServiceError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": model.isEmpty ? AIProviderKind.openai.defaultModel : model,
            "messages": [["role": "user", "content": prompt]]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data = try await send(req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let text = message["content"] as? String else {
            throw AIServiceError.emptyResponse
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func callAnthropic(prompt: String, model: String, apiKey: String) async throws -> String {
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else {
            throw AIServiceError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let body: [String: Any] = [
            "model": model.isEmpty ? AIProviderKind.anthropic.defaultModel : model,
            "max_tokens": 1024,
            "messages": [["role": "user", "content": prompt]]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data = try await send(req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]],
              let text = content.first?["text"] as? String else {
            throw AIServiceError.emptyResponse
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func callOllama(prompt: String, model: String, baseURL: String) async throws -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/api/generate") else {
            throw AIServiceError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model.isEmpty ? AIProviderKind.ollama.defaultModel : model,
            "prompt": prompt,
            "stream": false
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data = try await send(req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["response"] as? String else {
            throw AIServiceError.emptyResponse
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIServiceError.emptyResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw AIServiceError.httpError(http.statusCode, String(bodyText.prefix(240)))
        }
        return data
    }
}
