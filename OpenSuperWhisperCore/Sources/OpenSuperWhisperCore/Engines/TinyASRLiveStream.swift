import AVFoundation
import Foundation
import TinyASR

/// Live tinyASR for the recording bubble and Home: microphone buffers in, caption out.
///
/// `append` may be called from the audio thread; conversion and recognition run on one serial queue
/// of user-initiated QoS (a session is not thread-safe, and the calls block). `onUpdate` receives the
/// caption after every push that changed it, on that queue. It is a preview: the inserted text comes
/// from `TinyASREngine`'s file pass.
public final class TinyASRLiveStream: @unchecked Sendable {
    /// `settled` reads the same as in the previous update; `changing` is new or was rewritten.
    public typealias Update = (_ settled: String, _ changing: String) -> Void

    private let session: TinyASRSession
    private let queue = DispatchQueue(label: "TinyASRLiveStream", qos: .userInitiated)
    private let resampler = TinyASRResampler()
    private let onUpdate: Update
    private var transcript = TinyASRLiveTranscript()
    private var pending: [Float] = []
    private var finished = false
    /// The library works in chunks of its own; a push per tap buffer would mostly return nothing.
    private let pushSamples: Int

    init(model: TinyASRModel, language: String, contextTerms: [String], onUpdate: @escaping Update) throws {
        session = try TinyASRSession(model: model, language: language, hotwords: contextTerms)
        pushSamples = max(1_600, Int(tinyasr_chunk_ms(model.handle)) * 16)
        self.onUpdate = onUpdate
    }

    /// A stream in the language pack `selectedLanguage` resolves to, on the model the engine has
    /// loaded when it has one. Blocks while a model loads: call it off the main thread.
    public static func make(selectedLanguage: String, contextTerms: [String],
                            onUpdate: @escaping Update) throws -> TinyASRLiveStream {
        let (model, language) = try TinyASRRuntime.model(for: selectedLanguage, manager: .shared)
        return try TinyASRLiveStream(model: model, language: language,
                                     contextTerms: contextTerms, onUpdate: onUpdate)
    }

    /// A microphone buffer in any format.
    public func append(_ buffer: AVAudioPCMBuffer) {
        queue.async { [self] in
            guard !finished, let samples = resampler.convert(buffer) else { return }
            pending += samples
            guard pending.count >= pushSamples else { return }
            pushPending()
        }
    }

    private func pushPending() {
        let events = session.push(pending)
        pending.removeAll(keepingCapacity: true)
        apply(events)
    }

    private func apply(_ events: [TinyASREvent]) {
        guard !events.isEmpty else { return }
        let before = (transcript.settledText, transcript.changingText)
        events.forEach { transcript.apply($0) }
        let after = (transcript.settledText, transcript.changingText)
        if before != after { onUpdate(after.0, after.1) }
    }

    /// Pushes what is left, finishes the session and returns its whole text. Blocks until done.
    public func finish() -> String {
        queue.sync {
            guard !finished else { return transcript.fullText }
            if !pending.isEmpty { pushPending() }
            finished = true
            apply(session.finish())
            return transcript.fullText
        }
    }

    /// Drops everything without a final pass. The session is freed with the stream.
    public func cancel() {
        queue.async { [self] in
            finished = true
            pending.removeAll()
        }
    }
}

/// One live recognition (`tinyasr_session_*`). Not thread-safe; retains its model.
final class TinyASRSession {
    private let model: TinyASRModel
    private let handle: OpaquePointer

    init(model: TinyASRModel, language: String, hotwords: [String] = []) throws {
        self.model = model
        var error = [CChar](repeating: 0, count: 1024)
        guard let pointer = tinyasr_session_new(model.handle, language, nil, 0, 0, &error, error.count) else {
            throw TinyASRError.native(String(cString: error))
        }
        handle = pointer
        if let title = TinyASRRuntime.contextTitle(hotwords) {
            tinyasr_session_set_context(handle, title, nil, nil, 0)
        }
    }

    deinit { tinyasr_session_free(handle) }

    func push(_ pcm: [Float]) -> [TinyASREvent] {
        guard !pcm.isEmpty, let json = tinyasr_session_push(handle, pcm, pcm.count) else { return [] }
        return TinyASREvent.parse(String(cString: json))
    }

