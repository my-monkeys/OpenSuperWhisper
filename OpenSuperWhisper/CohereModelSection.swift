import SwiftUI
import OpenSuperWhisperCore

/// Cohere's Model group (Settings → Models when browsing Cohere): Transcribe 2.0 Nano and 2.0.
/// Download fetches a model and then uses it; Use activates one already on disk.
struct CohereModelSection: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject private var selection = ModelSelectionStore.shared
    @State private var downloading: String?
    @State private var progress: Double = 0
    @State private var downloaded = Set(CohereModels.available.map(\.id).filter(CohereModels.isDownloaded))
    @State private var failure: Failure?

    private enum Failure {
        case download
        /// The files arrived but Core ML could not compile or load them.
        case load
    }

    var body: some View {
        SettingsGroup("Model") {
            ForEach(CohereModels.available) { model in
                ModelRow(name: model.name,
                         detail: "\(summary(of: model)) · \(model.sizeString)",
                         size: model.sizeString,
                         state: state(of: model),
                         downloadDisabled: downloading != nil,
                         onUse: { viewModel.selectCohere(model) },
                         onDownload: { download(model) })
            }
            switch failure {
            case .download:
                SettingNotice("Download failed. Check your connection and try again.")
            case .load:
                SettingNotice("The model downloaded but failed to load.")
            case nil:
                EmptyView()
            }
        }
    }

    private func summary(of model: CohereModelOption) -> String {
        switch model.id {
        case "2.0": String(localized: "14 languages, most accurate")
        default: String(localized: "14 languages, light and fast")
        }
    }

    private func state(of model: CohereModelOption) -> ModelRowState {
        if downloading == model.id { return .downloading(progress: progress > 0 ? progress : nil, cancellable: false) }
        guard downloaded.contains(model.id) else { return .notDownloaded }
        let active = selection.active
        return active?.engine == "cohere" && active?.identifier == model.id ? .active : .downloaded
    }

    private func download(_ model: CohereModelOption) {
        guard downloading == nil else { return }
        failure = nil
        downloading = model.id
        progress = 0
        Task {
            do {
                // Each update hops to the main actor on its own task, so they can land out of
                // order: only ever forward.
                try await CohereModels.download(model.id) { value in
                    Task { @MainActor in progress = max(progress, value) }
                }
                await MainActor.run {
                    downloaded.insert(model.id)
                    downloading = nil
                    viewModel.selectCohere(model)
                }
            } catch {
                await MainActor.run {
                    downloading = nil
                    // A failed compile leaves the files on disk, where the menus already list
                    // the model: the row must say so too.
                    downloaded = Set(CohereModels.available.map(\.id).filter(CohereModels.isDownloaded))
                    failure = downloaded.contains(model.id) ? .load : .download
                }
            }
        }
    }
}
