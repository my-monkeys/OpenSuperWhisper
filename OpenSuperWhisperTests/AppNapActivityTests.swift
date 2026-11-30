import XCTest

@testable import OpenSuperWhisper

/// Holding App Nap off for the duration of a recording.
///
/// Reported in #98 as a freeze after switching audio input: the recording bubble stayed up, no
/// state ever changed, the trigger key did nothing, and force-quitting was the only way out.
/// Nothing was actually stuck. App Nap had suspended the app's timers and deferred its main-queue
/// work, because it only suppresses App Nap for audio *output* — a recorder has to say so itself.
/// CoreAudio's I/O threads are real-time and unaffected, so the clip kept growing the whole time,
/// which is what made it look like a hang rather than a throttle.
///
/// What is worth testing here is not App Nap itself — that is the system's behaviour, and the fix
/// was verified against the real bug — but that the assertion is always balanced. A leaked
/// assertion holds App Nap off for the rest of the process's life, which is invisible until
/// something else needs the power.
final class AppNapActivityTests: XCTestCase {

    private var recorder: AudioRecorder { AudioRecorder.shared }
    /// A path a claim can point at; nothing reads or writes it.
    private let claim = URL(fileURLWithPath: "/tmp/osw-app-nap-claim.wav")

    override func tearDown() {
        // Clears the claimed URL as well as the assertion: a leftover URL reads as a live take to
        // the production guards, and this recorder is process-wide.
        recorder.cancelRecording()
        recorder.endRecordingActivity()
        super.tearDown()
    }

    func testNoActivityIsHeldWhileIdle() {
        recorder.endRecordingActivity()
        XCTAssertFalse(recorder.isHoldingRecordingActivity)
    }

    func testClaimingATakeHoldsTheActivity() {
        recorder.claimTake(fileURL: claim)
        XCTAssertTrue(recorder.isHoldingRecordingActivity)
    }

    func testEndingReleasesIt() {
        recorder.claimTake(fileURL: claim)
        recorder.endRecordingActivity()
        XCTAssertFalse(recorder.isHoldingRecordingActivity)
    }

    /// The leak that matters. Two claims without a release between them must not stack, or the
    /// second assertion outlives every `endRecordingActivity` and App Nap stays off for good.
    func testTwoClaimsDoNotStackAssertions() {
        recorder.claimTake(fileURL: claim)
        recorder.claimTake(fileURL: claim)
        XCTAssertTrue(recorder.isHoldingRecordingActivity)
        recorder.endRecordingActivity()
        XCTAssertFalse(recorder.isHoldingRecordingActivity)
    }

    /// Ending is used on every exit path and as the guard inside `claimTake`, so it has to
    /// tolerate being called with nothing held.
    func testEndingWithNothingHeldIsHarmless() {
        recorder.endRecordingActivity()
        recorder.endRecordingActivity()
        XCTAssertFalse(recorder.isHoldingRecordingActivity)
    }

    /// Cancelling a recording releases the claim, the same as stopping one. Esc used to be the
    /// only way out of the state in #98, so it must not be the path that leaks.
    func testCancellingARecordingReleasesTheActivity() {
        recorder.claimTake(fileURL: claim)
        recorder.cancelRecording()
        XCTAssertFalse(recorder.isHoldingRecordingActivity)
    }
}
