//
//  OpenSuperWhisperApp.swift
//  OpenSuperWhisper
//
//  Created by user on 05.02.2025.
//

import AVFoundation
import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import OpenSuperWhisperCore

@main
enum AppMain {
    static func main() {
        AppCore.install()
        // `OpenSuperWhisper transcribe <file>` runs headless and never launches the GUI (#150).
        let args = CommandLine.arguments
        if CLI.shouldHandle(args) {
            CLI.run(args)
        }
        OpenSuperWhisperApp.main()
    }
}

struct OpenSuperWhisperApp: App {
    @StateObject private var appState = AppState()
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    /// Same key as `AppPreferences.textScale`, read through @AppStorage so the window redraws
    /// when the slider moves. Reading the preference directly would not: that is what made the
    /// slider appear to do nothing in 0.10.1 (#82).
    @AppStorage("textScale", store: DefaultsStore.current) private var textScale: Double = TextScale.default

    var body: some Scene {
        WindowGroup {
            Group {
                if !appState.hasCompletedOnboarding {
                    // The window opens at the Settings size and keeps it once onboarding is
                    // done, so onboarding fills it rather than sitting in a 450 pt column.
                    OnboardingView()
                        .frame(minWidth: 450, maxWidth: .infinity, minHeight: 400, maxHeight: .infinity)
                } else {
                    // Built again on every text size step: the plain init keeps the page and
                    // the open card where they are (#207).
                    AppShellView()
                }
            }
            .environmentObject(appState)
            // The main window never had this, so its history list ignored the text size
            // setting entirely while Settings obeyed it. Read through @AppStorage rather than
            // from AppPreferences: preferences aren't observed, and a value read once at window
            // construction is what made the slider look dead before (#82).
            .environment(\.appTextScale, textScale)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            // ⌘Q must not end dictation: the menu bar item and the global shortcut are the app,
            // the windows are only its interface (#254). Nothing here calls terminate, so the
            // quits that matter (menu bar "Quit", Dock, Sparkle's relaunch, logout and shutdown,
            // `osascript`) reach AppKit untouched and need no applicationShouldTerminate veto
            // that could stall a logout.
            CommandGroup(replacing: .appTermination) {
                Button("Quit to Menu Bar") {
                    AppDelegate.shared?.closeInterfaceWindows()
                }
                .keyboardShortcut("q", modifiers: .command)
                Button("Quit OpenSuperWhisper") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: [.command, .option])
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings...") {
                    AppNavigation.shared.showSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
        .handlesExternalEvents(matching: Set(arrayLiteral: "openMainWindow"))
    }

    init() {
        MainThreadWatchdog.shared.start()
        _ = ShortcutManager.shared
        _ = MicrophoneService.shared
    }
}

extension OpenSuperWhisperApp {
    static func startTranscriptionQueue() {
        // A test host must not transcribe or delete pending recordings on its own.
        guard !DefaultsStore.isRunningTests else { return }
        Task { @MainActor in
            TranscriptionQueue.shared.startProcessingQueue()
        }
    }

    static func startRetentionScheduler() {
        // A test host must not delete recordings behind the tests' backs.
        guard !DefaultsStore.isRunningTests else { return }
        Task { @MainActor in
            RecordingStore.shared.startRetentionScheduler()
        }
    }

    static func startICloudSettingsBackup() {
        // A test host must not write into the user's iCloud Drive.
        guard !DefaultsStore.isRunningTests else { return }
        Task { @MainActor in
            ICloudSettingsBackup.shared.start()
        }
    }

    /// Looks in `unfinished/` for takes an earlier run left behind, before the first dictation.
    static func startUnfinishedRecovery() {
        // A test host has its own storage root and its own recordings to look after.
        guard !DefaultsStore.isRunningTests else { return }
        Task { @MainActor in
            UnfinishedDictations.shared.start()
        }
    }

