import Foundation

/// Offline transcription with Cohere Transcribe 2 Nano via the bundled `local_transcribe.py`.
///
/// A helper process (`uv run --script local_transcribe.py --serve`) keeps the model loaded
/// and answers one JSON request per line. `prepare()` starts it when recording begins, so
/// the ~0.4 s model load overlaps with speaking; it then stays loaded until it has been idle
/// for `idleTimeout` seconds (~1–2 GB while resident) and exits, and is restarted on demand.
/// The helper also exits when the app quits, because its stdin pipe closes.
///
/// The script asks the model for a "clean" transcript (fillers and repetitions removed);
/// the model takes no vocabulary or prompt, so domain terms are fixed by the optional
/// AI cleanup step in `DictationCoordinator`, not here.
public final class LocalTranscriptionService: @unchecked Sendable {
    public enum LocalTranscriptionError: LocalizedError {
        case uvNotFound
        case scriptNotFound
        case timedOut(TimeInterval)
        case helperExited(String)
        case failed(String)
        case emptyTranscript

        public var errorDescription: String? {
            switch self {
            case .uvNotFound:
                return "Local transcription needs uv. Install it with: curl -LsSf https://astral.sh/uv/install.sh | sh"
            case .scriptNotFound:
                return "local_transcribe.py is missing from the app bundle. Rebuild the app."
            case .timedOut(let seconds):
                return "Local transcription timed out after \(Int(seconds)) s."
            case .helperExited(let message):
                return "Local transcription helper stopped: \(message)"
            case .failed(let message):
                return "Local transcription failed: \(message)"
            case .emptyTranscript:
                return "Local transcription returned no text."
            }
        }
    }

    public static let modelName = "Cohere Transcribe 2 Nano"

    /// Per-request limit once the helper has loaded the model.
    public var transcriptionTimeout: TimeInterval = 60
    /// Allowance for a helper that is still starting (first run may download ~0.9 GB).
    public var startupTimeout: TimeInterval = 900
    /// One-shot `--warmup` limit (installs Python packages and downloads the model).
    public var warmupTimeout: TimeInterval = 900
    /// Seconds without requests before the helper exits and frees its memory.
    public var idleTimeout: TimeInterval = AppConfig.Local.idleTimeout

    public var logHandler: ((DebugLog) -> Void)?

    private struct Pending {
        let id: UUID
        let continuation: CheckedContinuation<String, Error>
    }

    // All mutable state below is confined to `queue`.
    private let queue = DispatchQueue(label: "com.contextscribe.local-transcription")
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var isReady = false
    private var stdoutBuffer = Data()
    private var stderrTail = ""
    private var pending: [Pending] = []

    public init() {
        // Writing to a helper that just exited must raise EPIPE, not kill the app.
        signal(SIGPIPE, SIG_IGN)
    }

    deinit {
        stdinHandle?.closeFile()
    }

    // MARK: - Lookup

    /// Locations checked for `uv`; GUI apps do not inherit the shell PATH.
    static func uvCandidates(home: String = NSHomeDirectory()) -> [String] {
        [
            "\(home)/.local/bin/uv",
            "\(home)/.cargo/bin/uv",
            "/opt/homebrew/bin/uv",
            "/usr/local/bin/uv",
        ]
    }

