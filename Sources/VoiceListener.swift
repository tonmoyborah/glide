import Foundation
import AVFoundation
import Speech

/// Streams the microphone into Apple's speech recognizer and reports slide
/// commands from *partial* results, so a command fires as soon as it's heard
/// rather than after the sentence ends.
///
/// The audio engine runs continuously; recognition tasks are rotated (swapped
/// for a fresh one, with no audio gap) after each command, every ~50s, and on
/// errors. That keeps transcripts short and recognition fast.
final class VoiceListener {
    var onCommand: (SlideCommand) -> Void = { _ in }
    var onHeard: (String) -> Void = { _ in }
    var onLevel: (Float) -> Void = { _ in }
    var onError: (String?) -> Void = { _ in }
    var onLog: (String) -> Void = { _ in }

    private(set) var isRunning = false
    var isOnDevice: Bool { useOnDevice }

    private let engine = AVAudioEngine()
    private let recognizer: SFSpeechRecognizer?
    private var useOnDevice: Bool
    private let bufferLock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?  // guarded by bufferLock
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var firedInTask = 0
    private var taskText = ""
    private var taskStartedAt = Date()
    private var lastResultAt = Date.distantPast
    private var lastFired: [SlideCommand: (at: Date, phrase: String)] = [:]
    private var rotateTimer: Timer?
    private var restartWork: DispatchWorkItem?
    private var quickFailures = 0
    private var lastErrorLogged = ""
    private var dictationOff = false
    private var modernSink: ((AVAudioPCMBuffer) -> Void)?  // guarded by bufferLock
    private var modernStopper: (() -> Void)?
    private var firedAudio: [(command: SlideCommand, phrase: String, time: Double)] = []
    private var lastModernText = ""
    private(set) var engineName = "starting"
    private var lastVerbose = ""
    /// Word-by-word drafts in the log (for tuning keywords).
    private let verbose = UserDefaults.standard.bool(forKey: "verboseLog")
    /// Full sentences in the log. Off by default: only commands are logged.
    private let logTranscripts = UserDefaults.standard.bool(forKey: "logTranscripts")
        || UserDefaults.standard.bool(forKey: "verboseLog")

    // Audio-thread only: speech-gated automatic gain, so a quiet mic still
    // reaches the recognizer clearly. It only adapts while you're speaking and
    // holds steady through pauses, so the first word after a pause gets the
    // same treatment as the rest (a silence-driven boost would blast it).
    private var noiseFloor: Float = 0.002
    private var speechLevel: Float = 0.03
    private var gain: Float = 2

    /// Same command can't fire twice inside this window, so "go back to the
    /// previous slide" moves back once, not twice.
    private let sameCommandCooldown: TimeInterval = 1.5

    init() {
        recognizer = VoiceListener.bestRecognizer()
        useOnDevice = recognizer?.supportsOnDeviceRecognition ?? false
        NotificationCenter.default.addObserver(
            self, selector: #selector(audioConfigChanged),
            name: .AVAudioEngineConfigurationChange, object: engine)
    }

    var recognizerDescription: String {
        guard let recognizer else { return "none" }
        return "\(recognizer.locale.identifier), on-device: \(useOnDevice), available: \(recognizer.isAvailable)"
    }

    /// Indian English first when the Mac's region is India (better for the
    /// accent), then US English. Prefer whichever can run on this Mac.
    /// Built from plain language-region codes: identifiers like
    /// "en_US@rg=inzzzz" confuse the recognizer.
    private static func bestRecognizer() -> SFSpeechRecognizer? {
        var ids: [String] = []
        let region = Locale.current.region?.identifier.uppercased() ?? ""
        let rgOverride = Locale.current.identifier.lowercased().contains("rg=in")
        if region == "IN" || rgOverride { ids.append("en-IN") }
        if let lang = Locale.current.language.languageCode?.identifier, lang == "en", !region.isEmpty, region != "IN" {
            ids.append("en-\(region)")
        }
        ids.append("en-US")
        let recognizers = ids.compactMap { SFSpeechRecognizer(locale: Locale(identifier: $0)) }
        return recognizers.first(where: { $0.supportsOnDeviceRecognition && $0.isAvailable })
            ?? recognizers.first(where: { $0.isAvailable })
            ?? recognizers.first
    }

    // MARK: Control

    func start() {
        guard !isRunning else { return }
        isRunning = true
        guard startEngine() else { isRunning = false; return }
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !UserDefaults.standard.bool(forKey: "legacyEngine") {
            startModern()
            return
        }
        #endif
        startLegacy()
    }

