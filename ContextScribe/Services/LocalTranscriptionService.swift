import Foundation
import AVFoundation
import Speech

/// On-device streaming transcription built on the macOS 26 Speech framework
/// (`SpeechAnalyzer` + `DictationTranscriber`). No audio or text leaves the machine.
///
/// The service owns one live session at a time. Audio arrives as 16 kHz mono
/// Int16 buffers (the same format `AudioEngineService` writes to disk) and is
/// forwarded to the analyzer as Float32. Final and volatile (still-revising)
/// results are tracked separately so the HUD can show a live preview while
/// recording, and `finalizeSession()` returns the full transcript.
public final class LocalTranscriptionService {

    // MARK: - Errors

    public enum TranscriptionError: LocalizedError {
        case notAuthorized
        case localeNotSupported(String)
        case assetNotInstalled(String)
        case sessionFailed(String)

        public var errorDescription: String? {
            switch self {
            case .notAuthorized:
                return "Speech recognition permission denied or disabled"
            case .localeNotSupported(let code):
                return "No on-device dictation model available for language “\(code)”"
            case .assetNotInstalled(let code):
                return "The speech model for “\(code)” is not installed yet. Install it in Settings → Local Models."
            case .sessionFailed(let reason):
                return "Transcription failed: \(reason)"
            }
        }
    }

    /// Download state of the dictation model for a language.
    public enum AssetStatus: Equatable {
        case installed
        case needsDownload
        case unsupported
        case unknown
    }

    // MARK: - Authorization