    public func uvPath() -> String? {
        Self.uvCandidates().first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public func scriptURL() -> URL? {
        if let url = Bundle.main.url(forResource: "local_transcribe", withExtension: "py") {
            return url
        }
        // `swift run` / tests: resources live in the SwiftPM bundle. Bundle.module traps when
        // its bundle is absent, so only touch it outside a packaged .app.
        guard Bundle.main.bundleURL.pathExtension != "app" else { return nil }
        return Bundle.module.url(forResource: "local_transcribe", withExtension: "py")
    }

    // MARK: - Public API

    /// Starts the helper if it is not running, so the model loads while the user speaks.
    public func prepare() {
        queue.async { _ = try? self.ensureHelperRunning() }
    }

    /// Transcribes a recording and returns cleaned text. Retries once if the helper had
    /// just exited (idle timeout racing the request).
    ///
    /// `finishingLiveSession` names the live preview session of this recording: the helper
    /// then keeps the phrases it already committed and transcribes only the audio after the
    /// last one. Without a matching session (preview off, helper restarted) it runs a full pass.
    public func transcribe(audioFile: URL, language: String, finishingLiveSession: String? = nil) async throws -> String {
        do {
            return try await send(audioFile: audioFile, language: language, finalSession: finishingLiveSession)
        } catch LocalTranscriptionError.helperExited {
            return try await send(audioFile: audioFile, language: language, finalSession: finishingLiveSession)
        }
    }

    /// Live preview of a recording that is still being written. The helper keeps state per
    /// `session` and only re-transcribes the phrase in progress. Returns "" while the model
    /// is still loading, so previews never queue behind startup.
    public func transcribeLive(recording: URL, session: String, language: String) async throws -> String {
        try await send(audioFile: recording, language: language, liveSession: session)
    }

    /// Stops the helper now (e.g. local mode switched off).
    public func shutdown() {
        queue.async {
            self.process?.terminate()
        }
    }

    /// Installs dependencies and downloads the model so the first dictation is fast.
    public func warmUp() async throws {
        _ = try await runOneShot(arguments: ["--warmup"], timeout: warmupTimeout)
    }

    // MARK: - Helper process

    private func send(audioFile: URL, language: String, liveSession: String? = nil, finalSession: String? = nil) async throws -> String {
        let id = UUID()
        let text: String = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    if liveSession != nil, !(self.isReady && self.process?.isRunning == true) {
                        continuation.resume(returning: "")
                        return
                    }
                    try self.ensureHelperRunning()
                    var request: [String: String] = [
                        "audio": audioFile.path,
                        "language": language,
                        "mode": "clean",
                    ]
                    if let liveSession { request["live"] = liveSession }
                    if let finalSession { request["final"] = finalSession }
                    var line = try JSONSerialization.data(withJSONObject: request)
                    line.append(0x0A)
                    self.pending.append(Pending(id: id, continuation: continuation))
                    do {
                        try self.stdinHandle?.write(contentsOf: line)
                    } catch {
                        self.removePending(id)
                        self.process?.terminate()
                        continuation.resume(throwing: LocalTranscriptionError.helperExited("write failed"))
                        return
                    }
                    self.scheduleTimeout(for: id, after: self.isReady ? self.transcriptionTimeout : self.startupTimeout)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || liveSession != nil else { throw LocalTranscriptionError.emptyTranscript }
        return trimmed
    }

    /// Must run on `queue`.
    private func ensureHelperRunning() throws {
        if let process, process.isRunning { return }
        guard let uv = uvPath() else { throw LocalTranscriptionError.uvNotFound }
        guard let script = scriptURL() else { throw LocalTranscriptionError.scriptNotFound }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: uv)
        proc.arguments = [
            "run", "--quiet", "--script", script.path,
            "--serve", "--idle-timeout", String(Int(idleTimeout)),
        ]
        proc.environment = Self.helperEnvironment()

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.queue.async { self?.consumeStdout(data, from: proc) }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.queue.async { self?.consumeStderr(data) }
        }
        proc.terminationHandler = { [weak self] finished in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            self?.queue.async { self?.helperDidExit(finished) }
        }

