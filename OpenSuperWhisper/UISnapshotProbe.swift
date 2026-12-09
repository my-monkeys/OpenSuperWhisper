#if DEBUG
import AppKit
import SwiftUI
import OpenSuperWhisperCore

/// Debug-only renderer for the redesigned screens: `OpenSuperWhisper ui-snapshot <dir> [names…]`
/// draws each screen off-screen, in light and dark, and writes PNGs. It lets the windows be
/// checked against the design without opening a second copy of the app next to the user's own.
///
/// It refuses to run outside the test isolation (`XCTestConfigurationFilePath` set), so it only
/// ever sees a throwaway preferences suite and storage folder, never the user's real ones.
@MainActor
enum UISnapshotProbe {
    static let screens: [String: () -> AnyView] = [
        "home": { AnyView(AppShellView(page: .home)) },
        "recent-picker": { recentPicker() },
        "home-unfinished": { seedUnfinished(); return AnyView(AppShellView(page: .home)) },
        "home-unfinished-recovered": { seedUnfinished(recovered: true); return AnyView(AppShellView(page: .home)) },
        "home-large-text": { AppPreferences.shared.textScale = TextScale.maximum; return AnyView(AppShellView(page: .home)) },
        "home-cleanup-alert": { cleanupAlert() },
        "home-cleanup-alert-large-text": { AppPreferences.shared.textScale = TextScale.maximum; return cleanupAlert() },
        "dictionary": { seedDictionary(); return AnyView(AppShellView(page: .dictionary)) },
        "dictionary-off": {
            seedDictionary()
            AppPreferences.shared.customDictionaryEnabled = false
            return AnyView(AppShellView(page: .dictionary))
        },
        "dictionary-editor-new-word": {
            seedDictionary(newEntry: (true, "Rsets", "Rsets"))
            return AnyView(AppShellView(page: .dictionary))
        },
        "dictionary-editor-new-correction": {
            seedDictionary(newEntry: (false, "Maxime", "Maxim"))
            return AnyView(AppShellView(page: .dictionary))
        },
        "dictionary-editor": { seedDictionary(openEditor: true); return AnyView(AppShellView(page: .dictionary)) },
        "snippets": { seedSnippets(); return AnyView(AppShellView(page: .snippets)) },
        "snippets-off": { seedSnippets(); AppPreferences.shared.snippetsEnabled = false; return AnyView(AppShellView(page: .snippets)) },
        "snippets-empty": { seedSnippets(empty: true); return AnyView(AppShellView(page: .snippets)) },
        "snippets-editor": { seedSnippets(openEditor: true); return AnyView(AppShellView(page: .snippets)) },
        "snippets-editor-new": {
            seedSnippets(empty: true, starting: "my email")
            return AnyView(AppShellView(page: .snippets))
        },
        "snippets-large-text": {
            seedSnippets()
            AppPreferences.shared.textScale = TextScale.maximum
            return AnyView(AppShellView(page: .snippets))
        },
        "snippets-editor-large-text": {
            seedSnippets(openEditor: true)
            AppPreferences.shared.textScale = TextScale.maximum
            return AnyView(AppShellView(page: .snippets))
        },
        "dictionary-suggested": { seedSuggestions(); return AnyView(AppShellView(page: .dictionary)) },
        "dictionary-needs-accessibility": {
            seedSuggestions()
            DictionaryOptionsGroup.snapshotDeniesAccessibility = true
            return AnyView(AppShellView(page: .dictionary))
        },
        "dictionary-suggestion-notice": { suggestionNotice() },
        "dictionary-suggestion-notice-large-text": { suggestionNotice(textScale: TextScale.maximum) },
        "style": { AnyView(AppShellView(page: .style)) },
        "style-large-text": {
            AppPreferences.shared.textScale = TextScale.maximum
            return AnyView(AppShellView(page: .style))
        },
        "per-app": { seedPerApp(); return AnyView(AppShellView(page: .perApp)) },
        "per-app-expanded": { seedPerApp(expandFirst: true); return AnyView(AppShellView(page: .perApp)) },
        "per-app-keyboard": { seedPerApp(expandFirst: true, typedWithLayout: true); return AnyView(AppShellView(page: .perApp)) },
        "per-app-keyboard-large-text": {
            seedPerApp(expandFirst: true, typedWithLayout: true)
            AppPreferences.shared.textScale = TextScale.maximum
            return AnyView(AppShellView(page: .perApp))
        },
        "per-app-site-expanded": { seedPerApp(expandFirstSite: true); return AnyView(AppShellView(page: .perApp)) },
        "per-app-empty": { AnyView(AppShellView(page: .perApp)) },
        "per-app-large-text": {
            seedPerApp()
            AppPreferences.shared.textScale = TextScale.maximum
            return AnyView(AppShellView(page: .perApp))
        },
        "settings-models-remote": {
            let prefs = AppPreferences.shared
            prefs.selectedEngine = "remote"
            prefs.remoteServerURL = "https://api.groq.com/openai/v1"
            prefs.remoteServerModel = "whisper-large-v3-turbo"
            prefs.cachedRemoteModels = ["whisper-large-v3", "whisper-large-v3-turbo", "distil-whisper-large-v3-en"]
            ModelSelectionStore.shared.refresh()
            return settingsWindow(.models)
        },
        "settings-models-cohere": {
            AppPreferences.shared.selectedEngine = "cohere"
            ModelSelectionStore.shared.refresh()
            return settingsWindow(.models)
        },
        "help": { AppNavigation.shared.helpOpen = true; return AnyView(AppShellView(page: .home)) },
        "feedback-form": { feedbackCard() },
        "feedback-form-bug": { feedbackCard(stagedBug: true) },
        "feedback-form-bug-large-text": {
            AppPreferences.shared.textScale = TextScale.maximum
            return feedbackCard(stagedBug: true)
        },
        "feedback-form-too-long": { feedbackCard(message: String(repeating: "Log line: dictation stopped. ", count: 140)) },
        "feedback-audio-attached": { feedbackCard(stagedBug: true, audio: .attached) },
        "feedback-audio-attached-large-text": {
            AppPreferences.shared.textScale = TextScale.maximum
            return feedbackCard(stagedBug: true, audio: .attached)
        },
        "feedback-audio-picker": { feedbackCard(stagedBug: true, audio: .picking) },
        "feedback-sent": { feedbackCard(status: .sent) },
        "feedback-asked": { feedbackCard(asked: true) },
        "feedback-asked-large-text": {
            AppPreferences.shared.textScale = TextScale.maximum
            return feedbackCard(asked: true)
        },
        "mic-picker": { microphonePicker(.speaking) },
        "mic-picker-low": { microphonePicker(.murmuring) },
        "mic-picker-quiet": { microphonePicker(.tooQuiet) },
        "mic-picker-large-text": {
            AppPreferences.shared.textScale = TextScale.maximum
            return microphonePicker(.tooQuiet)
        },
        "settings-dictation-level": { microphoneSettings(.speaking) },
        "settings-dictation-level-low": { microphoneSettings(.murmuring) },
        "settings-dictation-level-quiet": { microphoneSettings(.tooQuiet) },
        "settings-dictation-level-large-text": {
            AppPreferences.shared.textScale = TextScale.maximum
            // Lower than the others: at this size the quiet band falls below the fold.
            return microphoneSettings(.tooQuiet, scrolledTo: "Input volume")
        },
        "mic-picker-fixed-volume": { microphonePicker(.speaking, volume: .fixed) },
        "mic-picker-fixed-volume-quiet": { microphonePicker(.tooQuiet, volume: .fixed) },
        "settings-dictation-fixed-volume": { microphoneSettings(.tooQuiet, volume: .fixed) },
        "onboarding": { AnyView(OnboardingView().environmentObject(AppState())) },
        "onboarding-2": { AnyView(OnboardingView(initialStep: .model).environmentObject(AppState())) },
        "onboarding-3": { AnyView(OnboardingView(initialStep: .words).environmentObject(AppState())) },
        "onboarding-4": { AnyView(OnboardingView(initialStep: .permissions).environmentObject(AppState())) },
        "onboarding-5": { AnyView(OnboardingView(initialStep: .firstTry).environmentObject(AppState())) },
        "settings-assistants-codex-missing": { assistantsSettings(codex: .noCodex) },
        "settings-assistants-codex-not-installed": { assistantsSettings(codex: .notInstalled) },
        "settings-assistants-codex-installed": { assistantsSettings(codex: .installed) },
        "settings-assistants-claude-on": { assistantsSettings(codex: .installed, claudeOn: true) },
        "settings-textAndAI-ai": {
            AppPreferences.shared.aiPostProcessingEnabled = true
            return scrolled(.textAndAI, to: "Format with AI")
        },
        "settings-textAndAI-default-style": { scrolled(.textAndAI, to: "Default style") },
        "settings-textAndAI-prompts": {
            AppPreferences.shared.aiPostProcessingEnabled = true
            AppPreferences.shared.aiBackend = "builtin"
            return scrolled(.textAndAI, to: "Opening instruction")
        },
        "settings-textAndAI-server": {
            AppPreferences.shared.aiPostProcessingEnabled = true
            AppPreferences.shared.aiBackend = "remote"
            return scrolled(.textAndAI, to: "Server")
        },
        "settings-textAndAI-server-failed": {
            AppPreferences.shared.aiPostProcessingEnabled = true
            AppPreferences.shared.aiBackend = "remote"
            AppPreferences.shared.aiRemoteEndpoint = "https://openrouter.ai/api/v1"
            AppPreferences.shared.aiRemoteModel = "google/gemini-2.5-flash-lite"
            AppPreferences.shared.aiRemoteAPIKey = "sk-or-v1-0000demo-a1b2"
            CleanupSessionStatus.shared.record(CleanupOutcome(
                text: "", status: .failed(model: "google/gemini-2.5-flash-lite", reason: "401 Invalid API key")),
                at: Date().addingTimeInterval(-120))
            return scrolled(.textAndAI, to: "Server")
        },
        "settings-textAndAI-server-openrouter": {
            AppPreferences.shared.aiPostProcessingEnabled = true
            AppPreferences.shared.aiBackend = "remote"
            AppPreferences.shared.aiRemoteEndpoint = "https://openrouter.ai/api/v1"
            AppPreferences.shared.aiRemoteModel = "google/gemini-2.5-flash-lite"
            AppPreferences.shared.aiRemoteAPIKey = "gsk_demo0000000000a1b2"
            return scrolled(.textAndAI, to: "Server")
        },
        "settings-textAndAI-insertion": { scrolled(.textAndAI, to: "Warn when no field is focused") },
        "settings-privacy-context": {
            AppPreferences.shared.customDictionaryEnabled = true
            AppPreferences.shared.suggestDictionaryWords = true
            return scrolled(.privacy, to: "Suggest words from your corrections")
        },
        "settings-privacy-history": { scrolled(.privacy, to: "Transcriptions folder") },
        "settings-general-backup": { scrolled(.general, to: "Back up to iCloud Drive") },
        "settings-appearance-list": { scrolled(.appearance, to: "Order and display") },
        "settings-appearance-notch": { scrolled(.appearance, to: "Notch opening width") },
        "agent-panel": { AgentPanelSnapshot.make(focused: true) },
        "agent-panel-large-text": { AgentPanelSnapshot.make(focused: true, textScale: TextScale.maximum) },
        "agent-panel-selection": { AgentPanelSnapshot.make(selecting: true) },
        "agent-panel-draft": { AgentPanelSnapshot.make(draft: "Yes, open it and ask for a review.") },
        "agent-panel-permission": { AgentPanelSnapshot.make(showing: .permission) },
        "agent-panel-question": { AgentPanelSnapshot.make(showing: .question) },
        "agent-panel-live": {
            AgentPanelSnapshot.make(liveText: (AgentPanelSnapshot.liveConfirmed, AgentPanelSnapshot.liveVolatile))
        },
        "agent-panel-live-short": { AgentPanelSnapshot.make(liveText: ("", "Yes, open it")) },
        "agent-panel-live-large-text": {
            AgentPanelSnapshot.make(liveText: (AgentPanelSnapshot.liveConfirmed, AgentPanelSnapshot.liveVolatile),
                                    textScale: TextScale.maximum)
        },
    ]

