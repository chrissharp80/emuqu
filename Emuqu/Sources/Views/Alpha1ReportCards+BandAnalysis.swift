// Alpha-1 artifact and band accounting, with no view state: ectopic-shadow detection,
// time in each alpha-1 band, clean timed readings and the first sustained AT1 crossing.

import Charts
import CoreLocation
import MapKit
import SwiftUI

extension Alpha1ReportCards {
    /// One short-lived α1 dip caused by a single ectopic / missed / extra
    /// beat contaminating the rolling DFA window. Not a physiological
    /// threshold event; labelled on the chart and excluded from AVG /
    /// MAX / MIN / band stats so the summary describes real physiology,
    /// not artifact.
    nonisolated struct EctopicShadow {
        /// Session-relative second the dip started (first sample < 0.75).
        let startSec: Int
        /// Session-relative second the dip ended (first sample back ≥ 0.75).
        let endSec: Int
        /// Session-relative second at the DEEPEST point of the dip.
        let offsetSec: Int
        /// α1 value at that deepest point.
        let alpha1: Double

        /// Does this shadow contain the given session offset?
        func contains(offsetSec s: Int) -> Bool {
            s >= startSec && s < endSec
        }
    }

    /// Detect ectopic-shadow events: sub-0.75 α1 excursions that recover
    /// above 0.75 within the α1 window length (~120 s). A real threshold
    /// crossing sustains longer because the user is genuinely at effort;
    /// an ectopic's shadow can't persist longer than the window that
    /// contains it, because once the ectopic rolls out the α1 fit
    /// recovers.
    ///
    /// Philosophy: don't hide these dips — they really happened to your
    /// RR stream. Label them so the user understands the chart; also
    /// exclude them from AVG / MAX / MIN / band stats so numeric claims
    /// describe real physiology, not single-beat artifacts.
    ///
    /// If the session ended while still in a dip, we don't know whether
    /// it was ectopic or a real sustained effort that wasn't given time
    /// to recover — it isn't labelled, leaving the chart neutral.
    ///
    /// A short dip during which heart rate climbed is a real effort (a hill
    /// surge, a 1–2 minute interval), not an artifact: one stray beat moves α1
    /// but not the smoothed heart rate. Those dips are kept as physiology —
    /// see `heartRateRose(into:in:)`.
    ///
    /// Nonisolated and pure so every surface that reports α1 bands (this card,
    /// the stored workout snapshot, the PDF) can apply the same exclusion.
    nonisolated static func ectopicShadows(in samples: [WorkoutSample]) -> [EctopicShadow] {
        var out: [EctopicShadow] = []
        var dip: Alpha1Dip?
        for s in samples {
            guard let a = s.alpha1 else { continue }
            guard a < HRVConstants.DFA.alpha1AerobicThreshold else {
                Self.closeDip(&dip, recoveredAt: s.offsetSec, into: &out)
                continue
            }
            Self.extendDip(&dip, offsetSec: s.offsetSec, alpha1: a)
        }
        return out.filter { !Self.heartRateRose(into: $0, in: samples) }
    }

    /// True when heart rate rose by at least `effortHeartRateRise` bpm between
    /// the start of the shadow's approach window and the dip's deepest point:
    /// the dip came with a real effort. Samples without heart rate are skipped,
    /// so a dip with no heart rate to judge stays a shadow.
    nonisolated private static func heartRateRose(into shadow: EctopicShadow, in samples: [WorkoutSample]) -> Bool {
        var lowest: Int?
        for s in samples where s.offsetSec >= shadow.startSec && s.offsetSec <= shadow.offsetSec {
            guard let hr = s.heartRate else { continue }
            let low = min(lowest ?? hr, hr)
            lowest = low
            if hr - low >= effortHeartRateRise { return true }
        }
        return false
    }

