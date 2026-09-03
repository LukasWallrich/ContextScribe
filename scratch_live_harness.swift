import Foundation
import AVFoundation
import Speech

// Live-session harness for LocalTranscriptionService: simulates the app's real
// feed path (16 kHz mono Int16 buffers arriving every ~100 ms, starting BEFORE
// startSession has finished) using a synthesized speech WAV passed as argv[1].
// Verifies the two live-session bugs: lost opening words and duplicated
// partial results in the final transcript.

@main
struct LiveHarness {
static func main() async {
    setbuf(stdout, nil)
    // A bare CLI binary cannot show the speech-permission prompt; surface the
    // status instead of hanging inside startSession's authorization await.
    let auth = SFSpeechRecognizer.authorizationStatus()
    print("speech auth status: \(auth.rawValue) (2=denied 3=authorized 0=notDetermined)")
    if auth != .authorized {
        print("NOT AUTHORIZED for this binary — grant Speech Recognition to the invoking terminal/app, or run once to trigger the prompt")
        if auth == .notDetermined {
            let granted = await withCheckedContinuation { c in
                let timer = DispatchWorkItem { c.resume(returning: false) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timer)
                SFSpeechRecognizer.requestAuthorization { s in timer.cancel(); c.resume(returning: s == .authorized) }
            }
            print("prompt result: \(granted ? "granted" : "not granted/timed out")")
            if !granted { exit(1) }
        } else {
            exit(1)
        }
    }
    let wavPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "scratch_speech.wav"
    guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: wavPath)) else {
        print("cannot open \(wavPath)"); exit(1)
    }

    // Engine target format: 16 kHz mono Int16 (mirrors AudioEngineService).
    guard let engineFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false
    ), let converter = AVAudioConverter(from: file.processingFormat, to: engineFormat) else {
        print("format setup failed"); exit(1)
    }

    // Decode the whole file into 100ms Int16 chunks up front.
    var chunks: [AVAudioPCMBuffer] = []
    let inChunk = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
    while true {
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: inChunk) else { break }
        try? file.read(into: inBuf, frameCount: inChunk)
        if inBuf.frameLength == 0 { break }
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: engineFormat, frameCapacity: 3200) else { break }
        var fed = false
        var err: NSError?
        converter.convert(to: outBuf, error: &err) { _, st in
            if fed { st.pointee = .noDataNow; return nil }
            fed = true; st.pointee = .haveData; return inBuf
        }
        if outBuf.frameLength > 0 { chunks.append(outBuf) }
    }
    print("decoded \(chunks.count) chunks of ~100ms")

    let service = LocalTranscriptionService()
    service.logHandler = { log in print("  [log] \(log.event) \(log.details)") }
    var previews = 0
    service.onPartialText = { _ in previews += 1 }

    // Feed task starts immediately — BEFORE startSession completes — exactly
    // like the app, where pre-buffering audio flows from the moment Fn is held.
    let feeder = Task {
        for chunk in chunks {
            service.feed(chunk)
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    do {
        try await service.startSession(languageTag: "en")
    } catch {
        print("startSession failed: \(error.localizedDescription)"); exit(1)
    }

    await feeder.value
    try? await Task.sleep(nanoseconds: 500_000_000)
    let transcript = await service.finalizeSession() ?? ""
    print("TRANSCRIPT: \(transcript)")
    print("previews received: \(previews)")

    var failures: [String] = []
    let lower = transcript.lowercased()
    if !lower.contains("quick brown fox") { failures.append("opening words missing") }
    // Duplication check: any 3-word sequence appearing twice means partials were stacked.
    let words = lower.split(separator: " ").map(String.init)
    var seen = Set<String>()
    for i in 0..<(max(words.count, 3) - 3) {
        let tri = words[i...i+2].joined(separator: " ")
        if !seen.insert(tri).inserted { failures.append("duplicated phrase: \(tri)"); break }
    }
    if transcript.isEmpty { failures.append("empty transcript") }

    if failures.isEmpty { print("ALL PASS") } else { print("FAIL: \(failures.joined(separator: "; "))") }
    exit(failures.isEmpty ? 0 : 2)
}
}
