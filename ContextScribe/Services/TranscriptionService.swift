import Foundation

/// Service for transcribing audio and refining text using OpenAI-compatible APIs
public final class TranscriptionService {

    // MARK: - Errors

    public enum TranscriptionError: LocalizedError {
        case noAPIKey
        case invalidAudioFile
        case networkError(Error)
        case apiError(String)
        case invalidResponse

        public var errorDescription: String? {
            switch self {
            case .noAPIKey:
                return "No API key found. Add one in Settings → Account & API."
            case .invalidAudioFile:
                return "Invalid or missing audio file"
            case .networkError(let error):
                return "Network error: \(error.localizedDescription)"
            case .apiError(let message):
                return "API error: \(message)"
            case .invalidResponse:
                return "Invalid response from API"
            }
        }
    }

    // MARK: - Properties

    private let keychainService: KeychainService
    public var baseURL: String
    private let timeout: TimeInterval
    public var logHandler: ((DebugLog) -> Void)?

    // MARK: - Initialization

    public init(
        keychainService: KeychainService = KeychainService(),
        baseURL: String = AppConfig.API.defaultBaseURL,
        timeout: TimeInterval = AppConfig.API.apiTimeout,
        logHandler: ((DebugLog) -> Void)? = nil
    ) {
        self.keychainService = keychainService
        self.baseURL = baseURL
        self.timeout = timeout
        self.logHandler = logHandler
    }

    // MARK: - Public Methods

    /// Transcribes audio file using Whisper API
    /// - Parameters:
    ///   - fileURL: URL of the audio file to transcribe
    ///   - model: The model to use (e.g., "whisper-1")
    ///   - language: Language code (e.g., "en")
    /// - Returns: Transcribed text
    /// - Throws: TranscriptionError if transcription fails
    public func transcribe(
        audioFile fileURL: URL,
        model: String = AppConfig.API.transcriptionModel,
        language: String = "en",
        keywords: [String] = []
    ) async throws -> String {
        let startTime = Date()

        logHandler?(DebugLog(
            event: "Transcription Started",
            details: [
                "model": model,
                "language": language,
                "file": fileURL.lastPathComponent
            ]
        ))

        // Verify file exists and is non-empty
        let path = fileURL.path
        let fileExists = FileManager.default.fileExists(atPath: path)
        let fileAttributes = try? FileManager.default.attributesOfItem(atPath: path)
        let fileSize = (fileAttributes?[.size] as? NSNumber)?.intValue ?? 0

        guard fileExists && fileSize > 0 else {
            logHandler?(DebugLog(
                event: "Transcription Failed",
                details: [
                    "error": "Invalid audio file",
                    "path": path,
                    "exists": String(fileExists),
                    "size_bytes": "\(fileSize)"
                ]
            ))
            throw TranscriptionError.invalidAudioFile
        }

        // Get API key
        guard let apiKey = try loadAPIKeyForCurrentProvider() else {
            logHandler?(DebugLog(event: "Transcription Failed", details: ["error": "No API key"]))
            throw TranscriptionError.noAPIKey
        }

        // Create request
        let url = try endpointURL("audio/transcriptions")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout * 2 // Allow 2x timeout for audio upload
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        // Create multipart form data
        let boundary = UUID().uuidString
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let httpBody = try createMultipartBody(
            fileURL: fileURL,
            boundary: boundary,
            model: model,
            language: language,
            keywords: Self.supportsKeywords(model: model) ? keywords : []
        )
        request.httpBody = httpBody

        // Send request
        let data: Data
        let response: URLResponse

        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            logHandler?(DebugLog(
                event: "Transcription Request Failed",
                details: [
                    "error": error.localizedDescription,
                    "underlying_error": String(describing: error)
                ]
            ))
            throw TranscriptionError.networkError(error)
        }

        // Check response
        guard let httpResponse = response as? HTTPURLResponse else {
            logHandler?(DebugLog(event: "Transcription Failed", details: ["error": "Invalid response"]))
            throw TranscriptionError.invalidResponse
        }

        guard httpResponse.statusCode == 200 else {
            let errorMessage = try? JSONDecoder().decode(OpenAIError.self, from: data).error.message
            logHandler?(DebugLog(
                event: "Transcription Failed",
                details: [
                    "error": errorMessage ?? "HTTP \(httpResponse.statusCode)",
                    "status_code": "\(httpResponse.statusCode)",
                    "response_body": responseSnippet(from: data)
                ]
            ))
            throw TranscriptionError.apiError(errorMessage ?? "HTTP \(httpResponse.statusCode)")
        }

