import Foundation
import TinyASR

/// Small in-process bridge to the vendored tinyASR C API (`TinyASR.xcframework`, Apache-2.0,
/// built by `Scripts/build-tinyasr.sh` from pinned upstream `82df8aa`). All inference runs in
/// `libtinyasr.a`; no helper executable is spawned.
enum TinyASRRuntime {
    /// `tinyasr_version()` of the linked static library (10).
    static var nativeVersion: UInt32 { tinyasr_version() }

    /// The performance cores, as upstream's Apple note recommends. The no_std build is
    /// single-threaded, so this is stored for the future std/threaded build and harmless now.
    static var threadCount: UInt32 {
        #if canImport(Darwin)
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) == 0, count > 0 {
            return UInt32(max(1, min(Int(count), 8)))
        }
        #endif
        return UInt32(max(1, min(ProcessInfo.processInfo.activeProcessorCount, 4)))
    }

    private static let cacheLock = NSLock()
    private static weak var cached: TinyASRModel?
    private static var cachedPack: URL?

    /// The model for `selected`'s pack, or for the first complete pack if its own is not
    /// downloaded, with the code to hand tinyASR. The file pass and the live stream share one
    /// loaded model; it is held weakly, so it goes when the engine and the stream let go of it.
    static func model(for selected: String, manager: TinyASRModelManager) throws -> (TinyASRModel, String) {
        let preferred = TinyASREngine.language(for: selected)
        let available = manager.downloadedLanguages()
        guard let language = available.contains(preferred) ? preferred : available.first,
              let entry = TinyASRModels.languageEntry(for: language),
              entry.version <= nativeVersion else {
            throw TranscriptionError.contextInitializationFailed
        }
        let pack = manager.fileURL(entry)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached, cachedPack == pack { return (cached, language) }
        let model = try makeModel(packURL: pack, vadURL: manager.vadURL, paragraphURL: manager.paragraphURL)
        cached = model
        cachedPack = pack
        return (model, language)
    }

    /// Hotwords as the one title string tinyASR takes its context from; nil when there are none.
    static func contextTitle(_ hotwords: [String]) -> String? {
        let clean = hotwords.map { $0.replacingOccurrences(of: "\0", with: " ") }.filter { !$0.isEmpty }
        return clean.isEmpty ? nil : clean.joined(separator: " | ")
    }

    static func makeModel(packURL: URL, vadURL: URL, paragraphURL: URL?,
                          threads: UInt32 = threadCount) throws -> TinyASRModel {
        guard let pack = try? Data(contentsOf: packURL, options: [.mappedIfSafe]),
              let vad = try? Data(contentsOf: vadURL, options: [.mappedIfSafe]) else {
            throw TranscriptionError.contextInitializationFailed
        }
        let paragraph = paragraphURL.flatMap { try? Data(contentsOf: $0) }
        do {
            return try TinyASRModel(pack: pack, vad: vad, paragraph: paragraph, threads: threads)
        } catch {
            throw TranscriptionError.contextInitializationFailed
        }
    }
}

enum TinyASRError: Error, LocalizedError, Equatable {
    case native(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .native(let message): return message
        case .invalidResponse: return "Invalid tinyASR response."
        }
    }
}

/// One word from `tinyasr_file_next`'s JSON array.
struct TinyASRWord: Codable, Equatable, Sendable {
    let text: String
    let start: Double
    let end: Double
    let join: Bool?

    static func render(_ words: [TinyASRWord]) -> String {
        var text = ""
        for word in words {
            // The word after a paragraph model's line break does not carry `join`.
            if !text.isEmpty && word.join != true && !text.hasSuffix("\n") { text += " " }
            text += word.text
        }
        return text
    }
}

/// Owns a loaded tinyASR model. Immutable after loading; recognizers and live sessions retain it,
/// and the library lets several of them use it at once.
final class TinyASRModel: @unchecked Sendable {
    let handle: OpaquePointer

    init(pack: Data, vad: Data, paragraph: Data?, threads: UInt32) throws {
        var error = [CChar](repeating: 0, count: 1024)
        let loaded = pack.withUnsafeBytes { packBytes -> OpaquePointer? in
            vad.withUnsafeBytes { vadBytes in
                tinyasr_load(
                    packBytes.bindMemory(to: UInt8.self).baseAddress, packBytes.count,
                    vadBytes.bindMemory(to: UInt8.self).baseAddress, vadBytes.count,
                    &error, error.count)
            }
        }
        guard let loaded else {
            throw TinyASRError.native(String(cString: error))
        }
        if let paragraph, !paragraph.isEmpty {
            let status = paragraph.withUnsafeBytes { bytes in
                tinyasr_set_para(loaded, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                                 &error, error.count)
            }
            guard status == 1 else {
                tinyasr_free(loaded)
                throw TinyASRError.native(String(cString: error))
            }
        }
        tinyasr_set_threads(loaded, max(1, threads))
        handle = loaded
    }

    deinit { tinyasr_free(handle) }

    var languages: [String] {
        (0..<tinyasr_lang_count(handle)).compactMap { index in
            tinyasr_lang(handle, index).map { String(cString: $0) }
        }
    }

    func makeFileRecognizer(language: String, beamWidth: UInt32,
                            hotwords: [String] = []) throws -> TinyASRFileRecognizer {
        try TinyASRFileRecognizer(model: self, language: language, beamWidth: beamWidth,
                                  hotwords: hotwords)
    }
}

/// One file recognition. Not shared between threads: `TinyASREngine` creates one per dictation.
final class TinyASRFileRecognizer {
    private let model: TinyASRModel
    private let handle: OpaquePointer

    init(model: TinyASRModel, language: String, beamWidth: UInt32, hotwords: [String]) throws {
        self.model = model
        var error = [CChar](repeating: 0, count: 1024)
        guard let pointer = language.withCString({ code in
            tinyasr_file_new(model.handle, code, beamWidth, &error, error.count)
        }) else {
            throw TinyASRError.native(String(cString: error))
        }
        handle = pointer
        if let title = TinyASRRuntime.contextTitle(hotwords) {
            tinyasr_file_set_context(handle, title, nil, nil, 0)
        }
    }

    deinit { tinyasr_file_free(handle) }

    func push(_ pcm: [Float]) throws -> [TinyASRWord] {
        guard !pcm.isEmpty else { return try drain() }
        pcm.withUnsafeBufferPointer { buffer in
            tinyasr_file_push(handle, buffer.baseAddress, buffer.count)
        }
        return try drain()
    }

    func finish() throws -> [TinyASRWord] {
        tinyasr_file_finish(handle)
        return try drain()
    }

    private func drain() throws -> [TinyASRWord] {
        var words: [TinyASRWord] = []
        while let pointer = tinyasr_file_next(handle) {
            let text = String(cString: pointer)
            guard let data = text.data(using: .utf8) else { throw TinyASRError.invalidResponse }
            let chunk = try JSONDecoder().decode([TinyASRWord].self, from: data)
            words.append(contentsOf: chunk)
        }
        return words
    }
}
