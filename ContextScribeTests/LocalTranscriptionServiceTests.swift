import AVFoundation
import XCTest
@testable import ContextScribe

final class LocalTranscriptionServiceTests: XCTestCase {

    func testScriptIsBundled() {
        let url = LocalTranscriptionService().scriptURL()
        XCTAssertNotNil(url, "local_transcribe.py should ship as a resource")
        if let url {
            let source = try? String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(source?.contains("mlx-audio==") ?? false, "Script should pin its mlx-audio dependency")
        }
    }

    func testUVCandidatesIncludeCommonInstallLocations() {
        let candidates = LocalTranscriptionService.uvCandidates(home: "/Users/test")
        XCTAssertTrue(candidates.contains("/Users/test/.local/bin/uv"))
        XCTAssertTrue(candidates.contains("/opt/homebrew/bin/uv"))
    }

    func testLocalModeIsOffByDefault() {
        XCTAssertFalse(AppConfig.StateDefaults.useLocalTranscription)
    }

    /// End-to-end run of the real model. Needs uv and the cached model, so it only runs
    /// when CONTEXTSCRIBE_LOCAL_ASR_TEST=1.
    func testTranscribesSpokenAudioEndToEnd() async throws {
        guard ProcessInfo.processInfo.environment["CONTEXTSCRIBE_LOCAL_ASR_TEST"] == "1" else {
            throw XCTSkip("Set CONTEXTSCRIBE_LOCAL_ASR_TEST=1 to run the local model")
        }
        let service = LocalTranscriptionService()
        try XCTSkipIf(service.uvPath() == nil, "uv not installed")

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("contextscribe-local-asr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appendingPathComponent("speech.wav")

        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", wav.path, "--data-format=LEI16@16000",
                         "Um, please send the report to the team by Friday."]
        try say.run()
        say.waitUntilExit()

        service.idleTimeout = 3
        service.prepare()
        let first = Date()
        let text = try await service.transcribe(audioFile: wav, language: "en-GB")
        XCTAssertTrue(text.lowercased().contains("report"), "Got: \(text)")
        XCTAssertFalse(text.lowercased().contains("um,"), "Clean mode should drop fillers. Got: \(text)")
        let coldSeconds = Date().timeIntervalSince(first)

        // Second request reuses the loaded helper, so it should be much faster.
        let second = Date()
        _ = try await service.transcribe(audioFile: wav, language: "en")
        let warmSeconds = Date().timeIntervalSince(second)
        XCTAssertLessThan(warmSeconds, 1.0, "warm request took \(warmSeconds)s (cold \(coldSeconds)s)")

        // Live preview of a recording that is still being written (stale WAV sizes, as
        // AVAudioFile leaves them until close), fed in half-second steps.
        let phrases = dir.appendingPathComponent("phrases.wav")
        let sayPhrases = Process()
        sayPhrases.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        sayPhrases.arguments = ["-o", phrases.path, "--data-format=LEI16@16000",
                                "Please send the report to the team by Friday. [[slnc 1500]] Then book the room for Monday."]
        try sayPhrases.run()
        sayPhrases.waitUntilExit()
        let pcm = try Self.pcmData(ofWAV: phrases)
        // Speech synthesis can outlast the 3 s idle timeout on a busy Mac, and previews never
        // restart the helper, so make sure it is running.
        _ = try await service.transcribe(audioFile: wav, language: "en")
        let growing = dir.appendingPathComponent("growing.wav")
        try Self.streamingWAVHeader().write(to: growing)
        let handle = try FileHandle(forWritingTo: growing)
        var live = ""
        var slowest: TimeInterval = 0
        for start in stride(from: 0, to: pcm.count, by: 16_000) {
            try handle.seekToEnd()
            try handle.write(contentsOf: pcm.subdata(in: start..<min(start + 16_000, pcm.count)))
            let t = Date()
            live = try await service.transcribeLive(recording: growing, session: "test", language: "en")
            slowest = max(slowest, Date().timeIntervalSince(t))
        }
        try handle.close()
        XCTAssertTrue(live.lowercased().contains("report"), "Got: \(live)")
        XCTAssertTrue(live.lowercased().contains("monday"), "Got: \(live)")
        XCTAssertLessThan(slowest, 1.0, "slowest live update took \(slowest)s")

        // Finishing the recording reuses the live session: the phrase before the pause is
        // already committed, so only the rest is transcribed. A second final request has no
        // session left and falls back to a full pass (of a closed file: a full pass cannot
        // read the stale sizes of one still being written).
        let events = EventLog()
        service.logHandler = { events.append($0) }
        let finished = try await service.transcribe(audioFile: growing, language: "en", finishingLiveSession: "test")
        XCTAssertTrue(finished.lowercased().contains("report") && finished.lowercased().contains("monday"), "Got: \(finished)")
        _ = try await service.transcribe(audioFile: phrases, language: "en", finishingLiveSession: "test")
        XCTAssertEqual(events.finalPasses, ["yes", "no (full pass)"])
        service.logHandler = nil

        // Same, but written by the app's own AudioFileWriter (AVAudioFile), kept open, in
        // 0.1 s buffers as the tap delivers them: checks what is on disk mid-recording.
        let recorded = dir.appendingPathComponent("recorded.wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
        let writer = try AudioFileWriter(outputURL: recorded, format: format)
        var written = 0
        var liveFromWriter = ""
        var maxLag: Double = 0
        while written < pcm.count {
            let chunk = pcm.subdata(in: written..<min(written + 3_200, pcm.count))
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk.count / 2))!
            buffer.frameLength = buffer.frameCapacity
            chunk.withUnsafeBytes { raw in
                buffer.int16ChannelData![0].update(from: raw.bindMemory(to: Int16.self).baseAddress!, count: chunk.count / 2)
            }
            try writer.write(buffer)
            written += chunk.count
            if written % 16_000 == 0 {
                let onDisk = try Self.pcmData(ofWAV: recorded).count
                maxLag = max(maxLag, Double(written - onDisk) / 32_000)
                liveFromWriter = try await service.transcribeLive(recording: recorded, session: "writer", language: "en")
            }
        }
        print("AVAudioFile on-disk lag up to \(String(format: "%.2f", maxLag))s; live text before close: \(liveFromWriter)")
        XCTAssertTrue(liveFromWriter.lowercased().contains("report"), "Got: \(liveFromWriter)")
        writer.cancel()

