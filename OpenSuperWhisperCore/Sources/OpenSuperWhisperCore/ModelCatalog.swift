import FluidAudio
import Foundation

/// Single source of truth for which models are actually usable right now
/// (downloaded locally, or advertised by the configured remote server) and for
/// applying a selection. The menu and the context rules read from here so they
/// always agree.
public enum ModelCatalog {
    /// Downloaded whisper.cpp model files.
    public static func whisperModels() -> [DictationModelOption] {
        WhisperModelManager.shared.getAvailableModels().map { url in
            DictationModelOption(
                engine: "whisper",
                identifier: url.path,
                displayName: url.deletingPathExtension().lastPathComponent
            )
        }
    }

    /// Downloaded Parakeet (FluidAudio) model versions only — hide ones that
    /// aren't on disk, since the menu must never trigger a download.
    public static func parakeetModels() -> [DictationModelOption] {
        SettingsFluidAudioModels.availableModels.compactMap { model in
            let version = AsrModelVersion(preference: model.version)
            let cache = AsrModels.defaultCacheDirectory(for: version)
            guard AsrModels.modelsExist(at: cache, version: version) else { return nil }
            return DictationModelOption(
                engine: "fluidaudio",
                identifier: model.version,
                displayName: model.name
            )
        }
    }

    /// SenseVoice — a single (int8) model, arm64-only and only when downloaded.
    public static func senseVoiceModels() -> [DictationModelOption] {
#if os(macOS) && arch(arm64)
        guard SenseVoiceModelManager.shared.isDownloaded else { return [] }
        return [DictationModelOption(engine: "sensevoice", identifier: "default", displayName: "SenseVoice")]
#else
        return []
#endif
    }

    /// Downloaded Cohere Transcribe models, Apple Silicon only. Like Parakeet's, never one that
    /// is not on disk: the menu must never trigger a download.
    public static func cohereModels() -> [DictationModelOption] {
        guard TranscriptionService.isCohereAvailable else { return [] }
        return CohereModels.available.compactMap { model in
            guard CohereModels.isDownloaded(model.id) else { return nil }
            return DictationModelOption(engine: "cohere", identifier: model.id, displayName: model.name)
        }
    }

    /// tinyASR — one engine entry once at least one language pack is complete on disk.
    public static func tinyasrModels() -> [DictationModelOption] {
        guard !TinyASRModelManager.shared.downloadedLanguages().isEmpty else { return [] }
        return [DictationModelOption(engine: "tinyasr", identifier: "default", displayName: "tinyASR")]
    }

    /// Models advertised by the remote server's /v1/models, cached by the
    /// settings panel when it last fetched. The currently-selected model is
    /// always included even if the cache is empty/stale, so the active choice is
    /// never missing from the list.
    public static func remoteModels() -> [DictationModelOption] {
        var ids = CoreAccess.preferences.cachedRemoteModels
        let current = CoreAccess.preferences.remoteServerModel
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty, !ids.contains(current) {
            ids.insert(current, at: 0)
        }
        return ids.map {
            DictationModelOption(engine: "remote", identifier: $0, displayName: $0)
        }
    }

    /// The system speech model (macOS 26+) — one entry, only when the OS supports it
    /// AND at least one locale's assets are already installed (the cached check keeps
    /// the never-download-from-the-menu rule).
    static func appleSpeechModels() -> [DictationModelOption] {
        guard AppleSpeechSupport.isSupported, AppleSpeechSupport.hasInstalledModel else { return [] }
        return [DictationModelOption(engine: "apple", identifier: "default", displayName: "Apple Speech")]
    }

    /// The system speech model, only when its assets for `language` are installed.
    public static func appleSpeechModels(forLanguage language: String) -> [DictationModelOption] {
        guard AppleSpeechSupport.isSupported, AppleSpeechSupport.hasInstalledModel(forLanguage: language) else {
            return []
        }
        return appleSpeechModels()
    }

    /// Every usable model across engines. Used to decide whether switching is
    /// even meaningful (one model → nothing to choose).
    public static func allAvailable() -> [DictationModelOption] {
        whisperModels() + parakeetModels() + senseVoiceModels() + cohereModels()
            + tinyasrModels() + appleSpeechModels() + remoteModels()
    }

    /// The model currently in effect (active engine + its selected model).
    public static func activeOption() -> DictationModelOption? {
        let prefs = CoreAccess.preferences
        switch prefs.selectedEngine {
        case "whisper":
            guard let path = prefs.selectedWhisperModelPath else { return nil }
            return DictationModelOption(
                engine: "whisper",
                identifier: path,
                displayName: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            )
        case "fluidaudio":
            return DictationModelOption(
                engine: "fluidaudio",
                identifier: prefs.fluidAudioModelVersion,
                displayName: prefs.fluidAudioModelVersion
            )
        case "sensevoice":
            return DictationModelOption(engine: "sensevoice", identifier: "default", displayName: "SenseVoice")
        case "cohere":
            let model = CohereModels.option(for: prefs.cohereModel)
            return DictationModelOption(engine: "cohere", identifier: model.id, displayName: model.name)
        case "tinyasr":
            return DictationModelOption(engine: "tinyasr", identifier: "default", displayName: "tinyASR")
        case "apple":
            return DictationModelOption(engine: "apple", identifier: "default", displayName: "Apple Speech")
        case "remote":
            let id = prefs.remoteServerModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty
                ? nil
                : DictationModelOption(engine: "remote", identifier: id, displayName: id)
        default:
            return nil
        }
    }

    /// Switch the active engine + model, then invalidate the engine so the next
    /// recording re-initializes with the new choice. Mirrors the Settings UI.
    public static func activate(_ option: DictationModelOption) {
        let prefs = CoreAccess.preferences
        prefs.selectedEngine = option.engine
        switch option.engine {
        case "whisper":
            prefs.selectedWhisperModelPath = option.identifier
        case "fluidaudio":
            prefs.fluidAudioModelVersion = option.identifier
        case "cohere":
            prefs.cohereModel = option.identifier
        case "remote":
            prefs.remoteServerModel = option.identifier
        case "sensevoice", "apple", "tinyasr":
            break  // single model, nothing else to set
        default:
            break
        }
        // reloadEngine() is @MainActor-isolated on TranscriptionService.
        Task { @MainActor in
            TranscriptionService.shared.reloadEngine()
        }
        // AppPreferences is the source of truth for the active model; tell any open
        // Settings window to reflect this change (it caches its own @Published copies).
        NotificationCenter.default.post(name: .modelSelectionDidChange, object: nil)
    }
}

public extension Notification.Name {
    /// Posted when the active engine/model changes outside the Settings view (the
    /// menu-bar Model picker), so an open Settings window re-syncs from AppPreferences.
    static let modelSelectionDidChange = Notification.Name("ModelSelectionDidChange")
}
