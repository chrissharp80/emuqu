// What a test sets or requires of the host before it runs: the app's
// language, and the encryption key.

@testable import Emuqu
import MachO
import XCTest

extension XCTestCase {
    /// Sets the app's language to English for the rest of this test and
    /// registers a teardown that puts the previous choice back.
    ///
    /// Copy reaches the screen through `LanguageManager.appBundle`, which
    /// follows the host's language unless the user picked one. A test that
    /// asserts English text, or renders a snapshot reference recorded in
    /// English, calls this first so it passes on a host set to any language.
    @MainActor
    func pinEnglishLanguage() {
        guard LanguageManager.appLocale.language.languageCode != .english else { return }
        let original = AppLanguage.current
        LanguageManager.shared.setLanguage(.en)
        addTeardownBlock { @MainActor in LanguageManager.shared.setLanguage(original) }
    }

    /// Fails the test, and stops it, when the app's encryption key is out of
    /// reach. Every runner is expected to have it
    /// (`EncryptionManagerTests.testIsAvailable`), so this is a failure, not
    /// a skip: an assertion behind `if EncryptionManager.shared.isAvailable`
    /// passed silently on a runner without the key, and `XCTSkip` would hide
    /// the same thing behind the skip budget.
    func requireEncryptionKey(file: StaticString = #filePath, line: UInt = #line) throws {
        let available: Bool? = EncryptionManager.shared.isAvailable ? true : nil
        _ = try XCTUnwrap(available, "The encryption key is unavailable on this runner", file: file, line: line)
    }
}