    static func preloadCleanupModel() {
        guard !DefaultsStore.isRunningTests else { return }
        let preferences = AppPreferences.shared
        if BuiltInLlamaBackend.shouldKeepModelLoaded(
            unloadBuiltInModelWhenIdle: preferences.unloadBuiltInModelWhenIdle,
            aiBackend: preferences.aiBackend,
            aiPostProcessingEnabled: preferences.aiPostProcessingEnabled,
            appContextFormattingEnabled: preferences.appContextFormattingEnabled,
            modelFileName: preferences.builtInModelFileName,
            selectedModelFileName: preferences.builtInModelFileName,
            modelDownloaded: LLMModelManager.shared.isModelDownloaded(name: preferences.builtInModelFileName)) {
            BuiltInLlamaBackend.shared.preload()
        }
    }
}

class AppState: ObservableObject {
    @Published var hasCompletedOnboarding: Bool {
        didSet {
            AppPreferences.shared.hasCompletedOnboarding = hasCompletedOnboarding
        }
    }

    init() {
        var onboarding = AppPreferences.shared.hasCompletedOnboarding
        #if DEBUG
        if let force = DevConfig.shared.forceShowOnboarding {
            onboarding = !force
        }
        #endif
        self.hasCompletedOnboarding = onboarding
    }
}

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, ObservableObject {
    /// The instance SwiftUI created for `@NSApplicationDelegateAdaptor`. `NSApp.delegate` is
    /// SwiftUI's own object, which forwards to this one, so `NSApp.delegate as? AppDelegate` is
    /// always nil: ⌘Q "Quit to Menu Bar" did nothing through it (#254).
    private(set) static weak var shared: AppDelegate?

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    private var statusItem: NSStatusItem?
    /// The app's own window, looked up rather than remembered: SwiftUI creates it after
    /// `applicationDidFinishLaunching` has run, and owns it from then on.
    /// The one on screen first: SwiftUI keeps hidden titled copies around, and the first titled
    /// window in the list can be one of those.
    private var mainWindow: NSWindow? {
        let settings = MainActor.assumeIsolated { SettingsWindowController.shared.window }
        let dashboards = NSApplication.shared.windows.filter { $0.styleMask.contains(.titled) && $0 !== settings }
        return dashboards.first(where: \.isVisible) ?? dashboards.first
    }
    private var languageSubmenu: NSMenu?
    private var modelSubmenu: NSMenu?
    private var recentSubmenu: NSMenu?
    private var styleSubmenu: NSMenu?

    /// Rows for the "Recent" submenu, kept current by `recordingsDidUpdateNotification` and by
    /// the end of a rerun (`recordingProgressDidUpdateNotification`) rather than fetched when the
    /// menu opens: reading the store is async, and `menuNeedsUpdate` is
    /// not, so an open menu can't wait for it.
    private var recentTranscripts: [Recording] = []
    private var microphoneService = MicrophoneService.shared
    private var microphoneObserver: AnyCancellable?
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Before the move offer below, whose modal alert handles events of its own and would
        // replace the launch's Apple event this is read from.
        let launchedAtLogin = LaunchAtLoginManager.wasLaunchedAtLogin
        // First, so nothing else appears or starts while the app is about to be replaced by its copy.
        if MainActor.assumeIsolated({ MoveToApplications.offerIfNeeded() }) { return }

        setupStatusBarItem()
        AppearanceController.shared.apply()

        // Start in the menu bar only when requested, and only when macOS opened the app at login.
        // Someone who opens it by hand gets the window: hidden, that launch looked like it did
        // nothing, and the second try only brought up a window that was already there (#323).
        // Never during onboarding either: the user needs the window to finish setup.
        //
        // The orderOut looks redundant next to the policy change and is not. Whether the window
        // exists yet depends on the macOS version, which is the same disagreement that produced
        // this bug. On 27 SwiftUI has already created it and this is what keeps it off the screen;
        // measured by removing it, the app launches with its window up. Where it has not been
        // created yet the lookup is nil and this does nothing, which is what the old code did
        // there anyway, so it cannot be a regression on either.
        let onboarded = AppPreferences.shared.hasCompletedOnboarding
        let startsHidden = AppPreferences.shared.startHidden && onboarded && launchedAtLogin
        if startsHidden {
            NSApplication.shared.setActivationPolicy(.accessory)
            mainWindow?.orderOut(nil)
        }
        MainActor.assumeIsolated {
            FeedbackPromptScheduler.shared.recordLaunch(onboarded: onboarded)
            CrashReporter.shared.start()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose),
            name: NSWindow.willCloseNotification,
            object: nil)

