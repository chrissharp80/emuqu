import Foundation

/// What the ground was like under a walk, hike or run. Grass costs more
/// oxygen than road at the same speed, and trail more again.
enum WorkoutSurface: String, Codable, Sendable, CaseIterable { case road, grass, trail }

/// What the person told the app about a walk, hike or run that changes its
/// oxygen cost: the surface, a carried pack and trekking poles. Each is nil
/// until answered; an untouched workout stores no tags at all.
struct WorkoutEffortTags: Codable, Equatable, Sendable {
    var surface: WorkoutSurface?
    var packKg: Double?
    var usedPoles: Bool?
}

extension WorkoutEffortTags {
    /// No question answered.
    var isEmpty: Bool { surface == nil && packKg == nil && usedPoles == nil }
}

extension WorkoutSurface {
    /// The surface's name on its picker.
    var localizedName: String {
        switch self {
        case .road: String(localized: "Road", bundle: LanguageManager.appBundle)
        case .grass: String(localized: "Grass", bundle: LanguageManager.appBundle)
        case .trail: String(localized: "Trail", bundle: LanguageManager.appBundle)
        }
    }
}

extension Sport {
    /// The sports the effort tags are asked for: on foot, outdoors.
    var takesEffortTags: Bool {
        switch self {
        case .walk, .hike, .run, .trailRun: true
        case .bike, .indoorBike, .treadmill, .row, .airBike, .crossFit: false
        }
    }
}