    func finish() -> [TinyASREvent] {
        guard let json = tinyasr_session_finish(handle) else { return [] }
        return TinyASREvent.parse(String(cString: json))
    }
}

/// An event of a live session.
enum TinyASREvent: Equatable {
    /// Final words, appended.
    case commit([TinyASRWord])
    /// At finish, with the paragraph model: all committed words, reformatted.
    case replace([TinyASRWord])
    /// Words not final yet; replaces the previous partial.
    case partial([TinyASRWord])

    private struct Raw: Decodable {
        let type: String
        let words: [TinyASRWord]?
        let open: [TinyASRWord]?
        let tail: [TinyASRWord]?
    }

    /// Other event types (`eou`, or one a newer library adds) are skipped, and malformed JSON
    /// yields no events: the caption is a preview and must not end the take.
    static func parse(_ json: String) -> [TinyASREvent] {
        guard let raws = try? JSONDecoder().decode([Raw].self, from: Data(json.utf8)) else { return [] }
        return raws.compactMap { raw in
            switch raw.type {
            case "commit": return .commit(raw.words ?? [])
            case "replace": return .replace(raw.words ?? [])
            case "partial": return .partial((raw.open ?? []) + (raw.tail ?? []))
            default: return nil
            }
        }
    }
}

/// The caption a session's events add up to.
struct TinyASRLiveTranscript: Equatable {
    private(set) var committed: [TinyASRWord] = []
    private(set) var partial: [TinyASRWord] = []
    /// How many words at the front of the partial read the same as in the partial before it. The
    /// library's own open/tail split leaves the tail empty most of the time, so what counts as
    /// still changing is what did change since the previous partial.
    private var steadyCount = 0

    mutating func apply(_ event: TinyASREvent) {
        switch event {
        case .commit(let words):
            committed += words
            // The words just committed were the front of the partial. Dropping that many keeps the
            // rest on screen until the next partial, instead of showing them twice.
            partial = Array(partial.dropFirst(words.count))
            steadyCount = max(0, steadyCount - words.count)
        case .replace(let words):
            committed = words
            partial = []
            steadyCount = 0
        case .partial(let words):
            steadyCount = zip(partial, words).prefix { Self.sameWord($0, $1) }.count
            partial = words
        }
    }

    /// The same word whatever its case or punctuation: the library often only re-punctuates the
    /// open sentence ("geldim," → "geldim."), which is not worth flagging.
    private static func sameWord(_ a: TinyASRWord, _ b: TinyASRWord) -> Bool {
        func letters(_ word: TinyASRWord) -> String { word.text.lowercased().filter { $0.isLetter || $0.isNumber } }
        return letters(a) == letters(b)
    }

    var settledText: String { TinyASRWord.render(committed + partial.prefix(steadyCount)) }
    var changingText: String { TinyASRWord.render(Array(partial.dropFirst(steadyCount))) }
    var fullText: String { TinyASRWord.render(committed + partial) }
}

/// Microphone buffers of any format to 16 kHz mono Float32. Stateful across calls (the converter
/// keeps its filter history), so a stream converted buffer by buffer has no seams.
///
/// The converter only resamples; the channels are mixed by `AudioPCMConverter`, as in the file pass.
/// A MacBook's microphone may reach the tap as three unlabeled channels, and AVAudioConverter's own
/// downmix of those is silence.
final class TinyASRResampler {
    private var converter: AVAudioConverter?

    /// Nil when the buffer's format cannot be converted.
    func convert(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        if converter?.inputFormat != buffer.format {
            converter = AudioPCMConverter.makeTargetFormat(channelCount: buffer.format.channelCount)
                .flatMap { AVAudioConverter(from: buffer.format, to: $0) }
        }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate) + 1024
        guard let converter,
              let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            return nil
        }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            status.pointee = fed ? .noDataNow : .haveData
            defer { fed = true }
            return fed ? nil : buffer
        }
        guard error == nil else { return nil }
        var samples: [Float] = []
        AudioPCMConverter.appendMixedSamples(from: out, to: &samples)
        return samples
    }
}
