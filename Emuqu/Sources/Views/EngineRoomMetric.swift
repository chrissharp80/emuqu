import Foundation

/// One row of the Engine Room metric grids (`HRVDetailV2View+Charts.swift`),
/// grouped by the grid's tab. It keys the grid, the per-metric guide
/// (`MetricInfoSheet.entry(for:)`) and the history plot
/// (`MetricCompareToHistorySheet`). Every switch over it is exhaustive, so a
/// row one of them does not cover fails to compile instead of showing an
/// empty sheet.
enum EngineRoomMetric: Hashable, Sendable, CaseIterable {
    case timeDomain(TimeDomain)
    case frequency(Frequency)
    case nonlinear(Nonlinear)
    case ans(ANS)
    case quality(Quality)

    /// The raw values are the English grid labels.
    enum TimeDomain: String, CaseIterable, Sendable {
        case meanRR = "Mean RR", sdnn = "SDNN", rmssd = "RMSSD", pnn50 = "pNN50", sdsd = "SDSD"
        case hrRange = "HR range", meanHR = "Mean HR", sdHR = "SD HR", triangularIndex = "HRV TI"
    }

    enum Frequency: String, CaseIterable, Sendable {
        case lf = "LF", hf = "HF", totalPower = "Total power", lfNu = "LF n.u.", hfNu = "HF n.u.", lfHfRatio = "LF/HF"
    }

    enum Nonlinear: String, CaseIterable, Sendable {
        case sd1 = "SD1", sd2 = "SD2", sd1Sd2Ratio = "SD1/SD2", dfaAlpha1 = "DFA α1", dfaAlpha2 = "DFA α2"
        case alpha1R2 = "α1 R²", sampleEntropy = "SampEn", approxEntropy = "ApEn"
    }

    enum ANS: String, CaseIterable, Sendable {
        case stress = "Stress", pns = "PNS", sns = "SNS", respirationRate = "Resp rate"
        case readiness = "Readiness", nocturnalHRDip = "Nocturnal HR dip"
    }

    enum Quality: String, CaseIterable, Sendable {
        case windowBeats = "Window beats", artifacts = "Artifacts", windowClassification = "Window classification"
    }

    static var allCases: [EngineRoomMetric] {
        TimeDomain.allCases.map(Self.timeDomain) + Frequency.allCases.map(Self.frequency)
            + Nonlinear.allCases.map(Self.nonlinear) + ANS.allCases.map(Self.ans)
            + Quality.allCases.map(Self.quality)
    }

    /// The English grid label: the key `MetricExplanationPopover.info(forKey:)`
    /// looks up. The name shown is `localizedName`.
    var englishKey: String {
        switch self {
        case .timeDomain(let metric): metric.rawValue
        case .frequency(let metric): metric.rawValue
        case .nonlinear(let metric): metric.rawValue
        case .ans(let metric): metric.rawValue
        case .quality(let metric): metric.rawValue
        }
    }

    /// Whether the metric has a number to plot. The window classification is
    /// a label, so it has no history sheet.
    var isPlottable: Bool { self != .quality(.windowClassification) }

    /// The value the archive index entry caches for an overnight, read
    /// without decoding the session. The entry's SDNN is filled only for
    /// Breathe readings, so SDNN is not read here.
    func indexValue(_ entry: SessionArchiveEntry) -> Double? {
        switch self {
        case .timeDomain(.rmssd): entry.meanRMSSD
        case .timeDomain(.meanHR): entry.meanHR
        case .ans(.stress): entry.stressIndex
        case .timeDomain, .frequency, .nonlinear, .ans, .quality: nil
        }
    }

    /// The metric's value in a stored analysis. An estimated value is no
    /// point of history (`HRVAnalysisResult.estimatedMetrics`).
    func historyValue(_ result: HRVAnalysisResult) -> Double? {
        switch self {
        case .timeDomain(let metric): metric.value(result)
        case .frequency(let metric): metric.value(result.frequencyDomain)
        case .nonlinear(let metric): metric.value(result)
        case .ans(let metric): metric.value(result.ansMetrics)
        case .quality(let metric): metric.value(result)
        }
    }
}

// MARK: - Stored values

