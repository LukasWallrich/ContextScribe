import Foundation
import FoundationModels

/// On-device text refinement using the Apple Intelligence foundation model
/// (FoundationModels framework, macOS 26+). Free, offline, no API key.
///
/// The on-device model has a small context window (~4K tokens), so
/// `AppConfig.localRefinementInstructions` builds a compact prompt. On any
/// failure the caller falls back to the raw transcription.
public final class LocalRefinementService {

    public enum RefinementError: LocalizedError {
        case modelUnavailable(String)

        public var errorDescription: String? {
            switch self {
            case .modelUnavailable(let reason):
                return "Apple Intelligence is unavailable: \(reason)"
            }
        }
    }

    public var logHandler: ((DebugLog) -> Void)?

    /// The model's ~4K-token window must hold instructions, context, vocabulary,
    /// snippets, the transcript, and the response. The clipboard is the one
    /// unbounded input (the user-facing cap defaults to 5000 chars), so it gets
    /// its own tighter budget here to keep the rest of the prompt from being
    /// crowded out.
    private static let clipboardCharBudget = 1500

    public init() {}

    /// Human-readable description of why the on-device model is unavailable,
    /// or nil when it is ready to use.
    public static func availabilityIssue() -> String? {
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(.deviceNotEligible):
            return "This device does not support Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled):
            return "Apple Intelligence is not enabled in System Settings."
        case .unavailable(.modelNotReady):
            return "The Apple Intelligence model is still downloading or preparing."
        @unknown default:
            return "Apple Intelligence is unavailable on this system."
        }
    }

    /// Refines a raw dictation transcript into polished text.
    /// - Parameters mirror the prompt sections in `AppConfig.localRefinementInstructions`.
    public func refine(
        rawText: String,
        context: ContextData,
        language: String,
        customFormattingRules: String?,
        customVocabulary: String?,
        snippetExpansionRules: String?
    ) async throws -> String {
        if let issue = Self.availabilityIssue() {
            throw RefinementError.modelUnavailable(issue)
        }

        let boundedContext = context.truncatingClipboard(to: Self.clipboardCharBudget)
        if boundedContext.clipboardText?.count != context.clipboardText?.count {
            logHandler?(DebugLog(
                event: "Clipboard Context Truncated for Local Model",
                details: [
                    "original_chars": "\(context.clipboardText?.count ?? 0)",
                    "budget_chars": "\(Self.clipboardCharBudget)"
                ]
            ))
        }
        let contextJSON = boundedContext.toJSONString() ?? "{}"

        let instructions = AppConfig.localRefinementInstructions(
            profileName: context.profile.displayName,
            contextJSON: contextJSON,
            language: language,
            customFormattingRules: customFormattingRules,
            customVocabulary: customVocabulary,
            snippetExpansionRules: snippetExpansionRules
        )

        let session = LanguageModelSession(instructions: instructions)
        let response = try await session.respond(to: rawText)

        let refined = response.content.trimmingCharacters(in: .whitespacesAndNewlines)

        // Guardrails: cleanup must neither add content (ballooning output means
        // the model answered or elaborated) nor replace it (an output sharing
        // almost no vocabulary with the transcript is a refusal — "I'm sorry,
        // but I cannot assist…" — or an invention). Either way, paste the raw
        // transcript rather than the model's text.
        // (The +200 floor keeps very short dictations from tripping on punctuation.)
        let ballooned = refined.count > max(rawText.count * 2, rawText.count + 200)
        if ballooned || !Self.outputPreservesInput(input: rawText, output: refined) {
            logHandler?(DebugLog(
                event: "Refinement Discarded",
                details: [
                    "reason": ballooned
                        ? "Output ballooned beyond input; using raw transcript"
                        : "Output shares too little vocabulary with input (refusal or invention); using raw transcript",
                    "input_chars": "\(rawText.count)",
                    "output_chars": "\(refined.count)"
                ]
            ))
            return rawText
        }
        logHandler?(DebugLog(
            event: "Local Refinement Complete",
            details: [
                "input_chars": "\(rawText.count)",
                "output_chars": "\(refined.count)"
            ]
        ))
        return refined.isEmpty ? rawText : refined
    }

    /// True when the output plausibly IS the cleaned input: at least half of the
    /// input's distinctive words (4+ letters, so canonicalization and grammar
    /// fixes on short words don't count against it) survive into the output.
    /// A refusal or invented reply shares almost nothing and fails this.
    /// Internal for testing.
    static func outputPreservesInput(input: String, output: String) -> Bool {
        let contentWords: (String) -> Set<String> = { text in
            Set(text.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 4 })
        }
        let inputWords = contentWords(input)
        // Too few distinctive words to judge — accept.
        guard inputWords.count >= 3 else { return true }
        let outputWords = contentWords(output)
        let surviving = inputWords.intersection(outputWords).count
        return Double(surviving) >= 0.5 * Double(inputWords.count)
    }
}