    public static func requestAuthorization() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }

    public static func authorizationGranted() -> Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    // MARK: - Locale & asset management

    /// Maps a language tag from settings ("en", "en-GB", "de"…) to a locale the
    /// on-device dictation model supports, trying both the exact tag and its base language.
    public static func resolveLocale(forLanguageTag tag: String) async -> Locale? {
        var candidates = [tag]
        if let base = tag.split(separator: "-").first, tag.contains("-") {
            candidates.append(String(base))
        }
        for candidate in candidates {
            if let match = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: candidate)) {
                return match
            }
        }
        return nil
    }

    public static func assetStatus(forLocale locale: Locale) async -> AssetStatus {
        let transcriber = Self.makeTranscriber(locale: locale)
        let status = await AssetInventory.status(forModules: [transcriber])
        switch status {
        case .installed:
            return .installed
        case .supported:
            return .needsDownload
        case .unsupported:
            return .unsupported
        @unknown default:
            return .unknown
        }
    }

    /// Downloads and installs the dictation model for a supported locale.
    /// Long-running; call from a background task.
    public static func installModel(forLocale locale: Locale) async throws {
        let transcriber = Self.makeTranscriber(locale: locale)
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else {
            return
        }
        try await request.downloadAndInstall()
    }

    private static func makeTranscriber(locale: Locale) -> DictationTranscriber {
        DictationTranscriber(
            locale: locale,
            contentHints: [],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )
    }

    // MARK: - Live session

    public var logHandler: ((DebugLog) -> Void)?
    public var onPartialText: ((String) -> Void)?

    // All mutable session state is guarded by stateLock. The results consumer
    // runs on an arbitrary executor and feed(_:) is called from the audio
    // processing queue, while start/finalize/cancel run from coordinator tasks.
    private let stateLock = NSLock()
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultTask: Task<Void, Never>?
    private var finalizedText = ""
    private var volatileText = ""
    private var isActive = false
    // While a session is starting (permission/locale/asset checks, analyzer
    // spin-up take ~100-300ms), fed buffers are queued here and flushed once the
    // analyzer is live — otherwise the first words of every dictation are lost.
    private var isStartingSession = false
    private var pendingBuffers: [AVAudioPCMBuffer] = []
    // While starting, keep everything up to 15s (trimming the front beyond that).
    // When idle, keep only a 3s rolling pre-roll: audio can start flowing before
    // startSession() is even entered (the engine spins up first), and this
    // pre-roll is what preserves those very first words.
    private static let startingFrameCap: AVAudioFrameCount = 240_000  // 15s at 16kHz
    private static let preRollFrameCap: AVAudioFrameCount = 48_000    // 3s at 16kHz
    // The audio format this session's analyzer requires (negotiated at session
    // start) and a cached converter into it. Feeding any other format is a fatal
    // precondition failure inside the Speech framework, not a thrown error.
    private var analyzerFormat: AVAudioFormat?
    private var feedConverter: AVAudioConverter?

    public init() {}

    /// Starts a new live transcription session for the given language tag.
    /// `contextualStrings` biases recognition toward names the speaker is likely
    /// to say (custom vocabulary, identifiers from the active context) so
    /// technical terms arrive correctly instead of as near-homophones.
    public func startSession(languageTag: String, contextualStrings: [String] = []) async throws {
        // Preserve the idle pre-roll across the reset: it holds the audio from
        // the moments before this call, i.e. the start of the dictation.
        let preRoll = withStateLock { pendingBuffers }
        resetSession()
        withStateLock {
            isStartingSession = true
            pendingBuffers = preRoll
        }
        do {
            try await startSessionBody(languageTag: languageTag, contextualStrings: contextualStrings)
        } catch {
            withStateLock { resetLocked() }
            throw error
        }
    }

    private func startSessionBody(languageTag: String, contextualStrings: [String]) async throws {
        guard await Self.requestAuthorization() else {
            throw TranscriptionError.notAuthorized
        }
        guard let locale = await Self.resolveLocale(forLanguageTag: languageTag) else {
            throw TranscriptionError.localeNotSupported(languageTag)
        }

        let transcriber = Self.makeTranscriber(locale: locale)

        switch await AssetInventory.status(forModules: [transcriber]) {
        case .unsupported:
            throw TranscriptionError.localeNotSupported(locale.identifier)
        case .supported:
            throw TranscriptionError.assetNotInstalled(locale.identifier)
        default:
            break
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let requiredFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])

        await Self.applyContextualStrings(contextualStrings, to: analyzer, logHandler: logHandler)

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()

        withStateLock {
            self.analyzer = analyzer
            self.inputContinuation = continuation
            self.analyzerFormat = requiredFormat
            self.feedConverter = nil
        }

        logHandler?(DebugLog(
            event: "Speech Analyzer Format",
            details: ["format": requiredFormat.map { "\($0.sampleRate)Hz ch\($0.channelCount) \($0.commonFormat.rawValue)" } ?? "unknown"]
        ))

        resultTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { break }
                    self.consume(result)
                }
            } catch is CancellationError {
            } catch {
                self?.logHandler?(DebugLog(
                    event: "Speech Result Stream Failed",
                    details: ["error": error.localizedDescription]
                ))
            }
        }

        do {
            try await analyzer.start(inputSequence: stream)
        } catch {
            cancelSession()
            throw TranscriptionError.sessionFailed(error.localizedDescription)
        }

        // Flush audio captured while the session was starting, then go live.
        // Buffers arriving during the flush keep queueing (isActive is still
        // false), so ordering is preserved; the loop drains until empty.
        while true {
            let batch: [AVAudioPCMBuffer] = withStateLock {
                if pendingBuffers.isEmpty {
                    isActive = true
                    isStartingSession = false
                    return []
                }
                let b = pendingBuffers
                pendingBuffers = []
                return b
            }
            if batch.isEmpty { break }
            for buffer in batch {
                convertAndYield(buffer, to: continuation, format: requiredFormat)
            }
        }

        logHandler?(DebugLog(
            event: "Speech Session Started",
            details: ["locale": locale.identifier]
        ))
    }

    /// Forwards one recorded buffer (16 kHz mono Int16, as produced by
    /// `AudioEngineService`) into the active analysis session, converting to the
    /// format the analyzer negotiated at session start. Safe to call from any
    /// thread when no session is running.
    public func feed(_ sourceBuffer: AVAudioPCMBuffer) {
        guard sourceBuffer.frameLength > 0 else { return }
        enum FeedAction { case yield(AsyncStream<AnalyzerInput>.Continuation, AVAudioFormat?); case queued }
        let action: FeedAction = withStateLock {
            if isActive, let continuation = inputContinuation {
                return .yield(continuation, analyzerFormat)
            }
            // No live analyzer: queue a copy (the engine reuses its buffers) —
            // as the session's backlog while starting, or as the idle pre-roll.
            if let copy = Self.copyBuffer(sourceBuffer) {
                pendingBuffers.append(copy)
                let cap = isStartingSession ? Self.startingFrameCap : Self.preRollFrameCap
                var totalFrames = pendingBuffers.reduce(AVAudioFrameCount(0)) { $0 + $1.frameLength }
                while totalFrames > cap, !pendingBuffers.isEmpty {
                    totalFrames -= pendingBuffers.removeFirst().frameLength
                }
            }
            return .queued
        }
        guard case .yield(let continuation, let targetFormat) = action else { return }
        convertAndYield(sourceBuffer, to: continuation, format: targetFormat, viaCache: true)
    }

    /// Converts one source buffer to the analyzer's format and yields it.
    /// `viaCache` reuses the session's cached converter (live path); the flush
    /// path builds converters ad hoc since it runs once.
    private func convertAndYield(
        _ sourceBuffer: AVAudioPCMBuffer,
        to continuation: AsyncStream<AnalyzerInput>.Continuation,
        format targetFormat: AVAudioFormat?,
        viaCache: Bool = false
    ) {
        // Without a negotiated format, pass the source through unchanged.
        guard let targetFormat, targetFormat != sourceBuffer.format else {
            continuation.yield(AnalyzerInput(buffer: sourceBuffer))
            return
        }

        let converter: AVAudioConverter? = !viaCache ? AVAudioConverter(from: sourceBuffer.format, to: targetFormat) : withStateLock {
            if let existing = feedConverter,
               existing.inputFormat == sourceBuffer.format,
               existing.outputFormat == targetFormat {
                return existing
            }
            let created = AVAudioConverter(from: sourceBuffer.format, to: targetFormat)
            feedConverter = created
            return created
        }
        guard let converter else { return }

        let ratio = targetFormat.sampleRate / sourceBuffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(sourceBuffer.frameLength) * ratio).rounded(.up) + 16)
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var fed = false
        var conversionError: NSError?
        let status = converter.convert(to: outBuffer, error: &conversionError) { _, outStatus in
            if fed {
                outStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return sourceBuffer
        }

        guard conversionError == nil, status != .error, outBuffer.frameLength > 0 else { return }
        continuation.yield(AnalyzerInput(buffer: outBuffer))
    }

    /// Ends the session, waits briefly for trailing results, and returns the
    /// complete transcript. Returns nil when nothing was recognized.
    public func finalizeSession() async -> String? {
        let (continuation, analyzer) = withStateLock {
            isActive = false
            let c = inputContinuation
            inputContinuation = nil
            return (c, self.analyzer)
        }

        continuation?.finish()

        if let analyzer {
            do {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                logHandler?(DebugLog(
                    event: "Speech Session Finalize Failed",
                    details: ["error": error.localizedDescription]
                ))
            }
        }

        // Wait (bounded) for the results consumer to drain trailing finals.
        if let task = pendingResultTask() {
            await waitFor(task, timeoutSeconds: 3)
            task.cancel()
        }

        let transcript = withStateLock {
            defer { resetLocked() }
            return combine(finalizedText: finalizedText, volatileText: "")
        }

        logHandler?(DebugLog(
            event: "Speech Session Finalized",
            details: ["text": DebugLog.redactedPreview(transcript ?? "")]
        ))

        return transcript
    }

    /// Aborts the current session without producing a transcript.
    public func cancelSession() {
        let (continuation, task, analyzer) = withStateLock {
            isActive = false
            let c = inputContinuation
            inputContinuation = nil
            let t = resultTask
            resultTask = nil
            return (c, t, self.analyzer)
        }

        continuation?.finish()
        task?.cancel()
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }

        withStateLock {
            resetLocked()
        }
    }

    // MARK: - Internals

    /// Runs `body` while holding the session state lock. Synchronous on purpose:
    /// NSLock must not be taken directly inside async contexts.
    private func withStateLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    private func pendingResultTask() -> Task<Void, Never>? {
        withStateLock { resultTask }
    }

    /// Awaits a task's completion, giving up after the timeout. The task is NOT
    /// cancelled by this helper.
    private func waitFor<T>(_ task: Task<T, Never>, timeoutSeconds: Double) async {
        _ = await withTaskGroup(of: Bool.self) { group in
            group.addTask { _ = await task.value; return true }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                return false
            }
            let finishedFirst = await group.next() ?? true
            group.cancelAll()
            return finishedFirst
        }
    }

    private func consume(_ result: DictationTranscriber.Result) {
        let text = String(result.text.characters)
        guard !text.isEmpty else { return }

        // A final result's range is settled and will not be re-delivered; a
        // volatile result is a live rewrite of the in-progress tail and
        // REPLACES the previous volatile text rather than appending.
        let preview = withStateLock {
            if result.isFinal {
                finalizedText = combine(finalizedText: finalizedText, volatileText: text) ?? text
                volatileText = ""
            } else {
                volatileText = text
            }
            return combine(finalizedText: finalizedText, volatileText: volatileText)
        }

        if let preview, !preview.isEmpty {
            onPartialText?(preview)
        }
    }

    private func combine(finalizedText: String, volatileText: String) -> String? {
        switch (!finalizedText.isEmpty, !volatileText.isEmpty) {
        case (true, true):
            return finalizedText + " " + volatileText
        case (true, false):
            return finalizedText
        case (false, true):
            return volatileText
        case (false, false):
            return nil
        }
    }

    /// Must be called with stateLock held.
    private func resetLocked() {
        finalizedText = ""
        volatileText = ""
        isStartingSession = false
        pendingBuffers = []
        resultTask = nil
        analyzer = nil
        analyzerFormat = nil
        feedConverter = nil
    }

    private func resetSession() {
        cancelSession()
    }

}

