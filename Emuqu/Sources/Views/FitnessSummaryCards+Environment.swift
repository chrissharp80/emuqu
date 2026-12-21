// The Conditions card: the weather the workout was done in, what it added
// to heat acclimatization, and the weather credit line.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

extension FitnessSummaryCards {
    /// Environment card — the weather this session was run in and what it
    /// did for heat acclimatization. Self-hiding: renders nothing unless
    /// the session captured (or was backfilled with) weather.
    @ViewBuilder
    var environmentCard: some View {
        if let weather = session.workoutMetadata?.weatherSnapshot {
            let unit = settingsManager.settings.temperatureUnit
            let exposure = HeatAcclimationCache.exposure(from: session, weather: weather)
            let stimulus = HeatAcclimation.sessionStimulus(exposure)
            environmentBody(weather, unit: unit, stimulus: stimulus)
        }
    }

    private func environmentBody(_ weather: WorkoutWeatherSnapshot, unit: TemperatureUnit, stimulus: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Conditions", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            headlineRow(
                String(localized: "Temperature", bundle: LanguageManager.appBundle),
                value: formatTemp(weather.temperatureC, unit: unit),
                caption: Self.conditionsCaption(weather)
            )
            Text(verbatim: heatContributionLine(stimulus: stimulus))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            weatherAttribution(weather)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private static func conditionsCaption(_ weather: WorkoutWeatherSnapshot) -> String {
        let humidity = Int(weather.relativeHumidityPercent.rounded())
        guard let conditions = weather.conditions else {
            return String(localized: "\(humidity)% humidity", bundle: LanguageManager.appBundle)
        }
        return String(localized: "\(WeatherService.localizedConditions(conditions)), \(humidity)% humidity", bundle: LanguageManager.appBundle)
    }

    /// The credit MET Norway's licence asks for. A fetched forecast carries
    /// wind; weather read from Apple Health carries none and isn't MET
    /// Norway's, so it gets no credit line.
    @ViewBuilder
    private func weatherAttribution(_ weather: WorkoutWeatherSnapshot) -> some View {
        if weather.windKMH != nil {
            Text("Weather data: MET Norway (CC BY 4.0)", bundle: LanguageManager.appBundle)
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }
}

private func formatTemp(_ tempC: Double, unit: TemperatureUnit) -> String {
    let shown = unit == .fahrenheit ? tempC * 9 / 5 + 32 : tempC
    let symbol = unit == .fahrenheit ? "°F" : "°C"
    return "\(Int(shown.rounded()))\(symbol)"
}

private func heatContributionLine(stimulus: Double) -> String {
    if stimulus <= 0 {
        return String(localized: "Cool enough that this session didn't add heat-acclimatization stress — that's about the effort, not the weather.", bundle: LanguageManager.appBundle)
    }
    let pct = Int((stimulus * 100).rounded())
    if stimulus >= 0.85 {
        return String(localized: "A strong heat stimulus — this run pushed your heat acclimatization hard. Sessions like this are how you adapt to summer racing.", bundle: LanguageManager.appBundle)
    }
    if stimulus >= 0.5 {
        return String(localized: "A solid heat stimulus (\(pct)% of a full dose) — this run moved your heat acclimatization forward.", bundle: LanguageManager.appBundle)
    }
    return String(localized: "A mild heat stimulus (\(pct)% of a full dose) — every hot session adds up toward heat acclimatization.", bundle: LanguageManager.appBundle)
}
