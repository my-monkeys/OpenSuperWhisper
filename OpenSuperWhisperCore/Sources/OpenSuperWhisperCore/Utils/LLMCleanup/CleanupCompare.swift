#if DEBUG
import Foundation

/// Debug-only harness entry: one cleanup pass on a backend picked by the caller, built exactly
/// like `LLMPostProcessor.process` builds it for a dictation with no app profile and no
/// translation, but always with the shipped instructions and without touching the Settings.
public enum CleanupCompare {
    public enum Engine: String, CaseIterable, Sendable {
        case qwen15 = "qwen-1.5b", qwen7 = "qwen-7b", apple
    }

    /// Kept for the whole run so the built-in context loads once.
    public static func makeBackend(_ engine: Engine) -> LLMCleanupBackend {
        switch engine {
        case .qwen15:
            return BuiltInLlamaBackend(computePolicy: CoreAccess.computePolicy,
                                       modelOverride: LLMModelManager.defaultModel)
        case .qwen7:
            return BuiltInLlamaBackend(computePolicy: CoreAccess.computePolicy,
                                       modelOverride: LLMModelManager.largeModel)
        case .apple:
            return AppleIntelligenceBackend(model: AppleIntelligence.model)
        }
    }

    public static func appleAvailability(language: String?) -> String {
        "\(AppleIntelligence.availability(language: language))"
    }

    public static func modelFileName(_ engine: Engine) -> String? {
        switch engine {
        case .qwen15: return LLMModelManager.defaultModel.fileName
        case .qwen7: return LLMModelManager.largeModel.fileName
        case .apple: return nil
        }
    }

    /// The system prompt the pass sends for `text`, the owner's dictionary spellings included.
    public static func systemPrompt(for text: String) -> (system: String, shipped: String) {
        let prefs = CoreAccess.preferences
        let vocabulary = prefs.customDictionaryEnabled
            ? LLMPostProcessor.cleanupVocabulary(
                CustomDictionary.boostTerms(entries: prefs.customDictionaryEntries), in: text) : []
        let style = ProcessInfo.processInfo.environment["OSW_STYLE_TEXT"] ?? ""
        let opening = style.isEmpty ? LLMPostProcessor.defaultInstruction
            : LLMPostProcessor.defaultInstruction + "\n\n" + style
        let closing = LLMPostProcessor.defaultClosingInstruction
        let system = LLMPostProcessor.assembleSystemPrompt(
            generalCleanup: true, generalPrompt: opening, profile: nil, closingPrompt: closing,
            translating: false, translationPrompt: "", vocabulary: vocabulary,
            writesLists: ProcessInfo.processInfo.environment["OSW_LISTS"] == "1") ?? ""
        let shipped = LLMPostProcessor.shippedInstructions(
            generalCleanup: true, generalPrompt: opening, profile: nil, closingPrompt: closing,
            translating: false, translationPrompt: "", vocabulary: vocabulary)
        return (system, shipped)
    }

    public static func clean(_ text: String, backend: LLMCleanupBackend) async -> LLMPostProcessor.Outcome {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return LLMPostProcessor.Outcome(text: text, kind: .blank, modelOutput: nil, error: "empty input")
        }
        let prompt = systemPrompt(for: text)
        return await LLMPostProcessor.run(text, system: prompt.system, shipped: prompt.shipped,
                                          backend: backend, condensingAllowed: false)
    }
}
#endif