extension EngineRoomMetric.TimeDomain {
    func value(_ result: HRVAnalysisResult) -> Double? {
        let td = result.timeDomain
        switch self {
        case .rmssd: return td.rmssd
        case .sdnn: return result.measuredSDNN
        case .sdsd: return result.measured(td.sdsd, as: .sdsd)
        case .meanRR: return result.measured(td.meanRR, as: .meanRR)
        case .meanHR: return result.measured(td.meanHR, as: .meanHR)
        case .hrRange: return result.measured(td.maxHR - td.minHR, as: .hrRange)
        case .sdHR: return result.measured(td.sdHR, as: .sdHR)
        case .pnn50: return result.measuredPNN50
        case .triangularIndex: return td.triangularIndex
        }
    }
}

extension EngineRoomMetric.Frequency {
    func value(_ fd: FrequencyDomainMetrics?) -> Double? {
        switch self {
        case .lf: fd?.lf
        case .hf: fd?.hf
        case .lfHfRatio: fd?.lfHfRatio
        case .totalPower: fd?.totalPower
        case .lfNu: fd?.lfNu
        case .hfNu: fd?.hfNu
        }
    }
}

extension EngineRoomMetric.Nonlinear {
    func value(_ result: HRVAnalysisResult) -> Double? {
        let nl = result.nonlinear
        switch self {
        case .sd1: return result.measured(nl.sd1, as: .sd1)
        case .sd2: return result.measured(nl.sd2, as: .sd2)
        case .sd1Sd2Ratio: return result.measured(nl.sd1Sd2Ratio, as: .sd1Sd2Ratio)
        case .dfaAlpha1: return nl.dfaAlpha1
        case .dfaAlpha2: return nl.dfaAlpha2
        case .alpha1R2: return nl.dfaAlpha1R2
        case .sampleEntropy: return nl.sampleEntropy
        case .approxEntropy: return nl.approxEntropy
        }
    }
}

extension EngineRoomMetric.ANS {
    func value(_ ans: ANSMetrics?) -> Double? {
        switch self {
        case .stress: ans?.stressIndex
        case .pns: ans?.pnsIndex
        case .sns: ans?.snsIndex
        case .readiness: ans?.readinessScore
        case .respirationRate: ans?.respirationRate
        case .nocturnalHRDip: ans?.nocturnalHRDip
        }
    }
}

extension EngineRoomMetric.Quality {
    func value(_ result: HRVAnalysisResult) -> Double? {
        switch self {
        case .artifacts: result.artifactPercentage
        case .windowBeats: result.measuredCleanBeatCount.map { Double($0) }
        case .windowClassification: nil
        }
    }
}

// MARK: - On-screen names

/// The names the grid shows, one exhaustive switch per group, so a new row
/// cannot fall through to an untranslated label. Abbreviations (RMSSD, SDNN,
/// LF…) are the same in every language.
extension EngineRoomMetric {
    var localizedName: String {
        switch self {
        case .timeDomain(let metric): metric.localizedName
        case .frequency(let metric): metric.localizedName
        case .nonlinear(let metric): metric.rawValue
        case .ans(let metric): metric.localizedName
        case .quality(let metric): metric.localizedName
        }
    }
}

extension EngineRoomMetric.TimeDomain {
    var localizedName: String {
        let bundle = LanguageManager.appBundle
        return switch self {
        case .meanRR: String(localized: "Mean RR", bundle: bundle)
        case .hrRange: String(localized: "HR range", bundle: bundle)
        case .meanHR: String(localized: "Mean HR", bundle: bundle)
        case .sdHR: String(localized: "SD HR", bundle: bundle)
        case .sdnn, .rmssd, .pnn50, .sdsd, .triangularIndex: rawValue
        }
    }
}

extension EngineRoomMetric.Frequency {
    var localizedName: String {
        switch self {
        case .totalPower: String(localized: "Total Power", bundle: LanguageManager.appBundle)
        case .lf, .hf, .lfNu, .hfNu, .lfHfRatio: rawValue
        }
    }
}

extension EngineRoomMetric.ANS {
    var localizedName: String {
        let bundle = LanguageManager.appBundle
        return switch self {
        case .stress: String(localized: "Stress", bundle: bundle)
        case .respirationRate: String(localized: "Respiratory rate", bundle: bundle)
        case .readiness: String(localized: "Readiness", bundle: bundle)
        case .nocturnalHRDip: String(localized: "Nocturnal HR dip", bundle: bundle)
        case .pns, .sns: rawValue
        }
    }
}

extension EngineRoomMetric.Quality {
    var localizedName: String {
        let bundle = LanguageManager.appBundle
        return switch self {
        case .windowBeats: String(localized: "Window beats", bundle: bundle)
        case .artifacts: String(localized: "Artifacts", bundle: bundle)
        case .windowClassification: String(localized: "Window classification", bundle: bundle)
        }
    }
}
