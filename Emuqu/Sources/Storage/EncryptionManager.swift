import CryptoKit
import Foundation
import os
import Security

/// Manages encryption for sensitive health data at rest.
/// Uses AES-GCM encryption with versioned keys stored in the Keychain.
///
/// Key versioning enables safe key rotation: new data is encrypted with the
/// current key version, while old data can still be decrypted using its
/// original key. The version byte is prepended to encrypted output.
///
/// Wire format (v2+): [0x46, 0x52 (magic "FR")] [version: UInt8] [nonce + ciphertext + tag: AES-GCM combined]
/// Legacy format (v1): [version: UInt8] [nonce + ciphertext + tag: AES-GCM combined]
///   or bare:          [nonce + ciphertext + tag: AES-GCM combined]
///
/// ## Keyring
///
/// Version 1 is a keyring, not one key: every key that has sealed data is
/// kept, each under a Keychain account of its own (its id), and a blob opens
/// with whichever key authenticates it (AES-GCM fails closed, so trying each
/// is safe). New data is sealed with the primary key
/// (`primaryAccount(among:)`). A key is minted only when the device holds
/// none, and always under a new account, so a key restored or migrated later
/// under the original account (`legacyAccount`) joins the ring beside it and
/// neither replaces the other. Keys are never deleted.
///
/// ## Key Rotation Procedure
///
/// 1. Increment ``currentKeyVersion`` (e.g. 1 → 2). A new 256-bit key is
///    auto-generated in the Keychain under account `session-encryption-key-v2`.
/// 2. New writes use the new key automatically. Old data remains readable
///    because ``decrypt(_:)`` reads the version byte and loads the matching
///    key (it never creates one).
/// 3. To migrate existing files, call ``reEncryptIfNeeded(_:)`` on each
///    encrypted blob — it returns re-encrypted data if the version differs,
///    or nil if already current. Nothing in the app calls it yet: a rotation
///    must add the pass that walks the session and backup files.
/// 4. Once all files are migrated, the old Keychain entry can optionally be
///    deleted via `SecItemDelete` with the old account name, but leaving it
///    is harmless (in case a backup restore brings back old data).
final class EncryptionManager: Sendable {
    static let shared = EncryptionManager(keyStore: .keychain)

    // MARK: - Key Versioning

    /// Current key version used for new encryption operations.
    /// Increment this when rotating keys and store the new key under the new account name.
    static let currentKeyVersion: UInt8 = 1

    /// Magic prefix bytes ("FR" for Emuqu) used to unambiguously identify
    /// the new versioned format vs. legacy data where the first byte could be a random nonce byte.
    private static let magicPrefix: [UInt8] = [0x46, 0x52]

    /// Keychain service identifier (shared across all key versions)
    private let keychainService = AppConfig.keychainService

    /// In-memory memo of the symmetric key per version. The key is immutable for
    /// the process lifetime, so after the first successful keychain read we reuse
    /// it instead of a keychain IPC round-trip on EVERY decrypt. A cold dashboard
    /// load decrypts ~35 sessions; without this they serialized on 35 keychain
    /// fetches (a real cold-start cost). The lock also serializes key creation,
    /// so two first-launch writers cannot each mint a key. The KEYCHAIN remains the
    /// source of truth — a relaunch re-reads it, and only a value we actually
    /// retrieved/created is cached, so a locked-device failure still propagates
    /// and is never memoized.
    private let cachedKeys = OSAllocatedUnfairLock<[UInt8: SymmetricKey]>(initialState: [:])

    /// Keychain account name for a specific key version
    private func keychainAccount(for version: UInt8) -> String {
        if version == 1 {
            // Version 1 uses the original account name for backward compatibility
            return "session-encryption-key"
        }
        return "session-encryption-key-v\(version)"
    }

    /// Where the version-1 keys are kept (`KeyStore`).
    private let keyStore: KeyStore

    /// The version-1 keys read or minted this process, and when the store
    /// was last read. Only keys actually read or minted are held, so a locked
    /// Keychain's failure is never memoized.
    private let keyring = OSAllocatedUnfairLock<KeyringState>(initialState: KeyringState())

    /// How soon after a read a blob no held key opens reads the store again,
    /// for a key that arrived since. Bounded, so a run of foreign or legacy
    /// blobs costs one Keychain read, not one each.
    private let keyRefreshInterval: TimeInterval

