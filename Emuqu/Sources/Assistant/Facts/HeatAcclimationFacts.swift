// The heat.acclimation.* namespace: the heat acclimatization level and
// summary from the shared cache.

import Foundation

/// `heat.acclimation.*` facts so the assistant can answer "how acclimated
/// am I to the heat?" / "how much more do I need to do?". Reads the shared
/// `HeatAcclimationCache` — the same source the Load & Trajectory card
/// renders, so the AI and the UI can never disagree — as the provider may
/// see it (`FactServices.heatAcclimationReadout()`): under
/// `.withoutAppleHealth` it is replayed from the workouts Emuqu recorded
/// only, and can differ from the card.
struct HeatAcclimationNamespace: FactNamespaceResolver {
    let namespace = "heat"
    let services: FactServices

    /// A finished compute: its readout, nil when there is nothing to score.
    private struct Computed {
        let readout: HeatAcclimationCache.Readout?
    }

    /// Answer for a compute still running at `AssistantTimeout.heatAcclimatization`; retryable.
    private static let stillComputing = FactValue.missing(
        reason: .notYetComputed,
        detail: "heat acclimatization is still being computed — ask again in a few seconds"
    )

    /// Await a readout, bounded by `AssistantTimeout.heatAcclimatization`,
    /// using the weather recorded with each workout (no network). Nil when
    /// it did not finish in time; the shared refresh keeps running for the
    /// next ask.
    private func readout() async -> Computed? {
        await FactResolveTimeout.withTimeout(.heatAcclimatization) {
            Computed(readout: await services.heatAcclimationReadout())
        }
    }

    var entries: [FactEntry] {
        [
            heatAcclimationLevelEntry,
            heatAcclimationSummaryEntry
        ]
    }

    private var heatAcclimationLevelEntry: FactEntry {
        .fixedAsync(
            key: "heat.acclimation.level",
            description: """
            Heat-acclimatization level, 0–100%. How adapted the user currently is to exercising in the heat, built by replaying each outdoor workout's logged temperature + humidity through a physiology model (induction ~5-day time constant, \
            ~2.5%/day decay without heat exposure). 0 = not heat-adapted, 85+ = fully acclimated. LIVE value; matches the Load & Trajectory card.
            """,
            valueType: "Double"
        ) {
            guard let computed = await self.readout() else { return Self.stillComputing }
            guard let r = computed.readout else {
                return self.missing(otherwise: "no outdoor workouts with weather yet — heat tracking builds from logged hot sessions")
            }
            return .double(r.level)
        }
    }

    private var heatAcclimationSummaryEntry: FactEntry {
        .fixedAsync(
            key: "heat.acclimation.summary",
            description: """
            Heat-acclimatization summary the user can act on: current level (0–100%), plain-language band, the heat level they're adapted to (≈ air temperature), how many more hot training days to reach full acclimatization, and how \
            many qualifying hot exposures are in the trailing window. THE canonical answer for 'how acclimated am I to the heat / summer?' and 'how much more do I need to do?'.
            """,
            valueType: "Record"
        ) { await self.resolveHeatAcclimationSummary() }
    }

    @MainActor private func resolveHeatAcclimationSummary() async -> FactValue {
        guard let computed = await self.readout() else { return Self.stillComputing }
        guard let r = computed.readout else {
            return missing(otherwise: "no outdoor workouts with weather yet")
        }
        var rec: [String: FactValue] = [
            "level_percent": .double(r.level),
            "band": .string(r.band.label),
            "hot_exposures_in_window": .integer(r.hotExposureCount)
        ]
        if let wbgt = r.adaptedWBGT {
            rec["adapted_to_wbgt_c"] = .double(wbgt)
            rec["adapted_to_air_temp_c_approx"] = .double(HeatAcclimation.approxAirTempC(fromWBGT: wbgt))
        }
        addAcclimationStatus(&rec, daysToTarget: r.daysToTarget)
        return .record(rec)
    }

    /// No readout. With heat tracking off the cache never computes one, so
    /// "no outdoor workouts" would be a false answer; say what is actually
    /// stopping it and where the user can change that.
    private func missing(otherwise detail: String) -> FactValue {
        guard services.settings.heatTrackingEnabled else {
            return .missing(
                reason: .notRecorded,
                detail: "heat tracking is turned off — the user can turn it on from the Heat acclimatization card on the Fitness tab"
            )
        }
        guard services.sharing.withholdsAppleHealth else { return .missing(reason: .notRecorded, detail: detail) }
        return .missing(
            reason: .notRecorded,
            detail: "\(detail) (only workouts recorded in Emuqu count here; workouts from Apple Health are not shared with this provider)"
        )
    }

    private func addAcclimationStatus(_ rec: inout [String: FactValue], daysToTarget: Int?) {
        switch daysToTarget {
        case .some(0):
            rec["status"] = .string("at or above target — fully acclimated to summer heat")
        case let .some(n):
            rec["more_hot_days_to_full"] = .integer(n)
            rec["status"] = .string("about \(n) more hot training day(s) to full acclimatization")
        case .none:
            rec["status"] = .string("current sessions aren't hot enough to reach full acclimatization — need hotter or longer outdoor exposure")
        }
    }
}