        // After the idle timeout the helper exits; the next request restarts it.
        try await Task.sleep(nanoseconds: 5_000_000_000)
        let again = try await service.transcribe(audioFile: wav, language: "en")
        XCTAssertTrue(again.lowercased().contains("report"), "Got: \(again)")
        print("local helper: cold \(String(format: "%.2f", coldSeconds))s, warm \(String(format: "%.2f", warmSeconds))s, slowest live update \(String(format: "%.2f", slowest))s")
    }

    func testLivePreviewReturnsEmptyWhileModelIsNotLoaded() async throws {
        let service = LocalTranscriptionService()
        let text = try await service.transcribeLive(
            recording: URL(fileURLWithPath: "/nonexistent.wav"), session: "s", language: "en")
        XCTAssertEqual(text, "", "Previews must not start the helper or queue behind model loading")
    }

    private final class EventLog: @unchecked Sendable {
        private let lock = NSLock()
        private var logs: [DebugLog] = []
        func append(_ log: DebugLog) { lock.lock(); logs.append(log); lock.unlock() }
        var finalPasses: [String] {
            lock.lock(); defer { lock.unlock() }
            return logs.filter { $0.event == "Local Final Pass" }.compactMap { $0.details["reused_live_preview"] }
        }
    }

    private static func pcmData(ofWAV url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        guard let range = data.range(of: Data("data".utf8)) else { throw CocoaError(.fileReadCorruptFile) }
        return data.subdata(in: (range.upperBound + 4)..<data.count)
    }

    /// RIFF/JUNK/fmt/FLLR/data header with zero sizes, like the app's file mid-recording.
    private static func streamingWAVHeader() -> Data {
        func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        var h = Data("RIFF".utf8) + le32(0) + Data("WAVE".utf8)
        h += Data("JUNK".utf8) + le32(28) + Data(count: 28)
        h += Data("fmt ".utf8) + le32(16) + le16(1) + le16(1) + le32(16_000) + le32(32_000) + le16(2) + le16(16)
        h += Data("FLLR".utf8) + le32(8) + Data(count: 8)
        h += Data("data".utf8) + le32(0)
        return h
    }
}
