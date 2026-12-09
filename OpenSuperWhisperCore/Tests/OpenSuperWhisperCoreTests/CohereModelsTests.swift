import FluidAudio
import XCTest
@testable import OpenSuperWhisperCore

/// The Cohere engine's two translations from the app's stored strings into FluidAudio's types:
/// the language setting and the stored checkpoint id (#368).
final class CohereModelsTests: CoreTestCase {

    /// "Auto" lets the model detect the language. FluidAudio's own parameter defaults to English,
    /// so a code the model does not know must reach it as nil too, never as English.
    func testLanguageSettingMapsToTheModelsLanguageOrDetection() {
        XCTAssertNil(CohereEngine.language(for: "auto"))
        XCTAssertEqual(CohereEngine.language(for: "fr"), .french)
        XCTAssertEqual(CohereEngine.language(for: "zh"), .chinese)
        XCTAssertNil(CohereEngine.language(for: "ru"), "Russian is not one of the 14")
        XCTAssertNil(CohereEngine.language(for: ""))
    }

    /// The language picker offers exactly what the model was trained on, plus detection.
    func testLanguagePickerOffersAutoAndTheModelsFourteenLanguages() {
        let offered = EngineCapabilities.supportedLanguages(engine: "cohere", fluidAudioModelVersion: "")
        XCTAssertEqual(offered.first, "auto")
        XCTAssertEqual(offered.count, 15)
        XCTAssertEqual(Set(offered.dropFirst()), Set(CohereAsrConfig.Language.allCases.map(\.rawValue)))
    }

    /// The stored id is FluidAudio's raw value. Anything else, the 03-2026 checkpoint the app
    /// does not offer included, loads Nano rather than failing.
    func testStoredModelIdPicksTheCheckpoint() {
        XCTAssertEqual(CohereModels.model(for: "2.0"), .transcribe2)
        XCTAssertEqual(CohereModels.model(for: "2.0-nano"), .transcribe2Nano)
        XCTAssertEqual(CohereModels.model(for: "03-2026"), .transcribe2Nano)
        XCTAssertEqual(CohereModels.model(for: ""), .transcribe2Nano)
    }

    // MARK: Downloaded

    /// A model counts as downloaded only when it can load. An interrupted download leaves the
    /// `.mlmodelc` folders in place holding `*.partial` weights (FluidAudio #819, #1067), or with
    /// files it had not started yet, since FluidAudio fetches several at once. Read as
    /// downloaded, the menus would list it, its row would offer no Download to repair it, and a
    /// bundle without its program crashes Core ML on load (FluidAudio #1147).
    func testOnlyACompleteDownloadCountsAsDownloaded() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cohere-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let encoder = folder.appendingPathComponent("cohere_encoder.mlmodelc")
        let decoder = folder.appendingPathComponent("cohere_decoder_cache_external_v3.mlmodelc")
        // The shape of a compiled ML Program: the program names its weights by bundle path.
        let program = """
            program(1.0)
            {
                func main<ios17>(tensor<fp16, [1, 128, 3000]> input_features) {
                    tensor<fp16, [1024]> w = const()[name = string("w"), val = tensor<fp16, [1024]>(BLOBFILE(path = string("@model_path/weights/weight.bin"), offset = uint64(64)))];
                } -> (w);
            }
            """
        for bundle in [encoder, decoder] {
            try FileManager.default.createDirectory(at: bundle.appendingPathComponent("weights"),
                                                    withIntermediateDirectories: true)
        }
        try Data("{}".utf8).write(to: folder.appendingPathComponent("vocab.json"))
        let encoderWeights = encoder.appendingPathComponent("weights/weight.bin")
        let decoderWeights = decoder.appendingPathComponent("weights/weight.bin")
        let partial = decoder.appendingPathComponent("weights/weight.bin.partial")
        try Data([1]).write(to: encoderWeights)
        try Data([1]).write(to: partial)
        XCTAssertFalse(CohereModels.isComplete(folder), "interrupted: the bundles hold no program yet")

        // Each step below leaves exactly one thing wrong.
        try FileManager.default.moveItem(at: partial, to: decoderWeights)
        for bundle in [encoder, decoder] {
            try Data([1]).write(to: bundle.appendingPathComponent("coremldata.bin"))
        }
        XCTAssertFalse(CohereModels.isComplete(folder), "no model.mil: Core ML would crash, not throw")

        for bundle in [encoder, decoder] {
            try Data(program.dropLast(12).utf8).write(to: bundle.appendingPathComponent("model.mil"))
        }
        XCTAssertFalse(CohereModels.isComplete(folder), "a model.mil cut short")

        for bundle in [encoder, decoder] {
            try Data(program.utf8).write(to: bundle.appendingPathComponent("model.mil"))
        }
        try FileManager.default.removeItem(at: decoderWeights)
        XCTAssertFalse(CohereModels.isComplete(folder), "the decoder's weights never started")

        try Data([1]).write(to: decoderWeights)
        try Data([1]).write(to: folder.appendingPathComponent("vocab.json.partial"))
        XCTAssertFalse(CohereModels.isComplete(folder), "a partial download is still there")

        try FileManager.default.removeItem(at: folder.appendingPathComponent("vocab.json.partial"))
        XCTAssertTrue(CohereModels.isComplete(folder))

        try FileManager.default.removeItem(at: folder.appendingPathComponent("vocab.json"))
        XCTAssertFalse(CohereModels.isComplete(folder), "no vocabulary")
    }
}
