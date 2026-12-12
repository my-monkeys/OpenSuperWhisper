import SwiftUI
import OpenSuperWhisperCore

/// Cohere's Model group (Settings → Models when browsing Cohere): Transcribe 2.0 Nano and 2.0.
/// Download fetches a model and then uses it; Use activates one already on disk.
struct CohereModelSection: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject private var selection = ModelSelectionStore.shared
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
                         downloadDisabled: viewModel.isDownloading,
                         onUse: { viewModel.selectCohere(model) },
                         onDownload: { download(model) },
                         onCancel: viewModel.cancelDownload)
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
        // Whichever view started the download, the row reads the result from disk when it ends.
        .onChange(of: viewModel.isDownloading) { _, isDownloading in
            if !isDownloading { readDownloadedFromDisk() }
        }
    }

    private func summary(of model: CohereModelOption) -> String {
        switch model.id {
        case "2.0": String(localized: "14 languages, most accurate")
        default: String(localized: "14 languages, light and fast")
        }
    }

    private func state(of model: CohereModelOption) -> ModelRowState {
        if viewModel.isDownloading && viewModel.downloadingModelName == model.name {
            let progress = viewModel.downloadProgress
            return .downloading(progress: progress > 0 && progress < 1 ? progress : nil, cancellable: true)
        }
        guard downloaded.contains(model.id) else { return .notDownloaded }
        let active = selection.active
        return active?.engine == "cohere" && active?.identifier == model.id ? .active : .downloaded
    }

    private func download(_ model: CohereModelOption) {
        failure = nil
        Task {
            do {
                try await viewModel.downloadCohereModel(model)
            } catch is CancellationError {
                // Cancelled from the row or the sidebar: nothing to report.
            } catch {
                // A failed compile leaves the files on disk, where the menus already list the
                // model, so the notice names the load rather than the connection.
                failure = CohereModels.isDownloaded(model.id) ? .load : .download
            }
        }
    }

    private func readDownloadedFromDisk() {
        downloaded = Set(CohereModels.available.map(\.id).filter(CohereModels.isDownloaded))
    }
}
