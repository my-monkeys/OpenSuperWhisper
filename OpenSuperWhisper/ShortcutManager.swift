import AppKit
import ApplicationServices
import Carbon
import Combine
import Cocoa
import Foundation
import KeyboardShortcuts
import SwiftUI
import OpenSuperWhisperCore

extension KeyboardShortcuts.Name {
    static let toggleRecord = Self("toggleRecord", initial: .init(.backtick, modifiers: .option))
    static let escape = Self("escape", initial: .init(.escape))
    /// Re-pastes the last transcription. Deliberately unbound by default — it is opt-in, and
    /// claiming a global combination for every user isn't ours to do. ⌃⌘V is a natural pick: it
    /// sits next to ⌘V without colliding with it or with paste-and-match-style (⌥⇧⌘V).
    static let pasteLastTranscription = Self("pasteLastTranscription")
    /// Opens a small panel next to the cursor with the last nine dictations, one digit key each.
    /// Unbound by default, like the other optional shortcuts: claiming a global combination for
    /// everyone isn't ours to do.
    static let pickRecentTranscription = Self("pickRecentTranscription")
    /// Dictates, then presses Return once the text lands — the keyboard twin of the submit
    /// mouse button. Unbound by default: claiming a global combination for everyone isn't
    /// ours to do. (#50)
    static let toggleRecordAndSubmit = Self("toggleRecordAndSubmit")
    /// Steps the default writing style to the next one (#160). Unbound by default, like the
    /// other optional shortcuts.
    static let nextWritingStyle = Self("nextWritingStyle")

    /// One registration handle per recorded key combination. Names are dynamic because the
    /// number of triggers is: the combinations themselves live in `recordingTriggers`, and
    /// these slots are only how the library is told about them. (#48)
    static func recordTriggerSlot(_ index: Int) -> Self { Self("recordTriggerSlot\(index)") }
    /// The same, for combinations in the hold-only list.
    static func holdTriggerSlot(_ index: Int) -> Self { Self("holdTriggerSlot\(index)") }
    /// Slots are cleared up to this index when the list shrinks, so a removed combination
    /// can't stay bound. Well above any realistic number of triggers.
    static let recordTriggerSlotLimit = 16
}

// KeyboardShortcuts 3 makes its whole API main-actor isolated, and every caller here is the
// app's own UI or the event tap, which already run on the main thread.
@MainActor
class ShortcutManager {
    static let shared = ShortcutManager()

    /// Watches the two permissions the modifier and mouse triggers need, so granting one arms
    /// them without a relaunch. Held here because nothing else keeps a manager alive for the
    /// life of the app.
    private var triggerPermissions: PermissionsManager?
    private var permissionSubscription: AnyCancellable?
    /// Puts back a key combination that stopped listening. Held here for the same reason.
    private var hotkeyKeeper: HotkeyKeeper?
    /// The trigger slots that hold a key combination, for the keeper to watch.
    private var boundComboSlots: [KeyboardShortcuts.Name] = []
    /// The take the trigger keys control. Internal so tests can stand one up.
    var activeVm: IndicatorViewModel?
    /// How long the microphone stays open after a take is ended. People let go on the last
    /// syllable, and closing the recorder on that instant cut the word short. Zero stops at once.
    var stopTail: TimeInterval = 0.25
    /// The stop of a take that has ended but is still recording its tail.
    private var pendingStop: Task<Void, Never>?
    private var holdWorkItem: DispatchWorkItem?
    /// A hold-only press waiting out `holdStartDelayMs` before it starts a recording.
    private var pendingHoldStart: DispatchWorkItem?
    /// Whether a hold-only press is still waiting out its start delay. For tests.
    var isWaitingForHoldStart: Bool { pendingHoldStart != nil }
    private let holdThreshold: TimeInterval = 0.3
    private var holdMode = false
    private var useModifierOnlyHotkey = false
    private var useMouseButtonHotkey = false

