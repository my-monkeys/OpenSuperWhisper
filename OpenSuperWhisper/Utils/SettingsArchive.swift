import Foundation
import OpenSuperWhisperCore

/// The settings file people export, import, and sync through a gist.
///
/// A JSON object with a format tag and the preference values, keyed by their UserDefaults name.
/// Values that UserDefaults keeps as `Data` hold JSON in practice (dictionary, snippets, rules),
/// so they are written as that JSON under `"$json"` to stay readable in a gist; anything else
/// stored as `Data` goes under `"$data"` as base64.
///
/// API keys live in the Keychain and are never part of it.
enum SettingsArchive {
    static let format = "opensuperwhisper-settings"
    static let version = 1
    static let fileName = "opensuperwhisper-settings.json"

    enum ReadError: LocalizedError {
        case notASettingsFile
        case newerVersion(Int)

        var errorDescription: String? {
            switch self {
            case .notASettingsFile:
                return String(localized: "This file is not an OpenSuperWhisper settings file.")
            case .newerVersion:
                return String(localized: "These settings come from a newer version of OpenSuperWhisper. Update the app, then try again.")
            }
        }
    }

    /// Preferences that describe this Mac or this install rather than how someone likes to
    /// dictate: devices and screen positions, file paths, caches, one-time flags. Every other key
    /// `AppPreferences` writes travels. `SettingsArchiveTests` checks both lists together cover
    /// every key, so a new preference has to be placed in one of them.
    static let localKeys: Set<String> = [
        "agentDisabledProjects",
        "agentRecentProjects",
        "cachedRemoteModels",
        "crashReportMode",
        "debugMode",
        "dictionarySuggestionsData",
        "didSeedAppContextPresets",
        "didMigrateDictionaryBoostSwitch",
        "didSeedTerminalInsertionRules",
        "feedbackPromptCampaign",
        "groqModel",
        "hasCompletedOnboarding",
        "iCloudSettingsBackupEnabled",
        "indicatorCustomAnchor",
        "lastModifierOnlyHotkey",
        "lastMouseButtonHotkey",
        "offeredAppContextPresets",
        "selectedMicrophoneData",
        "selectedWhisperModelPath",
    ]

    static let portableKeys: [String] = [
        "addSpaceAfterSentence", "agentAskOnPermission", "agentAskOnQuestion", "agentAskOnStop",
        "agentEnabledKinds", "agentWaitSeconds", "aiBackend", "aiOllamaDisableThinking", "aiOllamaEndpoint", "aiOllamaModel",
        "aiPostProcessingClosing", "aiPostProcessingEnabled", "aiPostProcessingPrompt",
        "aiPostProcessingTranslation", "aiRemoteDisableReasoning", "aiRemoteEndpoint", "aiRemoteModel",
        "aiSpokenFormattingEnabled", "appAppearance",
        "appContextFormattingEnabled", "appContextProfilesData", "appInsertionRulesData",
        "appModelRules", "autoCopyToClipboard", "autoPasteTranscription", "beamSize",
        "builtInModelFileName", "clipboardRestoreDelayMs", "cohereModel", "contextAwareModelMode",
        "customDictionaryData", "customDictionaryEnabled",
        "dictionaryRefusedWords", "escCancelWithoutConfirmation", "fillerWordsPattern",
        "fluidAudioModelVersion", "glassBubbleSize", "hideMenuBarIcon", "holdRecordingTriggers",
        "holdStartDelayMs", "holdToRecord",
        "indicatorLayout", "indicatorMeterMode", "indicatorPosition", "initialPrompt",
        "latchRecordingWithSpace", "liveTranscriptionEnabled", "matchTextAroundCaret",
        "modifierOnlyHotkey", "mouseButtonHotkey", "noSpeechThreshold", "notifyWhenNoPasteTarget",
        "pasteAgentPromptsInPieces", "pasteInsteadOfTyping", "pasteIntoOriginalField",
        "pasteListsAsRichText", "pauseMediaOnRecord", "playSoundOnRecordStart", "playSoundOnRecordStop",
        "postRecordHookCommand", "postRecordHookEnabled", "recordingTriggers", "reduceVolumeLevel",
        "reduceVolumeOnRecord", "remoteFallbackEnabled", "remoteFallbackModelData",
        "remoteServerModel", "remoteServerTimeoutEnabled", "remoteServerTimeoutSeconds",
        "remoteServerURL", "remoteUserPresets", "removeFillerWords", "retentionMaxAgeEnabled",
        "retentionMaxAgeUnit", "retentionMaxAgeValue", "retentionMaxCount",
        "retentionMaxCountEnabled", "saveTranscriptionHistory", "selectedEngine",
        "settingsAdvancedRubrics", "showCancelButtonOnIndicator", "showStopButtonOnIndicator",
        "showTimestamps", "snippetsBoostEnabled", "snippetsData", "snippetsEnabled", "startHidden",
        "stopPhrase", "stopPhraseSilenceMs", "stopPhraseSubmits", "submitModifierChord",
        "submitModifierOnlyHotkey", "submitMouseButtonHotkey", "submitOnVoiceCommand",
        "suggestDictionaryWords", "suppressBlankAudio", "temperature", "textScale",
        "translateToEnglish", "typingPaceMilliseconds", "uiTheme", "unloadBuiltInModelWhenIdle",
        "unloadWhisperModelWhenIdle", "useAsianAutocorrect", "useBeamSearch",
        "useSurroundingTextAsContext", "whisperLanguage", "writingStyleID", "customWritingStylesData",
        "appWritingStyles", "perAppDisabledBundleIDs", "appCleanupOverrides",
    ]