    /// The heart-rate climb (bpm) that marks a short α1 dip as effort rather
    /// than a beat artifact. Well above the beat-to-beat wobble of the
    /// smoothed heart rate, well below the climb of a surge or interval.
    nonisolated static let effortHeartRateRise = 10

    /// α1 came back above threshold: record the shadow if the dip was short
    /// enough to be one, and clear the run either way.
    nonisolated private static func closeDip(_ dip: inout Alpha1Dip?, recoveredAt: Int, into out: inout [EctopicShadow]) {
        if let shadow = dip?.shadow(recoveredAt: recoveredAt) { out.append(shadow) }
        dip = nil
    }

    /// Open a new dip at this sample, or deepen the one already running.
    nonisolated private static func extendDip(_ dip: inout Alpha1Dip?, offsetSec: Int, alpha1: Double) {
        guard dip != nil else {
            dip = Alpha1Dip(startSec: offsetSec, deepestOffset: offsetSec, deepestAlpha: alpha1)
            return
        }
        dip?.deepen(offsetSec: offsetSec, alpha1: alpha1)
    }

    /// An open sub-0.75 α1 excursion, tracked until α1 recovers above 0.75.
    nonisolated struct Alpha1Dip {
        let startSec: Int
        var deepestOffset: Int
        var deepestAlpha: Double

        mutating func deepen(offsetSec: Int, alpha1: Double) {
            guard alpha1 < deepestAlpha else { return }
            deepestOffset = offsetSec
            deepestAlpha = alpha1
        }

        /// The dip has closed (α1 rose back above 0.75). If the sub-0.75 span was
        /// shorter than one α1 window, this is an ectopic shadow.
        ///
        /// Critical: the shadow range covers the FULL α1 window length around the
        /// ectopic, not just the sub-0.75 portion. The physics: one ectopic lives
        /// inside the 120 s rolling window for 120 s. Every α1 sample emitted
        /// during that 120 s is contaminated — the sub-0.75 dip is only the severe
        /// middle of it; values like 0.87, 0.96 on the recovery shoulder are still
        /// artifact. Approach phase is shorter (α1 drops fast once the ectopic hits
        /// the window) so 60 s is enough there; recovery needs the full 120 s
        /// because α1 doesn't snap back until the ectopic exits the window
        /// entirely.
        ///
        /// Shorter pads leave artifact in the stats: a 30 s pad yields a false
        /// LT1 crossing, a 60 s pad leaves recovery-shoulder values (MIN 0.87).
        /// 120 s is the first sample whose window is genuinely ectopic-free.
        func shadow(recoveredAt endSec: Int) -> EctopicShadow? {
            let span = endSec - startSec
            guard span > 0, span <= Self.windowSec else { return nil }
            return EctopicShadow(
                startSec: max(0, startSec - Self.approachPad),
                endSec: endSec + Self.recoveryPad,
                offsetSec: deepestOffset,
                alpha1: deepestAlpha
            )
        }

        private static let windowSec = 120
        private static let approachPad = 60
        private static let recoveryPad = 120
    }

    /// Time spent in each α1 band, plus the first sustained AT1 crossing.
    nonisolated struct Alpha1Bands {
        var belowAT1 = 0
        var between = 0
        var aboveAT2 = 0
        var firstCrossing: (Int, Int?)?

        mutating func add(alpha1 a: Double, dt: Int) {
            if a >= HRVConstants.DFA.alpha1AerobicThreshold {
                belowAT1 += dt
            } else if a >= HRVConstants.DFA.alpha1AnaerobicThreshold {
                between += dt
            } else {
                aboveAT2 += dt
            }
        }
    }

