//
//  ContentView.swift
//  OpenSuperWhisper
//
//  Created by user on 05.02.2025.
//

import AppKit
import AVFoundation
import Combine
import KeyboardShortcuts
import SwiftUI
import OpenSuperWhisperCore

@MainActor
class ContentViewModel: ObservableObject {
    @Published var state: RecordingState = .idle
    @Published var isBlinking = false
    @Published var recorder: AudioRecorder = .shared
    @Published var transcriptionService = TranscriptionService.shared
    @Published var transcriptionQueue = TranscriptionQueue.shared
    @Published var recordingStore = RecordingStore.shared
    @Published var recordings: [Recording] = []
    @Published var isLoadingMore = false
    @Published var canLoadMore = true
    @Published var recordingDuration: TimeInterval = 0
    @Published var microphoneService = MicrophoneService.shared
    @Published var shouldClearSearch = false
    @Published var errorMessage: String?
    /// Which kind of recording the feed lists (Home's chips).
    @Published private(set) var filter: RecordingFilter = .all
    /// Failed recordings across the whole history, for the Errors chip.
    @Published private(set) var failedCount = 0

    private var currentPage = 0
    private let pageSize = 100
    private var currentSearchQuery = ""
    /// Bumped on every full reload so an in-flight load started before a reload
    /// (e.g. just before a retention prune) discards its now-stale results.
    private var loadGeneration = 0
    private var blinkTimer: Timer?
    private var recordingStartTime: Date?
    private var durationTimer: Timer?
    private var errorDismissTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    /// Local keyDown monitor for Esc-to-cancel while a main-window recording is live.
    private var escapeMonitor: Any?
    
    /// `startFailures` is the recorder's refusal feed, injectable so a test can drive one without
    /// a microphone. The default skips the value `@Published` replays on subscribe, which belongs
    /// to a previous take; an injected publisher is subscribed as-is. `takeIsLive` is read when a
    /// message lands: a refusal already past the recorder's live-take guard can still be delivered
    /// after the next take has claimed the recorder, and that take's UI is not ours to reset.
    ///
    /// `recordingStates` and `liveText` are injectable for the same reason.
    init(startFailures: AnyPublisher<String?, Never> =
            AudioRecorder.shared.$startFailureMessage.dropFirst().eraseToAnyPublisher(),
         takeIsLive: @escaping () -> Bool = { AudioRecorder.shared.currentRecordingURL != nil },
         recordingStates: AnyPublisher<Bool, Never> = AudioRecorder.shared.$isRecording.eraseToAnyPublisher(),
         liveText: HomeLiveTextStream = .shared) {
        self.liveText = liveText
        recorder.$isConnecting
            .receive(on: RunLoop.main)
            .sink { [weak self] isConnecting in
                guard let self = self else { return }
                if isConnecting && self.state != .decoding {
                    self.state = .connecting
                    self.stopBlinking()
                    self.stopDurationTimer()
                    self.recordingDuration = 0
                }
            }
            .store(in: &cancellables)
        
        recordingStates
            .receive(on: RunLoop.main)
            .sink { [weak self] isRecording in
                guard let self = self else { return }
                if isRecording {
                    self.liveTextTakeWentLive = self.ownsLiveText
                } else if self.liveTextTakeWentLive {
                    // The recorder ended the take by itself (the microphone dropped out).
                    self.stopLiveText()
                }
                if isRecording && self.state != .decoding {
                    self.state = .recording
                    self.startBlinking()
                    self.startDurationTimerIfNeeded()
                } else if !isRecording && self.state == .recording {
                    self.state = .idle
                    self.stopBlinking()
                    self.stopDurationTimer()
                    self.recordingDuration = 0
                }
            }
            .store(in: &cancellables)

        // A refused start never reaches `$isRecording`, so the optimistic `.recording` or
        // `.connecting` set by `startRecording` has to be undone here, and the reason shown: the
        // main window has no indicator bubble to carry it. The default feed skips the replayed
        // last failure, which belongs to a previous take. `takeIsLive` is re-checked at receipt:
        // a message already on its way can land after the next take claimed the recorder.
        // (#360 review)
        startFailures
            .receive(on: RunLoop.main)
            .sink { [weak self] message in
                guard let self = self, let message, !takeIsLive(),
                      self.state == .recording || self.state == .connecting else { return }
                self.removeEscapeMonitor()
                self.stopBlinking()
                self.stopDurationTimer()
                self.recordingDuration = 0
                self.state = .idle
                if self.ownsLiveText { self.stopLiveText() }
                self.showError(message)
            }
            .store(in: &cancellables)
    }
    