    /// Levels staged in each of the bar's zones: green, orange, and red with the warning.
    private enum StagedLevel {
        case speaking, murmuring, tooQuiet

        var reading: InputLevelReading {
            switch self {
            case .speaking: return InputLevelReading(levelDBFS: -24, peakDBFS: -19, verdict: .normal)
            case .murmuring: return InputLevelReading(levelDBFS: -44, peakDBFS: -39, verdict: .normal)
            case .tooQuiet: return InputLevelReading(levelDBFS: -57, peakDBFS: -53, verdict: .tooQuiet)
            }
        }
    }

    /// The built-in microphone's own volume as found on the Mac that prompted the slider, or one
    /// macOS keeps to itself, as on many USB microphones.
    private enum StagedVolume {
        case settable, fixed
    }

    /// The Home microphone popover, drawn as a card over Home: an off-screen window cannot show a
    /// real popover. Levels and volumes are staged, so no microphone is opened or changed.
    /// The panel behind a failed cleanup's warning, drawn over Home where the popover opens.
    private static func cleanupAlert() -> AnyView {
        AppPreferences.shared.aiPostProcessingEnabled = true
        let recording = Recording(id: UUID(), timestamp: Date(), fileName: "staged-cleanup.wav",
                                  transcription: "Add a search field and a button to clear the input in the history view.",
                                  duration: 6, status: .completed, progress: 1,
                                  cleanupModel: "Qwen2.5 1.5B Instruct (Q4_K_M)",
                                  cleanupError: "Reply cut off before the end")
        let card = FeedRowCleanupAlertPanel(recording: recording, model: recording.cleanupModel ?? "",
                                            reason: recording.cleanupError ?? "", onCleanup: { _ in }, onClose: {})
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(STheme.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
            .environment(\.appTextScale, AppPreferences.shared.textScale)
        return AnyView(AppShellView(page: .home).overlay(alignment: .topLeading) {
            card.padding(.top, 330).padding(.leading, 360)
        })
    }

    private static func microphonePicker(_ level: StagedLevel, volume: StagedVolume = .settable) -> AnyView {
        seedMicrophones(level, volume: volume)
        let card = MicrophonePickerList(microphoneService: MicrophoneService.shared)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(STheme.cardBg))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(STheme.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
            // A real popover inherits the window's text size; this card sits outside the shell.
            .environment(\.appTextScale, AppPreferences.shared.textScale)
        return AnyView(AppShellView(page: .home).overlay(alignment: .topTrailing) {
            card.padding(.top, 150).padding(.trailing, 60)
        })
    }

    private static func microphoneSettings(_ level: StagedLevel, volume: StagedVolume = .settable,
                                           scrolledTo row: String = "Microphone") -> AnyView {
        seedMicrophones(level, volume: volume)
        return scrolled(.dictation, to: row)
    }

    /// Two made-up microphones, set directly so nothing is saved to preferences.
    private static func seedMicrophones(_ level: StagedLevel, volume: StagedVolume) {
        let builtIn = MicrophoneService.AudioDevice(id: "probe-built-in", name: "MacBook Pro Microphone",
                                                    manufacturer: "Apple Inc.", isBuiltIn: true)
        let usb = MicrophoneService.AudioDevice(id: "probe-usb", name: "Shure MV7",
                                                manufacturer: "Shure", isBuiltIn: false)
        let service = MicrophoneService.shared
        service.availableMicrophones = [builtIn, usb]
        service.selectedMicrophone = builtIn
        service.currentMicrophone = builtIn
        InputLevelMonitor.shared.stage(level.reading)
        switch volume {
        case .settable: InputVolumeModel.shared.stage(volume: 0.38, isSettable: true)
        case .fixed: InputVolumeModel.shared.stage(volume: nil, isSettable: false)
        }
    }

    /// The Settings window's content on `rubric`, rendered directly: no window is opened.
    /// Settings › Assistants with the Codex plugin state staged and no agent answered, unless asked.
    private static func assistantsSettings(codex: CodexPlugin.Status, claudeOn: Bool = false) -> AnyView {
        AssistantsSettingsModel.snapshotCodexStatus = codex
        AppPreferences.shared.setAgentKind(.claudeCode, enabled: claudeOn)
        return settingsWindow(.assistants)
    }

    private static func settingsWindow(_ rubric: SettingsRubric) -> AnyView {
        AppNavigation.shared.settingsRubric = rubric
        return AnyView(SettingsWindowView(viewModel: SettingsViewModel()))
    }

    /// A rubric with Advanced on, scrolled to one of its rows, for the parts below the fold.
    private static func scrolled(_ rubric: SettingsRubric, to row: String) -> AnyView {
        AdvancedRubrics.shared.set(rubric.rawValue, true)
        let view = settingsWindow(rubric)
        AppNavigation.shared.settingsFocusRow = row
        return view
    }

    /// Home with the Feedback card open on a staged draft. Its sender fails without a request
    /// ever being made: the endpoint notifies the owner, and a snapshot is never meant to.
    private static func feedbackCard(stagedBug: Bool = false, message: String? = nil,
                                     status: FeedbackFormModel.Status = .editing,
                                     asked: Bool = false, audio: StagedAudio? = nil) -> AnyView {
        // The picker's list is the staged one too: the view's own refresh would read the probe's store.
        let choices = audio == nil ? [] : stagedAudioChoices()
        let model = FeedbackFormModel(sender: FeedbackSender(transport: { _ in throw URLError(.cancelled) }),
                                      recentDictations: { choices }, onSent: {})
        if let message {
            model.kind = .bug
            model.message = message
        }
        if stagedBug {
            model.kind = .bug
            model.message = "The bubble stays on screen after I stop dictating in Mail. It goes away once I click elsewhere."
            model.email = "camille@example.com"
        }
        model.stageStatus(status)
        if let audio {
            model.stageAudio(audio == .attached ? choices[0] : nil, choices: choices, picking: audio == .picking)
        }
        if asked {
            AppNavigation.shared.askForFeedback()
        } else {
            AppNavigation.shared.openFeedback()
        }
        return AnyView(AppShellView(page: .home, feedback: model))
    }

    enum StagedAudio { case attached, picking }

    /// Made-up dictations with the sizes the picker tells apart: fine, fine, gone, over the limit.
    private static func stagedAudioChoices() -> [DictationAudioChoice] {
        let samples: [(String, TimeInterval, Int?)] = [
            ("The bubble stays on screen after I stop dictating in Mail and I have to click elsewhere", 32, 1_024_000),
            ("Add a search field and a button to clear the input in the history view.", 6, 192_000),
            ("An idea for this weekend: turn my reading notes into index cards.", 9, nil),
            ("Let me walk you through the whole planning document from the beginning", 520, 31_400_000),
        ]
        return samples.enumerated().map { index, sample in
            let recording = Recording(id: UUID(), timestamp: Date().addingTimeInterval(Double(-index) * 3_600 - 600),
                                      fileName: "staged-\(index).wav", transcription: sample.0,
                                      duration: sample.1, status: .completed, progress: 1)
            return DictationAudioChoice(recording: recording, fileSize: sample.2)
        }
    }

    static func run(outputDir: String, names: [String]) -> Never {
        guard DefaultsStore.isRunningTests else {
            FileHandle.standardError.write(Data("ui-snapshot: set XCTestConfigurationFilePath=/dev/null so it runs isolated\n".utf8))
            exit(2)
        }
        let dir = URL(fileURLWithPath: (outputDir as NSString).expandingTildeInPath)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSApplication.shared.setActivationPolicy(.prohibited)
        AppPreferences.shared.hasCompletedOnboarding = true
        // OSW_SNAPSHOT_DEMO=1: a ready app on Parakeet v3, for the README's screenshots.
        if ProcessInfo.processInfo.environment["OSW_SNAPSHOT_DEMO"] != nil {
            PermissionsManager.snapshotGrantsAll = true
            AppPreferences.shared.selectedEngine = "fluidaudio"
            AppPreferences.shared.fluidAudioModelVersion = "v3"
            var triggers = RecordingTriggerSet.load(from: AppPreferences.shared.recordingTriggers)
            triggers.triggers = [.modifier(.rightOption)]
            AppPreferences.shared.recordingTriggers = triggers.json
            ModelSelectionStore.shared.refresh()
        }
        seedRecordings()

        var all = screens.merging(onboardingScreens) { current, _ in current }
            .merging(reportScreens) { current, _ in current }
            .merging(regenerateScreens) { current, _ in current }
        for rubric in SettingsRubric.allCases {
            all["settings-\(rubric.rawValue)"] = {
                AdvancedRubrics.shared.set(rubric.rawValue, false)
                return settingsWindow(rubric)
            }
            all["settings-\(rubric.rawValue)-advanced"] = {
                AdvancedRubrics.shared.set(rubric.rawValue, true)
                return settingsWindow(rubric)
            }
        }
        let wanted = names.isEmpty ? all.keys.sorted() : names
        let environment = ProcessInfo.processInfo.environment
        func size(_ name: String) -> CGSize {
            // The settings are their own window, with their own default size.
            let fallback = name.hasPrefix("settings-") ? SettingsWindowController.defaultSize
                : name == "recent-picker" ? CGSize(width: RecentPickerView.width + 2 * RecentPickerView.shadowRoom, height: 330)
                : CGSize(width: 1080, height: 760)
            return CGSize(width: Double(environment["OSW_SNAPSHOT_WIDTH"] ?? "") ?? fallback.width,
                          height: Double(environment["OSW_SNAPSHOT_HEIGHT"] ?? "") ?? fallback.height)
        }
        for name in wanted {
            guard let make = all[name] else {
                print("ui-snapshot: unknown screen \(name)")
                continue
            }
            for dark in [false, true] {
                AppNavigation.shared.helpOpen = false
                AppNavigation.shared.feedbackOpen = false
                resetReportStaging()
                // A large-text screen would otherwise leave every later screen of the run large.
                AppPreferences.shared.textScale = TextScale.default
                let view = make()
                let file = dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                render(view, size: size(name), dark: dark, to: file)
                print("ui-snapshot: \(file.path)")
            }
        }
        exit(0)
    }

    private static func render(_ view: AnyView, size: CGSize, dark: Bool, to url: URL) {
        let locale = Locale(identifier: ProcessInfo.processInfo.environment["OSW_SNAPSHOT_LOCALE"] ?? "en")
        let host = NSHostingView(rootView: view
            .environment(\.appTextScale, TextScale.default)
            .environment(\.locale, locale))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        }
        // OSW_SNAPSHOT_SCALE=2 draws at Retina density, whatever screen this runs on.
        let scale = Double(ProcessInfo.processInfo.environment["OSW_SNAPSHOT_SCALE"] ?? "") ?? 0
        let rep: NSBitmapImageRep
        if scale > 0, let custom = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
            custom.size = size
            rep = custom
        } else {
            guard let cached = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            rep = cached
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.close()
    }

