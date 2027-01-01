import XCTest

@testable import OpenSuperWhisper
@testable import OpenSuperWhisperCore

/// Feeding the transcriber what the user was already writing.
///
/// The value of this is that names and terms already on the page stop being guessed at. The
/// risk is that it reads someone's document, so the tests care as much about when it declines
/// as about when it works.
final class SurroundingContextTests: XCTestCase {

    // MARK: - Deciding whether to use it at all

    func testNothingIsUsedWhenTheSettingIsOff() {
        XCTAssertNil(TranscriptionPrompt.surroundingText(enabled: false,
                                                         captured: "Bunny insisted"))
    }

    func testNothingIsUsedWhenNothingWasCaptured() {
        XCTAssertNil(TranscriptionPrompt.surroundingText(enabled: true, captured: nil))
        XCTAssertNil(TranscriptionPrompt.surroundingText(enabled: true, captured: ""))
    }

    func testTheCapturedTextIsUsedWhenBothHold() {
        XCTAssertEqual(TranscriptionPrompt.surroundingText(enabled: true,
                                                           captured: "Bunny insisted"),
                       "Bunny insisted")
    }

    // MARK: - Assembling the prompt

    /// Whisper reads the prompt as the words just before the audio, so what the user was in the
    /// middle of writing has to sit closest to what they are about to say.
    func testTheSurroundingTextComesLast() {
        let prompt = TranscriptionPrompt.combined(userPrompt: "Write in British English.",
                                                  dictionaryBoost: "GitHub, Kubernetes",
                                                  surroundingText: "Charity had never cared for")

        XCTAssertEqual(prompt,
                       "Write in British English. GitHub, Kubernetes Charity had never cared for")
    }

    func testEmptySourcesAreLeftOut() {
        XCTAssertEqual(TranscriptionPrompt.combined(userPrompt: "",
                                                    dictionaryBoost: "GitHub",
                                                    surroundingText: nil),
                       "GitHub")
    }

    func testNoSourcesMeansNoPrompt() {
        XCTAssertNil(TranscriptionPrompt.combined(userPrompt: "   ",
                                                  dictionaryBoost: "",
                                                  surroundingText: nil))
    }

    func testWhitespaceDoesNotBecomeDoubleSpacing() {
        let prompt = TranscriptionPrompt.combined(userPrompt: "  a standing note  ",
                                                  dictionaryBoost: "",
                                                  surroundingText: "  the sentence so far ")

        XCTAssertEqual(prompt, "a standing note the sentence so far")
    }

    // MARK: - Slicing what was read out of the field

    func testOnlyTheTextBeforeTheCaretIsTaken() {
        let text = "Charity had never cared for bonfires, but Bunny insisted."

        XCTAssertEqual(SourceCapture.tail(of: text, upTo: 27), "Charity had never cared for")
    }

    func testACaretAtTheStartYieldsNothing() {
        XCTAssertNil(SourceCapture.tail(of: "Charity had never", upTo: 0))
    }

    /// AX can report a caret past the end while a field is being rebuilt, and an out-of-range
    /// slice would trap rather than degrade.
    func testACaretPastTheEndIsClamped() {
        XCTAssertEqual(SourceCapture.tail(of: "Bunny insisted", upTo: 9_000), "Bunny insisted")
    }

    func testANegativeCaretIsHarmless() {
        XCTAssertNil(SourceCapture.tail(of: "Bunny insisted", upTo: -3))
    }

    func testLongFieldsAreCappedToTheTail() {
        let long = String(repeating: "word ", count: 500)
        let slice = SourceCapture.tail(of: long, upTo: long.count)

        XCTAssertNotNil(slice)
        XCTAssertLessThanOrEqual(slice!.count, SourceCapture.focusedTextLimit)
    }

    /// A cut landing inside a word would hand the model half a token as though it were whole.
    func testTheCutDoesNotLandMidWord() {
        let text = String(repeating: "a", count: 300) + " Bunny insisted on bonfires"
        let slice = SourceCapture.tail(of: text, upTo: text.count)

        XCTAssertEqual(slice, "Bunny insisted on bonfires")
    }

    func testAFieldOfOnlyWhitespaceYieldsNothing() {
        XCTAssertNil(SourceCapture.tail(of: "   \n  ", upTo: 6))
    }

    // MARK: - What the engines are allowed to see