    func loadInitialData() {
        startFreshLoad(query: "")
    }

    /// Resets paging and starts a fresh page-0 load. Bumps the load generation so
    /// any in-flight load discards its stale results instead of overwriting the
    /// list, and clears `isLoadingMore` so the reload is never dropped by the
    /// in-flight guard.
    private func startFreshLoad(query: String) {
        refreshFailedCount()
        currentSearchQuery = query
        currentPage = 0
        canLoadMore = true
        recordings = []
        loadGeneration += 1
        isLoadingMore = false
        loadMore()
    }

    func loadMore() {
        guard !isLoadingMore && canLoadMore else { return }
        isLoadingMore = true
        
        // Capture current state for async task
        let generation = loadGeneration
        let page = currentPage
        let limit = pageSize
        let query = currentSearchQuery
        let filter = filter
        let offset = page * limit
        
        
        Task {
            let newRecordings: [Recording]
            if filter != .all {
                newRecordings = (try? await recordingStore.fetchRecordings(filter: filter, query: query, limit: limit, offset: offset)) ?? []
            } else if query.isEmpty {
                do {
                    newRecordings = try await recordingStore.fetchRecordings(limit: limit, offset: offset)
                } catch {
                    // The task is not throwing, so an uncaught error ended it silently with
                    // `isLoadingMore` still set, and paging stalled until the next fresh load.
                    // `canLoadMore` is left alone: the next scroll tries again.
                    print("Failed to load recordings: \(error)")
                    await MainActor.run {
                        if generation == self.loadGeneration { self.isLoadingMore = false }
                    }
                    return
                }
            } else {
                newRecordings = await recordingStore.searchRecordingsAsync(query: query, limit: limit, offset: offset)
            }
            
            
            await MainActor.run {
                // Discard results once a newer reload (e.g. after a retention
                // prune) has superseded this load, so stale rows never overwrite
                // the freshly reloaded list.
                guard generation == self.loadGeneration else { return }
                self.isLoadingMore = false

                if page == 0 {
                    self.recordings = newRecordings
                } else {
                    self.recordings.append(contentsOf: newRecordings)
                }
                
                if newRecordings.count < limit {
                    self.canLoadMore = false
                } else {
                    self.currentPage += 1
                }
            }
        }
    }
    
    func search(query: String) {
        startFreshLoad(query: query)
    }

    func setFilter(_ newFilter: RecordingFilter) {
        guard newFilter != filter else { return }
        filter = newFilter
        startFreshLoad(query: currentSearchQuery)
    }

    /// Reloads from the first page, keeping the search and the filter.
    func reload() {
        startFreshLoad(query: currentSearchQuery)
    }

    private func refreshFailedCount() {
        Task {
            let count = await recordingStore.countRecordings(filter: .errors)
            await MainActor.run { self.failedCount = count }
        }
    }
    
    func handleProgressUpdate(id: UUID, transcription: String?, progress: Float, status: RecordingStatus, isRegeneration: Bool?, modelUsed: String? = nil, wasFallback: Bool? = nil, rawTranscription: String? = nil) {
        if let index = recordings.firstIndex(where: { $0.id == id }) {
            if let transcription = transcription {
                recordings[index].transcription = transcription
            }
            recordings[index].progress = progress
            recordings[index].status = status
            if let isRegeneration = isRegeneration {
                recordings[index].isRegeneration = isRegeneration
            }
            if let modelUsed {
                recordings[index].modelUsed = modelUsed
            }
            if let wasFallback {
                recordings[index].wasFallback = wasFallback
            }
            if let rawTranscription {
                recordings[index].rawTranscription = rawTranscription
                recordings[index].cleanupModel = nil
                recordings[index].cleanupError = nil
            }
        }
        if status == .failed || status == .completed {
            refreshFailedCount()
        }
    }
    
    func deleteRecording(_ recording: Recording) {
        recordingStore.deleteRecording(recording)
        if let index = recordings.firstIndex(where: { $0.id == recording.id }) {
            recordings.remove(at: index)
        }
    }
    
    func deleteAllRecordings() {
        recordingStore.deleteAllRecordings()
        recordings.removeAll()
    }

    var isRecording: Bool {
        recorder.isRecording
    }

