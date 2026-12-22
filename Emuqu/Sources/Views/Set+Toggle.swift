// Toggling one member in or out of a set.

import SwiftUI

extension Set {
    /// Removes `member` when present, inserts it otherwise — what a tap on a
    /// tag chip does to the selection.
    mutating func toggle(_ member: Element) {
        if contains(member) {
            remove(member)
        } else {
            insert(member)
        }
    }
}
