// How long a test waits for background work before it gives up.

@testable import Emuqu
import MachO
import XCTest

/// How long a test waits for background work before it gives up. The
/// deadlines in this target were written for a plain run; under Thread
/// Sanitizer every access is instrumented and the whole suite shares one
/// process, so the same work can take many times longer and a deadline sized
/// for a plain run fails a correct test. `s(_:)` widens a deadline on a
/// sanitized run and leaves it as written otherwise. Only a wait for
/// something that should happen is widened; a wait asserting that something
/// does not happen (an inverted expectation) keeps its window.
enum TestTiming {
    /// The widening on a sanitized run.
    static let sanitizedScale: Double = 10

    /// Whether this process runs under Thread Sanitizer:
    /// `check_thread_sanitizer.sh` hands the runner `TSAN_OPTIONS`, and an
    /// Xcode run with the sanitizer on loads its runtime.
    static let isSanitized: Bool = {
        if ProcessInfo.processInfo.environment["TSAN_OPTIONS"] != nil { return true }
        for index in 0 ..< _dyld_image_count() {
            if let name = _dyld_get_image_name(index), String(cString: name).contains("clang_rt.tsan") { return true }
        }
        return false
    }()

    /// `seconds` as written, widened on a sanitized run.
    static func s(_ seconds: TimeInterval) -> TimeInterval {
        isSanitized ? seconds * sanitizedScale : seconds
    }
}
