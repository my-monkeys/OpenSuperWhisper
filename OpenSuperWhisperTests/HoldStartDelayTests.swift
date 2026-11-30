import XCTest

@testable import OpenSuperWhisper

/// "Hold before recording": a hold-only trigger can be made to wait before it starts a take, so a
/// brief press of a key with another use (Fn, Right ⌥) no longer opens a dictation.
@MainActor
final class HoldStartDelayTests: XCTestCase {
    private var savedDelay = 0

    override func setUp() async throws {
        savedDelay = AppPreferences.shared.holdStartDelayMs
        AppPreferences.shared.holdStartDelayMs = 300
    }

    override func tearDown() async throws {
        AppPreferences.shared.holdStartDelayMs = savedDelay
    }

    func testAPressShorterThanTheDelayStartsNothing() {
        let manager = ShortcutManager()

        manager.handleKeyDown(holdOnly: true)
        XCTAssertTrue(manager.isWaitingForHoldStart, "the press waits out the delay first")
        XCTAssertNil(manager.activeVm)

        manager.handleKeyUp(holdOnly: true)
        XCTAssertFalse(manager.isWaitingForHoldStart)

        // Past the delay, the cancelled start must not fire.
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        XCTAssertNil(manager.activeVm, "a press released before the delay never starts a take")
    }

    func testAutoRepeatKeepsTheFirstTimer() {
        let manager = ShortcutManager()
        manager.handleKeyDown(holdOnly: true)
        manager.handleKeyDown(holdOnly: true)
        XCTAssertTrue(manager.isWaitingForHoldStart)
        manager.handleKeyUp(holdOnly: true)
        XCTAssertFalse(manager.isWaitingForHoldStart)
    }

    /// A press that meets a running take acts on it at once: the delay only guards starting one.
    func testAPressDuringATakeDoesNotWait() {
        let manager = ShortcutManager()
        let vm = IndicatorViewModel()
        vm.stopRecordingOverride = { .tooShort }
        vm.state = .recording
        manager.activeVm = vm
        defer { manager.activeVm = nil; vm.cleanup() }

        manager.handleKeyDown(holdOnly: true)
        XCTAssertFalse(manager.isWaitingForHoldStart)
    }
}
