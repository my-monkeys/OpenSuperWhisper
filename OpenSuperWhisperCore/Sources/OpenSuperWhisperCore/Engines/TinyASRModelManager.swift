import Compression
import CryptoKit
import Foundation

/// Downloads, verifies and locates tinyASR model files under
/// `Application Support/<bundle>/TinyASR/`.
///
/// A download is never trusted until both checks pass: the gzipped archive matches its pinned
/// SHA-256 while streaming, then the unpacked file matches its pinned size and SHA-256 before it
/// is written to its final name. Temporary files carry a `.partial` suffix and are removed on
/// failure or cancellation.
public final class TinyASRModelManager: @unchecked Sendable {
    public static let shared = TinyASRModelManager(storageRoot: CoreAccess.storageRoot)

    private let storageRoot: URL
    private let fileManager = FileManager.default

    public init(storageRoot: URL) {
        self.storageRoot = storageRoot
    }

    public var modelsDirectory: URL {
        storageRoot.appendingPathComponent("TinyASR")
    }

    public func fileURL(_ file: TinyASRModelFile) -> URL {
        modelsDirectory.appendingPathComponent(file.id)
    }

    public var vadURL: URL { fileURL(TinyASRModels.vadFile) }
    public var paragraphURL: URL { fileURL(TinyASRModels.paragraphFile) }
    public var languageIDURL: URL { fileURL(TinyASRModels.languageIDFile) }

    public func packURL(for language: String,
                        libraryVersion: UInt32 = TinyASRModels.libraryVersion) -> URL? {
        guard let entry = TinyASRModels.languageEntry(for: language, libraryVersion: libraryVersion) else {
            return nil
        }
        return fileURL(entry)
    }

    /// On disk at the pinned size. Cheap enough to call from a menu; the SHA-256 is checked when
    /// the file arrives, not on every lookup.
    public func isDownloaded(_ file: TinyASRModelFile) -> Bool {
        guard let attributes = try? fileManager.attributesOfItem(atPath: fileURL(file).path),
              let size = attributes[.size] as? NSNumber else { return false }
        return size.int64Value == file.unpackedBytes
    }

    public func isDownloaded(language: String,
                             libraryVersion: UInt32 = TinyASRModels.libraryVersion) -> Bool {
        guard let entry = TinyASRModels.languageEntry(for: language, libraryVersion: libraryVersion) else {
            return false
        }
        return isDownloaded(entry)
            && isDownloaded(TinyASRModels.vadFile)
            && isDownloaded(TinyASRModels.paragraphFile)
            && isDownloaded(TinyASRModels.languageIDFile)
    }

    /// Offered languages whose pack and helper assets are complete on disk.
    public func downloadedLanguages(libraryVersion: UInt32 = TinyASRModels.libraryVersion) -> [String] {
        TinyASRModels.offeredLanguages.filter {
            isDownloaded(language: $0, libraryVersion: libraryVersion)
        }
    }

    /// Downloads the helper assets and the language pack covering `language`.
    public func download(language: String,
                         libraryVersion: UInt32 = TinyASRModels.libraryVersion,
                         progress: @escaping @Sendable (Double) -> Void) async throws {
        guard tinyASRCompatibility(libraryVersion: libraryVersion),
              let entry = TinyASRModels.languageEntry(for: language,
                                                      libraryVersion: libraryVersion) else {
            throw TranscriptionError.contextInitializationFailed
        }

        let required = [TinyASRModels.vadFile, TinyASRModels.paragraphFile,
                        TinyASRModels.languageIDFile, entry]
        let pending = required.filter { !isDownloaded($0) }
        if pending.isEmpty {
            progress(1)
            return
        }

        try fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        let total = pending.reduce(Int64(0)) { $0 + $1.archiveBytes }
        var completed: Int64 = 0
        for file in pending {
            try Task.checkCancellation()
            let base = completed
            let weight = file.archiveBytes
            try await download(file) { fraction in
                let done = base + Int64(Double(weight) * fraction)
                progress(total > 0 ? min(0.99, Double(done) / Double(total)) : 0)
            }
            completed += weight
            progress(total > 0 ? Double(completed) / Double(total) : 1)
        }
        progress(1)
    }

