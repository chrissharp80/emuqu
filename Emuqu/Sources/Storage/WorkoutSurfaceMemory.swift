import CoreLocation
import Foundation

/// The surface last chosen for a walk, hike or run that started in each
/// square of about 500 m, so the next workout starting there is offered it
/// again. The list of start places is location history, so it is sealed
/// with the app's key before it goes into UserDefaults, and is not stored
/// when it cannot be sealed. "Delete All My Data" sweeps the key with the
/// rest of the app's preferences.
struct WorkoutSurfaceMemory {
    let defaults: UserDefaults
    let seal: JSONFileSeal

    /// The app's memory: standard defaults, the app's key.
    static var app: WorkoutSurfaceMemory {
        WorkoutSurfaceMemory(defaults: .standard, seal: .app)
    }

    static let defaultsKey = "FlowRecovery.workout.surfaceByStartPlace"
    /// The places kept; the oldest choice goes first past this.
    static let maximumPlaces = 200

    /// A square of the start grid: about `Cell.sizeMeters` on a side, its
    /// east-west step widened by latitude so squares stay square.
    struct Cell: Codable, Hashable, Sendable {
        let row: Int
        let column: Int

        static let sizeMeters = 500.0
        private static let metersPerDegree = 111_320.0
        private static let rowDegrees = sizeMeters / metersPerDegree

        init(row: Int, column: Int) {
            self.row = row
            self.column = column
        }

        init(_ coordinate: CLLocationCoordinate2D) {
            let row = Int((coordinate.latitude / Self.rowDegrees).rounded(.down))
            self.init(row: row, column: Self.column(of: coordinate.longitude, row: row))
        }

        /// The eight squares around this one, a start just across an edge.
        var neighbors: [Cell] {
            (-1 ... 1).flatMap { dr in (-1 ... 1).map { dc in Cell(row: row + dr, column: column + dc) } }
                .filter { $0 != self }
        }

        private static func column(of longitude: Double, row: Int) -> Int {
            let centerLatitude = (Double(row) + 0.5) * rowDegrees
            let widening = max(cos(centerLatitude * .pi / 180), 0.1)
            return Int((longitude / (rowDegrees / widening)).rounded(.down))
        }
    }

    struct Entry: Codable, Equatable, Sendable {
        let cell: Cell
        let surface: WorkoutSurface
        let chosenAt: Date
    }

    // MARK: Reading and writing

    /// The surface remembered for a start at `coordinate`: its own square's,
    /// else the latest chosen in a square next to it. Nil when none is.
    func surface(near coordinate: CLLocationCoordinate2D) -> WorkoutSurface? {
        Self.rememberedSurface(near: Cell(coordinate), in: storedEntries())
    }

    /// Remembers `surface` for starts in the square of `coordinate`.
    func remember(_ surface: WorkoutSurface, at coordinate: CLLocationCoordinate2D, on date: Date = Date()) {
        let entries = Self.remembering(surface, in: Cell(coordinate), on: date, entries: storedEntries())
        do {
            defaults.set(try seal.sealJSON(entries, with: JSONEncoder()), forKey: Self.defaultsKey)
        } catch {
            debugLog("[WorkoutSurfaceMemory] not stored (it could not be sealed): \(error)", level: .warning)
        }
    }

    /// The stored places; none when nothing is stored or it cannot be opened.
    private func storedEntries() -> [Entry] {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return [] }
        return attempt("workoutSurfaceMemory.load") { try seal.openJSON([Entry].self, from: data, with: JSONDecoder()) } ?? []
    }

    // MARK: Pure rules

    static func rememberedSurface(near cell: Cell, in entries: [Entry]) -> WorkoutSurface? {
        if let own = entries.first(where: { $0.cell == cell }) { return own.surface }
        let around = Set(cell.neighbors)
        return entries.filter { around.contains($0.cell) }.max { $0.chosenAt < $1.chosenAt }?.surface
    }

    /// `entries` with the square's choice replaced by `surface`, the oldest
    /// places dropped past `maximumPlaces`.
    static func remembering(_ surface: WorkoutSurface, in cell: Cell, on date: Date, entries: [Entry]) -> [Entry] {
        let others = entries.filter { $0.cell != cell }.sorted { $0.chosenAt > $1.chosenAt }
        return [Entry(cell: cell, surface: surface, chosenAt: date)] + others.prefix(maximumPlaces - 1)
    }

    /// A surface chosen for a workout that started at `start` is remembered
    /// for that place. One left unchosen stays unchosen: the start screen
    /// offered the remembered one where the person could see it, and a tag
    /// always wins over the activity's default (section 5.3).
    func rememberChoice(in tags: WorkoutEffortTags?, startingAt start: CLLocationCoordinate2D?) {
        guard let start, let chosen = tags?.surface else { return }
        remember(chosen, at: start)
    }
}
