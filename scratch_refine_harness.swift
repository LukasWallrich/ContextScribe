import Foundation

// Test harness for the on-device refinement prompt. Compiled together with the
// real AppConfig / ContextData / LocalRefinementService sources, so it exercises
// exactly what the app runs. Usage:
//   swiftc scratch_refine_harness.swift ContextScribe/Models/{AppConfig,ContextData,DictationProfile,DebugLog}.swift ContextScribe/Services/LocalRefinementService.swift -o scratch_refine
//   ./scratch_refine

struct TestCase {
    let name: String
    let raw: String
    let context: ContextData
    /// Words that must appear in good output (content preservation)
    let mustContain: [String]
    /// Strings that must NOT appear (prompt-echo detection)
    let mustNotContain: [String]
}

let plainContext = ContextData(
    clipboardText: nil,
    windowTitle: "Untitled - TextEdit",
    appName: "TextEdit",
    bundleID: "com.apple.TextEdit",
    profile: .standard
)

let codeContext = ContextData(
    clipboardText: "func gatherContext(enabled: Bool, clipboardAge: TimeInterval?) -> ContextData",
    windowTitle: "ContextManagerService.swift",
    appName: "Xcode",
    bundleID: "com.apple.dt.Xcode",
    profile: .code
)

let cases: [TestCase] = [
    TestCase(
        name: "plain dictation (crash-session repro)",
        raw: "um one more test situation let's see what happens this time the subscription itself uh should be renewed next week and i want to make sure we we don't get charged twice",
        context: plainContext,
        mustContain: ["subscription", "renewed", "charged twice"],
        mustNotContain: ["Operator fix this", "Minimum Cleanup", "Style Profile", "As an AI"]
    ),
    TestCase(
        name: "short plain sentence",
        raw: "hi can you send me the report by friday thanks",
        context: plainContext,
        mustContain: ["report", "Friday"],
        mustNotContain: ["Operator", "Cleanup"]
    ),
    TestCase(
        name: "context token correction",
        raw: "the gather context function should also check the clipboard age",
        context: codeContext,
        mustContain: ["clipboard age"],
        mustNotContain: ["Operator fix this", "Cleanup"]
    ),
    TestCase(
        name: "plain with fillers",
        raw: "so um the meeting moved to three pm on thursday",
        context: plainContext,
        mustContain: ["meeting", "Thursday"],
        mustNotContain: ["Operator", "Cleanup"]
    ),
]

@main
struct RefineHarness {
static func main() async {
let service = LocalRefinementService()
if let issue = LocalRefinementService.availabilityIssue() {
    print("MODEL UNAVAILABLE: \(issue)")
    exit(1)
}

var failures = 0
for c in cases {
    print("=== \(c.name) ===")
    print("RAW: \(c.raw)")
    do {
        let out = try await service.refine(
            rawText: c.raw,
            context: c.context,
            language: "en",
            customFormattingRules: nil,
            customVocabulary: nil,
            snippetExpansionRules: nil
        )
        print("OUT (\(out.count) chars): \(out)")
        var problems: [String] = []
        let ratio = Double(out.count) / Double(c.raw.count)
        if ratio > 1.6 {
            problems.append("output \(String(format: "%.1f", ratio))x input length")
        }
        for needle in c.mustContain where !out.localizedCaseInsensitiveContains(needle) {
            problems.append("missing: \(needle)")
        }
        for needle in c.mustNotContain where out.localizedCaseInsensitiveContains(needle) {
            problems.append("prompt echo: \(needle)")
        }
        if problems.isEmpty {
            print("PASS")
        } else {
            failures += 1
            print("FAIL: \(problems.joined(separator: "; "))")
        }
    } catch {
        failures += 1
        print("ERROR: \(error.localizedDescription)")
    }
    print("")
}
print(failures == 0 ? "ALL PASS" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 2)
}
}