    private func startLegacy() {
        guard isRunning else { return }
        guard let recognizer else { onError("Speech recognition unavailable"); return }
        recognizer.defaultTaskHint = .dictation
        engineName = "older engine (\(recognizer.locale.identifier))"
        onLog("Listening with older engine: \(recognizerDescription)")
        startTask()
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private func startModern() {
        let modern = ModernRecognizer()
        modern.onResult = { [weak self] in self?.handleModern($0) }
        modern.onFailure = { [weak self] message in
            guard let self, self.isRunning else { return }
            self.onLog("New engine stopped (\(message)); restarting")
            self.restartModern()
        }
        let micFormat = engine.inputNode.outputFormat(forBus: 0)
        let gen = generation
        Task {
            do {
                try await modern.start(micFormat: micFormat,
                                       preferredLocales: VoiceListener.preferredLocaleIDs(),
                                       contextualStrings: CommandMatcher.contextualStrings)
                await MainActor.run {
                    guard self.isRunning, gen == self.generation else { modern.stop(); return }
                    self.bufferLock.lock()
                    self.modernSink = { [weak modern] in modern?.append($0) }
                    self.bufferLock.unlock()
                    self.modernStopper = { modern.stop() }
                    self.engineName = "new engine (\(modern.localeID))"
                    self.onLog("Listening with new engine, \(modern.localeID)")
                    self.onError(nil)
                }
            } catch {
                await MainActor.run {
                    self.onLog("New engine unavailable (\(error.localizedDescription)); using older engine")
                    self.startLegacy()
                }
            }
        }
    }

    @available(macOS 26.0, *)
    private func restartModern() {
        stopModern()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.isRunning else { return }
            self.startModern()
        }
    }
    #endif

    private func stopModern() {
        bufferLock.lock(); modernSink = nil; bufferLock.unlock()
        modernStopper?()
        modernStopper = nil
    }

    private static func preferredLocaleIDs() -> [String] {
        let region = Locale.current.region?.identifier.uppercased() ?? ""
        let indian = region == "IN" || Locale.current.identifier.lowercased().contains("rg=in")
        return indian ? ["en-IN", "en-US"] : ["en-\(region)", "en-US"]
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        rotateTimer?.invalidate()
        restartWork?.cancel()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        stopModern()
        bufferLock.lock(); let old = request; request = nil; bufferLock.unlock()
        old?.endAudio()
        task?.cancel()
        task = nil
        generation += 1
        onLevel(0)
    }

    // MARK: Audio

