// JSON Lines whose lines are each sealed, as the streamed backups write them.

import CryptoKit
import Foundation

/// JSON Lines whose lines are each sealed with `EncryptionManager` and
/// base64-encoded: the streamed files of `RawRRBackup` and
/// `WorkoutTrackBackup`. A line that could not be sealed is plain JSON.
/// Sealed bytes start with the `FR` framing, so a sealed line starts with
/// `R`, which no JSON value does; the first byte tells the two apart.
enum SealedJSONLines {
    enum Failure: Error {
        /// A line that is neither JSON nor base64.
        case unreadableLine
    }

    private static let newline = UInt8(ascii: "\n")
    private static let jsonLeadBytes = Set("{[\"-0123456789tfn".utf8)

    /// `manager` when its key can be reached, else nil.
    static func availableManager(_ manager: EncryptionManager) -> EncryptionManager? {
        manager.isAvailable ? manager : nil
    }

    /// One newline-terminated line per item. Lines are sealed while
    /// `manager` is non-nil; after the first sealing failure, which is
    /// logged, the rest of the batch is plain. `allSealed` is false when any
    /// line is plain. Throws only when an item does not encode.
    static func encode<Item: Encodable>(
        _ items: some Sequence<Item>, with encoder: JSONEncoder, manager: EncryptionManager?
    ) throws -> (data: Data, allSealed: Bool) {
        var sealer = manager
        var data = Data()
        for item in items {
            data.append(sealedOrPlain(try encoder.encode(item), sealer: &sealer))
            data.append(newline)
        }
        return (data, sealer != nil || data.isEmpty)
    }

    /// The sealed line, or the JSON itself once `sealer` is nil or sealing
    /// throws (which sets `sealer` to nil).
    private static func sealedOrPlain(_ json: Data, sealer: inout EncryptionManager?) -> Data {
        guard let manager = sealer else { return json }
        do {
            return try manager.encrypt(json).base64EncodedData()
        } catch {
            debugLog("[SealedJSONLines] sealing a line failed: \(error)", level: .error)
            sealer = nil
            return json
        }
    }

    /// The JSON a line holds: the line itself when plain, else opened.
    static func open(_ line: Substring, with manager: EncryptionManager) throws -> Data {
        let bytes = Data(line.utf8)
        guard !isPlain(bytes) else { return bytes }
        guard let sealed = Data(base64Encoded: bytes) else { throw Failure.unreadableLine }
        return try manager.decrypt(sealed)
    }

    /// Whether a line is plain JSON.
    static func isPlain(_ line: Data) -> Bool {
        line.first.map { jsonLeadBytes.contains($0) } ?? false
    }

    /// Whether any line of `data` is plain JSON.
    static func hasPlainLine(_ data: Data) -> Bool {
        data.split(separator: newline).contains(where: isPlain)
    }

    /// `data` with each plain line sealed and every other byte as it was,
    /// a trailing line without its newline included.
    static func resealed(_ data: Data, with manager: EncryptionManager) throws -> Data {
        let lines = try data.split(separator: newline, omittingEmptySubsequences: false).map { line in
            try isPlain(line) ? manager.encrypt(line).base64EncodedData() : line
        }
        return Data(lines.joined(separator: [newline]))
    }

    /// Rewrites the file at `url` with every plain line sealed, atomically
    /// and with `BackupProtection.appendable`, the class it was created
    /// with. True once the file read back holds no plain line; a file with
    /// none is not rewritten. Throws when it cannot be read, sealed or
    /// written.
    static func resealFile(at url: URL, with manager: EncryptionManager) throws -> Bool {
        let data = try Data(contentsOf: url)
        guard hasPlainLine(data) else { return true }
        try resealed(data, with: manager).write(to: url, options: [.atomic, BackupProtection.appendable])
        return try !hasPlainLine(Data(contentsOf: url))
    }
}
