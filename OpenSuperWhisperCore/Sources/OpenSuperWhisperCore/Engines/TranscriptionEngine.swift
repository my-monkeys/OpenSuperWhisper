import Foundation
import AVFoundation

protocol TranscriptionEngine: AnyObject {
    var isModelLoaded: Bool { get }
    var engineName: String { get }

    func initialize() async throws
    func transcribeAudio(url: URL, settings: TranscriptionSettings) async throws -> String
    func cancelTranscription()
    func getSupportedLanguages() -> [String]
}

/// An engine that can be told, in free text, what the speaker was already writing (#89).
///
/// Internal, like `TranscriptionEngine` itself: a public protocol cannot refine an internal one.
/// Nothing outside the module consumes these; `TranscriptionService` dispatches by conformance,
/// so an engine that does not declare one cannot be handed the text at all.
protocol ProseContextEngine: TranscriptionEngine {
    func transcribeAudio(url: URL, settings: TranscriptionSettings,
                         proseContext: String) async throws -> String
}

/// An engine that can be biased toward a list of terms taken from the field (#89).
protocol TermContextEngine: TranscriptionEngine {
    func transcribeAudio(url: URL, settings: TranscriptionSettings,
                         terms: [String]) async throws -> String
}

/// What an engine can do with the text already written in the field being dictated into (#89).
///
/// `none` and `remoteExcluded` are separate because "cannot" and "will not, on purpose" are
/// different things for the UI to say, and because a second hand-maintained list of remote
/// engine ids is a drift hazard.
public enum FieldContextMode: Sendable {
    /// Nowhere to put it.
    case none
    /// Whisper: free text, as an initial prompt.
    case prose
    /// Parakeet: a vocabulary list.
    case terms
    /// An input exists and it must never be used: the text would leave the machine.
    case remoteExcluded

    /// Whether this engine consumes the field.
    ///
    /// An exhaustive switch, deliberately not `self != .none`: `remoteExcluded` is not `.none`,
    /// so that shorthand would mark the one engine that must never see the field as capable and
    /// open its capture gate. A fifth case makes this a compile error rather than a silent
    /// "incapable".
    public var suppliesFieldContext: Bool {
        switch self {
        case .prose, .terms:
            return true
        case .none, .remoteExcluded:
            return false
        }
    }
}

/// Static engine capabilities keyed by the stored engine id (`AppPreferences.selectedEngine`),
/// so the UI can gate features without instantiating an engine.
public enum EngineCapabilities {
    /// Engines that can translate to English — the single source of truth for the
    /// translate toggle's gating AND the local-fallback picker. Add a provider here,
    /// never a new `case` elsewhere. Whisper translates locally; the remote engine
    /// forwards translation to the server's OpenAI `/audio/translations` endpoint.
    /// Parakeet (fluidaudio) / SenseVoice silently ignore `translateToEnglish` (#124).
    public static let translationCapableEngines: Set<String> = ["whisper", "remote"]

    public static func supportsTranslation(engine: String) -> Bool {
        translationCapableEngines.contains(engine)
    }

    /// The mode table: the single enumeration of every engine id and what it can do with the
    /// field's text (#89). `allEngineIds` is derived from it, so an id cannot exist in one place
    /// and be missing from the other — the drift the old pair of hand-maintained lists allowed.
    ///
    /// The stored ids are a persisted contract, so they stay strings.
    static let fieldContextModes: [String: FieldContextMode] = [
        "whisper": .prose,
        // A vocabulary list, reduced from the field's prose.
        "fluidaudio": .terms,
        // Not for want of a prompt: its prompt is posted to someone else's server, and this text
        // is the user's own writing.
        "remote": .remoteExcluded,
        "sensevoice": .none,
        "apple": .none,
        // An encoder-decoder with no input for a vocabulary or free text.
        "cohere": .none,
        // Decoder context from a text hint, as with Parakeet's term list.
        "tinyasr": .terms,
    ]

    /// Engines that can show words while the user speaks. The single gate for the live caption and
    /// its Settings switch, so the two cannot disagree.
    public static let liveTextEngines: Set<String> = ["fluidaudio", "tinyasr"]