    /// The portable preferences set in `defaults`, as the file's bytes. Keys left at their
    /// default are absent, so importing the file leaves them alone on the other Mac.
    static func export(from defaults: UserDefaults, appVersion: String, host: String? = nil, now: Date = Date()) throws -> Data {
        var settings: [String: Any] = [:]
        for key in portableKeys {
            guard let value = defaults.object(forKey: key) else { continue }
            settings[key] = jsonValue(value)
        }
        var file: [String: Any] = [
            "format": format,
            "version": version,
            "app": appVersion,
            "exportedAt": ISO8601DateFormatter().string(from: now),
            "settings": settings,
        ]
        if let host { file["host"] = host }
        return try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys])
    }

    /// The preference values in a settings file, ready for `apply`. Keys this version does not
    /// carry, local ones included, are dropped.
    static func read(_ data: Data) throws -> [String: Any] {
        guard let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              file["format"] as? String == format,
              let fileVersion = file["version"] as? Int,
              let settings = file["settings"] as? [String: Any]
        else { throw ReadError.notASettingsFile }
        guard fileVersion <= version else { throw ReadError.newerVersion(fileVersion) }
        let portable = Set(portableKeys)
        var values: [String: Any] = [:]
        for (key, value) in settings where portable.contains(key) {
            if let stored = storedValue(value) { values[key] = stored }
        }
        if boostedBehindOneSwitch(file: file, settings: settings),
           let data = values["customDictionaryData"] as? Data,
           let entries = try? JSONDecoder().decode([CustomDictionaryEntry].self, from: data) {
            values["customDictionaryData"] = try? JSONEncoder().encode(entries.withBoostOnNewWordsOnly())
        }
        return values
    }

    /// Whether the file comes from a version where one global switch, off in this file, kept every
    /// dictionary entry from steering recognition. That switch is not imported, so without this
    /// the entries' own switches, on by default back then, would all take effect at once.
    private static func boostedBehindOneSwitch(file: [String: Any], settings: [String: Any]) -> Bool {
        guard let app = file["app"] as? String,
              app.compare("0.15.6", options: .numeric) == .orderedAscending else { return false }
        return settings["customDictionaryBoostEnabled"] as? Bool != true
    }

    /// Who wrote a settings file and when, for the places that show it before importing.
    struct Origin: Equatable {
        let exportedAt: Date?
        let host: String?
        let app: String?
    }

    static func origin(of data: Data) -> Origin? {
        guard let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              file["format"] as? String == format
        else { return nil }
        return Origin(exportedAt: (file["exportedAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) },
                      host: file["host"] as? String,
                      app: file["app"] as? String)
    }

    static func apply(_ values: [String: Any], to defaults: UserDefaults) {
        for (key, value) in values {
            defaults.set(value, forKey: key)
        }
    }

    private static func jsonValue(_ value: Any) -> Any {
        guard let data = value as? Data else { return value }
        if let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            return ["$json": json]
        }
        return ["$data": data.base64EncodedString()]
    }

    private static func storedValue(_ value: Any) -> Any? {
        guard let wrapped = value as? [String: Any], wrapped.count == 1 else { return value }
        if let json = wrapped["$json"] {
            return try? JSONSerialization.data(withJSONObject: json, options: [.fragmentsAllowed])
        }
        if let base64 = wrapped["$data"] as? String {
            return Data(base64Encoded: base64)
        }
        return value
    }
}
