// A completed tool round-trip carried across provider calls.

import Foundation

/// A completed tool round-trip: the tool_use the model emitted, plus the
/// resolved result JSON we sent back. Carried across provider calls so the
/// continuation request includes the full exchange history.
struct ToolExchange: Hashable, Sendable {
    let toolUseID: String
    let toolName: String
    let inputJSON: String   // as emitted by the model
    let resultJSON: String  // serialised FactValue
}
