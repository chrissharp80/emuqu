import Foundation

/// Answers about now rather than a past record: the strap, the profile,
/// today's steps, and what the training load says comes next.
@MainActor
struct RecordStatus {
    let records: RecordAnswerer

    func answer(_ question: RecordQuestion, days: RecordDays?) async -> String? {
        switch question.measure {
        case .streak: return await streak()
        case .race: return await race(question)
        case .fresh: return await fresh()
        case .activity: return await activity(question, days)
        case .profile: return await profile()
        case .device: return await device()
        case .heartRateNow: return await heartRateNow()
        default: return nil
        }
    }

    private func amount(of key: String) async -> Double? { RecordAnswerer.number(await records.registry.resolveAsync(key)) }

    private func fields(_ key: String) async -> RecordAnswerer.Fields? {
        if case let .record(fields) = await records.registry.resolveAsync(key) { return fields }
        return nil
    }

    /// The lookup counts back from today, so before today's workout it reads
    /// 0; the days up to yesterday still stand.
    private func streak() async -> String? {
        guard let found = await amount(of: "workout.streak.consecutive_days") else { return nil }
        let week = await amount(of: "workout.streak.this_week_count").map { " You have \(Int($0)) \($0 == 1 ? "workout" : "workouts") this week." } ?? ""
        guard found == 0 else { return "You've worked out \(Int(found)) \(found == 1 ? "day" : "days") in a row, today included.\(week)" }
        guard let days = await daysInARowToYesterday() else { return nil }
        return days == 0 ? "You have no streak going: no workout is recorded today or yesterday.\(week)" : "You worked out \(days) \(days == 1 ? "day" : "days") in a row up to yesterday, with none recorded yet today.\(week)"
    }

    /// Read two weeks at a time, so a short streak doesn't read a year of workouts.
    private func daysInARowToYesterday() async -> Int? {
        var days = 0, read = 0
        while days == read {
            let span = RecordDays(first: RecordTimes.shifted(records.today, by: -(read + 14)), last: RecordTimes.shifted(records.today, by: -(read + 1)))
            guard let found = await records.workouts(RecordQuestion(measure: .workoutSummary, work: .list), span) else { return nil }
            let recorded = Set(found.compactMap { RecordAnswerer.date($0["date"]).map(FactLocalDay.formatter().string(from:)) })
            let unbroken = (1 ... 14).prefix { recorded.contains(RecordTimes.shifted(records.today, by: -(read + $0))) }.count
            days += unbroken
            read += 14
        }
        return days
    }

    private func race(_ question: RecordQuestion) async -> String? {
        let sport = question.activity == .any ? "run" : question.activity.lookupName ?? "run"
        guard let found = await fields("training.race_predictions(\(sport))") else { return "There's no prediction yet. It needs a recorded \(question.activity == .any ? "run" : question.activity.noun) of 3 km or more." }
        let times = [("5K", "5k"), ("10K", "10k"), ("half marathon", "half"), ("marathon", "marathon")].compactMap { name, key in
            RecordAnswerer.number(found["predicted_\(key)_sec"]).map { "\(name) \(Self.raceTime($0))" }
        }
        return times.isEmpty ? nil : "From your recorded efforts, the app predicts: \(times.joined(separator: ", "))."
    }

    private static func raceTime(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let rest = String(format: "%02d:%02d", total % 3600 / 60, total % 60)
        return total >= 3600 ? "\(total / 3600):\(rest)" : "\(total / 60):\(String(format: "%02d", total % 60))"
    }

    private func fresh() async -> String? {
        let found = await records.registry.resolveAsync("training.days_until_fresh")
        if let days = RecordAnswerer.number(found) {
            return days == 0 ? "Your training load says you're already fresh." : "With full rest, your training load says you'd be fresh in about \(Int(days)) \(days == 1 ? "day" : "days")."
        }
        return await amount(of: "training.load.atl") == nil ? "Your training load isn't ready yet. It builds from the workouts you record." : "Your training load says it would take more than 30 days of full rest to be fresh."
    }