    init(keyStore: KeyStore, keyRefreshInterval: TimeInterval = EncryptionConstants.keyRefreshInterval) {
        self.keyStore = keyStore
        self.keyRefreshInterval = keyRefreshInterval
    }

    // MARK: - Public API

    /// Encrypt data using AES-GCM with the current key version.
    /// - Parameter data: Plain data to encrypt
    /// - Returns: Versioned encrypted data: [magic "FR"] + [version byte] + [nonce + ciphertext + tag]
    func encrypt(_ data: Data) throws -> Data {
        let version = Self.currentKeyVersion
        let key = try sealingKey()
        let sealedBox = try AES.GCM.seal(data, using: key)

        guard let combined = sealedBox.combined else {
            throw EncryptionError.encryptionFailed
        }

        // Prepend magic prefix + version byte
        var versioned = Data(Self.magicPrefix)
        versioned.append(version)
        versioned.append(combined)
        return versioned
    }

    /// Decrypt data encrypted with encrypt().
    /// Supports both versioned (version byte prefix) and legacy (unversioned) formats.
    /// - Parameter encryptedData: Versioned or legacy encrypted data
    /// - Returns: Original plain data
    ///
    /// A bare legacy blob whose first nonce bytes happen to read as a version
    /// byte (1-127) or as the "FR" magic parses as framed; when that reading
    /// fails, the whole blob is tried as bare with the v1 key before giving up.
    /// AES-GCM authentication makes a wrong reading fail rather than return
    /// wrong bytes, and when both fail the first reading's error is thrown.
    func decrypt(_ encryptedData: Data) throws -> Data {
        try openReportingVersion(encryptedData).plaintext
    }

    /// The plaintext, and the key version that actually opened it: the
    /// version the blob's prefix names, or 1 when the framed reading failed
    /// and the whole blob opened as bare legacy data.
    private func openReportingVersion(_ encryptedData: Data) throws -> (plaintext: Data, version: UInt8) {
        let (version, payload) = extractVersion(from: encryptedData)
        do {
            return (try openSealed(payload, version: version), version)
        } catch {
            guard payload.count < encryptedData.count else { throw error }
            return (try openAsBare(encryptedData, otherwise: error), 1)
        }
    }

    /// The whole blob opened as bare legacy data with the v1 key, or
    /// `framedError` (the framed reading's failure) when that fails too.
    private func openAsBare(_ blob: Data, otherwise framedError: Error) throws -> Data {
        do {
            return try openSealed(blob, version: 1)
        } catch {
            throw framedError
        }
    }

