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

    /// The offered rows are the two 2.0 checkpoints, light one first, under the ids the
    /// preference stores.
    func testOfferedModelsAreNanoThenFull() {
        XCTAssertEqual(CohereModels.available.map(\.id), ["2.0-nano", "2.0"])
    }
}
