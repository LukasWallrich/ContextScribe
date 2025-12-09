import Foundation

/// Service for transcribing audio and refining text using OpenAI APIs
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
                return "No API key found. Please add your OpenAI API key in Settings."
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
    private let baseURL = "https://api.openai.com/v1"
    private let timeout: TimeInterval
    public var logHandler: ((DebugLog) -> Void)?

    // MARK: - Initialization

    public init(
        keychainService: KeychainService = KeychainService(),
        timeout: TimeInterval = AppConfig.API.apiTimeout,
        logHandler: ((DebugLog) -> Void)? = nil
    ) {
        self.keychainService = keychainService
        self.timeout = timeout
        self.logHandler = logHandler
    }

    // MARK: - Public Methods

    /// Transcribes audio file using gpt-4o-transcribe
    /// - Parameters:
    ///   - fileURL: URL of the audio file to transcribe
    ///   - language: Language code (e.g., "en")
    /// - Returns: Transcribed text
    /// - Throws: TranscriptionError if transcription fails
    public func transcribe(audioFile fileURL: URL, language: String = "en") async throws -> String {
        let startTime = Date()

        logHandler?(DebugLog(
            event: "Transcription Started",
            details: [
                "model": AppConfig.API.transcriptionModel,
                "language": language,
                "file": fileURL.lastPathComponent
            ]
        ))

        // Get API key
        guard let apiKey = try keychainService.loadAPIKey() else {
            logHandler?(DebugLog(event: "Transcription Failed", details: ["error": "No API key"]))
            throw TranscriptionError.noAPIKey
        }

        // Verify file exists
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            logHandler?(DebugLog(event: "Transcription Failed", details: ["error": "Invalid audio file"]))
            throw TranscriptionError.invalidAudioFile
        }

        // Create request
        let url = URL(string: "\(baseURL)/audio/transcriptions")!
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
            model: AppConfig.API.transcriptionModel,
            language: language
        )
        request.httpBody = httpBody

        // Send request
        let (data, response) = try await URLSession.shared.data(for: request)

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
                    "status_code": "\(httpResponse.statusCode)"
                ]
            ))
            throw TranscriptionError.apiError(errorMessage ?? "HTTP \(httpResponse.statusCode)")
        }

        // Parse response
        let result = try JSONDecoder().decode(TranscriptionResponse.self, from: data)
        let duration = Date().timeIntervalSince(startTime)

        logHandler?(DebugLog(
            event: "Transcription Completed",
            details: [
                "text_length": "\(result.text.count) chars",
                "text_preview": String(result.text.prefix(100))
            ],
            duration: duration
        ))

        return result.text
    }

    /// Refines transcribed text using context and profile
    /// - Parameters:
    ///   - rawText: Raw transcribed text
    ///   - context: Context data
    ///   - model: The model to use for refinement
    ///   - language: Language code for context (optional)
    /// - Returns: Refined text
    /// - Throws: TranscriptionError if refinement fails
    public func refine(rawText: String, context: ContextData, model: String = AppConfig.API.refinementModel, language: String = "en") async throws -> String {
        let startTime = Date()

        // Create system prompt with context
        let contextJSON = context.toJSONString() ?? "{}"
        let systemPrompt = AppConfig.systemPrompt(
            profileName: context.profile.displayName,
            contextJSON: contextJSON,
            language: language
        )

        logHandler?(DebugLog(
            event: "Refinement Started",
            details: [
                "model": model,
                "profile": context.profile.displayName,
                "language": language,
                "raw_text_length": "\(rawText.count) chars",
                "raw_text_preview": String(rawText.prefix(100)),
                "context_json": contextJSON
            ]
        ))

        logHandler?(DebugLog(
            event: "System Prompt",
            details: ["prompt": systemPrompt]
        ))

        // Get API key
        guard let apiKey = try keychainService.loadAPIKey() else {
            logHandler?(DebugLog(event: "Refinement Failed", details: ["error": "No API key"]))
            throw TranscriptionError.noAPIKey
        }

        // Create request
        let url = URL(string: "\(baseURL)/chat/completions")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        // Create request body - handle both max_tokens and max_completion_tokens
        let requestBody = ChatCompletionRequest(
            model: model,
            messages: [
                ChatMessage(role: "system", content: systemPrompt),
                ChatMessage(role: "user", content: rawText)
            ],
            temperature: 0.3,
            maxTokens: 500,
            maxCompletionTokens: model.contains("gpt-5") ? 500 : nil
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
                        "fallback": "Returning raw text"
                    ]
                ))
                throw TranscriptionError.apiError(errorMessage ?? "HTTP \(httpResponse.statusCode)")
            }

            // Parse response
            let result = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
            guard let refinedText = result.choices.first?.message.content else {
                logHandler?(DebugLog(event: "Refinement Failed", details: ["error": "Invalid response format"]))
                throw TranscriptionError.invalidResponse
            }

            let finalText = refinedText.trimmingCharacters(in: .whitespacesAndNewlines)
            let duration = Date().timeIntervalSince(startTime)

            logHandler?(DebugLog(
                event: "Refinement Completed",
                details: [
                    "refined_text_length": "\(finalText.count) chars",
                    "refined_text": finalText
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
            throw error
        }
    }

    /// Transcribes and refines audio in one call
    /// - Parameters:
    ///   - fileURL: URL of the audio file
    ///   - language: Language code (can be full locale like "en-GB" or simple "en")
    ///   - context: Context data for refinement
    ///   - model: The model to use for refinement
    /// - Returns: Refined text
    /// - Throws: TranscriptionError if process fails
    public func transcribeAndRefine(
        audioFile fileURL: URL,
        language: String = "en",
        context: ContextData,
        model: String = AppConfig.API.refinementModel
    ) async throws -> String {
        // Extract 2-letter language code for transcription model (en-GB -> en)
        let transcriptionLanguage = String(language.prefix(2)).lowercased()

        // Step 1: Transcribe
        let rawText = try await transcribe(audioFile: fileURL, language: transcriptionLanguage)

        // Step 2: Refine (with fallback to raw text)
        do {
            return try await refine(rawText: rawText, context: context, model: model, language: language)
        } catch {
            // If refinement fails, return raw transcription
            logHandler?(DebugLog(
                event: "Refinement Fallback",
                details: ["reason": "Error during refinement, returning raw text"]
            ))
            return rawText
        }
    }

    // MARK: - Private Methods

    private func createMultipartBody(
        fileURL: URL,
        boundary: String,
        model: String,
        language: String
    ) throws -> Data {
        var body = Data()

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
        body.append("Content-Type: audio/m4a\r\n\r\n")

        let fileData = try Data(contentsOf: fileURL)
        body.append(fileData)
        body.append("\r\n")

        // End boundary
        body.append("--\(boundary)--\r\n")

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

private struct ChatCompletionRequest: Codable {
    let model: String
    let messages: [ChatMessage]
    let temperature: Double
    let maxTokens: Int?
    let maxCompletionTokens: Int?

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case temperature
        case maxTokens = "max_tokens"
        case maxCompletionTokens = "max_completion_tokens"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(model, forKey: .model)
        try container.encode(messages, forKey: .messages)
        try container.encode(temperature, forKey: .temperature)

        // Encode only the non-nil token parameter
        if let maxCompletionTokens = maxCompletionTokens {
            try container.encode(maxCompletionTokens, forKey: .maxCompletionTokens)
        } else if let maxTokens = maxTokens {
            try container.encode(maxTokens, forKey: .maxTokens)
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
