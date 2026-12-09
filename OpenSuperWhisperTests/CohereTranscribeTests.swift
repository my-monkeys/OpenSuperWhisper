import XCTest
@testable import OpenSuperWhisper
@testable import OpenSuperWhisperCore

/// Cohere Transcribe 2.0 end to end, the way the app runs it: the model downloads through the
/// Settings path, is chosen through the selection store, and a clip goes through
/// `TranscriptionService`. Gated because it fetches about 505 MB (Nano) and 4 GB (2.0) on first
/// run, and the full model takes about 4 GB of memory.
@MainActor
final class CohereTranscribeTests: XCTestCase {

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OSW_TEST_COHERE"] == "1",
                          "Needs the Cohere Transcribe models")
        try XCTSkipUnless(TranscriptionService.isCohereAvailable, "Cohere is offered on Apple Silicon only")
    }

    func testNanoTranscribesJFK() async throws {
        try await assertTranscribesJFK(CohereModels.available[0])
    }

    func testFullModelTranscribesJFK() async throws {
        try await assertTranscribesJFK(CohereModels.available[1])
    }

    /// With the language on Auto the model names it itself: French speech comes back in French,
    /// not translated or forced into English, FluidAudio's own default.
    func testNanoDetectsFrenchWithLanguageOnAuto() async throws {
        let clip = try Self.frenchClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        try await use(CohereModels.available[0])

        let text = try await TranscriptionService.shared.transcribeAudio(
            url: clip, settings: Settings(freshInstallLanguage: "auto"))

        XCTAssertTrue(Self.words(text).contains("réserver une table"), text)
    }

    private func assertTranscribesJFK(_ model: CohereModelOption) async throws {
        try await use(model)

        let text = try await TranscriptionService.shared.transcribeAudio(
            url: Fixtures.jfkWav, settings: Settings(freshInstallLanguage: "en"))

        XCTAssertTrue(Self.words(text).contains("ask not what your country can do for you"), text)
        XCTAssertEqual(TranscriptionService.shared.lastUsedModel?.engine, "cohere")
        XCTAssertEqual(TranscriptionService.shared.lastUsedModel?.identifier, model.id)
    }

    /// Downloads the model as Settings → Models does, unless it is already on disk, then makes it
    /// the active one as the model row's Use button does.
    private func use(_ model: CohereModelOption) async throws {
        if !CohereModels.isDownloaded(model.id) {
            try await CohereModels.download(model.id) { _ in }
        }
        XCTAssertTrue(CohereModels.isDownloaded(model.id))
        ModelSelectionStore.shared.select(DictationModelOption(
            engine: "cohere", identifier: model.id, displayName: model.name))
        XCTAssertEqual(ModelSelectionStore.shared.active?.identifier, model.id)
        // `ModelCatalog.activate` schedules the reload on a later main-actor turn; a test that
        // transcribes straight away needs it done first.
        TranscriptionService.shared.reloadEngine()
    }

    /// Lowercased words without punctuation, so the check reads what was said, not how the model
    /// punctuated it.
    private static func words(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// A French sentence spoken by the system's French voice, written to a temporary WAV.
    private static func frenchClip() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cohere-fr-\(UUID().uuidString).wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Eddy (French (France))", "-o", url.path,
                         "--file-format=WAVE", "--data-format=LEI16@16000",
                         "Bonjour, je voudrais réserver une table pour quatre personnes ce soir."]
        try say.run()
        say.waitUntilExit()
        try XCTSkipUnless(say.terminationStatus == 0, "Needs the Eddy (French (France)) system voice")
        return url
    }
}
