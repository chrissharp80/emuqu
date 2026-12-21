// location.current_detailed: the cached fix with heading, speed, altitude and
// the reverse-geocoded address bundle.

import CoreLocation
import Foundation

extension WorkoutLiveCoachingNamespace {
    var locationCurrentDetailedEntry: FactEntry {
        .action(
            key: "location.current_detailed",
            description: """
            [ACTION] Get the user's current location with FULL navigation detail in ONE call: precise coords, heading (course over ground in degrees, 0=N/90=E + heading_compass cardinal), speed (m/s, mph, km/h), altitude (m + ft), GPS \
            horizontal_accuracy_m, plus the full reverse-geocoded address bundle (road / locality / sub_locality / administrative_area / sub_administrative_area \
            / country / country_code / postal_code / time_zone / area_of_interest / nearest_cross_street / nearest_intersection / compact_address / apple_maps_url / google_maps_url / lat_lon_string). Use for directional / precision \
            questions: 'which way am I facing', 'am I going up or down', 'how fast am I moving', 'what's the zip code here', 'am I in a different time zone'. Heading and speed are nil when stationary. When the address cache is older \
            than 5 min the coordinates, heading, speed and altitude are still returned, the address fields are left out and address_status is 'pending'. PRIVACY: precise location is only \
            released during an active workout — when none is running this returns notRecorded (location is workout-only; don't guess coordinates). For 'what's around me' / 'turn right in 200 ft' use the directions namespace.
            """,
            parameters: [],
            writes: .readOnly
        ) { _ in self.resolveLocationCurrentDetailed() }
    }

    private func resolveLocationCurrentDetailed() -> FactValue {
        // Privacy: gate precise location on
        // an active workout. This action returns the FULL nav
        // envelope (3-5 m coords + heading + speed + altitude),
        // so it must honor the same workout gate.
        guard self.workoutActive() else { return self.locationGatedOffMessage() }
        // Cache-only read. The app populates AmbientLocationService
        // on foreground; the AI doesn't need to know anything about
        // permissions, GPS pipelines, or timeouts. The address cache is
        // refreshed by distance and rate limit, not by time, so a fresh
        // fix is still returned when the address is older than 300 s.
        guard let cachedLoc = services.ambientLocationService.cachedLocation(maxAgeSec: 60) else {
            return .missing(
                reason: .notRecorded,
                detail: "location cache not warm yet — ask the user to open Emuqu for a moment, then ask again"
            )
        }
        let cachedRoad = services.ambientLocationService.cachedResolvedAddress(maxAgeSec: 300)
        return .record(detailedLocationRecord(cachedLoc, road: cachedRoad))
    }

    private func detailedLocationRecord(
        _ cachedLoc: CLLocation,
        road cachedRoad: RoadGeocodingService.RoadContext?
    ) -> [String: FactValue] {
        let lat = cachedLoc.coordinate.latitude
        let lon = cachedLoc.coordinate.longitude
        var rec = addressFields(lat: lat, lon: lon, cachedLoc: cachedLoc, cachedRoad: cachedRoad)
        addMotionFields(&rec, from: cachedLoc)
        return rec
    }

    private func addressFields(
        lat: Double,
        lon: Double,
        cachedLoc: CLLocation,
        cachedRoad: RoadGeocodingService.RoadContext?
    ) -> [String: FactValue] {
        var rec: [String: FactValue] = [
            "status": .string("resolved"),
            "address_status": .string(cachedRoad == nil ? "pending" : "resolved"),
            "lat": .double(lat),
            "lon": .double(lon),
            "horizontal_accuracy_m": .double(cachedLoc.horizontalAccuracy)
        ]
        if let cachedRoad {
            rec.merge(geocodedFields(cachedRoad)) { _, new in new }
        }
        rec.merge(mapLinkFields(lat: lat, lon: lon, cachedLoc: cachedLoc)) { _, new in new }
        return rec
    }

    private func geocodedFields(_ cachedRoad: RoadGeocodingService.RoadContext) -> [String: FactValue] {
        let rec: [String: FactValue] = [
            "road": .from(cachedRoad.road),
            "locality": .from(cachedRoad.locality),
            "administrative_area": .from(cachedRoad.administrativeArea),
            "country": .from(cachedRoad.country),
            "country_code": .from(cachedRoad.countryCode),
            "compact_address": .string(cachedRoad.compactAddress),
            "nearest_cross_street": .from(cachedRoad.nearestCrossStreet),
            "nearest_intersection": .from(cachedRoad.nearestIntersection),
            "sub_locality": .from(cachedRoad.subLocality),
            "sub_administrative_area": .from(cachedRoad.subAdministrativeArea),
            "postal_code": .from(cachedRoad.postalCode),
            "time_zone": .from(cachedRoad.timeZoneIdentifier),
            "area_of_interest": .from(cachedRoad.areaOfInterest)
        ]
        return rec
    }

    private func mapLinkFields(lat: Double, lon: Double, cachedLoc: CLLocation) -> [String: FactValue] {
        [
            "apple_maps_url": .string("https://maps.apple.com/?ll=\(lat),\(lon)"),
            "google_maps_url": .string("https://www.google.com/maps/search/?api=1&query=\(lat),\(lon)"),
            "lat_lon_string": .string(String(format: "%.5f,%.5f", lat, lon)),
            "age_seconds": .double(Date().timeIntervalSince(cachedLoc.timestamp)),
            "source": .string("cached")
        ]
    }

    private func addMotionFields(_ rec: inout [String: FactValue], from cachedLoc: CLLocation) {
        if cachedLoc.verticalAccuracy >= 0 {
            rec["altitude_m"] = .double(cachedLoc.altitude)
            rec["altitude_ft"] = .double(cachedLoc.altitude * UnitConstants.feetPerMeter)
        }
        if cachedLoc.course >= 0 {
            rec["heading_degrees"] = .double(cachedLoc.course)
            rec["heading_compass"] = .string(Self.compassDirection(degrees: cachedLoc.course))
        }
        if cachedLoc.speed >= 0 {
            rec["speed_mps"] = .double(cachedLoc.speed)
            rec["speed_mph"] = .double(cachedLoc.speed * UnitConstants.mphPerMetersPerSecond)
            rec["speed_kmh"] = .double(cachedLoc.speed * 3.6)
        }
    }
}
