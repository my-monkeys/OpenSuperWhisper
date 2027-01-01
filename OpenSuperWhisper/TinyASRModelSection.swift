import SwiftUI
import OpenSuperWhisperCore

/// tinyASR's Model group (Settings → Models when browsing tinyASR): one row per language pack
/// this slice offers. Download fetches the pack and the shared VAD/paragraph/LID assets, checks
/// every SHA-256, unpacks them into Application Support, then selects the engine and language.
struct TinyASRModelSection: View {
    @ObservedObject var viewModel: SettingsViewModel
    @State private var downloadingLanguage: String?
    @State private var progress: Double = 0
    @State private var downloaded = Set(TinyASRModels.offeredLanguages.filter {
        TinyASRModelManager.shared.isDownloaded(language: $0)
    })
    @State private var failed = false

    private var manager: TinyASRModelManager { .shared }

    var body: some View {
        SettingsGroup("Languages") {
            ForEach(TinyASRModels.offeredLanguages, id: \.self) { code in
                row(for: code)
            }
            if failed {
                SettingNotice("Download failed. Check your connection and try again.")
            }
            Text("Language packs are downloaded once and stored on this Mac. Dictation then runs fully offline.")
                .scaledFont(size: 13)
                .foregroundColor(STheme.hint)
                .fixedSize(horizontal: false, vertical: true)
                .modelRowFrame()
        }
        .onChange(of: viewModel.selectedEngine) { _, _ in
            downloaded = Set(TinyASRModels.offeredLanguages.filter {
                manager.isDownloaded(language: $0)
            })
        }
    }

    @ViewBuilder
    private func row(for code: String) -> some View {
        if let entry = TinyASRModels.languageEntry(for: code) {
            let isDownloaded = downloaded.contains(code)
            let isDownloading = downloadingLanguage == code
            let state: ModelRowState = isDownloading
                ? .downloading(progress: progress > 0 ? progress : nil, cancellable: false)
                : isDownloaded
                    ? (viewModel.selectedEngine == "tinyasr" && viewModel.selectedLanguage == code
                        ? .active : .downloaded)
                    : .notDownloaded
            ModelRow(name: Self.displayName(for: code),
                     detail: "\(Self.codes(entry)) · \(Self.sizeString(entry))",
                     size: Self.sizeString(entry),
                     state: state,
                     downloadDisabled: downloadingLanguage != nil,
                     onUse: { viewModel.selectTinyASR(language: code) },
                     onDownload: { download(code) })
        }
    }

    private func download(_ code: String) {
        guard downloadingLanguage == nil else { return }
        failed = false
        downloadingLanguage = code
        progress = 0
        Task {
            do {
                try await manager.download(language: code,
                                           libraryVersion: UInt32(TinyASRModels.libraryVersion)) { value in
                    Task { @MainActor in
                        guard downloadingLanguage == code else { return }
                        progress = max(progress, value)
                    }
                }
                await MainActor.run {
                    downloadingLanguage = nil
                    downloaded.insert(code)
                    progress = 0
                    viewModel.selectTinyASR(language: code)
                }
            } catch {
                await MainActor.run {
                    downloadingLanguage = nil
                    progress = 0
                    failed = true
                }
            }
        }
    }

    private static func displayName(for code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code)?.capitalized ?? code
    }

    private static func codes(_ entry: TinyASRModelFile) -> String {
        entry.languages.joined(separator: ", ")
    }

    private static func sizeString(_ entry: TinyASRModelFile) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: entry.unpackedBytes)
    }
}
