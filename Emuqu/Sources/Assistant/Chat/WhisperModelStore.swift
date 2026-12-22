import CryptoKit
import Foundation

/// Downloads the pinned Whisper files (`WhisperModelManifest`) into
/// Application Support, checks each one's size and SHA-256, and says where
/// they are. A file that fails its check is not written. WhisperKit then
/// loads from these folders with downloading off, so it makes no network
/// call of its own.
struct WhisperModelStore: Sendable {
    enum StoreError: Error, Equatable {
        case badURL(String)
        case httpStatus(Int, String)
        case hashMismatch(String)
        case noDirectory
    }

    let root: URL
    let transport: HTTPTransport

    /// `Application Support/WhisperKit/<model commit>`, excluded from backup:
    /// the files can be downloaded again.
    static func live() throws -> WhisperModelStore {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw StoreError.noDirectory
        }
        return WhisperModelStore(
            root: support.appending(path: "WhisperKit").appending(path: WhisperModelManifest.modelCommit), transport: .live
        )
    }

    var modelFolder: URL { root.appending(path: WhisperModelManifest.modelFolder) }
    var tokenizerFolder: URL { root.appending(path: "tokenizer") }

    /// Every pinned file present and matching its hash, downloading the ones
    /// that are not. Throws on the first file that cannot be had.
    func ensureFiles(
        model: [WhisperModelManifest.File] = WhisperModelManifest.modelFiles,
        tokenizer: [WhisperModelManifest.File] = WhisperModelManifest.tokenizerFiles
    ) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.excludeFromBackup(root)
        for file in model {
            try await ensure(file, in: modelFolder, from: WhisperModelManifest.modelURL(file))
        }
        for file in tokenizer {
            try await ensure(file, in: tokenizerFolder, from: WhisperModelManifest.tokenizerURL(file))
        }
    }

    /// Whether `url` holds the file the manifest names; false when it cannot
    /// be read, which means it is downloaded again.
    static func matches(_ url: URL, _ file: WhisperModelManifest.File) -> Bool {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            return false
        }
        return data.count == file.bytes && sha256(data) == file.sha256
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func ensure(_ file: WhisperModelManifest.File, in folder: URL, from url: URL?) async throws {
        let destination = folder.appending(path: file.path)
        if Self.matches(destination, file) { return }
        guard let url else { throw StoreError.badURL(file.path) }
        let (data, response) = try await transport.send(URLRequest(url: url))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw StoreError.httpStatus(status, file.path) }
        guard data.count == file.bytes, Self.sha256(data) == file.sha256 else { throw StoreError.hashMismatch(file.path) }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func excludeFromBackup(_ url: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(values)
    }
}
