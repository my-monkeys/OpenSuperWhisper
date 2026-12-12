import FluidAudio
import Foundation

/// A Cohere Transcribe checkpoint the app offers. `id` is what the `cohereModel` preference
/// stores: FluidAudio's own `CohereAsrConfig.Model` raw value.
public struct CohereModelOption: Identifiable, Sendable {
    public let id: String
    public let name: String
    /// Approximate download size, MB.
    public let size: Int

    public var sizeString: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: Int64(size) * 1_000_000)
    }
}

/// The Cohere Transcribe 2.0 models (FluidAudio's Core ML exports): what is offered, where each
/// lives on disk and how it gets there.
///
/// Only the 2.0 checkpoints: they detect the spoken language, which the app's "Auto" needs, and
/// the 03-2026 export takes a 1.8 GB encoder for a worse word error rate than 2.0 Nano.
public enum CohereModels {
    /// Lightest first: Nano is the default.
    public static let available = [
        CohereModelOption(
            id: CohereAsrConfig.Model.transcribe2Nano.rawValue,
            name: "Cohere Transcribe 2.0 Nano",
            size: 505
        ),
        CohereModelOption(
            id: CohereAsrConfig.Model.transcribe2.rawValue,
            name: "Cohere Transcribe 2.0",
            size: 3_990
        ),
    ]

    /// The checkpoint a stored `cohereModel` names. Anything else loads Nano, the default, so a
    /// preference written by a later build never asks for a model this one cannot load.
    static func model(for id: String) -> CohereAsrConfig.Model {
        switch CohereAsrConfig.Model(rawValue: id) {
        case .transcribe2: return .transcribe2
        default: return .transcribe2Nano
        }
    }

    /// The offered model a stored `cohereModel` loads, by the same rule as `model(for:)`.
    public static func option(for id: String) -> CohereModelOption {
        let loaded = model(for: id).rawValue
        return available.first { $0.id == loaded } ?? available[0]
    }

    /// FluidAudio's cache, the folder Parakeet's models share: the encoder, the decoder and
    /// `vocab.json` all land in the repo's own subfolder.
    static func directory(for model: CohereAsrConfig.Model) -> URL {
        MLModelConfigurationUtils.defaultModelsDirectory(for: model.repo)
    }

    /// Complete on disk, by FluidAudio's own rule (its internal `ModelCache.isCacheComplete`): an
    /// interrupted download leaves each `.mlmodelc` folder in place, holding `*.partial` weights or
    /// missing files not yet started, so the folders existing proves nothing. Every bundle must be
    /// loadable and no `*.partial` may remain.
    public static func isDownloaded(_ id: String) -> Bool {
        isComplete(directory(for: model(for: id)))
    }

    static func isComplete(_ directory: URL) -> Bool {
        let files = FileManager.default
        let complete = ModelNames.CohereTranscribe.requiredModels.allSatisfy { name in
            let path = directory.appendingPathComponent(name)
            return name.hasSuffix(".mlmodelc") ? isLoadable(path) : files.fileExists(atPath: path.path)
        }
        guard complete, let contents = files.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return false
        }
        return !contents.contains { ($0 as? URL)?.pathExtension == "partial" }
    }

    /// An ML Program bundle Core ML can open: `coremldata.bin`, a `model.mil` ending in the brace
    /// that closes it (a cut-short one does not), and a non-empty file for everything it names
    /// through `@model_path/`. With one of these gone, Core ML on the Neural Engine crashes the
    /// app instead of throwing (FluidAudio #1147), and `CoherePipeline.loadModels` does not check.
    private static func isLoadable(_ bundle: URL) -> Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: bundle.appendingPathComponent("coremldata.bin").path),
              let data = files.contents(atPath: bundle.appendingPathComponent("model.mil").path),
              let program = String(data: data, encoding: .utf8),
              program.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("}")
        else { return false }
        return program.components(separatedBy: "@model_path/").dropFirst().allSatisfy { rest in
            let file = bundle.appendingPathComponent(String(rest.prefix { $0 != "\"" }))
            return ((try? files.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0) > 0
        }
    }

    /// Fetches the model from Hugging Face, then loads it once so Core ML compiles it now rather
    /// than on the first dictation (minutes for the full model). `progress` is FluidAudio's own
    /// fraction, which gives the download 0…0.5 and leaves the rest to the compile; the compile
    /// reports nothing, so 1 comes only when it ends.
    public static func download(_ id: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        let model = model(for: id)
        try await ModelHub.download(
            model.repo,
            to: MLModelConfigurationUtils.defaultModelsDirectory(),
            progressHandler: { progress($0.fractionCompleted) })
        _ = try await load(model)
        progress(1)
    }

    static func load(_ model: CohereAsrConfig.Model) async throws -> CoherePipeline.LoadedModels {
        let directory = directory(for: model)
        return try await CoherePipeline.loadModels(
            encoderDir: directory, decoderDir: directory, vocabDir: directory, model: model)
    }
}
