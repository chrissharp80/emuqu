import Foundation
import os

/// What one call of a model-callable action may change, and whether the user
/// confirms it first. Every `.action` entry declares one, so an action cannot
/// be added to the catalog without saying how its changes reach the user's
/// data.
///
/// A tool call is never the user's consent: text the model read (a web
/// result, a route or road name, a pasted email) can steer which tools it
/// calls. A change needs the user's confirmation (`DestructiveActionContext.gate`)
/// when it saves content the model supplied, or removes, overwrites, stops or
/// silences something the user set up or recorded. Only a change that loses
/// nothing and that the user undoes with one tap runs without it, and says why.
enum ActionWrite: Sendable, Equatable {
    /// Reads or looks something up; nothing the user keeps changes.
    case readOnly
    /// Every call that changes something passes `DestructiveActionContext.gate`
    /// first. `FactResolverRegistry` checks that it did.
    case confirmed
    /// Changes something without asking, for the stated reason.
    case unconfirmed(reason: String)

    /// Whether a call with this write changes what the user keeps or the app's state.
    var changesSomething: Bool { self != .readOnly }
}

/// An action's `ActionWrite`, for the whole action or per value of the
/// argument that picks the operation.
enum ActionWritePolicy: Sendable {
    case uniform(ActionWrite)
    /// One `ActionWrite` per value of the `selector` argument. A call whose
    /// value is not listed is refused before the action runs.
    case byOperation(selector: String, [String: ActionWrite])

    static let readOnly = ActionWritePolicy.uniform(.readOnly)
    static let confirmed = ActionWritePolicy.uniform(.confirmed)

    /// The `ActionWrite` for a call with `args`, or nil when the policy does
    /// not cover the operation it names.
    func write(for args: [String: String]) -> ActionWrite? {
        switch self {
        case .uniform(let write):
            write
        case .byOperation(let selector, let writes):
            args[selector].flatMap { writes[$0.trimmingCharacters(in: .whitespaces).lowercased()] }
        }
    }

    /// The operation a call with `args` names, as the policy reads it; nil
    /// for a uniform policy or a call that names none.
    func operation(in args: [String: String]) -> String? {
        guard case .byOperation(let selector, _) = self else { return nil }
        return args[selector].map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    }

    /// Every operation the policy names with its `ActionWrite`; a uniform
    /// policy has one, under "".
    var operations: [String: ActionWrite] {
        switch self {
        case .uniform(let write): ["": write]
        case .byOperation(_, let writes): writes
        }
    }
}

/// Whether the confirmation step ran during the action call resolving on
/// this task. `DestructiveActionContext.gate` records each time it is asked.
final class ConfirmationConsult: Sendable {
    private let consulted = OSAllocatedUnfairLock(initialState: false)

    var wasConsulted: Bool { consulted.withLock { $0 } }

    func record() {
        consulted.withLock { $0 = true }
    }
}

enum ConfirmationAudit {
    /// The consult log of the `.confirmed` action call resolving on this
    /// task, nil outside one.
    @TaskLocal static var current: ConfirmationConsult?

    /// Whether `value`, returned by a `.confirmed` action without the
    /// confirmation step running, says it changed something: anything but
    /// a missing value or a record saying `changed: false`.
    static func claimsChange(_ value: FactValue) -> Bool {
        switch value {
        case .missing: return false
        case .record(let fields):
            if case .boolean(false)? = fields["changed"] { return false }
            return true
        default: return true
        }
    }

    /// The reply for a call that changed nothing because nothing needed
    /// changing, which a `.confirmed` action may give without asking.
    static func unchanged(_ note: String, _ fields: [String: FactValue] = [:]) -> FactValue {
        .record(fields.merging(["changed": .boolean(false), "note": .string(note)]) { _, new in new })
    }
}