    private func activity(_ question: RecordQuestion, _ days: RecordDays?) async -> String? {
        let steps = await steps(days)
        // "How far did I walk on March 3" may mean the walk they recorded.
        let walk = RecordQuestion(measure: .distance, work: days?.isOneDay ?? true ? .one : .total, activity: .walk)
        let span = days ?? RecordDays(first: records.today, last: records.today)
        guard question.words.lowercased().contains(#/\bwalk/#), let found = await records.series(walk, span), !found.isEmpty else { return steps.text }
        let recorded = await records.answer(walk, days: [span])
        return [recorded, steps.isFound ? steps.text : nil].compactMap { $0 }.joined(separator: " ")
    }

    /// Apple Health's steps; Emuqu shows today and the six days before. A
    /// lookup Apple Health did not answer says so, and days it did not answer
    /// for are named rather than counted.
    private func steps(_ days: RecordDays?) async -> (text: String, isFound: Bool) {
        let span = days ?? RecordDays(first: records.today, last: records.today)
        guard let week = await records.rows("app.healthkit.activity_week") else { return (RecordAnswerer.healthUnanswered, false) }
        guard !week.isEmpty else { return ("Apple Health has no steps Emuqu can read for the last seven days.", false) }
        let inSpan = week.compactMap { item -> (day: String, item: RecordAnswerer.Fields)? in
            guard let day = RecordAnswerer.date(item["date"]).map({ FactLocalDay.formatter().string(from: $0) }), day >= span.first, day <= span.last else { return nil }
            return (day, item)
        }
        let unread = inSpan.filter { Self.isUnanswered($0.item) }.map(\.day)
        let found = inSpan.filter { !Self.isUnanswered($0.item) }
        let isOlder = span.first < RecordTimes.shifted(records.today, by: -6)
        guard !found.isEmpty else { return (unread.isEmpty ? (isOlder ? "Emuqu shows Apple Health's steps for the last seven days only." : "Apple Health has no steps for that day.") : Self.unreadDays(unread), false) }
        func sum(_ key: String) -> Double { found.compactMap { RecordAnswerer.number($0.item[key]) }.reduce(0, +) }
        let english = Locale(identifier: "en_US_POSIX")
        let when = found.count == 1 ? (found[0].day == records.today ? "so far today" : "on \(RecordAnswerer.longDay(found[0].day))") : "over \(found.count) days"
        let distance = records.units.length.formatDistance(meters: sum("walking_running_distance_meters"))
        let flights = Int(sum("flights_climbed"))
        let text = "Apple Health has \(Int(sum("step_count")).formatted(.number.locale(Locale(identifier: "en_US")))) steps \(when), \(distance) on foot and \(flights.formatted(.number.locale(english))) \(flights == 1 ? "flight" : "flights") climbed."
            + (isOlder ? " Emuqu shows the last seven days only." : "") + (unread.isEmpty ? "" : " " + Self.unreadDays(unread))
        return (text, true)
    }

    /// An `activity_week` item for a day Apple Health did not answer.
    private static func isUnanswered(_ item: RecordAnswerer.Fields) -> Bool {
        if case .boolean(true)? = item["unanswered"] { return true }
        return false
    }

    private static func unreadDays(_ days: [String]) -> String {
        "Emuqu couldn't read Apple Health for \(days.sorted().map(RecordAnswerer.shortDay).joined(separator: ", ")) just now; those days aren't counted."
    }

    /// The profile the user entered. When Apple Health did not answer for
    /// age or weight, the reply says so rather than calling those empty.
    private func profile() async -> String? {
        var parts: [String] = []
        for (name, key, unit) in [("age", "age", ""), ("max heart rate", "max_hr", " bpm"), ("threshold heart rate", "lthr", " bpm"), ("cycling FTP", "cycling_ftp", " W"), ("running FTP", "running_ftp", " W")] {
            // An estimate from age is not something the user entered.
            if ["max_hr", "lthr"].contains(key), case .boolean(false) = await records.registry.resolveAsync("user.profile.\(key)_is_user_set") { continue }
            if let found = await amount(of: "user.profile.\(key)") { parts.append("\(name) \(Int(found.rounded()))\(unit)") }
        }
        if let kilograms = await amount(of: "user.profile.weight_kg") {
            parts.append("weight \(records.units.length.resolved == .imperial ? "\(Int((kilograms * 2.20462).rounded())) lb" : "\(Int(kilograms.rounded())) kg")")
        }
        let unanswered = await healthProfileUnanswered()
        guard !parts.isEmpty else { return unanswered ? RecordAnswerer.healthUnanswered : "Your profile is empty. You can fill it in under Settings." }
        let listed = "Your profile in Emuqu: \(parts.joined(separator: ", "))."
        return unanswered ? "\(listed) \(RecordAnswerer.healthUnanswered)" : listed
    }

    /// Whether the age or weight lookup went unanswered (Apple Health failed
    /// or timed out).
    private func healthProfileUnanswered() async -> Bool {
        for key in ["user.profile.age", "user.profile.weight_kg"] {
            let value = await records.registry.resolveAsync(key)
            guard !RecordAnswerer.isUnanswered(value) else { return true }
        }
        return false
    }

    private func device() async -> String? {
        guard case .boolean(true) = await records.registry.resolveAsync("app.devices.polar.connected") else { return "Your Polar isn't connected right now, so there's no battery level." }
        let battery = await amount(of: "app.devices.polar.battery_percent").map { " Its last battery level was \(Int($0))%." } ?? " It hasn't sent a battery level yet."
        return "Your Polar is connected.\(battery)"
    }

    private func heartRateNow() async -> String? {
        let value = await records.registry.resolveAsync("vitals.hr_now")
        if RecordAnswerer.isUnanswered(value) { return RecordAnswerer.healthUnanswered }
        guard case let .record(found) = value, let bpm = RecordAnswerer.number(found["bpm"]) else { return "There's no heart rate from the last 10 minutes." }
        let seconds = RecordAnswerer.number(found["age_seconds"]) ?? 0
        return "Your heart rate was \(Int(bpm.rounded())) bpm \(seconds < 60 ? "just now" : "about \(Int(seconds / 60)) min ago")."
    }
}