    /// True once the current recording has been latched, so releasing the trigger key no longer
    /// stops it.
    private var latched = false
    /// `systemUptime` of the previous trigger key-down, for double-tap detection.
    private var lastKeyDownTime: TimeInterval = 0
    private let doubleTapThreshold: TimeInterval = 0.35
    /// `systemUptime` of the current recording's start, for suppressing a stacked latch chime.
    private var recordingStartedUptime: TimeInterval = 0
    /// A latch landing sooner than this after the recording started would put its chime on top of
    /// the recording-start one — two beeps that read as a stutter, not as two events. Comfortably
    /// wider than the double-tap window, which is the case that produces it.
    nonisolated static let latchSoundQuietWindow: TimeInterval = 0.6

    init() {
        print("ShortcutManager init")
        // A test host would grab the hotkeys the daily app holds and rewrite the user's bindings
        // in UserDefaults.standard, which KeyboardShortcuts always uses. Checked here rather than
        // at launch because the stop phrase and the agent inbox also reach `.shared` lazily.
        guard !DefaultsStore.isRunningTests else { return }

        setupKeyboardShortcuts()
        setupRecordingTrigger()
        let keeper = HotkeyKeeper(liveNames: { [weak self] in self?.liveKeyCombos() ?? [] },
                                  takeRunning: { [weak self] in self?.activeVm != nil })
        keeper.start()
        hotkeyKeeper = keeper
        let permissions = PermissionsManager()
        triggerPermissions = permissions
        rearmTriggers(onChangeOf: permissions.$isAccessibilityPermissionGranted
            .combineLatest(permissions.$isInputMonitoringPermissionGranted)
            .map { TriggerPermissions(accessibility: $0, inputMonitoring: $1) }
            .eraseToAnyPublisher()) { [weak self] in self?.setupRecordingTrigger() }

        // The latch tap itself is started per recording (see startLatchTapIfEnabled);
        // only the callback is wired up front.
        LatchKeyMonitor.shared.onLatchKeyDown = { [weak self] in
            self?.handleLatchKey()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hotkeySettingsChanged),
            name: .hotkeySettingsChanged,
            object: nil
        )
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(indicatorWindowDidHide),
            name: .indicatorWindowDidHide,
            object: nil
        )
    }
    
    struct TriggerPermissions: Equatable {
        let accessibility: Bool
        let inputMonitoring: Bool
    }

    /// Triggers are armed at launch and on a settings change only, and an event tap that cannot
    /// be created without its permission just logs and stays off. Re-arming on a change, in
    /// either direction, is what makes a grant take effect now. The first value is the state at
    /// launch, which the launch arming already covered.
    func rearmTriggers(onChangeOf permissions: AnyPublisher<TriggerPermissions, Never>,
                       rearm: @escaping () -> Void) {
        permissionSubscription = permissions
            .removeDuplicates()
            .dropFirst()
            .sink { _ in rearm() }
    }

    @objc private func indicatorWindowDidHide() {
        activeVm = nil
        holdMode = false
        latched = false
        LatchKeyMonitor.shared.stop()
    }

    @objc private func hotkeySettingsChanged() {
        setupRecordingTrigger()
        // Turning the latch preference off mid-recording tears the tap down immediately;
        // turning it on mid-recording arms it for the recording already running.
        Task { @MainActor in
            if !AppPreferences.shared.latchRecordingWithSpace {
                LatchKeyMonitor.shared.stop()
            } else if self.activeVm != nil {
                LatchKeyMonitor.shared.start()
            }
        }
    }

    /// Arms the Space tap for the recording that just started. The tap's lifetime is the
    /// recording's lifetime — between recordings no tap exists, so an idle app is not in the
    /// path of anyone's keystrokes, and the tap callback needs no cross-thread "is a recording
    /// active?" flag: while the tap is up, the answer is yes by construction.
    @MainActor private func startLatchTapIfEnabled() {
        guard AppPreferences.shared.latchRecordingWithSpace else { return }
        LatchKeyMonitor.shared.start()
    }

    /// Space pressed while recording: latch it, or stop the recording if it is already latched.
    private func handleLatchKey() {
        Task { @MainActor in
            guard self.activeVm != nil else { return }
            if self.latched {
                self.endTake()
            } else {
                self.enterLatch()
            }
        }
    }

    /// Pins the current recording so releasing the trigger key won't stop it, and says so: the
    /// indicator's dot swells and goes solid, optionally with the same chime the recording start
    /// uses. Without that feedback there is no way to tell it is safe to let go.
    @MainActor private func enterLatch() {
        guard !latched else { return }
        holdWorkItem?.cancel()
        holdWorkItem = nil
        holdMode = false
        latched = true
        IndicatorWindowManager.shared.setLatched(true)

        let sinceStart = ProcessInfo.processInfo.systemUptime - recordingStartedUptime
        if AppPreferences.shared.playSoundOnRecordStart,
           Self.shouldPlayLatchSound(sinceRecordingStart: sinceStart) {
            AudioRecorder.shared.playNotificationSound()
        }
    }

    /// Whether this trigger press is the second half of a double-tap. Pure so the timing rule can
    /// be tested without an event tap.
    /// Whether letting go of the trigger ends a take held in push-to-talk. A hold shorter than a
    /// usable clip is a tap pressed a little long, not a dictation: stopping there produced a clip
    /// under `AudioRecorder.minimumUsableDuration`, which is dropped without a word, so the bubble
    /// opened and closed while the user went on talking into nothing (#220). That take carries on
    /// as a toggle instead. A hold-only trigger always ends on release, as its name says.
    nonisolated static func releaseEndsTake(heldFor: TimeInterval, holdOnly: Bool) -> Bool {
        holdOnly || heldFor >= AudioRecorder.minimumUsableDuration
    }

    nonisolated static func isDoubleTap(now: TimeInterval, previous: TimeInterval, threshold: TimeInterval) -> Bool {
        now - previous < threshold
    }

    /// Whether the latch deserves its own chime.
    ///
    /// Latching by double-tap happens within a few hundred milliseconds of the recording starting,
    /// so its chime would land on top of the recording-start one and read as a stutter rather than
    /// as confirmation of a second thing. Latching later — the hold-then-Space case, where the
    /// recording has been running a while and you may not be looking at the indicator — is exactly
    /// when the sound earns its place.
    nonisolated static func shouldPlayLatchSound(sinceRecordingStart: TimeInterval,
                                     quietWindow: TimeInterval = latchSoundQuietWindow) -> Bool {
        sinceRecordingStart >= quietWindow
    }
    
    private func setupKeyboardShortcuts() {
        // Self-heal a cleared cancel shortcut: KeyboardShortcuts' `default:` only applies when
        // the key is ABSENT from UserDefaults; a stored-empty value (`false`) overrides it, which
        // leaves cancel-on-Esc silently dead — and there's no UI to re-enable it. Restore the
        // default Esc when nothing is bound.
        if KeyboardShortcuts.getShortcut(for: .escape) == nil {
            KeyboardShortcuts.setShortcut(.init(.escape), for: .escape)
        }

        // One pair of handlers per slot, registered once for the process lifetime.
        for index in 0..<KeyboardShortcuts.Name.recordTriggerSlotLimit {
            let slot = KeyboardShortcuts.Name.recordTriggerSlot(index)
            KeyboardShortcuts.onKeyDown(for: slot) { [weak self] in self?.handleKeyDown() }
            KeyboardShortcuts.onKeyUp(for: slot) { [weak self] in self?.handleKeyUp() }
            let holdSlot = KeyboardShortcuts.Name.holdTriggerSlot(index)
            KeyboardShortcuts.onKeyDown(for: holdSlot) { [weak self] in self?.handleKeyDown(holdOnly: true) }
            KeyboardShortcuts.onKeyUp(for: holdSlot) { [weak self] in self?.handleKeyUp(holdOnly: true) }
        }

        // Ends the running take and submits it. Works alongside every trigger mode, since it is
        // a shortcut of its own, and never starts a recording. (#50)
        KeyboardShortcuts.onKeyDown(for: .toggleRecordAndSubmit) { [weak self] in
            self?.handleSubmitKey()
        }

        // On key-UP: the handler waits for the modifiers to lift before synthesizing ⌘V, and
        // starting that wait only once the key is released keeps a held-down shortcut from
        // firing repeatedly.
        KeyboardShortcuts.onKeyUp(for: .pasteLastTranscription) {
            Task { @MainActor in
                await PasteLastTranscript.run()
            }
        }

        // On key-UP for the same reason: the insertion that follows waits for modifiers to lift.
        KeyboardShortcuts.onKeyUp(for: .pickRecentTranscription) {
            Task { @MainActor in
                await RecentPickerController.shared.toggle()
            }
        }

        KeyboardShortcuts.onKeyUp(for: .nextWritingStyle) {
            Task { @MainActor in
                let prefs = AppPreferences.shared
                let style = WritingStyle.next(after: prefs.writingStyleID, custom: prefs.customWritingStyles)
                prefs.writingStyleID = style.id
                NotificationCenter.default.post(name: WritingStyle.didChangeNotification, object: nil)
                // Said on the bubble, which steps aside during a take: the style still applies
                // to it, since cleanup reads it once the take has ended.
                IndicatorWindowManager.shared.flash(.info(String(localized: "Style: \(WritingStyleText.name(style))")))
            }
        }

        KeyboardShortcuts.onKeyUp(for: .escape) { [weak self] in
            Task { @MainActor in self?.handleEscape() }
        }
        KeyboardShortcuts.disable(.escape)
    }
    
    /// Esc cancels the take that is recording, or else the one the bubble is still transcribing:
    /// stopping clears `activeVm`, so the transcribing case has to be asked of the bubble, as
    /// the cancel button does.
    @MainActor func handleEscape() {
        if activeVm != nil {
            // requestCancel() discards immediately for short recordings, but a long one arms a
            // confirmation and returns false — leave activeVm set so the next Esc (within the
            // window) confirms the cancel.
            if IndicatorWindowManager.shared.requestCancel() {
                activeVm = nil
            }
        } else if let stop = pendingStop {
            // Inside the tail the take is still recording, so there is no transcription yet to
            // discard: the recording itself is dropped, as Esc just after the stop always did.
            stop.cancel()
            pendingStop = nil
            IndicatorWindowManager.shared.stopForce()
        } else {
            IndicatorWindowManager.shared.discardDecoding()
        }
    }

    private func setupRecordingTrigger() {
        // Tears down and re-installs event taps on the main thread: logged, so a slow re-arm
        // shows up in the diagnostics rather than as a vague stutter.
        Diag.measure("setupRecordingTrigger") { armRecordingTriggers() }
    }

    private func armRecordingTriggers() {
        let set = RecordingTriggerSet.load(from: AppPreferences.shared.recordingTriggers)
        let holdSet = RecordingTriggerSet.load(from: AppPreferences.shared.holdRecordingTriggers)
        // Optional second bindings that dictate and then submit. Separate from the trigger list:
        // they end a take rather than starting one. (#50)
        let submitButton = MouseButton(rawValue: AppPreferences.shared.submitMouseButtonHotkey) ?? .none
        let submitModifier = ModifierKey(rawValue: AppPreferences.shared.submitModifierOnlyHotkey) ?? .none
        let submitChord = ModifierChord(storageValue: AppPreferences.shared.submitModifierChord)
        let triggerChords = set.chords

        ModifierKeyMonitor.shared.stop()
        MouseButtonMonitor.shared.stop()

        let mouseButtons = set.mouseButtons + holdSet.mouseButtons + (submitButton == .none ? [] : [submitButton])
        if !mouseButtons.isEmpty {
            MouseButtonMonitor.shared.onButtonDown = { [weak self] button in
                guard let self else { return }
                if submitButton != .none, button == submitButton {
                    self.handleSubmitKey()
                } else {
                    self.handleKeyDown(holdOnly: holdSet.mouseButtons.contains(button))
                }
            }
            MouseButtonMonitor.shared.onButtonUp = { [weak self] button in
                guard submitButton == .none || button != submitButton else { return }
                self?.handleKeyUp(holdOnly: holdSet.mouseButtons.contains(button))
            }
            MouseButtonMonitor.shared.start(mouseButtons: mouseButtons)
        }

        let modifiers = set.modifiers + holdSet.modifiers + (submitModifier == .none ? [] : [submitModifier])
        let chords = triggerChords + (submitChord.map { [$0] } ?? [])
        // A chord fires once, on release, so it acts as a tap: toggle a recording, or submit.
        // Hold-to-record has no meaning for it.
        ModifierKeyMonitor.shared.onChord = { [weak self] chord in
            guard let self else { return }
            if chord == submitChord {
                self.handleSubmitKey()
            } else if triggerChords.contains(chord) {
                self.handleKeyDown()
                self.handleKeyUp()
            }
        }
        if !modifiers.isEmpty || !chords.isEmpty {
            ModifierKeyMonitor.shared.onKeyDown = { [weak self] key in
                guard let self else { return }
                if submitModifier != .none, key == submitModifier {
                    self.handleSubmitKey()
                } else {
                    self.handleKeyDown(holdOnly: holdSet.modifiers.contains(key))
                }
            }
            ModifierKeyMonitor.shared.onKeyUp = { [weak self] key in
                guard submitModifier == .none || key != submitModifier else { return }
                self?.handleKeyUp(holdOnly: holdSet.modifiers.contains(key))
            }
            ModifierKeyMonitor.shared.start(modifierKeys: modifiers, chords: chords)
        }

        boundComboSlots = bindKeyComboSlots(set.keyCombos, to: KeyboardShortcuts.Name.recordTriggerSlot)
            + bindKeyComboSlots(holdSet.keyCombos, to: KeyboardShortcuts.Name.holdTriggerSlot)

        useMouseButtonHotkey = !set.mouseButtons.isEmpty || !holdSet.mouseButtons.isEmpty
        useModifierOnlyHotkey = !set.modifiers.isEmpty || !holdSet.modifiers.isEmpty || !chords.isEmpty
        print("ShortcutManager: \(set.triggers.count) recording trigger(s), \(holdSet.triggers.count) hold-only, armed")
    }

    /// Points one library slot at each recorded combination and clears the rest, so removing a
    /// trigger actually unbinds it rather than leaving a stale slot listening.
    ///
    /// Only the bindings move here. The handlers are registered once at launch, because
    /// `KeyboardShortcuts.onKeyDown` appends to a list rather than replacing: re-registering on
    /// every settings change stacked duplicates, and one key press then ran the toggle twice —
    /// starting a recording and immediately ending it, which looked like the mic firing with no
    /// indicator.
    ///
    /// Returns the slots that now hold a combination.
    private func bindKeyComboSlots(_ combos: [KeyboardShortcuts.Shortcut],
                                   to slotName: (Int) -> KeyboardShortcuts.Name) -> [KeyboardShortcuts.Name] {
        for index in 0..<KeyboardShortcuts.Name.recordTriggerSlotLimit {
            let slot = slotName(index)
            if index < combos.count {
                KeyboardShortcuts.setShortcut(combos[index], for: slot)
                KeyboardShortcuts.enable(slot)
            } else {
                KeyboardShortcuts.setShortcut(nil, for: slot)
                KeyboardShortcuts.disable(slot)
            }
        }
        return (0..<min(combos.count, KeyboardShortcuts.Name.recordTriggerSlotLimit)).map(slotName)
    }

    /// The key combinations that should be listening now: the bound trigger slots and the
    /// optional shortcuts the user set. Esc is left out: it only listens while the bubble shows.
    private func liveKeyCombos() -> [KeyboardShortcuts.Name] {
        let optional: [KeyboardShortcuts.Name] = [.toggleRecordAndSubmit, .pasteLastTranscription, .pickRecentTranscription, .nextWritingStyle]
        return boundComboSlots + optional.filter { KeyboardShortcuts.getShortcut(for: $0) != nil }
    }

    /// Stops the running take and asks for Return once its text lands. Deliberately cannot
    /// START a recording: one key begins a dictation, the others only end it. Both keys being
    /// able to do both made the outcome depend on which one you happened to press first, which
    /// is invisible from the outside. (#50)
    private func handleSubmitKey() {
        endActiveTake(submit: true)
    }

    /// Starts a recording, or stops the one running, as one press of the trigger would. For the
    /// agent panel's Dictate button.
    @MainActor func toggleRecordingFromApp(showBubble: Bool = true) {
        if activeVm == nil, !showBubble {
            IndicatorWindowManager.shared.hideNextBubble = true
        }
        handleKeyDown()
        handleKeyUp()
    }

    /// Discards the running take, without the confirmation Esc asks for on a long one: this is
    /// a button the user aimed at, not a key that may have been brushed.
    func cancelRecordingFromApp() {
        Task { @MainActor in
            guard self.activeVm != nil else { return }
            IndicatorWindowManager.shared.stopForce()
            self.activeVm = nil
            self.holdMode = false
            LatchKeyMonitor.shared.stop()
        }
    }

    /// The stop phrase was heard at the end of the live transcript: end the take the way the
    /// trigger would, through here so the hold and latch state is cleared with it. (#145)
    func endTakeOnStopPhrase() {
        endActiveTake(submit: AppPreferences.shared.stopPhraseSubmits)
    }

    private func endActiveTake(submit: Bool) {
        Task { @MainActor in
            // Nothing to end: these have no meaning outside a recording.
            guard let vm = self.activeVm else { return }
            if submit { vm.submitAfterInsert = true }
            self.endTake()
        }
    }

    /// The bubble's own stop button. It used to reach the view model directly and leave
    /// `activeVm` set until the bubble hid, so the next trigger press took the stop branch on a
    /// take that was already transcribing and reported it as lost. Ignored when no take is
    /// running: the bubble may only be showing the transcription of one that already ended.
    @MainActor func stopTakeFromBubble() {
        guard activeVm != nil else { return }
        endTake()
    }

    /// The one way a running take ends. Every stop path clears the same state here, so a press
    /// that follows starts a fresh recording instead of stopping the old one a second time.
    @MainActor private func endTake() {
        holdWorkItem?.cancel()
        holdWorkItem = nil
        holdMode = false
        latched = false
        activeVm = nil
        LatchKeyMonitor.shared.stop()
        stopAfterTail()
    }

    /// Stops the recorder once the tail has gone by. The take already counts as ended: a press
    /// inside the tail starts a new one, which stops this one first (`flushPendingStop`).
    @MainActor private func stopAfterTail() {
        guard stopTail > 0 else {
            IndicatorWindowManager.shared.stopRecording()
            return
        }
        let tail = UInt64(stopTail * 1_000_000_000)
        pendingStop = Task { @MainActor [self] in
            try? await Task.sleep(nanoseconds: tail)
            // Checked with no suspension before the stop, so a flush or an Esc on the main actor
            // either cancelled this already or finds it gone.
            guard !Task.isCancelled else { return }
            pendingStop = nil
            IndicatorWindowManager.shared.stopRecording()
        }
    }

    /// Ends a tail now. The recorder and the bubble are shared, so a new take must not start
    /// while the last one still holds them.
    @MainActor func flushPendingStop() {
        guard let stop = pendingStop else { return }
        stop.cancel()
        pendingStop = nil
        IndicatorWindowManager.shared.stopRecording()
    }

    /// `holdOnly` is for the hold-only triggers: the recording lasts exactly as long as the key
    /// is down, with no tap-to-toggle window, whatever `holdToRecord` says. With a start delay
    /// set, a hold-only press that would start a take waits it out first; let go sooner and the
    /// press is dropped. A press that would stop or latch a running take acts at once.
    /// Internal so tests can press a trigger without an event tap.
    func handleKeyDown(holdOnly: Bool = false) {
        let delayMs = min(max(AppPreferences.shared.holdStartDelayMs, 0), AppPreferences.holdStartDelayRange.upperBound)
        guard holdOnly, delayMs > 0, activeVm == nil else {
            pendingHoldStart?.cancel()
            pendingHoldStart = nil
            performKeyDown(holdOnly: holdOnly)
            return
        }
        // Auto-repeat or a second hold key while waiting: keep the first timer.
        guard pendingHoldStart == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.pendingHoldStart != nil else { return }
            self.pendingHoldStart = nil
            Diag.mark("hold-only held \(delayMs)ms → start")
            self.performKeyDown(holdOnly: true)
        }
        pendingHoldStart = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: item)
    }

    private func performKeyDown(holdOnly: Bool) {
        holdWorkItem?.cancel()
        holdMode = false

        let pressedAt = DispatchTime.now()
        let now = ProcessInfo.processInfo.systemUptime
        let isDoubleTap = AppPreferences.shared.latchRecordingWithSpace
            && Self.isDoubleTap(now: now, previous: lastKeyDownTime, threshold: doubleTapThreshold)
        lastKeyDownTime = now

        let holdToRecordEnabled = AppPreferences.shared.holdToRecord
        if holdOnly { holdMode = true }

        Task { @MainActor in
            if self.activeVm == nil {
                self.flushPendingStop()
                Diag.mark("keyDown → start recording")
                let recorderStarted = AudioRecorder.shared.startRecordingInBackground(pressedAt: pressedAt)
                // Pressed while the agent panel has focus: the take answers the agent there,
                // and the panel shows the recording instead of the bubble.
                if AgentInbox.shared.claimTrigger() {
                    IndicatorWindowManager.shared.hideNextBubble = true
                }
                let cursorPosition = FocusUtils.getCurrentCursorPosition()
                var caret: CGRect? = nil
                // Only "cursor" mode needs the caret; other positions anchor to
                // screen geometry, so skip the synchronous AX caret query (a
                // main-thread hang risk) when its result would be discarded.
                if FocusUtils.shouldAnchorToCaret(indicatorPosition: AppPreferences.shared.indicatorPosition) {
                    caret = Diag.measure("getCaretRect") { FocusUtils.getCaretRect() }
                }
                let indicatorPoint: NSPoint? = caret.map { FocusUtils.convertAXPointToCocoa($0.origin) } ?? cursorPosition
                let vm = Diag.measure("IndicatorWindowManager.show") {
                    IndicatorWindowManager.shared.show(nearPoint: indicatorPoint)
                }
                Diag.measure("vm.startRecording") { vm.startRecording(recorderStarted: recorderStarted) }
                self.activeVm = vm
                self.recordingStartedUptime = ProcessInfo.processInfo.systemUptime
                self.startLatchTapIfEnabled()
            } else if isDoubleTap && !self.latched {
                // Second tap of a double-tap latches the recording the first tap started, rather
                // than immediately stopping it — the same gesture as Space, without leaving the
                // trigger key.
                self.enterLatch()
            } else if !self.holdMode || self.latched {
                // A latched recording no longer follows the held key, so pressing a hold trigger
                // again stops it, same as a toggle.
                //
                // Paired with "keyDown → start recording": a stop that is missing from the log
                // never reached the app, which is a different bug from one that reached it and
                // did nothing.
                Diag.mark("keyDown → stop recording")
                self.endTake()
            }
        }
        
        if holdToRecordEnabled && !holdOnly {
            let workItem = DispatchWorkItem { [weak self] in
                self?.holdMode = true
            }
            holdWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + holdThreshold, execute: workItem)
        }
    }
    
    func handleKeyUp(holdOnly: Bool = false) {
        if holdOnly, let pending = pendingHoldStart {
            pending.cancel()
            pendingHoldStart = nil
            Diag.mark("hold-only released before the start delay → ignored")
            return
        }
        holdWorkItem?.cancel()
        holdWorkItem = nil
        
        let holdToRecordEnabled = AppPreferences.shared.holdToRecord || holdOnly
        let heldFor = ProcessInfo.processInfo.systemUptime - lastKeyDownTime

        Task { @MainActor in
            // A latched recording ignores the trigger key coming back up — that is the whole point
            // — and waits for Space (or the trigger) to stop it.
            //
            // Only a take that is still running can be stopped here. The press that stops a
            // toggled take also arms the hold timer, so holding it past the threshold used to
            // send a second stop on release, which found no audio and reported the dictation
            // as lost while the first stop was already pasting it.
            guard holdToRecordEnabled && self.holdMode && !self.latched && self.activeVm != nil else { return }
            guard Self.releaseEndsTake(heldFor: heldFor, holdOnly: holdOnly) else {
                Diag.mark("keyUp after \(Int(heldFor * 1000))ms → too short for push-to-talk, recording goes on as a toggle")
                self.holdMode = false
                return
            }
            Diag.mark("keyUp → stop recording (hold)")
            self.endTake()
        }
    }
}