    /// Warmup + sustained-cross guard, the rule the PDF's
    /// `firstDownwardAT1Crossing` applies. Samples before `warmupSec` are not
    /// fed in; a crossing needs α1 at or above 0.75 after the warm-up first
    /// (a session already below it at 2:00 never crossed), then sub-0.75 for
    /// at least `sustainSec`.
    nonisolated struct AT1CrossDetector {
        let warmupSec = 120
        let sustainSec = 180
        private var pendingOffset: Int?
        private var pendingHR: Int?
        private var sustainedBelowSec = 0
        /// Set once α1 has been at or above 0.75, so a run below it is a
        /// crossing rather than where the session started.
        private var armed = false

        /// The crossing, once this sample makes it mature. Nil until then.
        mutating func step(alpha1 a: Double, sample s: WorkoutSample, dt: Int) -> (Int, Int?)? {
            guard a < HRVConstants.DFA.alpha1AerobicThreshold else {
                armed = true
                sustainedBelowSec = 0
                pendingOffset = nil
                pendingHR = nil
                return nil
            }
            guard armed else { return nil }
            if pendingOffset == nil {
                pendingOffset = s.offsetSec
                pendingHR = s.heartRate
            }
            sustainedBelowSec += dt
            guard sustainedBelowSec >= sustainSec, let off = pendingOffset else { return nil }
            return (off, pendingHR)
        }
    }

    /// Ectopic-shadow samples don't reflect real physiology. Skip them so the
    /// easy/threshold/above-AT2 band counts describe the session MINUS the
    /// artifacts. (The chart still renders them — with a neutral "beat artifact"
    /// marker — so the user can see the artefact in situ.)
    ///
    /// Each α1 sample counts the time since the previous one, capped at
    /// `maxSampleGapSec`. Uncapped, the first sample took every second from
    /// the session start (α1 needs about 2 minutes of beats first), and the
    /// first sample after a strap dropout took the whole gap, which inflated
    /// the band minutes and could satisfy the crossing's sustain rule alone.
    ///
    /// Nonisolated and pure, like `ectopicShadows(in:)`, so the snapshot
    /// builder and the PDF can use the same timing (`sampleSeconds`).
    nonisolated static func alpha1BandTotals(samples: [WorkoutSample], shadows: [EctopicShadow]) -> Alpha1Bands {
        var bands = Alpha1Bands()
        var cross = AT1CrossDetector()
        for r in timedCleanAlpha1(samples: samples, shadows: shadows) {
            bands.add(alpha1: r.alpha1, dt: r.dt)
            if bands.firstCrossing == nil, r.sample.offsetSec >= cross.warmupSec {
                bands.firstCrossing = cross.step(alpha1: r.alpha1, sample: r.sample, dt: r.dt)
            }
        }
        return bands
    }

    /// Each α1 reading outside a beat-artifact dip, with the seconds it stands
    /// for (`sampleSeconds`, timed against the previous α1 sample whether or
    /// not that one was in a dip). The one walk behind the band totals, the
    /// clean min / max / avg and every other surface that times α1.
    nonisolated static func timedCleanAlpha1(
        samples: [WorkoutSample],
        shadows: [EctopicShadow]
    ) -> [(sample: WorkoutSample, alpha1: Double, dt: Int)] {
        var readings: [(sample: WorkoutSample, alpha1: Double, dt: Int)] = []
        var prevOffset: Int?
        for s in samples {
            guard let a = s.alpha1 else { continue }
            let dt = sampleSeconds(at: s.offsetSec, previous: prevOffset)
            prevOffset = s.offsetSec
            guard !shadows.contains(where: { $0.contains(offsetSec: s.offsetSec) }) else { continue }
            readings.append((sample: s, alpha1: a, dt: dt))
        }
        return readings
    }

    /// The seconds one α1 sample stands for: the time since the previous α1
    /// sample, at least 1 and at most `maxSampleGapSec`; 1 for the first.
    nonisolated static func sampleSeconds(at offsetSec: Int, previous: Int?) -> Int {
        previous.map { min(max(1, offsetSec - $0), maxSampleGapSec) } ?? 1
    }

    /// The longest stretch one α1 sample may stand for. Samples arrive about
    /// once a second; a longer gap is missing data, not time in a band.
    nonisolated static let maxSampleGapSec = 5
}
