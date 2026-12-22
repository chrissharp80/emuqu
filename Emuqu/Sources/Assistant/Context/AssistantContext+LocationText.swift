// The ambient location as prompt text: place, heading, speed, altitude and
// fix quality, and when a render carrying it is sensitive.

import Foundation

extension AssistantContext {
    /// `imperial` says speed in mph and altitude in feet; otherwise km/h and metres.
    static func ambientLocationBits(_ loc: AmbientLocationSnapshot, imperial: Bool) -> [String] {
        placeBits(loc) + motionBits(loc, imperial: imperial)
    }

    /// Speed in m/s and in the user's road unit.
    static func speedText(_ metersPerSecond: Double, imperial: Bool) -> String {
        imperial
            ? String(format: "speed %.1f m/s (%.1f mph)", metersPerSecond, metersPerSecond * 3_600 / UnitConstants.metersPerMile)
            : String(format: "speed %.1f m/s (%.1f km/h)", metersPerSecond, metersPerSecond * 3.6)
    }

    static func accuracyText(_ meters: Double, imperial: Bool) -> String {
        imperial ? "GPS ±\(Int((meters * UnitConstants.feetPerMeter).rounded())) ft" : "GPS ±\(Int(meters.rounded()))m"
    }

    static func altitudeText(_ meters: Double, imperial: Bool) -> String {
        imperial ? "alt \(Int((meters * UnitConstants.feetPerMeter).rounded())) ft" : "alt \(Int(meters.rounded()))m"
    }

    /// Where the user is, from the most specific name outward.
    private static func placeBits(_ loc: AmbientLocationSnapshot) -> [String] {
        var bits: [String] = []
        if let road = loc.road { bits.append("on \(road)") }
        if let cross = loc.nearestCrossStreet, cross != loc.road { bits.append("near \(cross)") }
        if let locality = loc.locality { bits.append("in \(locality)") }
        if let sub = loc.subdivision, sub != loc.locality { bits.append("(\(sub))") }
        if let admin = loc.administrativeArea { bits.append(admin) }
        if let country = loc.country { bits.append(country) }
        return bits
    }

    /// Heading, speed, altitude, fix quality, and how stale the fix is.
    private static func motionBits(_ loc: AmbientLocationSnapshot, imperial: Bool) -> [String] {
        var bits: [String] = []
        if let cardinal = loc.headingCardinal {
            let degrees = loc.headingDegrees.map { " (\(Int($0.rounded()))°)" } ?? ""
            bits.append("heading \(cardinal)\(degrees)")
        }
        if let speed = loc.speedMS, speed >= 0 { bits.append(speedText(speed, imperial: imperial)) }
        if let alt = loc.altitudeMeters { bits.append(altitudeText(alt, imperial: imperial)) }
        if let acc = loc.accuracyMeters, acc > 0 { bits.append(accuracyText(acc, imperial: imperial)) }
        if let age = loc.ageSeconds { bits.append("(\(age)s old)") }
        return bits
    }

    /// What a render that includes the ambient location carries that not
    /// every provider may see: the location line outside a workout
    /// (`TurnSensitivity.ambientLocation`). Nil when the render has no such
    /// line or a workout is recording, when every consented provider may see
    /// it. A reply produced from that render is marked with it.
    func sensitivity(ofRenderIncludingAmbientLocation included: Bool) -> TurnSensitivity? {
        guard included, liveWorkout == nil, !ambientLocationLines(includeAmbientLocation: true).isEmpty else { return nil }
        return .ambientLocation
    }

    /// The always-on location line.
    ///
    /// Renders whenever the ambient-location cache has data,
    /// workout or not. It is the AI's universal location source; the workout
    /// block still contributes route-topology / climb / weather, but the
    /// basic "where am I" does not depend on a recording being active.
    ///
    /// `includeAmbientLocation` is a privacy gate, not a formatting option: an
    /// on-device render always keeps this line because nothing leaves the phone,
    /// while a cloud-bound render must pass the disclosure-matched check, since
    /// ProviderConsentSheet names ambient location as reaching a cloud provider
    /// during an active workout, not at any time. "Always-on" therefore means
    /// always on DEVICE (see the doc comment on `compactRender`).
    func ambientLocationLines(includeAmbientLocation: Bool) -> [String] {
        guard includeAmbientLocation, let loc = ambientLocation else { return [] }
        let locBits = Self.ambientLocationBits(loc, imperial: userProfile.unitsPreference == "imperial")
        guard !locBits.isEmpty else { return [] }
        return ["📍 LOCATION: " + locBits.joined(separator: ", ")]
    }
}
