// One recent workout as a training snapshot keeps it.

import Foundation

/// Lightweight workout snapshot for storing with session
struct WorkoutSnapshot: Codable {
    let date: Date
    let type: String
    let durationMinutes: Double
    /// The workout's load on the user's scale (`userScaledLoad`), stored
    /// under its original name.
    let trimp: Double
}