extension LocalTranscriptionService {
    fileprivate static func applyContextualStrings(
        _ strings: [String],
        to analyzer: SpeechAnalyzer,
        logHandler: ((DebugLog) -> Void)?
    ) async {
        guard !strings.isEmpty else { return }
        let context = AnalysisContext()
        context.contextualStrings[.general] = strings
        do {
            try await analyzer.setContext(context)
            logHandler?(DebugLog(
                event: "Contextual Strings Applied",
                details: ["count": "\(strings.count)"]
            ))
        } catch {
            logHandler?(DebugLog(
                event: "Contextual Strings Failed",
                details: ["error": error.localizedDescription]
            ))
        }
    }

    fileprivate static func copyBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else { return nil }
        copy.frameLength = source.frameLength
        let src = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source.audioBufferList))
        let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (s, d) in zip(src, dst) {
            guard let sd = s.mData, let dd = d.mData else { return nil }
            memcpy(dd, sd, Int(s.mDataByteSize))
        }
        return copy
    }
}

// MARK: - Automatic model provisioning

extension LocalTranscriptionService {

    private static let provisioningLock = NSLock()
    private static var provisioningLocales = Set<String>()

    /// Ensures the dictation model for the language is installed, downloading it
    /// when needed. No-op when the model is already installed or the language is
    /// unsupported; concurrent calls for the same locale coalesce into one
    /// download. `notify` receives user-facing status messages (download started,
    /// finished, failed).
    public static func ensureModelInstalled(
        languageTag: String,
        notify: @escaping (String) -> Void,
        log: ((DebugLog) -> Void)? = nil
    ) async {
        guard let locale = await resolveLocale(forLanguageTag: languageTag) else { return }
        guard await assetStatus(forLocale: locale) == .needsDownload else { return }

        provisioningLock.lock()
        let alreadyRunning = !provisioningLocales.insert(locale.identifier).inserted
        provisioningLock.unlock()
        guard !alreadyRunning else { return }
        defer {
            provisioningLock.lock()
            provisioningLocales.remove(locale.identifier)
            provisioningLock.unlock()
        }

        notify("Downloading the speech model for \(locale.identifier)… Dictation will work once it finishes.")
        log?(DebugLog(event: "Speech Model Download Started", details: ["locale": locale.identifier]))
        do {
            try await installModel(forLocale: locale)
            notify("Speech model for \(locale.identifier) is ready. You can dictate now.")
            log?(DebugLog(event: "Speech Model Download Complete", details: ["locale": locale.identifier]))
        } catch {
            notify("Speech model download failed: \(error.localizedDescription). Retry in Settings → Local Models.")
            log?(DebugLog(
                event: "Speech Model Download Failed",
                details: ["locale": locale.identifier, "error": error.localizedDescription]
            ))
        }
    }
}

