import Foundation

/// One file tinyASR needs on disk, pinned to the Hugging Face revision and checked by SHA-256
/// before it is unpacked and again after.
public struct TinyASRModelFile: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case language
        case vad
        case languageIdentification
        case paragraph
    }

    /// The unpacked file name, and so the file name on disk (`tr-az.tzf`).
    public let id: String
    public let kind: Kind
    /// The language codes this file covers. Empty for helper assets.
    public let languages: [String]
    /// The lowest `tinyasr_version()` that may load this file.
    public let version: UInt32
    /// Download basename (`tr-az.tzf.gz`).
    public let archiveName: String
    public let sha256Archive: String
    public let sha256Unpacked: String
    public let archiveBytes: Int64
    public let unpackedBytes: Int64
    public let remoteURL: URL

    init(id: String, kind: Kind, languages: [String] = [], version: UInt32,
         archiveName: String, sha256Archive: String, sha256Unpacked: String,
         archiveBytes: Int64, unpackedBytes: Int64, remoteURL: URL) {
        self.id = id
        self.kind = kind
        self.languages = languages
        self.version = version
        self.archiveName = archiveName
        self.sha256Archive = sha256Archive
        self.sha256Unpacked = sha256Unpacked
        self.archiveBytes = archiveBytes
        self.unpackedBytes = unpackedBytes
        self.remoteURL = remoteURL
    }
}

/// The pinned tinyASR model catalog (upstream `models.json`, format version 10).
///
/// The upstream manifest at
/// https://huggingface.co/TelegramMessenger/TinyASR/resolve/688bb321efd4609a4ff1378647faba0a6ce4e48e/models.json
/// is a list of entries with `languages`, `model` and `version`. This is the subset the app
/// ships: English (`en` in `en-ru-uk.tzf`) and Turkish (`tr` in `tr-az.tzf`), plus the shared
/// VAD, language-ID and paragraph assets. Every file is addressed at one Hugging Face commit, so
/// a later upload cannot change what a user downloads.
public enum TinyASRModels {
    /// The Hugging Face revision every file below is downloaded from.
    public static let pinnedRevision = "688bb321efd4609a4ff1378647faba0a6ce4e48e"
    /// The library API/model format version this catalog was resolved against.
    public static let libraryVersion: UInt32 = 10
    /// Languages this slice offers in Settings. Each maps to a language pack.
    public static let offeredLanguages = ["en", "tr"]

    private static let base = URL(
        string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/\(pinnedRevision)/models/")!

    private static func file(_ id: String, kind: TinyASRModelFile.Kind,
                             languages: [String] = [], version: UInt32 = 10,
                             archiveBytes: Int64, unpackedBytes: Int64,
                             sha256Archive: String, sha256Unpacked: String) -> TinyASRModelFile {
        TinyASRModelFile(
            id: id, kind: kind, languages: languages, version: version,
            archiveName: "\(id).gz", sha256Archive: sha256Archive, sha256Unpacked: sha256Unpacked,
            archiveBytes: archiveBytes, unpackedBytes: unpackedBytes,
            remoteURL: base.appendingPathComponent("\(id).gz"))
    }

    /// In upstream `models.json` order: helper assets first, then language packs. For entries of
    /// the same version the first one wins, per the upstream version rule.
    public static let files: [TinyASRModelFile] = [
        file("tinylid.bin", kind: .languageIdentification,
             archiveBytes: 3_877_996, unpackedBytes: 4_443_098,
             sha256Archive: "40237963d6012b31ac8a62a3efe887f0a1a1a07ed6dd99bf0b3e48b739029876",
             sha256Unpacked: "fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc"),
        file("tinypar.tpar", kind: .paragraph,
             archiveBytes: 714_826, unpackedBytes: 809_036,
             sha256Archive: "cc84c450dd4e4fd84932e09f1e4154cced22ce2026a2e949d26ceeca072a4d50",
             sha256Unpacked: "0a1d94dd4580a67ba3a38946ff66681e2640bf02e411604410a12b6103896ac9"),
        file("silero_vad.onnx", kind: .vad,
             archiveBytes: 1_936_861, unpackedBytes: 2_204_103,
             sha256Archive: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13",
             sha256Unpacked: "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31"),
        file("en-ru-uk.tzf", kind: .language, languages: ["en", "ru", "uk"],
             archiveBytes: 33_400_935, unpackedBytes: 38_257_705,
             sha256Archive: "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53",
             sha256Unpacked: "78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69"),
        file("tr-az.tzf", kind: .language, languages: ["tr", "az"],
             archiveBytes: 31_313_496, unpackedBytes: 37_020_527,
             sha256Archive: "8c24de3262e4615cb0734a32be7ebf9e48eaddf60d9a9bfd4f95d16bb0691a78",
             sha256Unpacked: "7026d94521e77c9a85daa14a24a5b255cb27fce9455de2bb4d1c92a3ff2cd3e6"),
    ]

    public static let languageFiles = files.filter { $0.kind == .language }
    public static let vadFile = files.first { $0.kind == .vad }!
    public static let paragraphFile = files.first { $0.kind == .paragraph }!
    public static let languageIDFile = files.first { $0.kind == .languageIdentification }!

    /// Codes compare case-insensitively with `_` equal to `-`, as the library does.
    static func normalized(_ code: String) -> String {
        code.lowercased().replacingOccurrences(of: "_", with: "-")
    }

    /// The upstream resolve rule: for one code, the entry with the highest version that is not
    /// newer than the library; same version keeps the earlier entry in file order.
    static func resolve(_ candidates: [TinyASRModelFile], for code: String,
                        libraryVersion: UInt32) -> TinyASRModelFile? {
        let wanted = normalized(code)
        var best: TinyASRModelFile?
        for entry in candidates where entry.kind == .language && entry.version <= libraryVersion {
            guard entry.languages.contains(where: { normalized($0) == wanted }) else { continue }
            if best == nil || entry.version > best!.version { best = entry }
        }
        return best
    }

    public static func languageEntry(for code: String,
                                     libraryVersion: UInt32 = TinyASRModels.libraryVersion) -> TinyASRModelFile? {
        resolve(languageFiles, for: code, libraryVersion: libraryVersion)
    }

    public static func entry(id: String) -> TinyASRModelFile? {
        files.first { $0.id == id }
    }
}
