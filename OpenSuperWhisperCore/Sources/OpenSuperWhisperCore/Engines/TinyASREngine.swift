import AVFoundation
import Foundation
import TinyASR

/// tinyASR (Apache-2.0) through the in-process static library built by
/// `Scripts/build-tinyasr.sh` from pinned upstream `82df8aa`.
///
/// Standard file dictation first: the existing 16 kHz mono conversion, then `FileRecognizer`
/// chunks, then the shared post-processing. The selected language picks the language pack;
/// field terms become tinyASR's decoder context (`FileRecognizer.setContext`).
final class TinyASREngine: TranscriptionEngine, TermContextEngine {
    var engineName: String { "tinyASR" }
    var onProgressUpdate: ((Float) -> Void)?

    private let modelManager: TinyASRModelManager
    private let stateLock = NSLock()
    private var _isCancelled = false
    private var loadedModel: TinyASRModel?
    private var loadedPack: String?
    private var loadedLanguage: String?

    init(modelManager: TinyASRModelManager = .shared) {
        self.modelManager = modelManager
    }

    var isModelLoaded: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return loadedModel != nil
    }

    private var isCancelled: Bool {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _isCancelled
        }
        set {
            stateLock.lock()
            _isCancelled = newValue
            stateLock.unlock()
        }
    }

    func initialize() async throws {
        guard let language = modelManager.downloadedLanguages().first else {
            throw TranscriptionError.contextInitializationFailed
        }
        _ = try loadModel(for: language)
    }

    func cancelTranscription() { isCancelled = true }

    func getSupportedLanguages() -> [String] {
        EngineCapabilities.supportedLanguages(engine: "tinyasr", fluidAudioModelVersion: "")
    }

    func transcribeAudio(url: URL, settings: TranscriptionSettings) async throws -> String {
        try await transcribe(url: url, settings: settings, terms: nil)
    }

    func transcribeAudio(url: URL, settings: TranscriptionSettings,
                         terms: [String]) async throws -> String {
        try await transcribe(url: url, settings: settings, terms: terms)
    }

    private func transcribe(url: URL, settings: TranscriptionSettings,
                            terms: [String]?) async throws -> String {
        isCancelled = false
        onProgressUpdate?(0.05)

        guard let converted = try await AudioPCMConverter.convertAudioToPCM(fileURL: url) else {
            throw TranscriptionError.audioConversionFailed
        }
        guard !isCancelled else { throw CancellationError() }
        onProgressUpdate?(0.15)

        let (model, language) = try loadModel(for: settings.selectedLanguage)
        guard !isCancelled else { throw CancellationError() }

        let recognizer = try model.makeFileRecognizer(
            language: language, beamWidth: 4, hotwords: terms ?? [])

        var words: [TinyASRWord] = []
        let chunkSize = 8_000 // 0.5 s at 16 kHz: responsive cancellation and progress
        var offset = 0
        while offset < converted.count {
            try Task.checkCancellation()
            guard !isCancelled else { throw CancellationError() }
            let end = min(offset + chunkSize, converted.count)
            // The C API expects samples in [-1, 1]; the converter and QuietClipGain already
            // keep speech inside that range, so this only guards odd input.
            let chunk = converted[offset..<end].map { value -> Float in
                value.isFinite ? max(-1, min(1, value)) : 0
            }
            words += try recognizer.push(chunk)
            offset = end
            let fraction = Float(offset) / Float(max(converted.count, 1))
            onProgressUpdate?(0.15 + 0.80 * fraction)
        }
        words += try recognizer.finish()
        guard !isCancelled else { throw CancellationError() }
        onProgressUpdate?(1.0)

        let text = TinyASRWord.render(words)
        return TranscriptionPostProcessing.finish(text, settings: settings)
    }

    /// The pack language this app offers for a stored `selectedLanguage` code.
    static func language(for selected: String) -> String {
        switch TinyASRModels.normalized(selected) {
        case "tr", "az":
            return "tr"
        case "en", "ru", "uk":
            return "en"
        default:
            return "en"
        }
    }

    /// Loads the pack for `selected`, or the first complete pack if its own is not downloaded,
    /// and returns the model with the code to hand tinyASR.
    private func loadModel(for selected: String) throws -> (TinyASRModel, String) {
        let preferred = Self.language(for: selected)
        let available = modelManager.downloadedLanguages()
        guard !available.isEmpty else {
            throw TranscriptionError.contextInitializationFailed
        }
        let language = available.contains(preferred) ? preferred : available[0]
        guard let entry = TinyASRModels.languageEntry(for: language),
              entry.version <= TinyASRRuntime.nativeVersion,
              modelManager.isDownloaded(language: language) else {
            throw TranscriptionError.contextInitializationFailed
        }

        stateLock.lock()
        if let loadedModel, loadedPack == entry.id, loadedLanguage == language {
            stateLock.unlock()
            return (loadedModel, language)
        }
        stateLock.unlock()

        let model = try TinyASRRuntime.makeModel(
            packURL: modelManager.fileURL(entry),
            vadURL: modelManager.vadURL,
            paragraphURL: modelManager.paragraphURL)

        stateLock.lock()
        loadedModel = model
        loadedPack = entry.id
        loadedLanguage = language
        stateLock.unlock()
        return (model, language)
    }
}
