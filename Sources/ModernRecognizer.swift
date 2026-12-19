import Foundation
import AVFoundation
import CoreMedia
import Speech

struct HeardWord {
    let text: String
    let time: Double?  // seconds into the audio stream
}

struct HeardResult {
    let words: [HeardWord]
    let alternatives: [[HeardWord]]
    let text: String
    let isFinal: Bool
    let start: Double
    let end: Double
}

#if compiler(>=6.2)  // SpeechAnalyzer ships with the macOS 26 SDK (Swift 6.2)
/// Apple's newer streaming speech engine (SpeechAnalyzer, macOS 26+). Built for
/// continuous long-form speech: unlike SFSpeechRecognizer it doesn't restart
/// its transcript after pauses and drop the first words after them, which is
/// exactly when people say "next slide". Every word carries an audio timestamp,
/// so the same spoken command is never fired twice as results are revised.
@available(macOS 26.0, *)
final class ModernRecognizer {
    var onResult: (HeardResult) -> Void = { _ in }
    var onFailure: (String) -> Void = { _ in }
    private(set) var localeID = ""

    private var analyzer: SpeechAnalyzer?
    private var resultsTask: Task<Void, Never>?

    // Shared with the audio thread.
    private let lock = NSLock()
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var ready = false

    func start(micFormat: AVAudioFormat, preferredLocales: [String], contextualStrings: [String]) async throws {
        var chosen: Locale?
        for id in preferredLocales {
            if let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: id)) {
                chosen = locale
                break
            }
        }
        guard let locale = chosen else { throw Self.error("No supported English speech model") }

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults, .alternativeTranscriptions],
            attributeOptions: [.audioTimeRange])

        // Downloads the model only if it's missing (normally a no-op).
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber], considering: micFormat) else {
            throw Self.error("No compatible audio format")
        }
        try await analyzer.prepareToAnalyze(in: format)

        let context = AnalysisContext()
        context.contextualStrings[.general] = contextualStrings
        try? await analyzer.setContext(context)

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
        let converter = format == micFormat ? nil : AVAudioConverter(from: micFormat, to: format)

        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    self?.deliver(result)
                }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { self?.onFailure(message) }
            }
        }

        try await analyzer.start(inputSequence: stream)
        self.analyzer = analyzer
        localeID = locale.identifier

        activate(continuation: continuation, converter: converter, format: format)
    }

    private func activate(continuation: AsyncStream<AnalyzerInput>.Continuation,
                          converter: AVAudioConverter?, format: AVAudioFormat) {
        lock.lock()
        self.continuation = continuation
        self.converter = converter
        self.targetFormat = format
        self.ready = true
        lock.unlock()
    }

    func stop() {
        lock.lock()
        ready = false
        let continuation = self.continuation
        self.continuation = nil
        converter = nil
        lock.unlock()

        continuation?.finish()
        resultsTask?.cancel()
        resultsTask = nil
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
    }

    /// Audio thread.
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let ok = ready, continuation = self.continuation, converter = self.converter, format = targetFormat
        lock.unlock()
        guard ok, let continuation, let format else { return }

        if let converter {
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                if fed {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                fed = true
                inputStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, output.frameLength > 0 else { return }
            continuation.yield(AnalyzerInput(buffer: output))
        } else if let copy = Self.copy(buffer) {
            continuation.yield(AnalyzerInput(buffer: copy))
        }
    }

    private func deliver(_ result: SpeechTranscriber.Result) {
        let heard = HeardResult(
            words: Self.words(in: result.text),
            alternatives: result.alternatives.map { Self.words(in: $0) },
            text: String(result.text.characters),
            isFinal: result.isFinal,
            start: result.range.start.seconds,
            end: (result.range.start + result.range.duration).seconds)
        DispatchQueue.main.async { [weak self] in self?.onResult(heard) }
    }

    private static func words(in text: AttributedString) -> [HeardWord] {
        var out: [HeardWord] = []
        for run in text.runs {
            let piece = String(text[run.range].characters)
            let time = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self]?.start.seconds
            for word in piece.split(whereSeparator: { $0.isWhitespace }) {
                out.append(HeardWord(text: String(word), time: time))
            }
        }
        return out
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let channels = Int(buffer.format.channelCount)
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            for c in 0..<channels { dst[c].update(from: src[c], count: Int(buffer.frameLength)) }
        } else if let src = buffer.int16ChannelData, let dst = copy.int16ChannelData {
            for c in 0..<channels { dst[c].update(from: src[c], count: Int(buffer.frameLength)) }
        }
        return copy
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "Glide", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
#endif
