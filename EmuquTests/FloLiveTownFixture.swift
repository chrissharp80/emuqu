import CoreLocation
@testable import Emuqu
import Foundation
import simd

/// A small town of named streets and a workout through it, built in code
/// for the live tooling checks: the streets as the Overpass reply the road
/// graph reads, a sample a second along the route, earlier passes of the
/// same route, and what the geometry says at any second (the street, the
/// nearest and next cross streets, the turns ahead).
struct FloLiveTownFixture {
    /// A street through its points in metres east and north of the origin;
    /// every crossing with another street is one of its points.
    struct Street {
        let name: String
        let points: [SIMD2<Double>]
        var highway = "residential"
        /// False for a way OpenStreetMap has no name for (a forest track):
        /// `name` is then only the fixture's handle for it.
        var named = true
    }

    /// One straight stretch of the route along a street.
    struct Leg {
        let street: String
        let from: SIMD2<Double>
        let to: SIMD2<Double>
        var length: Double { simd_distance(from, to) }
    }

    let name: String
    let origin: CLLocationCoordinate2D
    let streets: [Street]
    let legs: [Leg]
    /// Metres a second on the route, earlier passes slower by their factor.
    let speed: Double
    let units: UnitsPreference
    /// Deterministic GPS scatter in metres, 0 for clean fixes.
    let gpsNoise: Double
    var sport = "Run"

    var length: Double { legs.map(\.length).reduce(0, +) }

    // MARK: - Geometry

    func coordinate(_ point: SIMD2<Double>) -> CLLocationCoordinate2D {
        let perLon = UnitConstants.metersPerDegreeLatitude * cos(origin.latitude * .pi / 180)
        return CLLocationCoordinate2D(latitude: origin.latitude + point.y / UnitConstants.metersPerDegreeLatitude, longitude: origin.longitude + point.x / perLon)
    }

    /// The leg, its index and the point `distance` metres along the route.
    func place(at distance: Double) -> (leg: Leg, index: Int, point: SIMD2<Double>) {
        var start = 0.0
        for (index, leg) in legs.enumerated() {
            if distance <= start + leg.length || index == legs.count - 1 {
                let fraction = min(max((distance - start) / leg.length, 0), 1)
                return (leg, index, leg.from + (leg.to - leg.from) * fraction)
            }
            start += leg.length
        }
        return (legs[0], 0, legs[0].from)
    }

    /// Where along the route each leg starts.
    var legStarts: [Double] {
        legs.indices.map { index in legs.prefix(index).map(\.length).reduce(0, +) }
    }

    /// The points of `street` where another street crosses it, with that street.
    func crossings(on street: String) -> [(point: SIMD2<Double>, street: String)] {
        guard let own = streets.first(where: { $0.name == street }) else { return [] }
        return own.points.flatMap { point in
            streets.filter { $0.name != street && $0.points.contains { simd_distance($0, point) < 0.5 } }.map { (point, $0.name) }
        }
    }

    func isNamed(_ street: String) -> Bool {
        streets.first { $0.name == street }?.named ?? false
    }

    /// The nearest crossing on the current street, and the next one ahead on the current leg with its distance.
    func crossStreets(at distance: Double) -> (nearest: String?, ahead: (name: String, meters: Double)?) {
        let (leg, _, point) = place(at: distance)
        let crossings = crossings(on: leg.street)
        let nearest = crossings.filter { isNamed($0.street) }.min { simd_distance($0.point, point) < simd_distance($1.point, point) }?.street
        let direction = simd_normalize(leg.to - leg.from)
        let ahead = crossings.map { ($0.street, simd_dot($0.point - point, direction)) }.filter { $0.1 > 1 }.min { $0.1 < $1.1 }
        return (nearest, ahead.map { (name: $0.0, meters: $0.1) })
    }

    /// The turns from leg to leg after the current one: where, which way, onto which street.
    func turnsAhead(at distance: Double) -> [(meters: Double, direction: String, onto: String)] {
        let index = place(at: distance).index
        return legs.indices.dropFirst(index + 1).map { next in
            let before = legs[next - 1].to - legs[next - 1].from, after = legs[next].to - legs[next].from
            let cross = before.x * after.y - before.y * after.x
            return (legStarts[next] - distance, cross > 0 ? "left" : "right", legs[next].street)
        }
    }