    private func openSealed(_ combined: Data, version: UInt8) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: combined)
        guard version != Self.currentKeyVersion else { return try openWithKeyring(box) }
        return try AES.GCM.open(box, using: try loadKey(version: version))
    }

    /// Check if encryption is available (current key version)
    var isAvailable: Bool {
        do {
            _ = try sealingKey()
            return true
        } catch {
            return false
        }
    }

    /// Re-encrypt data from any key version to the current key version.
    /// Returns nil if the data is already encrypted with the current version.
    ///
    /// The version that counts is the one whose key opened the blob, not the
    /// one its first bytes appear to name: a bare legacy blob whose random
    /// first nonce byte reads as another version (2-127) opens with the v1
    /// key, so it is already under the current key and is left as it is.
    /// - Parameter encryptedData: Previously encrypted data (any version)
    /// - Returns: Re-encrypted data with current key version, or nil if already current
    func reEncryptIfNeeded(_ encryptedData: Data) throws -> Data? {
        let (version, _) = extractVersion(from: encryptedData)
        guard version != Self.currentKeyVersion else { return nil }

        // Decrypt with the key that opens it; re-encrypt only off an old key.
        let opened = try openReportingVersion(encryptedData)
        guard opened.version != Self.currentKeyVersion else { return nil }
        return try encrypt(opened.plaintext)
    }

    // MARK: - Version Extraction

    /// Extract key version from encrypted data.
    ///
    /// Three formats are supported (newest to oldest):
    /// 1. Magic-prefixed: [0x46, 0x52, version, AES-GCM combined...] — current format
    /// 2. Version-prefixed (legacy v1): [version(1-127), AES-GCM combined...] — old format
    /// 3. Bare (legacy v0): [AES-GCM combined...] — original unversioned format
    ///
    /// Detection: if the first two bytes are 0x46, 0x52 ("FR"), it's the new format.
    /// Otherwise fall back to the old heuristic for pre-magic data, and finally bare format.
    /// All legacy paths use version 1 (same key as the original unversioned key).
    private func extractVersion(from data: Data) -> (version: UInt8, payload: Data) {
        guard !data.isEmpty else { return (1, data) }
        if let magic = magicPrefixed(data) { return magic }
        if let legacy = legacyVersionPrefixed(data) { return legacy }
        // Bare legacy format: no version byte, entire data is AES-GCM combined.
        // Use version 1 (same key as the original unversioned key).
        return (1, data)
    }

    /// New format: magic prefix [0x46, 0x52] then a version byte.
    /// Minimum size: 2 (magic) + 1 (version) + 28 (AES-GCM minimum) = 31.
    private func magicPrefixed(_ data: Data) -> (version: UInt8, payload: Data)? {
        guard data.count >= 31,
              data[data.startIndex] == Self.magicPrefix[0],
              data[data.startIndex + 1] == Self.magicPrefix[1] else { return nil }
        return (
            data[data.startIndex + 2],
            data.subdata(in: (data.startIndex + 3) ..< data.endIndex)
        )
    }

    /// Legacy version-prefixed format (pre-magic): first byte 1-127, rest is
    /// valid AES-GCM.
    private func legacyVersionPrefixed(_ data: Data) -> (version: UInt8, payload: Data)? {
        let firstByte = data[data.startIndex]
        guard firstByte >= 1, firstByte <= 127, data.count >= 29 else { return nil }
        let payload = data.subdata(in: (data.startIndex + 1) ..< data.endIndex)
        guard payload.count >= 28 else { return nil }
        return (firstByte, payload)
    }

    // MARK: - Key Management

    /// The key of a version other than the keyring's (`currentKeyVersion`),
    /// under that version's own account; a frame naming a version this
    /// install never had throws `keyNotFound`.
    ///
    /// Errors other than `keyNotFound` (e.g. errSecInteractionNotAllowed when
    /// the device is locked) propagate and are NOT cached, so a later unlocked
    /// call re-tries the keychain. We must never silently create a new key
    /// when the old one is just temporarily inaccessible.
    /// Decryption only ever reads keys. Creating one for whatever version
    /// byte a blob carries would store a new random key for every corrupt or
    /// bare legacy file, and that key could never open it.
    ///
    /// The Keychain round-trips run outside the lock, so a thread decrypting
    /// with a cached key (the main thread, on a cold dashboard) never waits
    /// behind another thread's Keychain IPC. Two threads that miss together
    /// both read the same stored key; the first to store it wins.
    private func loadKey(version: UInt8) throws -> SymmetricKey {
        if let cached = cachedKeys.withLock({ $0[version] }) { return cached }
        let account = keychainAccount(for: version)
        let key = SymmetricKey(data: try retrieveKeyFromKeychain(account: account))
        Self.makeKeyMigratable(account: account)
        return cachedKeys.withLock { cache in
            if let existing = cache[version] { return existing }
            cache[version] = key
            return key
        }
    }

    /// Not `ThisDeviceOnly`. The session files this key encrypts are in the
    /// device backup, and a this-device-only key is not: restored to a new
    /// phone, every night was listed and none could be opened, while a fresh
    /// key was minted over them. Without the suffix the key moves with an
    /// encrypted or iCloud backup and with a phone-to-phone transfer, next to
    /// the files it opens. It still never leaves the device in the clear.
    static var keyAccessibility: CFString { kSecAttrAccessibleAfterFirstUnlock }

    /// Keys stored by earlier builds were this-device-only. Their accessibility
    /// is updated in place on first use — the key bytes do not change — so the
    /// next backup carries them. A failure is harmless and retried next launch.
    static func makeKeyMigratable(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppConfig.keychainService,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let update: [String: Any] = [kSecAttrAccessible as String: Self.keyAccessibility]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound {
            debugLog("[Encryption] could not make the local key migratable: \(status)", level: .warning)
        }
    }

    /// Distinguishes "key genuinely absent" from "keychain temporarily
    /// inaccessible" (e.g. device locked → errSecInteractionNotAllowed). Only
    /// `keyNotFound` should trigger key creation; all other errors must
    /// propagate to avoid overwriting an existing key with a new one.
    private func retrieveKeyFromKeychain(account: String) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let keyData = result as? Data {
            return keyData
        }
        if status == errSecItemNotFound {
            throw EncryptionError.keyNotFound
        }
        throw EncryptionError.keychainError(status)
    }

    // MARK: - Errors

    enum EncryptionError: Error, LocalizedError {
        case encryptionFailed
        case decryptionFailed
        case keyNotFound
        case keychainError(OSStatus)

        /// Reaches Settings through the sync error line, so it is localized.
        var errorDescription: String? {
            let bundle = LanguageManager.appBundle
            return switch self {
            case .encryptionFailed:
                String(localized: "Failed to encrypt data", bundle: bundle)
            case .decryptionFailed:
                String(localized: "Failed to decrypt data", bundle: bundle)
            case .keyNotFound:
                String(localized: "Encryption key not found in keychain", bundle: bundle)
            case let .keychainError(status):
                String(localized: "Keychain error: \(Int(status))", bundle: bundle)
            }
        }
    }
}

