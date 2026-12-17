import FluidAudio
import Foundation

/// Cohere Transcribe 2.0 (Nano or full) through FluidAudio's Core ML port, fully on-device.
/// An encoder-decoder model: it reads the whole clip, so there is no live preview, and it has no
/// input for a vocabulary or the field's text.
final class CohereEngine: TranscriptionEngine {
    var engineName: String { "Cohere" }

    private var models: CoherePipeline.LoadedModels?
    private let pipeline = CoherePipeline()
    private var isCancelled = false

    init() {}

    var isModelLoaded: Bool { models != nil }

    /// Loads the selected model from FluidAudio's cache. Never downloads: Settings → Models does,
    /// so choosing a model is the only thing that fetches gigabytes.
    func initialize() async throws {
        let id = CoreAccess.preferences.cohereModel
        guard CohereModels.isDownloaded(id) else { throw TranscriptionError.contextInitializationFailed }
        models = try await CohereModels.load(CohereModels.model(for: id))
    }

    func transcribeAudio(url: URL, settings: TranscriptionSettings) async throws -> String {
        guard let models else { throw TranscriptionError.contextInitializationFailed }
        isCancelled = false

        guard let samples = try await AudioPCMConverter.convertAudioToPCM(fileURL: url) else {
            throw TranscriptionError.audioConversionFailed
        }
        guard !isCancelled else { throw CancellationError() }

        // Verbatim, not Cohere's "clean" mode: filler words stay the app's own cleanup's call,
        // as they are for every other engine.
        let result = try await pipeline.transcribeLong(
            audio: samples, models: models,
            language: Self.language(for: settings.selectedLanguage),
            transcriptMode: .verbatim)
        guard !isCancelled else { throw CancellationError() }

        return TranscriptionPostProcessing.finish(result.text, settings: settings)
    }

    func cancelTranscription() { isCancelled = true }

    func getSupportedLanguages() -> [String] {
        EngineCapabilities.supportedLanguages(engine: "cohere", fluidAudioModelVersion: "")
    }

    /// The language to name in the prompt. `nil` is the model's own detection: for "auto", and
    /// for a code outside its 14, which it has no token for. FluidAudio's parameter defaults to
    /// English, so `nil` has to be passed, not left out.
    static func language(for code: String) -> CohereAsrConfig.Language? {
        CohereAsrConfig.Language(rawValue: code)
    }
}
