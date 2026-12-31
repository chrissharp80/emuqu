// The profile fields that can be filled from Apple Health.

import Foundation

/// A profile field the "Fill from Apple Health" action can set.
enum HealthProfileField: String, Codable, CaseIterable {
    case birthday, biologicalSex, bodyWeight
}