// MARK: - Keyring (key version 1)

extension EncryptionManager {
    /// One version-1 key and the Keychain account it is stored under, which
    /// is its id.
    struct StoredKey: Sendable {
        let account: String
        let key: SymmetricKey
    }

    /// Where the version-1 keys live: the Keychain in the app; tests hold
    /// them in memory.
    struct KeyStore: Sendable {
        /// Every version-1 key held; throws when the store refuses the read
        /// (a Keychain locked before the first unlock), which is not "none".
        let read: @Sendable () throws -> [StoredKey]
        /// Adds a new key under an account of its own and returns it.
        let add: @Sendable () throws -> StoredKey

        static let keychain = KeyStore(read: { try EncryptionManager.keychainRing() }, add: { try EncryptionManager.mintInKeychain() })
    }

    /// The ring held in memory, and when the store was last read.
    struct KeyringState: Sendable {
        var keys: [StoredKey] = []
        var lastRead: Date?
    }

    /// The account the original single key was stored under, and still is on
    /// every install from before the keyring. A restored Keychain brings a key
    /// back under it.
    static let legacyAccount = "session-encryption-key"

    /// Accounts of keys minted for the ring: each new key gets its own, so
    /// none is ever written over another.
    static let ringAccountPrefix = "session-encryption-key-id-"

    /// Which held key seals new data: the original account's when present
    /// (every older install keeps sealing as it did), otherwise the lowest
    /// ring account, so the choice does not change between launches. Nil when
    /// none is held.
    static func primaryAccount(among accounts: [String]) -> String? {
        if accounts.contains(legacyAccount) { return legacyAccount }
        return accounts.filter { $0.hasPrefix(ringAccountPrefix) }.min()
    }

    /// The primary key, read from the store on first use and minted under
    /// an account of its own only when the store holds none. A locked store
    /// throws and mints nothing. Minting is serialized, so two first writers
    /// share one key.
    func sealingKey() throws -> SymmetricKey {
        if let key = Self.primaryKey(in: keyring.withLock { $0.keys }) { return key }
        if let key = Self.primaryKey(in: try readStore()) { return key }
        return try keyring.withLock { ring in
            if let key = Self.primaryKey(in: ring.keys) { return key }
            let minted = try keyStore.add()
            ring.keys.append(minted)
            debugLog("[Encryption] minted a key under its own account; any key restored later is kept beside it")
            return minted.key
        }
    }

    /// Opens a version-1 box with whichever held key authenticates it, the
    /// primary first. When none does, and the store was not read in the last
    /// `keyRefreshInterval`, it is read again: a key that arrived since (a
    /// restored or migrated Keychain item) joins the ring and is tried.
    /// Throws `keyNotFound` when no key is held at all, the store's error when
    /// it refuses the read, and an authentication failure otherwise.
    func openWithKeyring(_ box: AES.GCM.SealedBox, now: Date = Date()) throws -> Data {
        let state = keyring.withLock { $0 }
        if let opened = Self.open(box, withAnyOf: state.keys) { return opened }
        let stale = state.lastRead.map { now.timeIntervalSince($0) >= keyRefreshInterval } ?? true
        let held = stale ? try readStore(now: now) : state.keys
        guard !held.isEmpty else { throw EncryptionError.keyNotFound }
        let arrived = held.filter { key in !state.keys.contains { $0.account == key.account } }
        if let opened = Self.open(box, withAnyOf: arrived) { return opened }
        throw CryptoKitError.authenticationFailure
    }

    /// Reads the store and adds what it holds to the ring; the whole ring.
    private func readStore(now: Date = Date()) throws -> [StoredKey] {
        let held = try keyStore.read()
        return keyring.withLock { ring in
            for key in held where !ring.keys.contains(where: { $0.account == key.account }) {
                ring.keys.append(key)
            }
            ring.lastRead = now
            return ring.keys
        }
    }