        OpenSuperWhisperApp.startTranscriptionQueue()
        OpenSuperWhisperApp.startRetentionScheduler()
        OpenSuperWhisperApp.startICloudSettingsBackup()
        OpenSuperWhisperApp.startUnfinishedRecovery()
        OpenSuperWhisperApp.preloadCleanupModel()
        AgentBridge.registerRunningApp()
        AgentInbox.shared.start()
        observeMicrophoneChanges()

        // The Apple Speech locale lists are async-only; refresh the sync caches the
        // model catalog and language picker read (menu must never trigger a download).
        // Not in a test host: the write lands seconds later, in the middle of whichever test is
        // running, and a test that counts the keys it writes sees one it never wrote.
#if canImport(FoundationModels)
        if #available(macOS 26.0, *), !DefaultsStore.isRunningTests {
            Task.detached(priority: .utility) { await AppleSpeechSupport.refreshCaches() }
        }
#endif
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        guard isAudioFile(url) else {
            return false
        }

        queueAudioURLs([url])
        return true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let audioURLs = filenames
            .map { URL(fileURLWithPath: $0) }
            .filter { isAudioFile($0) }

        sender.reply(toOpenOrPrint: audioURLs.isEmpty ? .failure : .success)
        queueAudioURLs(audioURLs)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let audioURLs = urls.filter { isAudioFile($0) }
        queueAudioURLs(audioURLs)
    }

    private func queueAudioURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }

        Task { @MainActor in
            showMainWindow()

            for url in urls {
                await TranscriptionQueue.shared.addFileToQueue(url: url)
            }
        }
    }

    private func isAudioFile(_ url: URL) -> Bool {
        let contentType = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension)
        return FileDropHandler.acceptedTypes.contains { contentType?.conforms(to: $0) ?? false }
    }
    
    private func observeMicrophoneChanges() {
        microphoneObserver = microphoneService.$availableMicrophones
            .sink { [weak self] _ in
                self?.updateStatusBarMenu()
            }
    }
    
    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        
        if let button = statusItem?.button {
            if let iconImage = NSImage(named: "tray_icon") {
                iconImage.size = NSSize(width: 48, height: 48)
                iconImage.isTemplate = true
                button.image = iconImage
            } else {
                button.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "OpenSuperWhisper")
            }
            
            button.action = #selector(statusBarButtonClicked(_:))
            button.target = self
        }
        
        updateStatusBarMenu()
        applyMenuBarIconVisibility()

        // Registered here rather than in updateStatusBarMenu: that runs again on every language
        // or model change, so observers added there piled up one per rebuild.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(languagePreferenceChanged),
            name: .appPreferencesLanguageChanged,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applyMenuBarIconVisibility),
            name: .menuBarIconVisibilityChanged,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refreshRecentTranscripts),
            name: RecordingStore.recordingsDidUpdateNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(recordingProgressChanged(_:)),
            name: RecordingStore.recordingProgressDidUpdateNotification,
            object: nil)
        refreshRecentTranscripts()
    }

    private func updateStatusBarMenu() {
        let menu = NSMenu()

        // Named after what it does: as "Transcriptions" people did not see it as the way back to
        // the window and looked for one in Settings. "Settings…" below opens the Settings window.
        let openItem = NSMenuItem(title: NSLocalizedString("Open OpenSuperWhisper", comment: ""),
                                  action: #selector(openMainWindowFromMenu), keyEquivalent: "o")
        openItem.target = self   // without a target macOS disables the item
        menu.addItem(openItem)

        let transcriptionLanguageItem = NSMenuItem(title: NSLocalizedString("Language", comment: ""), action: nil, keyEquivalent: "")
        languageSubmenu = NSMenu()
        
        // Add language options — only those the active engine/model can transcribe (#155).
        let menuLanguages = EngineCapabilities.supportedLanguages(
            engine: AppPreferences.shared.selectedEngine,
            fluidAudioModelVersion: AppPreferences.shared.fluidAudioModelVersion)
        for languageCode in menuLanguages {
            let languageName = LanguageUtil.languageNames[languageCode] ?? languageCode
            let languageItem = NSMenuItem(title: languageName, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            languageItem.target = self
            languageItem.representedObject = languageCode
            languageItem.state = (AppPreferences.shared.whisperLanguage == languageCode) ? .on : .off
            languageSubmenu?.addItem(languageItem)
        }
        
        languageSubmenu?.addItem(NSMenuItem.separator())
        let fromLayout = NSMenuItem(title: NSLocalizedString(KeyboardLanguage.displayName, comment: ""),
                                    action: #selector(selectLanguage(_:)), keyEquivalent: "")
        fromLayout.target = self
        fromLayout.representedObject = KeyboardLanguage.selectionCode
        fromLayout.state = (AppPreferences.shared.whisperLanguage == KeyboardLanguage.selectionCode) ? .on : .off
        languageSubmenu?.addItem(fromLayout)

        transcriptionLanguageItem.submenu = languageSubmenu
        menu.addItem(transcriptionLanguageItem)

        // Translation needs a Whisper-class model or a remote server; Parakeet/SenseVoice only
        // transcribe in the source language (#124). Off those, gray the item out and say why
        // instead of silently ignoring it.
        let engine = AppPreferences.shared.selectedEngine
        let translateSupported = EngineCapabilities.supportsTranslation(
            engine: engine, modelPath: AppPreferences.shared.selectedWhisperModelPath)
        let turboBlocks = engine == "whisper" && !translateSupported
        let translateItem = NSMenuItem(
            title: translateSupported
                ? NSLocalizedString("Translate to English", comment: "")
                : turboBlocks
                    ? NSLocalizedString("Translate to English (not with turbo models)", comment: "")
                    : NSLocalizedString("Translate to English (Whisper only)", comment: ""),
            action: translateSupported ? #selector(toggleTranslateToEnglish) : nil,
            keyEquivalent: "")
        translateItem.target = self
        translateItem.state = (translateSupported && AppPreferences.shared.translateToEnglish) ? .on : .off
        menu.addItem(translateItem)

        // Model picker — quick cross-engine switch. Its items are (re)built each time
        // the submenu opens (menuNeedsUpdate) so newly-downloaded or newly-fetched
        // remote models show up without relaunching. (F2)
        let modelMenuItem = NSMenuItem(title: NSLocalizedString("Model", comment: ""), action: nil, keyEquivalent: "")
        let modelMenu = NSMenu()
        modelMenu.delegate = self
        modelSubmenu = modelMenu
        populateModelSubmenu()
        modelMenuItem.submenu = modelMenu
        menu.addItem(modelMenuItem)

        // The writing style AI cleanup uses by default, switchable without opening the window
        // (#160). Rebuilt on open, so a style written meanwhile appears.
        let styleMenuItem = NSMenuItem(title: NSLocalizedString("Style", comment: ""), action: nil, keyEquivalent: "")
        let styleMenu = NSMenu()
        styleMenu.delegate = self
        styleSubmenu = styleMenu
        populateStyleSubmenu()
        styleMenuItem.submenu = styleMenu
        menu.addItem(styleMenuItem)

        menu.addItem(NSMenuItem.separator())

        // Reaching an earlier dictation otherwise means opening the main window and copying out
        // of the history list. Rebuilt on open like the model submenu, from a cache the store's
        // change notification keeps current.
        let recentItem = NSMenuItem(title: NSLocalizedString("Recent", comment: ""), action: nil, keyEquivalent: "")
        let recentMenu = NSMenu()
        recentMenu.delegate = self
        recentSubmenu = recentMenu
        populateRecentSubmenu()
        recentItem.submenu = recentMenu
        menu.addItem(recentItem)

        let microphoneMenu = NSMenuItem(title: NSLocalizedString("Microphone", comment: ""), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        
        let microphones = microphoneService.availableMicrophones
        let pinnedID = microphoneService.selectedMicrophone?.id
        
        let automaticItem = NSMenuItem(
            title: NSLocalizedString("System Default", comment: ""),
            action: #selector(selectSystemDefaultMicrophone),
            keyEquivalent: ""
        )
        automaticItem.target = self
        automaticItem.state = MicrophoneSelection.isChecked(deviceID: nil, pinnedID: pinnedID) ? .on : .off
        submenu.addItem(automaticItem)
        submenu.addItem(NSMenuItem.separator())
        
        if microphones.isEmpty {
            let noDeviceItem = NSMenuItem(title: NSLocalizedString("No microphones available", comment: ""), action: nil, keyEquivalent: "")
            noDeviceItem.isEnabled = false
            submenu.addItem(noDeviceItem)
        } else {
            let builtInMicrophones = microphones.filter { $0.isBuiltIn }
            let externalMicrophones = microphones.filter { !$0.isBuiltIn }
            
            for microphone in builtInMicrophones {
                submenu.addItem(microphoneItem(microphone, pinnedID: pinnedID))
            }
            
            if !builtInMicrophones.isEmpty && !externalMicrophones.isEmpty {
                submenu.addItem(NSMenuItem.separator())
            }
            
            for microphone in externalMicrophones {
                submenu.addItem(microphoneItem(microphone, pinnedID: pinnedID))
            }
        }
        
        microphoneMenu.submenu = submenu
        menu.addItem(microphoneMenu)
        
        menu.addItem(NSMenuItem.separator())

        // No "," keyEquivalent: it makes macOS treat this as the standard Settings
        // command and auto-adds a gear icon, which the other plain items don't have.
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: "")
        settingsItem.target = self
        settingsItem.image = nil
        menu.addItem(settingsItem)

        let updateItem = NSMenuItem(title: NSLocalizedString("Check for Updates…", comment: ""), action: #selector(checkForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: NSLocalizedString("Quit", comment: ""), action: #selector(quitApp), keyEquivalent: "q"))

        statusItem?.menu = menu
    }

    @objc private func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            SparkleUpdater.shared.checkForUpdates()
        }
    }

    @objc private func toggleTranslateToEnglish() {
        MainActor.assumeIsolated { TranslateStore.shared.toggle() }
        updateStatusBarMenu()
    }
    
    private func microphoneItem(_ microphone: MicrophoneService.AudioDevice, pinnedID: String?) -> NSMenuItem {
        let item = NSMenuItem(
            title: microphone.displayName,
            action: #selector(selectMicrophone(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = microphone
        item.state = MicrophoneSelection.isChecked(deviceID: microphone.id, pinnedID: pinnedID) ? .on : .off
        return item
    }

    @objc private func selectSystemDefaultMicrophone() {
        microphoneService.resetToDefault()
        updateStatusBarMenu()
    }

    @objc private func selectMicrophone(_ sender: NSMenuItem) {
        guard let device = sender.representedObject as? MicrophoneService.AudioDevice else { return }
        microphoneService.selectMicrophone(device)
        updateStatusBarMenu()
    }

    // MARK: - Model picker (F2)

    // The Model submenu opening is the moment to snapshot the app the user is in,
    // so binding a model targets the right app without requiring a recording first.
    // Opening a status-bar menu doesn't steal focus, so the frontmost app is still
    // the one the cursor is in.
    func menuWillOpen(_ menu: NSMenu) {
        RecordingContext.shared.captureFrontmost(forRecording: false)
    }

    // Rebuild the Model submenu just before it opens, so it reflects the latest
    // downloaded/fetched models and the current selection.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === modelSubmenu {
            populateModelSubmenu()
        }
        if menu === recentSubmenu {
            populateRecentSubmenu()
        }
        if menu === styleSubmenu {
            populateStyleSubmenu()
        }
    }

    private func populateStyleSubmenu() {
        guard let submenu = styleSubmenu else { return }
        submenu.removeAllItems()
        let prefs = AppPreferences.shared
        for style in WritingStyle.builtIns + prefs.customWritingStyles {
            let item = NSMenuItem(title: WritingStyleText.name(style),
                                  action: #selector(selectWritingStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.id
            item.state = style.id == prefs.writingStyleID ? .on : .off
            submenu.addItem(item)
        }
        if !prefs.aiPostProcessingEnabled {
            submenu.addItem(.separator())
            let off = NSMenuItem(title: NSLocalizedString("AI cleanup is off", comment: ""), action: nil, keyEquivalent: "")
            off.isEnabled = false
            submenu.addItem(off)
        }
    }

    @objc private func selectWritingStyle(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        AppPreferences.shared.writingStyleID = id
        NotificationCenter.default.post(name: WritingStyle.didChangeNotification, object: nil)
    }

    private func populateRecentSubmenu() {
        guard let submenu = recentSubmenu else { return }
        submenu.removeAllItems()

        guard !recentTranscripts.isEmpty else {
            let empty = NSMenuItem(title: NSLocalizedString("No transcriptions yet", comment: ""),
                                   action: nil, keyEquivalent: "")
            empty.isEnabled = false
            submenu.addItem(empty)
            return
        }

        for recording in recentTranscripts {
            let item = NSMenuItem(title: RecentTranscripts.menuTitle(for: recording.transcription),
                                  action: #selector(insertRecentTranscript(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = recording.transcription
            // The truncated title loses the end of a long dictation; the tooltip keeps it, so
            // picking between two that start alike doesn't need the main window.
            item.toolTip = recording.transcription
            submenu.addItem(item)
            if let original = recording.distinctOriginal {
                submenu.addItem(originalAlternate(of: item, original: original))
            }
        }

        if let latest = recentTranscripts.first {
            submenu.addItem(.separator())
            let copy = NSMenuItem(title: NSLocalizedString("Copy to Clipboard", comment: "Recent submenu, latest dictation"),
                                  action: #selector(copyRecentTranscript(_:)), keyEquivalent: "")
            copy.target = self
            copy.representedObject = latest.transcription
            submenu.addItem(copy)
        }
    }

    /// Puts the latest dictation on the clipboard without pasting it anywhere.
    @objc private func copyRecentTranscript(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Shown in place of `item` while ⌥ is held: the same dictation as the engine wrote it,
    /// before the cleanup (#168).
    private func originalAlternate(of item: NSMenuItem, original: String) -> NSMenuItem {
        let title = String(format: NSLocalizedString("Original: %@", comment: "Recent submenu, with ⌥ held"),
                           RecentTranscripts.menuTitle(for: original))
        let alternate = NSMenuItem(title: title, action: item.action, keyEquivalent: item.keyEquivalent)
        alternate.target = self
        alternate.representedObject = original
        alternate.toolTip = original
        alternate.keyEquivalentModifierMask = [.option]
        alternate.isAlternate = true
        return alternate
    }

    @objc private func insertRecentTranscript(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        Task { @MainActor in
            await PasteLastTranscript.insert(text)
        }
    }

    /// Refreshes the cache behind the "Recent" submenu. Cheap (one indexed read) and only runs
    /// when the stored recordings actually changed.
    @objc private func refreshRecentTranscripts() {
        Task { @MainActor in
            guard let recordings = try? await RecordingStore.shared.fetchRecordings(
                limit: RecentTranscripts.scanDepth, offset: 0) else { return }

            recentTranscripts = RecentTranscripts.pick(from: recordings,
                                                       limit: RecentTranscripts.menuCount)
            populateRecentSubmenu()
        }
    }

    /// A rerun rewrites a row in place and only posts its progress: once it lands, the menu must
    /// not keep offering the old text, or an original the new text no longer goes with (#168).
    @objc private func recordingProgressChanged(_ notification: Notification) {
        guard let status = notification.userInfo?["status"] as? RecordingStatus,
              status == .completed || status == .failed else { return }
        refreshRecentTranscripts()
    }

    private func populateModelSubmenu() {
        guard let submenu = modelSubmenu else { return }
        submenu.removeAllItems()

        let active = ModelCatalog.activeOption()
        let groups: [(label: String, options: [DictationModelOption])] = [
            ("Whisper", ModelCatalog.whisperModels()),
            ("Parakeet", ModelCatalog.parakeetModels()),
            ("SenseVoice", ModelCatalog.senseVoiceModels()),
            ("Cohere", ModelCatalog.cohereModels()),
            ("tinyASR", ModelCatalog.tinyasrModels()),
            ("Remote", ModelCatalog.remoteModels()),
        ]

        var addedAnything = false
        for group in groups where !group.options.isEmpty {
            if addedAnything { submenu.addItem(NSMenuItem.separator()) }
            let header = NSMenuItem(title: group.label, action: nil, keyEquivalent: "")
            header.isEnabled = false
            submenu.addItem(header)

            for option in group.options {
                let item = NSMenuItem(
                    title: option.displayName,
                    action: #selector(selectModel(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = option
                item.indentationLevel = 1
                if let active, active.engine == option.engine, active.identifier == option.identifier {
                    item.state = .on
                }
                submenu.addItem(item)
            }
            addedAnything = true
        }

        if !addedAnything {
            let none = NSMenuItem(title: NSLocalizedString("No models available", comment: ""), action: nil, keyEquivalent: "")
            none.isEnabled = false
            submenu.addItem(none)
        }
    }

    @objc private func selectModel(_ sender: NSMenuItem) {
        guard let option = sender.representedObject as? DictationModelOption else { return }
        let context = RecordingContext.shared
        // Ask the scope only when it's meaningful: context-awareness is on, there's
        // more than one model to choose between, and we're in a recognized app
        // whose current rule differs. Otherwise just set the system default.
        if AppPreferences.shared.contextAwareModelMode.prompts,
           ModelCatalog.allAvailable().count > 1,
           let bundleID = context.bundleID, let scopeLabel = context.scopeLabel,
           AppContextModelRules.rule(for: bundleID, host: context.host) != option {
            promptForModelScope(option, bundleID: bundleID, host: context.host, scopeLabel: scopeLabel)
        } else {
            MainActor.assumeIsolated { ModelSelectionStore.shared.select(option) }
        }
        populateModelSubmenu()
    }

    /// Picking a model can mean: the system default (everywhere, except apps with
    /// their own rule), the default for the current app, just the next recording in
    /// that app, or — when the app already has a rule — forgetting it. Never
    /// overwrites a rule silently.
    private func promptForModelScope(_ option: DictationModelOption, bundleID: String, host: String?, scopeLabel: String) {
        // "scope" is the most specific bindable context: the site (host) inside a
        // browser, otherwise the app.
        let hasRule = AppContextModelRules.exactRule(for: bundleID, host: host) != nil
        let alert = NSAlert()
        alert.messageText = "Apply “\(option.displayName)”?"
        alert.informativeText = "Set it as your system default, the default for \(scopeLabel), or just for your next recording."
        alert.addButton(withTitle: "System Default")
        alert.addButton(withTitle: "Default for \(scopeLabel)")
        alert.addButton(withTitle: "Just This Time")
        if hasRule {
            alert.addButton(withTitle: "Forget \(scopeLabel)’s Default")
        }
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            // System default — change the active model everywhere (scopes with
            // their own rule still win); drop any pending one-time override.
            MainActor.assumeIsolated { ModelSelectionStore.shared.select(option) }
            RecordingContext.shared.clearOneTimeModel(for: bundleID)
        case .alertSecondButtonReturn:
            // Default for this scope (site or app) — apply now and persist.
            MainActor.assumeIsolated { ModelSelectionStore.shared.select(option) }
            AppContextModelRules.set(option, for: bundleID, host: host)
            RecordingContext.shared.clearOneTimeModel(for: bundleID)
        case .alertThirdButtonReturn:
            // Just this time — next recording uses it; the system default is left
            // untouched (the override fires at record-start).
            RecordingContext.shared.setOneTimeModel(option, for: bundleID)
        default:
            // Fourth button (only present when this scope has a rule): forget it so
            // it falls back to the app rule, then the system default.
            AppContextModelRules.remove(bundleID: bundleID, host: host)
            RecordingContext.shared.clearOneTimeModel(for: bundleID)
        }
    }
    
    /// Shows or hides the menu bar icon per "Hide menu bar icon". Hidden, the app keeps running;
    /// reopening it is the way back to the window (see `showMainWindow`).
    @objc private func applyMenuBarIconVisibility() {
        statusItem?.isVisible = !AppPreferences.shared.hideMenuBarIcon
    }

    @objc private func statusBarButtonClicked(_ sender: Any) {
        statusItem?.button?.performClick(nil)
    }
    
    @objc private func openSettings() {
        MainActor.assumeIsolated { AppNavigation.shared.showSettings() }
    }

    @objc private func openMainWindowFromMenu() {
        showMainWindow()
        NotificationCenter.default.post(name: .showTranscriptions, object: nil)
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
    
    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let languageCode = sender.representedObject as? String else { return }

        // Single mutation point — persists and notifies an open Settings window.
        MainActor.assumeIsolated { LanguageStore.shared.select(languageCode) }

        // Update menu item states
        if let submenu = sender.menu {
            for item in submenu.items {
                item.state = .off
            }
            sender.state = .on
        }
    }
    
    @objc private func languagePreferenceChanged() {
        updateLanguageMenuSelection()
    }
    
    private func updateLanguageMenuSelection() {
        guard let languageSubmenu = languageSubmenu else { return }
        
        let currentLanguage = AppPreferences.shared.whisperLanguage
        
        for item in languageSubmenu.items {
            if let languageCode = item.representedObject as? String {
                item.state = (languageCode == currentLanguage) ? .on : .off
            }
        }
    }
    
    /// ⌘Q: the dashboard and Settings go away, the app stays in the menu bar. Closing them is
    /// what `windowWillClose` already turns into the accessory policy.
    ///
    /// Every visible window with a title bar goes, not just the one `mainWindow` finds: it was a
    /// hidden copy of the dashboard, so ⌘Q closed nothing on screen. The bubble and the agent
    /// panel are panels and stay where they are.
    func closeInterfaceWindows() {
        MainActor.assumeIsolated { SettingsWindowController.shared.close() }
        for window in NSApplication.shared.windows
        where window.isVisible && window.styleMask.contains(.titled) && !(window is NSPanel) {
            window.close()
        }
    }

    func showMainWindow() {
        NSApplication.shared.setActivationPolicy(.regular)

        if let window = mainWindow {
            if !window.isVisible {
                window.makeKeyAndOrderFront(nil)
            }
            window.orderFrontRegardless()
            NSApplication.shared.activate(ignoringOtherApps: true)
        } else {
            // No window exists (the WindowGroup window was closed, or macOS didn't
            // open it at launch — seen on macOS 26/27). Re-opening the app bundle
            // triggers the reopen handler, which makes SwiftUI re-create the window.
            // (The old `openSuperWhisper://` scheme was never declared in Info.plist,
            // so that fallback silently failed — hence the menu item doing nothing.)
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
    }
}

extension AppDelegate {
    /// Keeps the Dock icon in step with what is on screen. A window delegate cannot do this:
    /// SwiftUI owns both scenes and never hands their windows over, so the callbacks that used
    /// to live here were only ever reached by the status item's window.
    @objc func windowWillClose(_ notification: Notification) {
        // The closing window is still listed, and still visible, while this fires.
        DispatchQueue.main.async {
            let onScreen = NSApplication.shared.windows.contains {
                $0.isVisible && $0.styleMask.contains(.titled)
            }
            let policy: NSApplication.ActivationPolicy = onScreen ? .regular : .accessory
            guard NSApplication.shared.activationPolicy() != policy else { return }
            NSApplication.shared.setActivationPolicy(policy)
        }
    }
}