        stdoutBuffer = Data()
        stderrTail = ""
        isReady = false
        try proc.run()
        process = proc
        stdinHandle = stdinPipe.fileHandleForWriting
        log("Local Helper Started", ["idle_timeout": "\(Int(idleTimeout))s"])
    }

    private func consumeStdout(_ data: Data, from proc: Process) {
        guard proc === process else { return }
        stdoutBuffer.append(data)
        while let newline = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = stdoutBuffer[stdoutBuffer.startIndex..<newline]
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...newline)
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
                continue  // not protocol output
            }
            if object["ready"] as? Bool == true {
                isReady = true
                log("Local Helper Ready", [:])
                continue
            }
            guard !pending.isEmpty else { continue }
            let next = pending.removeFirst()
            if let reused = object["reused_live"] as? Bool {
                log("Local Final Pass", ["reused_live_preview": reused ? "yes" : "no (full pass)"])
            }
            if let text = object["text"] as? String {
                next.continuation.resume(returning: text)
            } else {
                let message = object["error"] as? String ?? "unknown error"
                next.continuation.resume(throwing: LocalTranscriptionError.failed(message))
            }
        }
    }

    private func consumeStderr(_ data: Data) {
        stderrTail += String(decoding: data, as: UTF8.self)
        if stderrTail.count > 4000 { stderrTail = String(stderrTail.suffix(4000)) }
    }

    private func helperDidExit(_ finished: Process) {
        guard finished === process else { return }
        process = nil
        stdinHandle = nil
        isReady = false
        let reason = stderrTail.split(whereSeparator: \.isNewline).last.map(String.init)
            ?? "exit status \(finished.terminationStatus)"
        log("Local Helper Exited", ["status": "\(finished.terminationStatus)"])
        let failed = pending
        pending.removeAll()
        for item in failed {
            item.continuation.resume(throwing: LocalTranscriptionError.helperExited(reason))
        }
    }

    private func scheduleTimeout(for id: UUID, after seconds: TimeInterval) {
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.pending.contains(where: { $0.id == id }) else { return }
            // A helper still loading (first-run download) gets the full startup allowance.
            if !self.isReady && seconds < self.startupTimeout {
                self.scheduleTimeout(for: id, after: self.startupTimeout - seconds)
                return
            }
            guard let item = self.removePending(id) else { return }
            // Later replies would be misaligned with the queue, so restart the helper.
            self.process?.terminate()
            item.continuation.resume(throwing: LocalTranscriptionError.timedOut(seconds))
        }
    }

    @discardableResult
    private func removePending(_ id: UUID) -> Pending? {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return nil }
        return pending.remove(at: index)
    }

    private func log(_ event: String, _ details: [String: String]) {
        logHandler?(DebugLog(event: event, details: details))
    }

    private static func helperEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let extraPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        environment["PATH"] = [environment["PATH"], extraPath].compactMap { $0 }.joined(separator: ":")
        environment["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
        environment["TOKENIZERS_PARALLELISM"] = "false"
        return environment
    }

    // MARK: - One-shot runs (warm-up)

    private func runOneShot(arguments: [String], timeout: TimeInterval) async throws -> String {
        guard let uv = uvPath() else { throw LocalTranscriptionError.uvNotFound }
        guard let script = scriptURL() else { throw LocalTranscriptionError.scriptNotFound }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: uv)
        process.arguments = ["run", "--quiet", "--script", script.path] + arguments
        process.environment = Self.helperEnvironment()

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let collector = OutputCollector()
        stdoutPipe.fileHandleForReading.readabilityHandler = { collector.append(stdout: $0.availableData) }
        stderrPipe.fileHandleForReading.readabilityHandler = { collector.append(stderr: $0.availableData) }

        return try await withCheckedThrowingContinuation { continuation in
            let finished = OnceFlag()

            process.terminationHandler = { proc in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                collector.append(stdout: stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                collector.append(stderr: stderrPipe.fileHandleForReading.readDataToEndOfFile())
                guard finished.claim() else { return }
                if proc.terminationStatus == 0 {
                    continuation.resume(returning: collector.stdoutString)
                } else {
                    let lastLine = collector.stderrString
                        .split(whereSeparator: \.isNewline)
                        .last
                        .map(String.init) ?? "exit status \(proc.terminationStatus)"
                    continuation.resume(throwing: LocalTranscriptionError.failed(lastLine))
                }
            }

            do {
                try process.run()
            } catch {
                guard finished.claim() else { return }
                continuation.resume(throwing: LocalTranscriptionError.failed(error.localizedDescription))
                return
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard finished.claim() else { return }
                process.terminate()
                continuation.resume(throwing: LocalTranscriptionError.timedOut(timeout))
            }
        }
    }
}

private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()

    func append(stdout data: Data) { lock.lock(); stdout.append(data); lock.unlock() }
    func append(stderr data: Data) { lock.lock(); stderr.append(data); lock.unlock() }

    var stdoutString: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: stdout, as: UTF8.self)
    }

    var stderrString: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: stderr, as: UTF8.self)
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    /// Returns true for the first caller only.
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