    private static func primaryKey(in keys: [StoredKey]) -> SymmetricKey? {
        guard let account = primaryAccount(among: keys.map(\.account)) else { return nil }
        return keys.first { $0.account == account }?.key
    }

    /// The plaintext from the first of `keys`, primary first, whose key
    /// authenticates `box`; nil when none does.
    private static func open(_ box: AES.GCM.SealedBox, withAnyOf keys: [StoredKey]) -> Data? {
        let primary = primaryAccount(among: keys.map(\.account))
        let ordered = keys.filter { $0.account == primary } + keys.filter { $0.account != primary }
        for stored in ordered {
            do {
                return try AES.GCM.open(box, using: stored.key)
            } catch {
                // A key that does not authenticate the box fails closed; the next is tried.
                continue
            }
        }
        return nil
    }

    /// Every version-1 key in the Keychain: the original account's and each
    /// ring account's. `errSecItemNotFound` is none; any other failure (a
    /// locked device) throws rather than reading as none, so it never leads
    /// to a mint. The original account's key is made backup-eligible on read
    /// (`makeKeyMigratable`).
    static func keychainRing() throws -> [StoredKey] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppConfig.keychainService,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw EncryptionError.keychainError(status) }
        let keys = items.compactMap(storedKey(from:))
        if keys.contains(where: { $0.account == legacyAccount }) { makeKeyMigratable(account: legacyAccount) }
        return keys
    }

    private static func storedKey(from item: [String: Any]) -> StoredKey? {
        guard let account = item[kSecAttrAccount as String] as? String,
              account == legacyAccount || account.hasPrefix(ringAccountPrefix),
              let data = item[kSecValueData as String] as? Data else { return nil }
        return StoredKey(account: account, key: SymmetricKey(data: data))
    }

    /// A new key under a new ring account, backup-eligible
    /// (`keyAccessibility`) and kept on this device's Keychain only (not
    /// synchronizable, as the original key). Nothing is deleted first.
    static func mintInKeychain() throws -> StoredKey {
        let key = SymmetricKey(size: .bits256)
        let account = ringAccountPrefix + UUID().uuidString
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppConfig.keychainService,
            kSecAttrAccount as String: account,
            kSecValueData as String: key.withUnsafeBytes { Data($0) },
            kSecAttrAccessible as String: keyAccessibility
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw EncryptionError.keychainError(status) }
        return StoredKey(account: account, key: key)
    }
}

extension EncryptionManager {
    /// The JSON held in a file that is sealed with `encrypt`.
    ///
    /// Files written as plain JSON by builds that did not seal them start
    /// with `{` or `[` and are returned as they are; the caller's next write
    /// replaces them sealed. Sealed bytes start with the `FR` framing, so the
    /// two can never be confused.
    func openStoredJSON(_ stored: Data) throws -> Data {
        guard let first = stored.first, first != UInt8(ascii: "{"), first != UInt8(ascii: "[") else {
            return stored
        }
        return try decrypt(stored)
    }
}

/// Seals and opens the local JSON files that hold health, location or
/// profile data with the app's key, as the session archive is. `app` uses
/// `EncryptionManager`; tests pass closures that fail as a locked keychain
/// does.
struct JSONFileSeal: Sendable {
    /// Seals bytes for the disk; throws when no key can be read or made.
    let seal: @Sendable (Data) throws -> Data
    /// The JSON in stored bytes: sealed bytes opened, plain JSON written by a
    /// build that did not seal the file passed through as it is.
    let open: @Sendable (Data) throws -> Data

    /// `value` encoded with `encoder`, then sealed.
    func sealJSON(_ value: some Encodable, with encoder: JSONEncoder) throws -> Data {
        try seal(encoder.encode(value))
    }

    /// The `T` held in `stored`, opened, then decoded with `decoder`.
    func openJSON<T: Decodable>(_ type: T.Type, from stored: Data, with decoder: JSONDecoder) throws -> T {
        try decoder.decode(type, from: open(stored))
    }

    /// Whether `error`, thrown by `seal` or `open`, is the keychain refusing
    /// the key for now (the device has not been unlocked since it started),
    /// so a sealed file may be intact and opens later. A key that is not
    /// there at all, or bytes that fail authentication, are not: this
    /// install can never open those bytes.
    static func isKeyLocked(_ error: any Error) -> Bool {
        if case .keychainError? = error as? EncryptionManager.EncryptionError { return true }
        return false
    }
}
