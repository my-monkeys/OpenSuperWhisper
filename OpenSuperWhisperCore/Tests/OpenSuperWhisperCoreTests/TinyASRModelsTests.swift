import Foundation
import XCTest
@testable import OpenSuperWhisperCore

/// The pinned tinyASR catalog, its resolve rule, the unpacker, and the manager's on-disk state.
/// The live download + inference test is gated by `OSW_TINYASR_DOWNLOAD=1` (it fetches ~66 MB).
final class TinyASRModelsTests: CoreTestCase {

    // MARK: Catalog

    func testManifestIsPinnedAndCoversEnglishAndTurkish() throws {
        XCTAssertEqual(TinyASRModels.pinnedRevision, "688bb321efd4609a4ff1378647faba0a6ce4e48e")
        XCTAssertEqual(TinyASRModels.offeredLanguages, ["en", "tr"])

        let en = try XCTUnwrap(TinyASRModels.languageEntry(for: "en"))
        let tr = try XCTUnwrap(TinyASRModels.languageEntry(for: "tr"))
        XCTAssertEqual(en.id, "en-ru-uk.tzf")
        XCTAssertEqual(tr.id, "tr-az.tzf")
        XCTAssertEqual(en.languages, ["en", "ru", "uk"])
        XCTAssertEqual(tr.languages, ["tr", "az"])
        XCTAssertEqual(en.version, 10)
        XCTAssertEqual(tr.version, 10)
        XCTAssertTrue(en.remoteURL.path.hasSuffix("/688bb321efd4609a4ff1378647faba0a6ce4e48e/models/en-ru-uk.tzf.gz"))
        XCTAssertTrue(tr.remoteURL.path.hasSuffix("/688bb321efd4609a4ff1378647faba0a6ce4e48e/models/tr-az.tzf.gz"))

        // Helpers are always part of a language download.
        XCTAssertEqual(TinyASRModels.vadFile.id, "silero_vad.onnx")
        XCTAssertEqual(TinyASRModels.languageIDFile.id, "tinylid.bin")
        XCTAssertEqual(TinyASRModels.paragraphFile.id, "tinypar.tpar")
        for file in TinyASRModels.files {
            XCTAssertEqual(file.sha256Archive.count, 64, file.id)
            XCTAssertEqual(file.sha256Unpacked.count, 64, file.id)
            XCTAssertGreaterThan(file.archiveBytes, 0, file.id)
            XCTAssertGreaterThan(file.unpackedBytes, file.archiveBytes, file.id)
        }
    }

    func testLanguageCodesMatchCaseInsensitivelyAndWithUnderscores() {
        XCTAssertEqual(TinyASRModels.languageEntry(for: "TR")?.id, "tr-az.tzf")
        XCTAssertEqual(TinyASRModels.languageEntry(for: "En")?.id, "en-ru-uk.tzf")
        XCTAssertNil(TinyASRModels.languageEntry(for: "de"))
        XCTAssertEqual(TinyASRModels.normalized("zh_Hans"), "zh-hans")
    }

    /// The upstream version rule, on entries of our shape: highest version <= library, first
    /// entry wins ties, newer files are invisible to an older library.
    func testResolveUsesHighestVersionNotNewerThanTheLibrary() {
        let base = URL(string: "https://example.invalid/a")!
        func entry(_ id: String, _ langs: [String], _ version: UInt32) -> TinyASRModelFile {
            TinyASRModelFile(id: id, kind: .language, languages: langs, version: version,
                             archiveName: "\(id).gz", sha256Archive: String(repeating: "a", count: 64),
                             sha256Unpacked: String(repeating: "b", count: 64),
                             archiveBytes: 1, unpackedBytes: 2, remoteURL: base)
        }
        let old = entry("v10.tzf", ["en", "tr"], 10)
        let tie = entry("v10b.tzf", ["en"], 10)
        let new = entry("v11.tzf", ["tr"], 11)
        let script = entry("zh.tzf", ["zh-Hans"], 10)

        XCTAssertEqual(TinyASRModels.resolve([old, tie, new], for: "en", libraryVersion: 10)?.id, "v10.tzf")
        XCTAssertEqual(TinyASRModels.resolve([old, tie, new], for: "en", libraryVersion: 11)?.id, "v10.tzf")
        XCTAssertEqual(TinyASRModels.resolve([old, tie, new], for: "tr", libraryVersion: 10)?.id, "v10.tzf")
        XCTAssertEqual(TinyASRModels.resolve([old, tie, new], for: "tr", libraryVersion: 11)?.id, "v11.tzf")
        XCTAssertNil(TinyASRModels.resolve([old], for: "de", libraryVersion: 10))
        XCTAssertEqual(TinyASRModels.resolve([script], for: "ZH_hans", libraryVersion: 10)?.id, "zh.tzf")
    }