    @discardableResult
    private func startEngine() -> Bool {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            onError("No microphone found")
            return false
        }
        onLog("Mic format: \(Int(format.sampleRate)) Hz, \(format.channelCount) ch")
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.consume(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
            onError(nil)
            return true
        } catch {
            onError("Mic error: \(error.localizedDescription)")
            onLog("Mic error: \(error)")
            return false
        }
    }

    /// Audio thread.
    private func consume(_ buffer: AVAudioPCMBuffer) {
        let n = Int(buffer.frameLength)
        if let channels = buffer.floatChannelData, n > 0 {
            // Measure the raw level.
            var sum: Float = 0
            let first = channels[0]
            for i in 0..<n { sum += first[i] * first[i] }
            let rms = sqrt(sum / Float(n))

            // Noise floor: drops fast to quiet, creeps up slowly.
            noiseFloor = rms < noiseFloor ? noiseFloor * 0.7 + rms * 0.3 : noiseFloor * 1.002
            let speaking = rms > max(noiseFloor * 3, 0.003)
            if speaking {
                // Typical speaking level, learned slowly (~1s), only from speech.
                speechLevel = speechLevel * 0.97 + rms * 0.03
                let target = max(1, min(5, 0.06 / max(speechLevel, 0.004)))
                gain += (target - gain) * 0.05
            }

            if gain > 1.05 {
                for c in 0..<Int(buffer.format.channelCount) {
                    let samples = channels[c]
                    for i in 0..<n {
                        // Soft limiter: rounds off peaks instead of clipping them.
                        samples[i] = tanhf(samples[i] * gain)
                    }
                }
            }

            let boosted = rms * gain
            let db = 20 * log10(max(boosted, 0.000_001))
            let level = max(0, min(1, (db + 50) / 34))
            DispatchQueue.main.async { [weak self] in self?.onLevel(level) }
        }

        bufferLock.lock()
        let current = request
        let sink = modernSink
        bufferLock.unlock()
        if let sink {
            sink(buffer)
        } else {
            current?.append(buffer)
        }
    }

    @objc private func audioConfigChanged(_ note: Notification) {
        // Mic changed (AirPods connected, etc.). Rebuild the tap with the new format.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning else { return }
            self.onLog("Audio device changed; restarting mic")
            self.stop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.start() }
        }
    }

    // MARK: Recognition

    private func startTask() {
        restartWork?.cancel()
        guard isRunning, let recognizer else { return }
        guard recognizer.isAvailable else {
            onError("Speech recognizer unavailable — retrying")
            onLog("Recognizer unavailable; retrying in 2s")
            scheduleRestart(after: 2)
            return
        }

        if logTranscripts && !taskText.isEmpty { onLog("Heard: \"\(taskText)\"") }
        taskText = ""

        generation += 1
        let gen = generation
        let newRequest = SFSpeechAudioBufferRecognitionRequest()
        newRequest.shouldReportPartialResults = true
        newRequest.taskHint = .dictation
        newRequest.contextualStrings = CommandMatcher.contextualStrings
        newRequest.addsPunctuation = false
        newRequest.requiresOnDeviceRecognition = useOnDevice

        // Swap requests atomically so no audio is dropped between tasks.
        bufferLock.lock()
        let oldRequest = request
        request = newRequest
        bufferLock.unlock()
        let oldTask = task

        firedInTask = 0
        taskStartedAt = Date()
        task = recognizer.recognitionTask(with: newRequest) { [weak self] result, error in
            DispatchQueue.main.async { self?.handle(result: result, error: error, generation: gen) }
        }
        oldRequest?.endAudio()
        oldTask?.cancel()

        rotateTimer?.invalidate()
        rotateTimer = Timer.scheduledTimer(withTimeInterval: 50, repeats: false) { [weak self] _ in
            self?.rotateWhenQuiet()
        }
    }

    /// Avoid cutting a phrase in half: only rotate during a pause.
    private func rotateWhenQuiet() {
        guard isRunning else { return }
        if Date().timeIntervalSince(lastResultAt) > 1.5 {
            startTask()
        } else {
            rotateTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
                self?.rotateWhenQuiet()
            }
        }
    }

    private func scheduleRestart(after delay: TimeInterval) {
        restartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.startTask() }
        restartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?, generation gen: Int) {
        guard gen == generation, isRunning else { return }

        if let result {
            quickFailures = 0
            if dictationOff {
                dictationOff = false
                onError(nil)
                onLog("Dictation is on; recognition working")
            }
            lastResultAt = Date()
            let text = result.bestTranscription.formattedString
            // The recognizer restarts its transcript after pauses; keep the
            // full text of this task for the log.
            if !taskText.isEmpty && !text.lowercased().hasPrefix(String(taskText.lowercased().prefix(8))) && text.count < taskText.count {
                if logTranscripts { onLog("Heard: \"\(taskText)\"") }
            }
            taskText = text
            onHeard(text)
            if verbose && text != lastVerbose {
                lastVerbose = text
                onLog("  · \(text)")
            }

            let matches = bestMatches(in: result)
            if matches.count > firedInTask {
                let fresh = matches[firedInTask...]
                firedInTask = matches.count
                for match in fresh { fire(match) }
                startTask()  // fresh transcript for the next command
                return
            }
            if result.isFinal {
                startTask()
                return
            }
        }

        if let error {
            let ns = error as NSError
            let summary = "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
            // Code 1110 is just "no speech detected" during silence.
            if summary != lastErrorLogged && ns.code != 1110 {
                lastErrorLogged = summary
                onLog("Recognition error \(summary)")
            }
            // Speech recognition needs macOS Dictation switched on. Say so, and
            // keep retrying quietly so it recovers the moment it's enabled.
            if ns.code == 201 || ns.localizedDescription.localizedCaseInsensitiveContains("dictation") {
                dictationOff = true
                onError("Turn on Dictation — click to open Keyboard settings")
                scheduleRestart(after: 2)
                return
            }
            let quick = Date().timeIntervalSince(taskStartedAt) < 1.5
            quickFailures = quick ? quickFailures + 1 : 0

            // On-device model failing straight away (missing or broken model):
            // fall back to Apple's servers rather than going deaf.
            if useOnDevice && quickFailures >= 3 {
                useOnDevice = false
                quickFailures = 0
                onLog("On-device recognition keeps failing; switching to Apple's servers")
            }
            scheduleRestart(after: quickFailures > 3 ? 1.0 : 0.05)
        }
    }

    /// Checks the top transcript, the recognizer's alternative transcripts, and
    /// the per-word alternatives, and keeps whichever finds the most commands.
    /// That way an accent that makes "next slide" the recognizer's second
    /// guess still triggers.
    private func bestMatches(in result: SFSpeechRecognitionResult) -> [CommandMatcher.Match] {
        var best = CommandMatcher.matches(in: result.bestTranscription.formattedString)
        for alternative in result.transcriptions.dropFirst() {
            let m = CommandMatcher.matches(in: alternative.formattedString)
            if m.count > best.count { best = m }
        }
        let lattice = result.bestTranscription.segments.map { [$0.substring] + $0.alternativeSubstrings }
        let m = CommandMatcher.matches(segments: lattice)
        if m.count > best.count {
            if verbose { onLog("  (matched via word alternatives: \(lattice.filter { $0.count > 1 }))") }
            best = m
        }
        return best
    }

    // MARK: New engine results

    private func handleModern(_ result: HeardResult) {
        guard isRunning else { return }
        lastResultAt = Date()
        if !result.text.trimmingCharacters(in: .whitespaces).isEmpty { onHeard(result.text) }
        if verbose && result.text != lastModernText {
            lastModernText = result.text
            onLog("  \(result.isFinal ? "✓" : "·") \(result.text)")
        } else if logTranscripts && result.isFinal && !result.text.isEmpty {
            onLog("Heard: \"\(result.text)\"")
        }

        let start = result.start, end = max(result.end, result.start)

        /// Commands in this result as *intents*: "go back to the previous
        /// slide" (different phrases, close together) is one intent; "next
        /// slide, next slide" (same phrase repeated) is two.
        func intents(_ words: [HeardWord]) -> [(match: CommandMatcher.Match, time: Double)] {
            var out: [(match: CommandMatcher.Match, time: Double, index: Int)] = []
            for hit in CommandMatcher.positionedMatches(segments: words.map { [$0.text] }) {
                if let last = out.last, last.match.command == hit.match.command,
                   last.match.phrase != hit.match.phrase, hit.index - last.index <= 6 { continue }
                // No timestamp on draft words: spread them across the result's span.
                let raw = words[hit.index].time
                    ?? start + (end - start) * Double(hit.index) / Double(max(words.count, 1))
                out.append((hit.match, min(max(raw, start), end), hit.index))
            }
            return out.map { ($0.match, $0.time) }
        }
        var best = intents(result.words)
        for alternative in result.alternatives {
            let found = intents(alternative)
            if found.count > best.count { best = found }
        }

        // The engine re-sends the same stretch of audio as it refines its
        // guess (draft → final). Commands already fired from audio inside
        // this result's time range are the same spoken words: only fire the
        // extra ones.
        for command in [SlideCommand.next, .previous] {
            let wanted = best.filter { $0.match.command == command }
            let already = firedAudio.filter {
                $0.command == command && $0.time >= start - 0.3 && $0.time <= end + 0.3
            }.count
            guard wanted.count > already else { continue }
            for item in wanted[already...] { fire(item.match, atAudioTime: item.time) }
        }
    }

    private func fire(_ match: CommandMatcher.Match, atAudioTime time: Double) {
        // Draft and corrected versions of the same words arrive well under a
        // second apart; nobody says the same command again that fast.
        if let last = lastFired[match.command], Date().timeIntervalSince(last.at) < 0.9,
           let lastAudio = firedAudio.last(where: { $0.command == match.command }),
           abs(time - lastAudio.time) < 4 {
            firedAudio.append((match.command, match.phrase, time))
            return
        }
        // A different phrase for the same command right after ("go back"…
        // "previous slide") is the same intent, split across results.
        if let last = lastFired[match.command], last.phrase != match.phrase,
           Date().timeIntervalSince(last.at) < sameCommandCooldown {
            onLog("Suppressed \"\(match.phrase)\" (right after \"\(last.phrase)\")")
            firedAudio.append((match.command, match.phrase, time))
            return
        }
        lastFired[match.command] = (Date(), match.phrase)
        firedAudio.append((match.command, match.phrase, time))
        firedAudio.removeAll { $0.time < time - 30 }
        if verbose { onLog("  fired \(match.phrase) at audio \(String(format: "%.2f", time))s") }
        onCommand(match.command)
    }

    /// Repeating the same phrase ("next slide… next slide") always fires.
    /// A *different* phrase for the same command right after ("go back to the
    /// previous slide") is one intent, so it's suppressed.
    private func fire(_ match: CommandMatcher.Match) {
        let now = Date()
        if let last = lastFired[match.command] {
            let gap = now.timeIntervalSince(last.at)
            let samePhrase = last.phrase == match.phrase
            if gap < (samePhrase ? 0.5 : sameCommandCooldown) {
                onLog("Suppressed \"\(match.phrase)\" (\(String(format: "%.1f", gap))s after \"\(last.phrase)\")")
                return
            }
        }
        lastFired[match.command] = (now, match.phrase)
        onCommand(match.command)
    }
}