    public static func supportsLiveText(engine: String) -> Bool {
        liveTextEngines.contains(engine)
    }

    /// Every engine id this build knows, sorted so the order does not depend on hashing.
    public static let allEngineIds: [String] = fieldContextModes.keys.sorted()

    /// What one engine can do with the focused field's text (#89). An id this table does not
    /// describe has nowhere to put it: `.none` rather than a guess, because a wrong `.prose`
    /// would read someone's document for nothing.
    public static func fieldContextMode(for engine: String) -> FieldContextMode {
        fieldContextModes[engine] ?? .none
    }

    /// The single gate for the Settings switch and the capture path.
    public static func supportsFieldContext(engine: String) -> Bool {
        fieldContextMode(for: engine).suppliesFieldContext
    }

    /// Engines that read the user's instructions for the model: Whisper as its initial prompt, the
    /// remote engine as the API's `prompt` field. Parakeet, SenseVoice and Apple Speech have no
    /// input for free text, so the box does nothing there.
    static let promptReadingEngines: Set<String> = ["whisper", "remote"]

    public static func readsPrompt(engine: String) -> Bool {
        promptReadingEngines.contains(engine)
    }

    /// Whisper can translate, but the turbo models cannot, whatever their documentation says.
    ///
    /// Measured on the same Czech clip: `ggml-small` returns English with `translate` set, while
    /// `ggml-large-v3-turbo-q5_0` returns the Czech unchanged, byte for byte identical to the
    /// untranslated run. Every Whisper model the setup screen offers is a turbo build, so a user
    /// who followed setup had no reachable configuration that could translate, and the toggle
    /// stayed enabled while doing nothing. Reported by a Czech user on 0.10.2.
    public static func supportsTranslation(engine: String, modelPath: String?) -> Bool {
        guard supportsTranslation(engine: engine) else { return false }
        guard engine == "whisper", let modelPath else { return true }
        return !isTurboModel(modelPath)
    }

    static func isTurboModel(_ modelPath: String) -> Bool {
        (modelPath as NSString).lastPathComponent.lowercased().contains("turbo")
    }

    /// The language codes an engine+model can transcribe, in display order. The single source of
    /// truth for both the engines' `getSupportedLanguages()` and the language picker, so the UI can
    /// filter without instantiating an engine and the two can't drift (#155). Whisper uses the full
    /// Whisper set; "auto" (where present) means let the model detect the language.
    public static func supportedLanguages(engine: String, fluidAudioModelVersion: String) -> [String] {
        switch engine {
        case "remote":
            // The remote server decides language support; advertise the full Whisper set
            // (incl. "auto") so the user's choice is forwarded verbatim.
            return LanguageUtil.availableLanguages
        case "apple":
            // System speech model (macOS 26). "auto" = the user's system language — the
            // transcriber has no cross-language auto-detect. The cache is refreshed at
            // launch; before the first refresh, English is the only safe promise.
            let cached = AppleSpeechSupport.cachedSupportedLanguages
            return ["auto"] + (cached.isEmpty ? ["en"] : cached)
        case "sensevoice":
            return ["auto", "zh", "en", "ja", "ko", "yue"]
        case "cohere":
            // Both 2.0 models: their 14 languages, and "auto" for their own detection.
            return ["auto", "en", "fr", "de", "es", "it", "pt", "nl", "pl", "el", "ar", "ja", "zh",
                    "ko", "vi"]
        case "tinyasr":
            // One recognition takes exactly one code; this slice offers the English and Turkish
            // packs. Auto-detection (TinyLID) is deferred with the download asset already in place.
            return TinyASRModels.offeredLanguages
        case "fluidaudio":
            return fluidAudioModelVersion == "v2"
                ? ["en"]
                : ["en", "de", "es", "fr", "it", "pt", "ru", "pl", "nl", "tr", "cs", "ar", "zh", "ja",
                   "hu", "fi", "hr", "sk", "sr", "sl", "uk", "ca", "da", "el", "bg"]
        default: // whisper — the full Whisper language set
            return LanguageUtil.availableLanguages
        }
    }
}

