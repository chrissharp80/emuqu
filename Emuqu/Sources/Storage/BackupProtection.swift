// The data-protection classes backup files are written with.

import CryptoKit
import Foundation

/// The protection classes backup files are written with. The app has no
/// data-protection entitlement, so a write that names no class gets
/// until-first-unlock; every write here names its class explicitly anyway.
enum BackupProtection {
    /// Sealed one-shot files, and every file appended to while the device
    /// may be locked (headers, points, the index, workout streams): readable
    /// and writable from the first unlock after a boot.
    static let appendable: Data.WritingOptions = .completeFileProtectionUntilFirstUserAuthentication
    /// `appendable` as a file attribute, for folders and the migration walk.
    static let appendableClass = FileProtectionType.completeUntilFirstUserAuthentication
    /// A whole file written in plain JSON because the key was out of reach.
    /// It can be created while the device is locked, which is when that
    /// happens, and once closed it is unreadable until the next unlock.
    static let plaintext: Data.WritingOptions = .completeFileProtectionUnlessOpen
}
