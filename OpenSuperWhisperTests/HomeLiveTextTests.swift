import Combine
import XCTest
@testable import OpenSuperWhisper

/// The live text of a take recorded from the main window ends with that take, however it ends. A
/// stream left running keeps the microphone open and blocks the next take's live text.
@MainActor
final class HomeLiveTextTests: XCTestCase {
    private final class Calls {
        var started = 0
        var cancelled = 0
    }

    private let calls = Calls()
    private let recording = PassthroughSubject<Bool, Never>()
    private let failures = PassthroughSubject<String?, Never>()

    private func makeViewModel(available: Bool = true) -> ContentViewModel {
        let calls = calls
        return ContentViewModel(
            startFailures: failures.eraseToAnyPublisher(), takeIsLive: { false },
            recordingStates: recording.eraseToAnyPublisher(),
            liveText: HomeLiveTextStream(isAvailable: { available },
                                         start: { _ in calls.started += 1 },
                                         cancel: { calls.cancelled += 1 }))
    }

    private func settle() async throws { try await Task.sleep(nanoseconds: 100_000_000) }

    func testAMicrophoneDropoutEndsTheLiveText() async throws {
        let viewModel = makeViewModel()
        viewModel.startLiveText()
        recording.send(true)
        try await settle()
        XCTAssertEqual(viewModel.state, .recording)
        XCTAssertEqual(calls.started, 1)
        XCTAssertEqual(calls.cancelled, 0)

        recording.send(false)
        try await settle()
        XCTAssertEqual(viewModel.state, .idle)
        XCTAssertEqual(calls.cancelled, 1)
    }

    func testARefusedStartEndsTheLiveText() async throws {
        let viewModel = makeViewModel()
        viewModel.startLiveText()
        viewModel.state = .recording
        try await settle()

        failures.send("No microphone")
        try await settle()
        XCTAssertEqual(viewModel.errorMessage, "No microphone")
        XCTAssertEqual(calls.cancelled, 1)
    }

    /// The second take of a row used to lose its live text to this.
    func testTheRecorderComingUpDoesNotEndTheLiveText() async throws {
        let viewModel = makeViewModel()
        for _ in 0..<2 {
            viewModel.startLiveText()
            viewModel.state = .recording
            recording.send(false)
            recording.send(true)
            try await settle()
            XCTAssertEqual(calls.cancelled, calls.started - 1)
            recording.send(false)
            try await settle()
        }
        XCTAssertEqual(calls.started, 2)
        XCTAssertEqual(calls.cancelled, 2)
    }

    /// The bubble records through the same recorder and ends its own stream.
    func testATakeOfTheBubbleIsLeftAlone() async throws {
        let viewModel = makeViewModel()
        recording.send(true)
        try await settle()
        recording.send(false)
        try await settle()
        XCTAssertEqual(viewModel.state, .idle)
        XCTAssertEqual(calls.cancelled, 0)
    }

    func testNothingStartsWhileLiveTextIsUnavailable() async throws {
        makeViewModel(available: false).startLiveText()
        try await settle()
        XCTAssertEqual(calls.started, 0)
    }

    func testLiveTextWaitsForEveryRunningFilePass() {
        func canStream(_ enabled: Bool, _ dictation: Bool, _ service: Bool, _ queue: Bool) -> Bool {
            HomeLiveTextStream.canStream(enabled: enabled, dictationTranscribing: dictation,
                                         serviceTranscribing: service, queueProcessing: queue)
        }
        XCTAssertTrue(canStream(true, false, false, false))
        XCTAssertFalse(canStream(false, false, false, false))
        XCTAssertFalse(canStream(true, true, false, false))
        XCTAssertFalse(canStream(true, false, true, false))
        XCTAssertFalse(canStream(true, false, false, true))
    }
}