    func showError(_ message: String) {
        errorMessage = message
        errorDismissTimer?.invalidate()
        errorDismissTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.errorMessage = nil
            }
        }
    }

    func startRecording() {
        // Arm Esc-to-cancel for this main-window recording via a LOCAL key monitor: the
        // global `.escape` shortcut is unreliable while our own window is frontmost, and a
        // local monitor also needs no Input-Monitoring grant. Removed again on stop/cancel.
        installEscapeMonitor()

        // Capture where the dictation is happening (frontmost app + browser site) and
        // apply any context-aware model rule before the engine spins up. See F2.
        RecordingContext.shared.captureFrontmost()
        ContextModelSwitcher.applyForCurrentContext()

        if microphoneService.isActiveMicrophoneRequiresConnection() {
            state = .connecting
            stopBlinking()
            stopDurationTimer()
            recordingDuration = 0
        } else {
            state = .recording
            startBlinking()
            recordingStartTime = Date()
            recordingDuration = 0
            startDurationTimerIfNeeded()
        }
        
        Task.detached { [recorder] in
            recorder.startRecording()
        }
        startLiveText()
    }

    /// Bumped by every start and stop of the live text, so a start that finishes after its take
    /// ended tears its stream down.
    private var liveTextTake = 0
    private let liveText: HomeLiveTextStream
    /// Whether the live text running is this window's. The recorder is shared with the bubble,
    /// whose takes end its own stream.
    private var ownsLiveText = false
    /// Whether the recorder has reported the take that owns the live text as recording. It also
    /// publishes `false` while a take is starting, which must not end that take's live text.
    private var liveTextTakeWentLive = false

    /// Live text for a take recorded from this window, as the shortcut's takes get on the
    /// bubble: the stream runs beside the recorder and Home shows it above the record button.
    /// Preview only: the text itself still comes from the file pass on stop. Same conditions as
    /// the bubble (live text on, an engine that streams, no transcription already running).
    func startLiveText() {
        guard liveText.isAvailable() else { return }
        liveTextTake &+= 1
        let take = liveTextTake
        ownsLiveText = true
        liveTextTakeWentLive = false
        let terms = RecognitionBoost.terms(dictionary: AppPreferences.shared.dictionaryBoostTerms,
                                           snippets: AppPreferences.shared.dictationSnippetTriggers)
        Task { @MainActor in
            do {
                try await liveText.start(terms)
                // Stopped or cancelled while the stream was still starting. Not read from
                // `state`: it passes through .idle while the recorder comes up, and the stream
                // was torn down at once on every take after the first.
                if take != self.liveTextTake {
                    await liveText.cancel()
                }
            } catch {
                Diag.mark("home live text start failed: \(error)")
            }
        }
    }

    private func stopLiveText() {
        liveTextTake &+= 1
        ownsLiveText = false
        liveTextTakeWentLive = false
        Task { [liveText] in await liveText.cancel() }
    }

    /// Discard the in-progress main-window recording (Esc): throw the audio away instead
    /// of transcribing it, and return to idle. No-op unless a recording is actually live.
    func cancelRecording() {
        guard state == .recording || state == .connecting else { return }
        removeEscapeMonitor()
        recorder.cancelRecording()
        stopLiveText()
        stopBlinking()
        stopDurationTimer()
        recordingDuration = 0
        state = .idle
    }

    /// Local key monitor that cancels the recording on the configured cancel shortcut
    /// (default: plain Esc). Local — fires while our window is key, no permission needed.
    private func installEscapeMonitor() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.state == .recording || self.state == .connecting else { return event }
            guard let shortcut = KeyboardShortcuts.getShortcut(for: .escape), let key = shortcut.key,
                  Int(event.keyCode) == key.rawValue,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]) == shortcut.modifiers
            else { return event }
            self.cancelRecording()
            return nil  // swallow the key (no system beep / propagation)
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }

    func startDecoding() {
        removeEscapeMonitor()
        state = .decoding
        stopBlinking()
        stopDurationTimer()

        IndicatorWindowManager.shared.hide()
        stopLiveText()

        if let tempURL = recorder.stopRecording().url {
            Task { [weak self] in
                guard let self = self else { return }

                do {
                    print("start decoding...")
                    var settings = Settings()
                    settings.snippetTriggers = AppPreferences.shared.dictationSnippetTriggers
                    let rawText = try await transcriptionService.transcribeAudio(url: tempURL, settings: settings)
                    let spokenLanguage = settings.translateToEnglish ? "en" : settings.selectedLanguage
                    let cleanedText = AppPreferences.shared.cleanTranscription(rawText, language: spokenLanguage)
                    // Optional LLM cleanup (no-op when disabled; returns the raw text on failure).
                    // App-aware formatting keys off the app captured at record-start, not the
                    // frontmost app: recording from the main window makes OSW itself frontmost, so
                    // asking the workspace here would never match a profile.
                    let bundleID = RecordingContext.shared.bundleID
                    let host = RecordingContext.shared.host
                    let cleanup = await LLMPostProcessor.processWithOutcome(
                        cleanedText, bundleID: bundleID,
                        translating: AppPreferences.shared.translateToEnglish,
                        writesLists: RichListPaste.cleanupWritesLists(into: bundleID),
                        style: AppPreferences.shared.writingStyle(for: bundleID, host: host).instructions,
                        generalCleanup: AppPreferences.shared.cleanupEnabled(bundleID: bundleID, host: host))
                    // After the cleanup, as in the dictation pipeline, so the model cannot rewrite
                    // a snippet's text. (#167)
                    let text = AppPreferences.shared.expandSnippets(cleanup.text)

                    if AppPreferences.shared.saveTranscriptionHistory {
                        // Capture the current recording duration
                        let duration = await MainActor.run { self.recordingDuration }

                        // Create a new Recording instance
                        let timestamp = Date()
                        let recordingId = UUID()
                        let fileName = Recording.fileName(startedAt: timestamp, id: recordingId)
                        let finalURL = Recording(
                            id: recordingId,
                            timestamp: timestamp,
                            fileName: fileName,
                            transcription: text,
                            duration: duration,
                            status: .completed,
                            progress: 1.0,
                            sourceFileURL: nil
                        ).url

                        // Move the temporary recording to final location
                        try recorder.moveTemporaryRecording(from: tempURL, to: finalURL)

                        // Source context captured at record-start.
                        let ctx = RecordingContext.shared
                        let original = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

                        // Save the recording to store
                        await MainActor.run {
                            // The model that actually produced the text (the local fallback,
                            // not the configured remote model, when the server was unreachable).
                            let modelUsed = TranscriptionService.shared.lastUsedModel?.displayName
                                ?? ModelCatalog.activeOption()?.displayName
                            let wasFallback = TranscriptionService.shared.lastUsedFallback
                            let newRecording = Recording(
                                id: recordingId,
                                timestamp: timestamp,
                                fileName: fileName,
                                transcription: text,
                                duration: self.recordingDuration,
                                status: .completed,
                                progress: 1.0,
                                sourceFileURL: nil,
                                sourceAppName: ctx.appName,
                                sourceWindowTitle: ctx.windowTitle,
                                sourceURL: ctx.fullURL,
                                modelUsed: modelUsed,
                                wasFallback: wasFallback,
                                rawTranscription: original.isEmpty ? nil : original,
                                cleanupModel: cleanup.model,
                                cleanupError: cleanup.failureReason
                            )
                            self.recordingStore.addRecording(newRecording)

                            // Clear search and show the new recording
                            if !self.currentSearchQuery.isEmpty {
                                self.shouldClearSearch = true
                                self.currentSearchQuery = ""
                            }
                            self.recordings.insert(newRecording, at: 0)
                        }
                    } else {
                        // Delete the temporary recording immediately
                        try? FileManager.default.removeItem(at: tempURL)
                    }

                    print("Transcription result: \(text.count) characters")
                } catch {
                    print("Error transcribing audio: \(error)")
                    // Preserve temp recording so user can retry
                    await MainActor.run {
                        self.showError("Transcription failed")
                    }
                }

                await MainActor.run {
                    self.state = .idle
                    self.recordingDuration = 0
                }
            }
        } else {
            state = .idle
            recordingDuration = 0
        }
    }

    private func stopDurationTimer() {
        durationTimer?.invalidate()
        durationTimer = nil
        recordingStartTime = nil
    }
    
    private func startDurationTimerIfNeeded() {
        guard durationTimer == nil else { return }
        if recordingStartTime == nil {
            recordingStartTime = Date()
            recordingDuration = 0
        }
        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let startTime = Date()
            Task { @MainActor in
                if let recordingStartTime = self.recordingStartTime {
                    self.recordingDuration = startTime.timeIntervalSince(recordingStartTime)
                }
            }
        }
        RunLoop.main.add(durationTimer!, forMode: .common)
    }

    private func startBlinking() {
        blinkTimer?.invalidate()
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.isBlinking.toggle()
            }
        }
        RunLoop.main.add(blinkTimer!, forMode: .common)
    }

    private func stopBlinking() {
        blinkTimer?.invalidate()
        blinkTimer = nil
        isBlinking = false
    }
}