        // Parse response
        let result: TranscriptionResponse

        do {
            result = try JSONDecoder().decode(TranscriptionResponse.self, from: data)
        } catch {
            logHandler?(DebugLog(
                event: "Transcription Failed",
                details: [
                    "error": "Invalid response format: \(error.localizedDescription)",
                    "response_body": responseSnippet(from: data)
                ]
            ))
            throw TranscriptionError.invalidResponse
        }
        let duration = Date().timeIntervalSince(startTime)

        logHandler?(DebugLog(
            event: "Transcription Completed",
            details: [
                "text": DebugLog.redactedPreview(result.text)
            ],
            duration: duration
        ))

        return result.text
    }

    /// Returns true if Gemini OpenAI-compatible single-pass audio processing can be used.
    public func supportsGeminiSinglePass(model: String, baseURL: String) -> Bool {
        let modelName = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return modelName.contains("gemini") && normalizedBaseURL.contains("generativelanguage.googleapis.com")
    }

    /// Returns true if OpenAI single-pass audio processing can be used with the current model.
    public func supportsOpenAISinglePass(model: String, baseURL: String) -> Bool {
        let modelName = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isOpenAIEndpoint = normalizedBaseURL.contains("api.openai.com")
        let isAudioModel = modelName.hasPrefix("gpt-audio")
        return isOpenAIEndpoint && isAudioModel
    }

    /// Returns true if a one-pass audio+refinement request is supported for this model/baseURL pair.
    public func supportsSinglePassAudioRefinement(model: String, baseURL: String) -> Bool {
        supportsGeminiSinglePass(model: model, baseURL: baseURL) ||
        supportsOpenAISinglePass(model: model, baseURL: baseURL)
    }

    /// Reasoning setting sent with chat requests. Dictation cleanup needs little or no
    /// reasoning, and Gemini 3+ thinks by default: with no setting, gemini-3-flash-preview
    /// took 4-10 s per clip versus ~1.2 s at "minimal" (2026-12-08 benchmark).
    public static func reasoningEffort(for model: String) -> String? {
        let name = model.lowercased()
        if name.hasPrefix("gpt-6") { return "none" }      // gpt-6 rejects "minimal"
        if name.hasPrefix("gpt-5") { return "low" }
        if name.contains("gemini") && !name.contains("gemini-2") { return "minimal" }
        return nil
    }

    /// gpt-transcribe accepts a `keywords[]` list; with the custom vocabulary passed this
    /// way it spelled 14/15 domain terms correctly versus 6/15 without (2026-12-08 test).
    public static func supportsKeywords(model: String) -> Bool {
        model.lowercased().hasPrefix("gpt-transcribe")
    }

    /// OpenAI reasoning-era models reject `max_tokens` and need `max_completion_tokens`.
    public static func usesMaxCompletionTokens(_ model: String) -> Bool {
        let name = model.lowercased()
        return name.hasPrefix("gpt-5") || name.hasPrefix("gpt-6")
    }

    /// Returns the keychain account slot expected for the current provider endpoint.
    public func requiredKeyAccountName(baseURL: String) -> String {
        let normalizedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedBaseURL.contains("generativelanguage.googleapis.com") {
            return AppConfig.Security.geminiKeychainAccountName
        }
        return AppConfig.Security.openAIKeychainAccountName
    }

    /// Returns true when `/audio/transcriptions` is expected to be available on the configured base URL.
    public func supportsAudioTranscriptionsEndpoint(baseURL: String) -> Bool {
        let normalizedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !normalizedBaseURL.contains("generativelanguage.googleapis.com")
    }

    /// Transcribes and refines audio in a single multimodal request.
    public func transcribeAndRefineSinglePassAudio(
        audioFile fileURL: URL,
        context: ContextData,
        model: String = AppConfig.API.geminiSinglePassModel,
        language: String = "en",
        customFormattingRules: String? = nil,
        customVocabulary: String? = nil,
        snippetExpansionRules: String? = nil,
        modeName: String? = nil
    ) async throws -> String {
        let startTime = Date()

        logHandler?(DebugLog(
            event: "Single-Pass Processing Started",
            details: [
                "model": model,
                "language": language,
                "file": fileURL.lastPathComponent
            ]
        ))

        let path = fileURL.path
        let fileExists = FileManager.default.fileExists(atPath: path)
        let fileAttributes = try? FileManager.default.attributesOfItem(atPath: path)
        let fileSize = (fileAttributes?[.size] as? NSNumber)?.intValue ?? 0

        guard fileExists && fileSize > 0 else {
            logHandler?(DebugLog(
                event: "Single-Pass Processing Failed",
                details: [
                    "error": "Invalid audio file",
                    "path": path,
                    "exists": String(fileExists),
                    "size_bytes": "\(fileSize)"
                ]
            ))
            throw TranscriptionError.invalidAudioFile
        }

        let maxInlineAudioBytes = 20 * 1024 * 1024
        guard fileSize <= maxInlineAudioBytes else {
            logHandler?(DebugLog(
                event: "Single-Pass Processing Failed",
                details: [
                    "error": "Audio file too large for inline audio",
                    "size_bytes": "\(fileSize)",
                    "max_bytes": "\(maxInlineAudioBytes)"
                ]
            ))
            throw TranscriptionError.apiError("Audio file exceeds the 20 MB limit for one-pass processing.")
        }

        guard let apiKey = try loadAPIKeyForCurrentProvider() else {
            logHandler?(DebugLog(event: "Single-Pass Processing Failed", details: ["error": "No API key"]))
            throw TranscriptionError.noAPIKey
        }

        let contextJSON = context.promptJSONString()
        let systemPrompt = AppConfig.systemPrompt(
            profileName: modeName ?? context.profile.displayName,
            contextJSON: contextJSON,
            language: language,
            customFormattingRules: customFormattingRules,
            customVocabulary: customVocabulary,
            snippetExpansionRules: snippetExpansionRules,
            audioInput: true
        )

        let audioData = try Data(contentsOf: fileURL)
        let url = try endpointURL("chat/completions")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout * 2
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var requestBody: [String: Any] = [
            "model": model,
            "messages": [
                [
                    "role": "system",
                    "content": systemPrompt
                ],
                [
                    "role": "user",
                    "content": [
                        [
                            "type": "text",
                            "text": "Transcribe this audio and apply the system instructions. Output only the final text."
                        ],
                        [
                            "type": "input_audio",
                            "input_audio": [
                                "data": audioData.base64EncodedString(),
                                "format": inputAudioFormat(for: fileURL)
                            ]
                        ]
                    ]
                ]
            ]
        ]

        if let effort = Self.reasoningEffort(for: model) {
            requestBody["reasoning_effort"] = effort
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            logHandler?(DebugLog(
                event: "Single-Pass Request Failed",
                details: [
                    "error": error.localizedDescription,
                    "underlying_error": String(describing: error)
                ]
            ))
            throw TranscriptionError.networkError(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            logHandler?(DebugLog(event: "Single-Pass Processing Failed", details: ["error": "Invalid response"]))
            throw TranscriptionError.invalidResponse
        }

        guard httpResponse.statusCode == 200 else {
            let errorMessage = try? JSONDecoder().decode(OpenAIError.self, from: data).error.message
            logHandler?(DebugLog(
                event: "Single-Pass Processing Failed",
                details: [
                    "error": errorMessage ?? "HTTP \(httpResponse.statusCode)",
                    "status_code": "\(httpResponse.statusCode)",
                    "response_body": responseSnippet(from: data)
                ]
            ))
            throw TranscriptionError.apiError(errorMessage ?? "HTTP \(httpResponse.statusCode)")
        }

        guard let assistantText = extractAssistantText(from: data) else {
            logHandler?(DebugLog(
                event: "Single-Pass Processing Failed",
                details: [
                    "error": "Could not extract assistant output",
                    "response_body": responseSnippet(from: data)
                ]
            ))
            throw TranscriptionError.invalidResponse
        }

        let finalText = assistantText.trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = Date().timeIntervalSince(startTime)

        logHandler?(DebugLog(
            event: "Single-Pass Processing Completed",
            details: [
                "text": DebugLog.redactedPreview(finalText)
            ],
            duration: duration
        ))

        return finalText
    }

    /// Refines transcribed text using context and profile
    /// - Parameters:
    ///   - rawText: Raw transcribed text
    ///   - context: Context data
    ///   - model: The model to use for refinement
    ///   - language: Language code for context (optional)
    ///   - customFormattingRules: Custom formatting rules from ModeConfiguration (optional)
    ///   - customVocabulary: Custom vocabulary for disambiguation (optional)
    ///   - snippetExpansionRules: Snippet expansion rules (optional)
    /// - Returns: Refined text
    /// - Throws: TranscriptionError if refinement fails
    public func refine(
        rawText: String,
        context: ContextData,
        model: String = AppConfig.API.refinementModel,
        language: String = "en",
        customFormattingRules: String? = nil,
        customVocabulary: String? = nil,
        snippetExpansionRules: String? = nil,
        modeName: String? = nil
    ) async throws -> String {
        let startTime = Date()

        // Create system prompt with context
        let contextJSON = context.promptJSONString()
        let systemPrompt = AppConfig.systemPrompt(
            profileName: modeName ?? context.profile.displayName,
            contextJSON: contextJSON,
            language: language,
            customFormattingRules: customFormattingRules,
            customVocabulary: customVocabulary,
            snippetExpansionRules: snippetExpansionRules
        )

        logHandler?(DebugLog(
            event: "Refinement Started",
            details: [
                "model": model,
                "profile": context.profile.displayName,
                "language": language,
                "raw_text": DebugLog.redactedPreview(rawText),
                "context_json": DebugLog.redactedPreview(contextJSON)
            ]
        ))

        logHandler?(DebugLog(
            event: "System Prompt",
            details: ["prompt": DebugLog.redactedPreview(systemPrompt)]
        ))

        // Get API key
        guard let apiKey = try loadAPIKeyForCurrentProvider() else {
            logHandler?(DebugLog(event: "Refinement Failed", details: ["error": "No API key"]))
            throw TranscriptionError.noAPIKey
        }

        // Create request
        let url = try endpointURL("chat/completions")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // Match the transcription request's allowance: a 10s cap frequently timed out on
        // longer refinements and silently fell back to raw text.
        request.timeoutInterval = timeout * 2
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        // Create request body - handle both max_tokens and max_completion_tokens.
        // Size the cap from the input for ALL models: refined output can't meaningfully
        // exceed the input plus headroom, and a fixed small cap (e.g. 500) truncated long
        // dictations mid-sentence for non-reasoning models. Reasoning models (gpt-5-*)
        // additionally need headroom for hidden reasoning tokens.
        // Estimate: ~1000 base + roughly 1 token per 3 chars of input.
        let isReasoningModel = Self.usesMaxCompletionTokens(model)
        let estimatedInputTokens = (systemPrompt.count + rawText.count) / 3
        let tokenLimit = 1000 + estimatedInputTokens

        let requestBody = ChatCompletionRequest(
            model: model,
            messages: [
                ChatMessage(role: "system", content: systemPrompt),
                // Labelled and fenced so a dictated question reads as text to clean up, not a request.
                ChatMessage(role: "user", content: "Clean up this dictated transcript.\n\n<transcript>\n\(rawText)\n</transcript>")
            ],
            maxTokens: isReasoningModel ? nil : tokenLimit,
            maxCompletionTokens: isReasoningModel ? tokenLimit : nil,
            reasoningEffort: Self.reasoningEffort(for: model)
        )

        request.httpBody = try JSONEncoder().encode(requestBody)

        // Send request
        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                logHandler?(DebugLog(event: "Refinement Failed", details: ["error": "Invalid response"]))
                throw TranscriptionError.invalidResponse
            }

            guard httpResponse.statusCode == 200 else {
                let errorMessage = try? JSONDecoder().decode(OpenAIError.self, from: data).error.message
                logHandler?(DebugLog(
                    event: "Refinement Failed",
                    details: [
                        "error": errorMessage ?? "HTTP \(httpResponse.statusCode)",
                        "status_code": "\(httpResponse.statusCode)",
                        "response_body": responseSnippet(from: data),
                        "fallback": "Returning raw text"
                    ]
                ))
                throw TranscriptionError.apiError(errorMessage ?? "HTTP \(httpResponse.statusCode)")
            }

            // Parse response
            let result: ChatCompletionResponse

            do {
                result = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
            } catch {
                logHandler?(DebugLog(
                    event: "Refinement Failed",
                    details: [
                        "error": "Invalid response format: \(error.localizedDescription)",
                        "response_body": responseSnippet(from: data)
                    ]
                ))
                throw TranscriptionError.invalidResponse
            }
            guard let refinedText = result.choices.first?.message.content else {
                logHandler?(DebugLog(event: "Refinement Failed", details: ["error": "Invalid response format"]))
                throw TranscriptionError.invalidResponse
            }

            let finalText = refinedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !finalText.isEmpty else {
                // Callers fall back to the raw transcript (with a warning) on this error.
                logHandler?(DebugLog(event: "Refinement Failed", details: ["error": "Model returned no text"]))
                throw TranscriptionError.invalidResponse
            }
            let duration = Date().timeIntervalSince(startTime)

            logHandler?(DebugLog(
                event: "Refinement Completed",
                details: [
                    "refined_text": DebugLog.redactedPreview(finalText)
                ],
                duration: duration
            ))

            return finalText
        } catch {
            // On refinement failure, return raw text as fallback
            if case TranscriptionError.apiError = error {
                logHandler?(DebugLog(
                    event: "Refinement Fallback",
                    details: ["reason": "API error, returning raw text"]
                ))
                return rawText
            }
            if case TranscriptionError.invalidResponse = error {
                throw error
            }
            logHandler?(DebugLog(
                event: "Refinement Failed",
                details: [
                    "error": error.localizedDescription,
                    "underlying_error": String(describing: error)
                ]
            ))
            throw error
        }
    }

    /// Transcribes and refines audio in one call
    /// - Parameters:
    ///   - fileURL: URL of the audio file
    ///   - language: Language code (can be full locale like "en-GB" or simple "en")
    ///   - context: Context data for refinement
    ///   - model: The model to use for refinement
    ///   - customFormattingRules: Custom formatting rules from ModeConfiguration (optional)
    ///   - customVocabulary: Custom vocabulary for disambiguation (optional)
    ///   - snippetExpansionRules: Snippet expansion rules (optional)
    /// - Returns: Refined text
    /// - Throws: TranscriptionError if process fails
    public func transcribeAndRefine(
        audioFile fileURL: URL,
        language: String = "en",
        context: ContextData,
        model: String = AppConfig.API.refinementModel,
        customFormattingRules: String? = nil,
        customVocabulary: String? = nil,
        snippetExpansionRules: String? = nil,
        modeName: String? = nil
    ) async throws -> String {
        // Extract 2-letter language code for transcription model (en-GB -> en)
        let transcriptionLanguage = String(language.prefix(2)).lowercased()

        // Step 1: Transcribe
        let rawText = try await transcribe(audioFile: fileURL, language: transcriptionLanguage)

        // Step 2: Refine (with fallback to raw text)
        do {
            return try await refine(
                rawText: rawText,
                context: context,
                model: model,
                language: language,
                customFormattingRules: customFormattingRules,
                customVocabulary: customVocabulary,
                snippetExpansionRules: snippetExpansionRules,
                modeName: modeName
            )
        } catch {
            // If refinement fails, return raw transcription
            logHandler?(DebugLog(
                event: "Refinement Fallback",
                details: [
                    "reason": "Error during refinement, returning raw text",
                    "error": error.localizedDescription,
                    "underlying_error": String(describing: error)
                ]
            ))
            return rawText
        }
    }

    // MARK: - Private Methods

    private func createMultipartBody(
        fileURL: URL,
        boundary: String,
        model: String,
        language: String,
        keywords: [String] = []
    ) throws -> Data {
        var body = Data()

        // Custom vocabulary as recognition hints (gpt-transcribe `keywords[]`)
        for keyword in keywords {
            body.append("--\(boundary)\r\n")
            body.append("Content-Disposition: form-data; name=\"keywords[]\"\r\n\r\n")
            body.append("\(keyword)\r\n")
        }

        // Add model field
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
        body.append("\(model)\r\n")

        // Add language field
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"language\"\r\n\r\n")
        body.append("\(language)\r\n")

        // Add file
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileURL.lastPathComponent)\"\r\n")
        body.append("Content-Type: \(mimeType(for: fileURL))\r\n\r\n")

        let fileData = try Data(contentsOf: fileURL)
        body.append(fileData)
        body.append("\r\n")

        // End boundary
        body.append("--\(boundary)--\r\n")

        return body
    }

    private func mimeType(for fileURL: URL) -> String {
        switch fileURL.pathExtension.lowercased() {
        case "wav":
            return "audio/wav"
        case "m4a":
            return "audio/m4a"
        case "caf":
            return "audio/x-caf"
        default:
            return "application/octet-stream"
        }
    }

    private func inputAudioFormat(for fileURL: URL) -> String {
        let ext = fileURL.pathExtension.lowercased()
        switch ext {
        case "wav", "mp3", "flac", "aiff", "aac", "ogg", "m4a":
            return ext
        default:
            return "wav"
        }
    }

    private func extractAssistantText(from data: Data) -> String? {
        if let decoded = try? JSONDecoder().decode(ChatCompletionResponse.self, from: data),
           let content = decoded.choices.first?.message.content {
            return content
        }

        guard
            let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = raw["choices"] as? [[String: Any]],
            let message = choices.first?["message"] as? [String: Any]
        else {
            return nil
        }

        if let content = message["content"] as? String {
            return content
        }

        if let contentParts = message["content"] as? [[String: Any]] {
            let text = contentParts
                .compactMap { $0["text"] as? String }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }

        return nil
    }

    /// A malformed custom base URL (e.g. a bad port) becomes a recoverable error, so the
    /// recording is kept for retry instead of the app crashing.
    private func endpointURL(_ path: String) throws -> URL {
        guard let url = URL(string: "\(baseURL)/\(path)"), url.scheme != nil, url.host != nil else {
            throw TranscriptionError.apiError("Invalid API base URL: \(baseURL)")
        }
        return url
    }

    /// Google API keys start with "AIza"; used to tell a pre-migration Gemini key stored in the
    /// OpenAI slot from an OpenAI key, which must never be sent to Google.
    public static func isLikelyGeminiKey(_ key: String) -> Bool {
        key.hasPrefix("AIza")
    }

    private func loadAPIKeyForCurrentProvider() throws -> String? {
        let requiredAccount = requiredKeyAccountName(baseURL: baseURL)

        if let key = try keychainService.loadAPIKey(forAccount: requiredAccount) {
            return key
        }

        // Migration fallback: before provider-specific key storage, a single key was stored in
        // the OpenAI slot. Keep compatibility for Gemini users until they explicitly save a Gemini key.
        if requiredAccount == AppConfig.Security.geminiKeychainAccountName,
           let legacyKey = try keychainService.loadAPIKey(forAccount: AppConfig.Security.openAIKeychainAccountName),
           Self.isLikelyGeminiKey(legacyKey) {
            return legacyKey
        }

        // Backward compatibility for custom keychain account configurations
        // (e.g., injected test keychains using non-provider-specific account names). Never for a
        // provider slot: in the app the default account is the OpenAI slot, whose key must not
        // be sent to another provider.
        let providerAccounts = [AppConfig.Security.openAIKeychainAccountName, AppConfig.Security.geminiKeychainAccountName]
        if !providerAccounts.contains(keychainService.defaultAccountName),
           let defaultConfiguredKey = try keychainService.loadAPIKey() {
            return defaultConfiguredKey
        }

        return nil
    }

    private func responseSnippet(from data: Data, limit: Int = 1000) -> String {
        let body = String(data: data, encoding: .utf8) ?? "<non-utf8>"
        if body.count > limit {
            let prefix = body.prefix(limit)
            return String(prefix) + " [truncated]"
        }
        return body
    }
}