    /// The remote engine posts the prompt to whatever endpoint the user configured, so the
    /// surrounding text must reach the local prompt assembly and nothing else. This pins the
    /// separation: the setting never writes into `initialPrompt`, which is the field the remote
    /// engine reads.
    func testTheStandingPromptIsNeverRewritten() {
        let before = AppPreferences.shared.initialPrompt
        _ = TranscriptionPrompt.combined(userPrompt: before,
                                         dictionaryBoost: "",
                                         surroundingText: "a private sentence")

        XCTAssertEqual(AppPreferences.shared.initialPrompt, before)
    }

    func testTheSettingIsOffUntilAskedFor() {
        // Reading what someone is writing is not a sensible default.
        let fresh = UserDefaults(suiteName: "surrounding-context-default-\(UUID().uuidString)")!
        XCTAssertFalse(fresh.bool(forKey: "useSurroundingTextAsContext"))
    }

    // MARK: - Which engines can be told anything at all

    /// Whisper takes the field's prose; Parakeet takes the terms reduced from it. Apple takes
    /// contextual strings only through a module this app does not use, and SenseVoice takes
    /// nothing, so on those two the field's contents have nowhere to go. Their toggle stays
    /// disabled rather than live: #99 is what a switch that flips and changes nothing costs.
    func testWhichEnginesCanBeToldWhatToExpect() {
        XCTAssertTrue(EngineCapabilities.supportsFieldContext(engine: "whisper"))
        XCTAssertTrue(EngineCapabilities.supportsFieldContext(engine: "fluidaudio"))
        XCTAssertTrue(EngineCapabilities.supportsFieldContext(engine: "tinyasr"))

        for engine in ["apple", "sensevoice"] {
            XCTAssertFalse(EngineCapabilities.supportsFieldContext(engine: engine), engine)
        }
    }

    /// Not for want of a prompt field. The remote engine has one and posts it to whatever server
    /// the user configured, which is the one place this text must never reach.
    func testTheRemoteEngineIsExcludedEvenThoughItHasAPrompt() {
        XCTAssertTrue(EngineCapabilities.translationCapableEngines.contains("remote"))
        XCTAssertFalse(EngineCapabilities.supportsFieldContext(engine: "remote"))
    }

    // MARK: - One clip's field never reaches another clip

    /// Someone can start a second dictation while the first is still being transcribed, and the
    /// two are usually in different fields. The text has to ride on the clip, the way the app
    /// and the model already do, or the queue hands the older clip whatever the newer one was
    /// started in. (parallel-recording)
    @MainActor
    func testEachClipIsTranscribedWithItsOwnField() async {
        let prefs = AppPreferences.shared
        let savedHistory = prefs.saveTranscriptionHistory
        let savedPaste = prefs.autoPasteTranscription
        let savedCopy = prefs.autoCopyToClipboard
        let savedAI = prefs.aiPostProcessingEnabled
        prefs.saveTranscriptionHistory = false
        prefs.autoPasteTranscription = false
        prefs.autoCopyToClipboard = false
        prefs.aiPostProcessingEnabled = false
        defer {
            prefs.saveTranscriptionHistory = savedHistory
            prefs.autoPasteTranscription = savedPaste
            prefs.autoCopyToClipboard = savedCopy
            prefs.aiPostProcessingEnabled = savedAI
        }

        final class Seen: @unchecked Sendable { var fields: [String?] = [] }
        let seen = Seen()

        let pipeline = DictationPipeline.shared
        pipeline.transcribeOverride = { _, _, field in
            seen.fields.append(field)
            return "text"
        }
        defer { pipeline.transcribeOverride = nil }

        for (i, field) in ["the bonfire was Bunny's idea", "Dear Charity,"].enumerated() {
            pipeline.enqueue(
                tempURL: URL(fileURLWithPath: "/tmp/osw-field-test-\(i).wav"),
                startedAt: Date(),
                streamedFallback: "",
                context: DictationPipeline.ContextSnapshot(focusedText: field),
                modelOption: nil)
        }

        var waited = 0
        while pipeline.isProcessing && waited < 500 {
            try? await Task.sleep(nanoseconds: 10_000_000)
            waited += 1
        }

        XCTAssertEqual(seen.fields, ["the bonfire was Bunny's idea", "Dear Charity,"])
    }
}
