import OpenSuperWhisperCore

/// The live text stream as Home uses it, so that its lifetime can be tested without a microphone.
@MainActor
struct HomeLiveTextStream {
    var isAvailable: () -> Bool
    var start: (_ boostTerms: [String]) async throws -> Void
    var cancel: () async -> Void

    static let shared = HomeLiveTextStream(
        isAvailable: {
            canStream(enabled: IndicatorViewModel.shouldUseLiveStreaming,
                      dictationTranscribing: DictationPipeline.shared.isTranscribing,
                      serviceTranscribing: TranscriptionService.shared.isTranscribing,
                      queueProcessing: TranscriptionQueue.shared.isProcessing)
        },
        start: { try await StreamingTranscriptionController.shared.start(boostTerms: $0) },
        cancel: { await StreamingTranscriptionController.shared.cancel() })

    /// The bubble's conditions: live text is on, the engine streams, and no file pass is running
    /// that the stream would contend with, the queue of imported files included.
    nonisolated static func canStream(enabled: Bool, dictationTranscribing: Bool,
                                      serviceTranscribing: Bool, queueProcessing: Bool) -> Bool {
        enabled && !dictationTranscribing && !serviceTranscribing && !queueProcessing
    }
}