// MARK: - Data Extensions

private extension Data {
    mutating func append(_ string: String) {
        if let data = string.data(using: .utf8) {
            append(data)
        }
    }
}

// MARK: - API Models

private struct TranscriptionResponse: Codable {
    let text: String
}

// Temperature is intentionally omitted because some models (e.g., gpt-5-nano) reject it.
private struct ChatCompletionRequest: Codable {
    let model: String
    let messages: [ChatMessage]
    let maxTokens: Int?
    let maxCompletionTokens: Int?
    let reasoningEffort: String?

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case maxTokens = "max_tokens"
        case maxCompletionTokens = "max_completion_tokens"
        case reasoningEffort = "reasoning_effort"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(model, forKey: .model)
        try container.encode(messages, forKey: .messages)

        // Encode only the non-nil token parameter
        if let maxCompletionTokens = maxCompletionTokens {
            try container.encode(maxCompletionTokens, forKey: .maxCompletionTokens)
        } else if let maxTokens = maxTokens {
            try container.encode(maxTokens, forKey: .maxTokens)
        }

        // Include reasoning effort for reasoning models
        if let reasoningEffort = reasoningEffort {
            try container.encode(reasoningEffort, forKey: .reasoningEffort)
        }
    }
}

private struct ChatMessage: Codable {
    let role: String
    let content: String
}

private struct ChatCompletionResponse: Codable {
    let choices: [Choice]

    struct Choice: Codable {
        let message: ChatMessage
    }
}

private struct OpenAIError: Codable {
    let error: ErrorDetail

    struct ErrorDetail: Codable {
        let message: String
    }
}