// MARK: - Batch file transcription (retry path)

extension LocalTranscriptionService {

    /// Transcribes a saved recording file (e.g. a failed recording being retried).
    /// Runs a one-shot analysis session over the file's decoded audio.
    public func transcribeFile(at url: URL, languageTag: String, contextualStrings: [String] = []) async throws -> String {
        guard await Self.requestAuthorization() else {
            throw TranscriptionError.notAuthorized
        }
        guard let locale = await Self.resolveLocale(forLanguageTag: languageTag) else {
            throw TranscriptionError.localeNotSupported(languageTag)
        }

        let transcriber = Self.makeTranscriber(locale: locale)

        switch await AssetInventory.status(forModules: [transcriber]) {
        case .unsupported:
            throw TranscriptionError.localeNotSupported(locale.identifier)
        case .supported:
            throw TranscriptionError.assetNotInstalled(locale.identifier)
        default:
            break
        }

        let audioFile = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            ?? audioFile.processingFormat

        await Self.applyContextualStrings(contextualStrings, to: analyzer, logHandler: logHandler)

        // Consume results while feeding the file's buffers. The transcript is
        // owned by the task and only read via its result, so there is no shared
        // mutable state between the consumer and this method.
        let consumer = Task<String, Never> {
            var collected = ""
            do {
                for try await result in transcriber.results where result.isFinal {
                    let text = String(result.text.characters)
                    if !text.isEmpty {
                        collected += collected.isEmpty ? text : " " + text
                    }
                }
            } catch {}
            return collected
        }
        defer { consumer.cancel() }

        try await analyzer.start(inputSequence: fileInputSequence(audioFile: audioFile, targetFormat: targetFormat))

        do {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            throw TranscriptionError.sessionFailed(error.localizedDescription)
        }

        // Give the consumer a bounded window to drain final results, then cancel
        // and read whatever it gathered (awaiting the value after cancellation
        // is safe: the loop exits promptly and the read is ordered after it).
        await waitFor(consumer, timeoutSeconds: 5)
        consumer.cancel()
        let collected = await consumer.value

        let transcript = collected.trimmingCharacters(in: .whitespacesAndNewlines)
        logHandler?(DebugLog(
            event: "File Transcribed",
            details: [
                "file": url.lastPathComponent,
                "text": DebugLog.redactedPreview(transcript)
            ]
        ))
        return transcript.isEmpty ? "" : transcript
    }

