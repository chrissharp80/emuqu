// An object a test case builds on first use and drops in `tearDown`.

@testable import Emuqu
import MachO
import XCTest

/// An object a test case builds on first use and drops in `tearDown`.
///
/// XCTest keeps every test case it ran until the whole run ends, so an object
/// a test case stores (a collector, a sync manager, a view model) stays
/// alive through every later test and keeps reacting to the process's
/// notices: archive changes, re-upload requests, account changes. Built and
/// held here, it goes when its test does (`release()`).
final class TestOwned<Value: AnyObject> {
    private var value: Value?

    /// The held object, built by `build` when there is none.
    func callAsFunction(_ build: () -> Value) -> Value {
        if let value { return value }
        let built = build()
        value = built
        return built
    }

    /// Drop the held object; the next use builds another.
    func release() {
        value = nil
    }
}
