import Foundation

/// Cloud text refinement over an OpenAI-compatible chat-completions endpoint.
/// Two providers are supported; both use the same compact instructions as the
/// on-device path. Callers fall back to `LocalRefinementService` on any error,
/// so failures here throw rather than degrade silently.
public final class CloudRefinementService {

    public enum Provider: String, CaseIterable {
        case gemini
        case openai

        public var displayName: String {
            switch self {
            case .gemini: return "Google Gemini"
            case .openai: return "OpenAI"
            }
        }

        var baseURL: String {
            switch self {
            case .gemini: return AppConfig.CloudRefinement.geminiBaseURL
            case .openai: return AppConfig.CloudRefinement.openAIBaseURL
            }
        }

        public var defaultModel: String {
            switch self {
            case .gemini: return AppConfig.CloudRefinement.geminiDefaultModel
            case .openai: return AppConfig.CloudRefinement.openAIDefaultModel
            }
        }

        public var keychainAccount: String {
            switch self {
            case .gemini: return AppConfig.Security.geminiKeychainAccountName
            case .openai: return AppConfig.Security.openAIKeychainAccountName
            }
        }
    }

    public enum CloudRefinementError: LocalizedError {
        case noAPIKey(Provider)
        case httpError(Int, String)
        case emptyResponse

        public var errorDescription: String? {
            switch self {
            case .noAPIKey(let provider):
                return "No API key stored for \(provider.displayName)"
            case .httpError(let code, let body):
                return "Cloud refinement failed (HTTP \(code)): \(body)"
            case .emptyResponse:
                return "Cloud refinement returned no text"
            }
        }
    }

    public var logHandler: ((DebugLog) -> Void)?

    private let keychain: KeychainService

    public init(keychain: KeychainService = KeychainService()) {
        self.keychain = keychain
    }

    public func hasAPIKey(for provider: Provider) -> Bool {
        (try? keychain.loadAPIKey(forAccount: provider.keychainAccount)) != nil
    }

    /// Refines a transcript via the given provider. Applies the same
    /// ballooning/refusal guardrails as the local path; a guardrail hit throws
    /// so the caller can fall back rather than paste model chatter.
    public func refine(
        rawText: String,
        context: ContextData,
        provider: Provider,
        model: String? = nil,
        language: String,
        customFormattingRules: String?,
        customVocabulary: String?,
        snippetExpansionRules: String?
    ) async throws -> String {
        guard let apiKey = try? keychain.loadAPIKey(forAccount: provider.keychainAccount) else {
            throw CloudRefinementError.noAPIKey(provider)
        }

        let modelName = model?.isEmpty == false ? model! : provider.defaultModel

        let instructions = AppConfig.localRefinementInstructions(
            profileName: context.profile.displayName,
            contextJSON: context.toJSONString() ?? "{}",
            language: language,
            customFormattingRules: customFormattingRules,
            customVocabulary: customVocabulary,
            snippetExpansionRules: snippetExpansionRules
        )

        var request = URLRequest(url: URL(string: "\(provider.baseURL)/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = AppConfig.CloudRefinement.requestTimeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        // Output cannot meaningfully exceed the input plus headroom.
        let tokenLimit = 500 + rawText.count / 3
        var body: [String: Any] = [
            "model": modelName,
            "temperature": 0,
            "max_tokens": tokenLimit,
            "messages": [
                ["role": "system", "content": instructions],
                ["role": "user", "content": rawText]
            ]
        ]
        if provider == .openai {
            // Priority processing: measurably lower latency, negligible absolute cost.
            body["service_tier"] = "priority"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let started = Date()
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let preview = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw CloudRefinementError.httpError(code, preview)
        }

        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = json["choices"] as? [[String: Any]],
            let message = choices.first?["message"] as? [String: Any],
            let content = message["content"] as? String
        else {
            throw CloudRefinementError.emptyResponse
        }

        let refined = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !refined.isEmpty else { throw CloudRefinementError.emptyResponse }

        let ballooned = refined.count > max(rawText.count * 2, rawText.count + 200)
        if ballooned || !LocalRefinementService.outputPreservesInput(input: rawText, output: refined) {
            throw CloudRefinementError.httpError(
                0, "Guardrail: output does not look like the cleaned transcript")
        }

        logHandler?(DebugLog(
            event: "Cloud Refinement Complete",
            details: [
                "provider": provider.rawValue,
                "model": modelName,
                "input_chars": "\(rawText.count)",
                "output_chars": "\(refined.count)",
                "duration": String(format: "%.2fs", Date().timeIntervalSince(started))
            ]
        ))
        return refined
    }
}