    /// The "Pick a recent dictation" panel over the seeded recordings, the second row highlighted.
    private static func recentPicker() -> AnyView {
        var recordings: [Recording]?
        Task { recordings = (try? await RecordingStore.shared.fetchRecordings(limit: RecentPicker.scanDepth, offset: 0)) ?? [] }
        while recordings == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let model = RecentPickerModel(rows: RecentPicker.rows(from: recordings ?? []))
        model.highlighted = 1
        return AnyView(RecentPickerView(model: model, onPick: { _ in }))
    }

    /// A few made-up dictations so Home has something to show.
    private static func seedRecordings() {
        let now = Date()
        let samples: [(TimeInterval, String, String?, String?, RecordingStatus, String?)] = [
            (-60 * 18, "I'll send you the mockups tomorrow morning. Thanks for the feedback, shall we meet on Thursday?", "Mail", "Parakeet v3", .completed, nil),
            (-60 * 29, "Add a search field and a button to clear the input in the history view.", "Claude Code", "Parakeet v3", .completed, nil),
            (-60 * 62, "product-meeting-0910.m4a", nil, "Whisper large-v3-turbo", .completed, "/tmp/product-meeting-0910.m4a"),
            (-60 * 90, "Failed to transcribe: the audio file is empty", nil, "Parakeet v3", .failed, nil),
            (-86_400 - 3_600, "An idea for this weekend: turn my reading notes into index cards.", "Notes", "Parakeet v3", .completed, nil),
        ]
        // What the engine wrote before the cleanup, for the first one: the history offers it back.
        let originals = [0: "i'll send you the mock ups tomorrow morning thanks for the feedback shall we meet on thursday"]
        // The first was cleaned up; the second hit a refused key and kept the engine's text.
        let cleanups: [Int: (String, String?)] = [0: ("google/gemini-2.5-flash-lite", nil),
                                                   1: ("google/gemini-2.5-flash-lite", "401 Invalid API key")]
        try? FileManager.default.createDirectory(at: Recording.recordingsDirectory, withIntermediateDirectories: true)
        for (index, (offset, text, app, model, status, source)) in samples.enumerated() {
            let recording = Recording(id: UUID(), timestamp: now.addingTimeInterval(offset),
                                      fileName: "\(Int(now.timeIntervalSince1970 + offset)).wav",
                                      transcription: text, duration: 6, status: status, progress: 1,
                                      sourceFileURL: source, sourceAppName: app, modelUsed: model,
                                      rawTranscription: originals[index] ?? (source == nil ? text : nil),
                                      cleanupModel: cleanups[index]?.0, cleanupError: cleanups[index]?.1)
            if index < 3 {
                // Real files, so the weight shown on Home and in Privacy is the folder's.
                try? Data(count: 4_200_000).write(to: recording.url)
            }
            RecordingStore.shared.addRecording(recording)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        // The off-screen window never runs the views' .task, so count the folder here, once the
        // inserts above have landed (each one adds its file to a count that already exists).
        Task { await RecordingsDiskUsage.shared.refresh() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    }
}
#endif
