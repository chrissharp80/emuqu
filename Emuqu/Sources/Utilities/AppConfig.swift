// App identifiers shared with entitlements, the Keychain and container lookups.

import Foundation

/// Centralized app identifiers — single source of truth for strings that appear
/// in entitlements, Keychain queries, and container lookups.
enum AppConfig {
    /// App Group identifier (must match Signing & Capabilities → App Groups)
    static let appGroupIdentifier = "group.com.chrissharp.flowrecovery"

    /// iCloud container identifier (must match CloudKit entitlement)
    static let iCloudContainerIdentifier = "iCloud.com.chrissharp.flowrecovery"

    /// Keychain service for encryption keys
    static let keychainService = "com.chrissharp.flowrecovery.encryption"

    /// Directory name for session archive storage
    static let archiveDirectoryName = "HRVArchive"

    /// Directory name for raw RR backup storage
    static let backupDirectoryName = "RRBackup"

    /// The developer's address: support, privacy questions, reports of AI
    /// output, and the contact third-party map and elevation services ask for.
    static let contactEmail = "chrissharp80@gmail.com"

    /// A `mailto:` link to `contactEmail`.
    static func contactMailURL(subject: String, body: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = contactEmail
        components.queryItems = [URLQueryItem(name: "subject", value: subject)]
            + (body.map { [URLQueryItem(name: "body", value: $0)] } ?? [])
        return components.url
    }

    /// Resolves the shared App Group container URL, falling back to Documents.
    static func sharedContainerURL() -> URL {
        resolvedSharedContainerURL
    }

    /// Resolved once per process: the container does not move while the app
    /// runs, and a fallback is logged once instead of on every call.
    private static let resolvedSharedContainerURL: URL = resolveSharedContainerURL()

    /// NSLog, not `debugLog`: `DebugLogger`'s initialiser resolves its log
    /// file through `sharedContainerURL()`, so routing this through the
    /// logger would re-enter that initialiser and hang the launch.
    private static func resolveSharedContainerURL() -> URL {
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) {
            return container
        }
        // Not `urls(...)[0]`: iOS guarantees a Documents
        // URL exists, but the docs allow `urls(for:in:)` to return an
        // empty array if the search location can't be resolved. A
        // crash here would be catastrophic (called from app start /
        // archive paths), so fall back to a tmp URL on the impossible
        // path rather than trap.
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            NSLog("[AppConfig] App Group container %@ unavailable; using Documents", appGroupIdentifier)
            return docs
        }
        NSLog("[AppConfig] App Group container %@ and Documents unavailable; using the temporary directory", appGroupIdentifier)
        return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }
}