    // MARK: Unpacking

    func testGunzipMatchesThePinnedPayload() throws {
        // gzip of "tinyASR gzip test payload 0123456789" (36 bytes).
        let archive = try XCTUnwrap(Data(base64Encoded:
            "H4sIAP/aN2sC/yvJzKt0DA5SSK/KLFAoSS0uUShIrMzJT0xRMDA0MjYxNTO3sAQADER04iQAAAA="))
        let unpacked = try TinyASRModelManager.gunzip(archive, expectedSize: 36)
        XCTAssertEqual(String(decoding: unpacked, as: UTF8.self),
                       "tinyASR gzip test payload 0123456789")
        XCTAssertThrowsError(try TinyASRModelManager.gunzip(archive, expectedSize: 35))
        XCTAssertThrowsError(try TinyASRModelManager.gunzip(Data("not gzip".utf8), expectedSize: 36))
    }

    // MARK: Manager

    func testManagerRequiresPackAndAllHelperAssets() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TinyASRModelsTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = TinyASRModelManager(storageRoot: root)
        XCTAssertFalse(manager.isDownloaded(language: "en"))
        XCTAssertTrue(manager.downloadedLanguages().isEmpty)

        // Sparse files of the pinned sizes, so the test does not write 45 MB.
        try FileManager.default.createDirectory(at: manager.modelsDirectory, withIntermediateDirectories: true)
        for file in [TinyASRModels.languageEntry(for: "en")!, TinyASRModels.languageEntry(for: "tr")!,
                     TinyASRModels.vadFile, TinyASRModels.paragraphFile, TinyASRModels.languageIDFile] {
            let url = manager.fileURL(file)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(file.unpackedBytes))
            try handle.close()
        }
        XCTAssertTrue(manager.isDownloaded(language: "en"))
        XCTAssertTrue(manager.isDownloaded(language: "tr"))
        XCTAssertEqual(manager.downloadedLanguages(), ["en", "tr"])
    }

    func testEngineLanguageMappingIsOnePerRecognition() {
        XCTAssertEqual(TinyASREngine.language(for: "tr"), "tr")
        XCTAssertEqual(TinyASREngine.language(for: "az"), "tr")
        XCTAssertEqual(TinyASREngine.language(for: "en"), "en")
        XCTAssertEqual(TinyASREngine.language(for: "auto"), "en")
        XCTAssertEqual(TinyASREngine.language(for: "de"), "en")
    }

    // MARK: End to end (network)

    /// Downloads through the real manager (SHA-256, gzip, atomic rename), then transcribes the
    /// English JFK fixture and the Turkish fixture through `TinyASREngine` with the app's audio
    /// conversion and post-processing. Skips unless `OSW_TINYASR_DOWNLOAD=1`, because it fetches
    /// about 66 MB from Hugging Face. Manual run:
    ///   TEST_RUNNER_OSW_TINYASR_DOWNLOAD=1 ./Scripts/test-core.sh macos
    func testDownloadAndTranscribeEnglishAndTurkish() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OSW_TINYASR_DOWNLOAD"] == "1",
                          "set OSW_TINYASR_DOWNLOAD=1 to run the tinyASR download/inference test")
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TinyASRIntegration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = TinyASRModelManager(storageRoot: root)

        try await manager.download(language: "en", libraryVersion: TinyASRRuntime.nativeVersion) { _ in }
        XCTAssertTrue(manager.isDownloaded(language: "en"))

        let engine = TinyASREngine(modelManager: manager)
        try await engine.initialize()
        XCTAssertTrue(engine.isModelLoaded)

        var settings = Fixtures.pinnedSettings()
        settings.selectedLanguage = "en"
        let english = try await engine.transcribeAudio(url: Fixtures.jfkWav, settings: settings)
        XCTAssertTrue(english.lowercased().contains("country"), english)

        try await manager.download(language: "tr", libraryVersion: TinyASRRuntime.nativeVersion) { _ in }
        XCTAssertTrue(manager.isDownloaded(language: "tr"))
        settings.selectedLanguage = "tr"
        let turkish = try await engine.transcribeAudio(url: Fixtures.tinyASRTrWav, settings: settings)
        XCTAssertTrue(turkish.lowercased().contains("merhaba"), turkish)
        XCTAssertTrue(turkish.lowercased().contains("türkçe"), turkish)

        let contextual = try await engine.transcribeAudio(
            url: Fixtures.tinyASRTrWav, settings: settings, terms: ["tinyASR"])
        XCTAssertFalse(contextual.isEmpty)
    }
}
