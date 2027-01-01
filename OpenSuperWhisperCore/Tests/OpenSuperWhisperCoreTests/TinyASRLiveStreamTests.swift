import AVFoundation
import XCTest
@testable import OpenSuperWhisperCore

/// The live caption of tinyASR: event parsing, what settles and what still changes, resampling.
/// The last test needs the real Turkish model and is gated by `OSW_TINYASR_MODELS=<folder>`.
final class TinyASRLiveStreamTests: XCTestCase {
    private func words(_ text: String) -> [TinyASRWord] {
        text.split(separator: " ").map { TinyASRWord(text: String($0), start: 0, end: 0, join: nil) }
    }

    func testParsesEventsAndSkipsUnknownOnes() {
        let json = """
        [{"type":"commit","words":[{"text":"Merhaba","start":0.5,"end":0.9},{"text":",","start":0.9,"end":0.9,"join":true}]},
         {"type":"partial","open":[{"text":"nasıl","start":1,"end":1.2}],"tail":[{"text":"sın","start":1.2,"end":1.5}]},
         {"type":"eou","at":3.1,"p":0.93}, {"type":"later"}]
        """
        let events = TinyASREvent.parse(json)
        XCTAssertEqual(events.count, 2)
        guard case .commit(let committed) = events[0] else { return XCTFail("commit expected") }
        XCTAssertEqual(TinyASRWord.render(committed), "Merhaba,")
        XCTAssertEqual(events[1], .partial([TinyASRWord(text: "nasıl", start: 1, end: 1.2, join: nil),
                                            TinyASRWord(text: "sın", start: 1.2, end: 1.5, join: nil)]))
        XCTAssertEqual(TinyASREvent.parse("not json"), [])
    }

    func testOnlyNewOrRewrittenWordsCountAsChanging() {
        var live = TinyASRLiveTranscript()
        live.apply(.partial(words("bugün hava")))
        XCTAssertEqual(live.settledText, "")
        XCTAssertEqual(live.changingText, "bugün hava")

        live.apply(.partial(words("bugün havalar çok")))
        XCTAssertEqual(live.settledText, "bugün")
        XCTAssertEqual(live.changingText, "havalar çok")

        // Re-cased and re-punctuated: the same words.
        live.apply(.partial(words("Bugün, havalar çok.")))
        XCTAssertEqual(live.settledText, "Bugün, havalar çok.")
        XCTAssertEqual(live.changingText, "")
    }

    func testCommitLeavesThePartialAndReplaceReformats() {
        var live = TinyASRLiveTranscript()
        live.apply(.partial(words("bugün hava")))
        live.apply(.commit(words("Bugün")))
        XCTAssertEqual(live.fullText, "Bugün hava", "a committed word is not shown twice")
        live.apply(.replace(words("Bugün hava güzel.")))
        XCTAssertEqual(live.settledText, "Bugün hava güzel.")
        XCTAssertEqual(live.changingText, "")
    }

    func testNoSpaceAfterAParagraphBreak() {
        let breakWord = TinyASRWord(text: "\n\n", start: 0, end: 0, join: true)
        XCTAssertEqual(TinyASRWord.render(words("Dava açıldı.") + [breakWord] + words("Karar verildi.")),
                       "Dava açıldı.\n\nKarar verildi.")
    }

    func testResamplesMicrophoneBuffersTo16kMono() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        let resampler = TinyASRResampler()
        // Ten seconds: the converter holds back a fixed 70 ms or so; a loss at every buffer seam
        // would be ten times that.
        let count = try (0..<100).reduce(0) { sum, _ in try sum + XCTUnwrap(resampler.convert(buffer)).count }
        XCTAssertEqual(Double(count), 160_000, accuracy: 1_600)
    }

    /// A MacBook's built-in microphone can hand the tap its three capsules as three unlabeled
    /// channels. AVAudioConverter's own downmix of those is silence, so the caption stayed empty.
    func testUnlabeledMicrophoneChannelsKeepTheirLevel() throws {
        for active in [[0], [1], [0, 1, 2]] {
            let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 3))
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
            buffer.frameLength = 48_000
            let channels = try XCTUnwrap(buffer.floatChannelData)
            for channel in 0..<3 {
                for frame in 0..<48_000 {
                    channels[channel][frame] = active.contains(channel)
                        ? Float(0.2 * sin(Double(frame) / 48_000 * 440 * 2 * .pi)) : 0
                }
            }
            let samples = try XCTUnwrap(TinyASRResampler().convert(buffer))
            let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count))).squareRoot()
            XCTAssertEqual(rms, Float(0.2 / 2.0.squareRoot()), accuracy: 0.01, "channels \(active)")
        }
    }

    /// The Turkish fixture, fed like the microphone tap, through the linked library. Offline:
    ///   TEST_RUNNER_OSW_TINYASR_MODELS=<folder with tr-az.tzf, silero_vad.onnx, tinypar.tpar> \
    ///     ./Scripts/test-core.sh macos -only-testing:OpenSuperWhisperCoreTests/TinyASRLiveStreamTests
    func testCaptionArrivesWhileAudioIsStillComing() throws {
        guard let folder = ProcessInfo.processInfo.environment["OSW_TINYASR_MODELS"] else {
            throw XCTSkip("set OSW_TINYASR_MODELS to run the tinyASR live test")
        }
        let root = URL(fileURLWithPath: folder)
        let model = try TinyASRRuntime.makeModel(
            packURL: root.appendingPathComponent("tr-az.tzf"),
            vadURL: root.appendingPathComponent("silero_vad.onnx"),
            paragraphURL: root.appendingPathComponent("tinypar.tpar"))
        let lock = NSLock()
        var updates: [String] = []
        let stream = try TinyASRLiveStream(model: model, language: "tr", contextTerms: ["tinyASR"]) { settled, changing in
            lock.withLock { updates.append([settled, changing].filter { !$0.isEmpty }.joined(separator: " ")) }
        }
        let file = try AVAudioFile(forReading: Fixtures.tinyASRTrWav)
        while file.framePosition < file.length {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_096))
            try file.read(into: buffer, frameCount: 4_096)
            stream.append(buffer)
        }
        let text = stream.finish().lowercased()
        XCTAssertGreaterThan(lock.withLock { updates.count }, 1)
        XCTAssertTrue(text.contains("merhaba"), text)
        XCTAssertTrue(text.contains("türkçe"), text)
    }
}