    /// Checks the library version at runtime without importing the native module here, so this
    /// file stays free of any dependence on where the binary came from.
    private func tinyASRCompatibility(libraryVersion: UInt32) -> Bool {
        libraryVersion <= TinyASRModels.libraryVersion
    }

    private func download(_ file: TinyASRModelFile,
                          progress: @escaping @Sendable (Double) -> Void) async throws {
        let (bytes, response) = try await URLSession.shared.bytes(from: file.remoteURL)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw TranscriptionError.processingFailed
        }

        let archiveURL = modelsDirectory
            .appendingPathComponent(".\(file.archiveName).\(UUID().uuidString).partial")
        fileManager.createFile(atPath: archiveURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: archiveURL)
        defer {
            try? handle.close()
            try? fileManager.removeItem(at: archiveURL)
        }

        var hasher = SHA256()
        var buffer = Data()
        buffer.reserveCapacity(1 << 20)
        var received: Int64 = 0
        for try await byte in bytes {
            buffer.append(byte)
            received += 1
            if buffer.count >= (1 << 20) {
                try Task.checkCancellation()
                hasher.update(data: buffer)
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                if file.archiveBytes > 0 {
                    progress(min(0.99, Double(received) / Double(file.archiveBytes)))
                }
            }
        }
        if !buffer.isEmpty {
            hasher.update(data: buffer)
            try handle.write(contentsOf: buffer)
        }
        try handle.close()

        let archiveDigest = Self.hex(hasher.finalize())
        guard received == file.archiveBytes, archiveDigest == file.sha256Archive else {
            throw TranscriptionError.processingFailed
        }

        let archive = try Data(contentsOf: archiveURL, options: [.mappedIfSafe])
        let unpacked = try Self.gunzip(archive, expectedSize: Int(file.unpackedBytes))
        let unpackedDigest = Self.hex(SHA256.hash(data: unpacked))
        guard unpackedDigest == file.sha256Unpacked else {
            throw TranscriptionError.processingFailed
        }

        try unpacked.write(to: fileURL(file), options: .atomic)
        progress(1)
    }

    /// Decompresses one gzip member into a buffer of the pinned unpacked size.
    ///
    /// Foundation has no gzip API that keeps a fixed size and reports a short result, and
    /// `Compression` takes a raw DEFLATE stream, so the gzip header and trailer are parsed here
    /// and the payload is handed to it. The SHA-256 of the result is checked by the caller.
    static func gunzip(_ data: Data, expectedSize: Int) throws -> Data {
        let bytes = [UInt8](data)
        guard expectedSize > 0, expectedSize <= 128 * 1024 * 1024,
              bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else {
            throw TranscriptionError.processingFailed
        }
        let flags = bytes[3]
        guard flags & 0xe0 == 0 else { throw TranscriptionError.processingFailed }
        var index = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard index + 2 <= bytes.count else { throw TranscriptionError.processingFailed }
            let length = Int(bytes[index]) | Int(bytes[index + 1]) << 8
            index += 2 + length
        }
        if flags & 0x08 != 0 { // FNAME
            while index < bytes.count && bytes[index] != 0 { index += 1 }
            index += 1
        }
        if flags & 0x10 != 0 { // FCOMMENT
            while index < bytes.count && bytes[index] != 0 { index += 1 }
            index += 1
        }
        if flags & 0x02 != 0 { index += 2 } // FHCRC
        guard index + 8 <= bytes.count else { throw TranscriptionError.processingFailed }

        let deflate = Array(bytes[index..<(bytes.count - 8)])
        // One extra byte so a payload larger than the pinned size reports that byte and fails the
        // exact check; a buffer of exactly expectedSize would silently truncate instead.
        var output = [UInt8](repeating: 0, count: expectedSize + 1)
        let written = deflate.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                compression_decode_buffer(destination.baseAddress!, expectedSize + 1,
                                          source.baseAddress!, source.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else { throw TranscriptionError.processingFailed }
        return Data(output[0..<expectedSize])
    }

    private static func hex<S: Sequence>(_ digest: S) -> String where S.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