    /// Reads an AVAudioFile chunk by chunk, converting to the analyzer-compatible
    /// format, and yields each chunk as AnalyzerInput.
    private func fileInputSequence(audioFile: AVAudioFile, targetFormat: AVAudioFormat) -> AsyncStream<AnalyzerInput> {
        AsyncStream { continuation in
            let task = Task {
                do {
                    guard let converter = AVAudioConverter(from: audioFile.processingFormat, to: targetFormat) else {
                        continuation.finish()
                        return
                    }

                    let chunkFrames: AVAudioFrameCount = 4096
                    guard let readBuffer = AVAudioPCMBuffer(
                        pcmFormat: audioFile.processingFormat,
                        frameCapacity: chunkFrames
                    ) else {
                        continuation.finish()
                        return
                    }

                    var eof = false
                    while !eof && !Task.isCancelled {
                        guard let outBuffer = AVAudioPCMBuffer(
                            pcmFormat: targetFormat,
                            frameCapacity: chunkFrames * 2
                        ) else { break }

                        var conversionError: NSError?
                        let status = converter.convert(to: outBuffer, error: &conversionError) { _, outStatus in
                            do {
                                try audioFile.read(into: readBuffer, frameCount: chunkFrames)
                            } catch {
                                outStatus.pointee = .endOfStream
                                return nil
                            }
                            if readBuffer.frameLength == 0 {
                                outStatus.pointee = .endOfStream
                                return nil
                            }
                            outStatus.pointee = .haveData
                            return readBuffer
                        }

                        if let conversionError {
                            continuation.finish()
                            return
                        }

                        if status == .error {
                            continuation.finish()
                            return
                        }

                        if outBuffer.frameLength > 0 {
                            continuation.yield(AnalyzerInput(buffer: outBuffer))
                        }
                        if status == .inputRanDry || status == .endOfStream {
                            // inputRanDry should not happen since we always supply data;
                            // treat both as loop end only for endOfStream.
                            if status == .endOfStream {
                                eof = true
                            }
                        }
                    }

                    continuation.finish()
                } catch {
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