    // MARK: - The streets as Overpass data

    func overpass() -> Data {
        var nodeIDs: [String: Int] = [:]
        var nodes: [String] = []
        func nodeID(_ point: SIMD2<Double>) -> Int {
            let key = "\(Int(point.x.rounded())),\(Int(point.y.rounded()))"
            if let id = nodeIDs[key] { return id }
            let id = 1_000 + nodeIDs.count
            nodeIDs[key] = id
            let at = coordinate(point)
            nodes.append(#"{"type":"node","id":\#(id),"lat":\#(at.latitude),"lon":\#(at.longitude),"tags":{}}"#)
            return id
        }
        let ways = streets.enumerated().map { index, street in
            let ids = street.points.map(nodeID).map(String.init).joined(separator: ",")
            let geometry = street.points.map { point in coordinate(point) }.map { #"{"lat":\#($0.latitude),"lon":\#($0.longitude)}"# }.joined(separator: ",")
            let name = street.named ? #","name":"\#(street.name)""# : ""
            return #"{"type":"way","id":\#(500 + index),"nodes":[\#(ids)],"geometry":[\#(geometry)],"tags":{"highway":"\#(street.highway)"\#(name)}}"#
        }
        return Data(#"{"version":0.6,"elements":[\#((ways + nodes).joined(separator: ","))]}"#.utf8)
    }

    // MARK: - The workout

    /// One second of a pass of the route at `slower` times the base pace,
    /// the heart rate climbing a beat a minute from `heartRateBase`.
    func rows(slower: Double = 1, heartRateBase: Double = 140, strapSilent: ClosedRange<Int>? = nil) -> [FloLiveScenario.Row] {
        let pace = 1_000 / (speed / slower)
        return (0 ... Int(length / (speed / slower))).map { second in
            let distance = min(Double(second) * speed / slower, length)
            let (leg, _, point) = place(at: distance)
            let at = coordinate(point + noise(second))
            return FloLiveScenario.Row(
                t: second, distanceM: distance, lat: at.latitude, lon: at.longitude, altM: 10, hr: heartRateBase + Double(second) / 60,
                paceSecPerKm: pace, cadenceSpm: 160, gradePercent: 0, road: isNamed(leg.street) ? leg.street : "", strapOk: !(strapSilent?.contains(second) ?? false)
            )
        }
    }

    /// Repeatable error of up to `gpsNoise` metres that drifts over tens of
    /// seconds, as a phone's GPS error does, rather than jumping each fix.
    private func noise(_ second: Int) -> SIMD2<Double> {
        guard gpsNoise > 0 else { return .zero }
        return SIMD2(sin(Double(second) / 17) * gpsNoise, cos(Double(second) / 23) * gpsNoise)
    }

    /// The geometry's answer at a second, as the live harness reads it.
    func truths(for rows: [FloLiveScenario.Row]) -> [FloLiveScenario.Truth] {
        rows.map { row in
            let (leg, _, _) = place(at: row.distanceM)
            let heading = (atan2(leg.to.x - leg.from.x, leg.to.y - leg.from.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
            let turns = turnsAhead(at: row.distanceM).map { FloLiveScenario.Truth.Turn(distanceM: $0.meters, direction: $0.direction, onto: isNamed($0.onto) ? $0.onto : "") }
            return FloLiveScenario.Truth(
                t: row.t, road: isNamed(leg.street) ? leg.street : "", heading: "N", headingDeg: heading, nearestCrossStreet: crossStreets(at: row.distanceM).nearest ?? "",
                nextTurn: turns.first, turnsAhead: turns, kmSplitsSec: [], climbAheadM: nil, onClimb: false
            )
        }
    }

    // MARK: - The towns

    /// Every outdoor world the tooling checks run in.
    static var all: [FloLiveTownFixture] { [harborGrid, harborRide, canalWalk, woodsTrail] }

    /// A grid, run in imperial units on clean GPS: three streets each way, 200 m apart.
    static let harborGrid: FloLiveTownFixture = {
        let xs = ["West Lane": 0.0, "Middle Avenue": 200.0, "East Road": 400.0]
        let ys = ["Dock Street": 0.0, "Market Street": 200.0, "Hill Street": 400.0]
        let streets = xs.map { name, x in Street(name: name, points: ys.values.sorted().map { SIMD2(x, $0) }) }
            + ys.map { name, y in Street(name: name, points: xs.values.sorted().map { SIMD2($0, y) }) }
        let legs = [
            Leg(street: "Dock Street", from: SIMD2(0, 0), to: SIMD2(400, 0)), Leg(street: "East Road", from: SIMD2(400, 0), to: SIMD2(400, 400)),
            Leg(street: "Hill Street", from: SIMD2(400, 400), to: SIMD2(0, 400)), Leg(street: "West Lane", from: SIMD2(0, 400), to: SIMD2(0, 0))
        ]
        return FloLiveTownFixture(
            name: "harbor grid", origin: CLLocationCoordinate2D(latitude: 36.5, longitude: -45), streets: streets, legs: legs, speed: 3, units: .imperial, gpsNoise: 0
        )
    }()

    /// The grid on a bike: 8 m/s, so distances ahead and turns come quicker.
    static let harborRide: FloLiveTownFixture = {
        var ride = harborGrid
        ride = FloLiveTownFixture(
            name: "harbor ride", origin: ride.origin, streets: ride.streets, legs: ride.legs, speed: 8, units: .imperial, gpsNoise: 2, sport: "Bike"
        )
        return ride
    }()

    /// A trail run in the woods: Ridge Trail north, crossed at 300 m by a
    /// forest track with no name and at 500 m by Creek Trail; the run turns
    /// onto the unnamed track. GPS under the trees wanders 8 m.
    static let woodsTrail: FloLiveTownFixture = {
        let streets = [
            Street(name: "Ridge Trail", points: [SIMD2(0, 0), SIMD2(0, 300), SIMD2(0, 500), SIMD2(0, 700)], highway: "path"),
            Street(name: "forest track", points: [SIMD2(-200, 300), SIMD2(0, 300), SIMD2(500, 300)], highway: "track", named: false),
            Street(name: "Creek Trail", points: [SIMD2(-200, 500), SIMD2(0, 500), SIMD2(300, 500)], highway: "path")
        ]
        let legs = [
            Leg(street: "Ridge Trail", from: SIMD2(0, 0), to: SIMD2(0, 300)),
            Leg(street: "forest track", from: SIMD2(0, 300), to: SIMD2(500, 300))
        ]
        return FloLiveTownFixture(
            name: "woods trail", origin: CLLocationCoordinate2D(latitude: 52, longitude: -30), streets: streets, legs: legs, speed: 2.8,
            units: .metric, gpsNoise: 8, sport: "Trail Run"
        )
    }()

    /// A walk in metric units with scattered GPS, along a diagonal canal path
    /// that crosses the grid at its corners, then east and south.
    static let canalWalk: FloLiveTownFixture = {
        let streets = [
            Street(name: "Canal Path", points: [SIMD2(0, 0), SIMD2(250, 250), SIMD2(500, 500)]),
            Street(name: "Lock Street", points: [SIMD2(0, 250), SIMD2(250, 250), SIMD2(500, 250)]),
            Street(name: "Quay Road", points: [SIMD2(0, 500), SIMD2(250, 500), SIMD2(500, 500)]),
            Street(name: "Bridge Avenue", points: [SIMD2(500, 0), SIMD2(500, 250), SIMD2(500, 500)]),
            Street(name: "Mill Avenue", points: [SIMD2(250, 0), SIMD2(250, 250), SIMD2(250, 500)])
        ]
        let legs = [
            Leg(street: "Canal Path", from: SIMD2(0, 0), to: SIMD2(500, 500)),
            Leg(street: "Bridge Avenue", from: SIMD2(500, 500), to: SIMD2(500, 0))
        ]
        return FloLiveTownFixture(
            name: "canal walk", origin: CLLocationCoordinate2D(latitude: -40, longitude: -5), streets: streets, legs: legs, speed: 1.4, units: .metric, gpsNoise: 3
        )
    }()
}
