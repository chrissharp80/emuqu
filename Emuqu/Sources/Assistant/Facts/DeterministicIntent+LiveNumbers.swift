import Foundation

// The workout's own numbers, asked for out loud while it records: pace,
// average pace, speed, distance, time, last split, cadence, climb and zone,
// read from the live snapshot.
//
// One rule decides: the utterance names the number, and every other word in
// it is a filler that changes nothing ("what's", "my", "right now"). Any word
// outside that ("should", "yesterday", "good", "left") could change the
// question, so it goes to the model, as does one whose number is missing.
extension DeterministicIntent {
    private static let fillerWords =
        #"(?:(?:can|could)\s+you(?=\s+(?:tell|give|check)\b)|hey|ok(?:ay)?|flo|please|just|and|so|far|what(?:['’]?s)?|how(?:['’]?s)?|is|tell|give|me|my|the|a|current(?:ly)?"#
        + #"|now|right\s+now|at\s+the\s+moment|check|looking|i|i['’]?m|am|doing|at|(?:(?:on|for|in)\s+)?this\s+(?:run|walk|hike|ride|workout))"#

    /// A trigger for `number` among fillers and the `extra` words that are
    /// fillers for it alone.
    private static func namingNumber(_ number: String, with extra: String = "flo") -> String {
        let word = "(?:" + fillerWords + "|" + extra + ")"
        return #"^\s*(?:"# + word + #"\s+)*(?:"# + number + #")(?:\s+"# + word + #")*\s*$"#
    }

    private static let kilometerWords = #"(?:k|kms?|kilomet(?:er|re)s?)"#
    private static let goingWords = "going|running|walking|riding|moving|hiking|cycling|holding"
    private static let haveIWords = #"(?:have\s+i|i\s+have|i['’]?ve)"#

    static let liveNumberPatterns: [Pattern] = [
        Pattern(id: "live_average_pace", triggers: [namingNumber(#"(?:average|avg|overall)\s+pace"#, with: #"i['’]?ve|held|been|"# + goingWords)], handler: liveAveragePace),
        Pattern(id: "live_pace", triggers: [
            namingNumber(#"pace(?:\s+am\s+i\s+(?:on|in))?"#, with: goingWords), namingNumber(#"min(?:ute)?s?\s+(?:per|a)\s+(?:mile|"# + kilometerWords + ")")
        ], handler: livePace),
        Pattern(id: "live_speed", triggers: [namingNumber("speed"), namingNumber(#"how\s+many\s+(?:miles|"# + kilometerWords + #")\s+(?:an|per)\s+hour"#, with: goingWords), namingNumber(#"how\s+(?:fast|quick(?:ly)?)\s+(?:am\s+i|i['’]?m)"#, with: goingWords)], handler: liveSpeed),
        Pattern(id: "live_distance", triggers: [
            namingNumber(#"distance|mileage"#, with: "covered"),
            namingNumber(#"how\s+(?:far|much(?=\s+(?:distance\s+)?have\s+i\s+covered)|many\s+(?:miles|"# + kilometerWords + #"))\s+"# + haveIWords, with: "gone|come|run|walked|ridden|done|covered|been|travel(?:l)?ed"),
            #"^\s*how\s+(?:far|many\s+(?:miles|"# + kilometerWords + #"))\s+(?:(?:in\s+)?am\s+i(?:\s+(?:at|in))?)(?:\s+(?:so\s+far|(?:right\s+)?now))?\s*$"#
        ], handler: liveDistance),
        Pattern(id: "live_time", triggers: [
            namingNumber(#"elapsed\s+time|time\s+elapsed|(?:total|workout|running|my)\s+time"#), namingNumber(#"how\s+long\s+(?:since\s+i\s+started|has\s+this\s+(?:run|walk|hike|ride|workout)\s+been)"#, with: goingWords),
            namingNumber(#"how\s+(?:long|much\s+time|many\s+minutes)\s+(?:"# + haveIWords + #"|has\s+it|has\s+gone|in\s+am\s+i|am\s+i\s+in)"#, with: goingWords + "|been|it|by|out|here|done|passed")
        ], handler: liveTime),
        Pattern(id: "live_last_split", triggers: [
            #"^(?!\s*(?:is|am)\b|.*\blooking\b)"# + namingNumber(#"(?:last|that|that\s+last)\s+(?:split|mile|"# + kilometerWords + #")|split\s+time"#, with: "was|fast|quick|long|did|take|took|time|split|pace")
        ], handler: liveLastSplit),
        Pattern(id: "live_cadence", triggers: [namingNumber(#"cadence|step\s+rate|steps\s+(?:per|a)\s+minute"#, with: "many")], handler: liveCadence),
        Pattern(id: "live_climbed", triggers: [
            #"^(?!.*\bthis\b)"# + namingNumber(#"total\s+(?:climb(?:ing)?|elevation|ascent)|ascent|(?:elevation|height)\s+gain(?:ed)?"#, with: "total|much|have|i['’]?ve"),
            namingNumber(#"how\s+(?:much|far|high|many\s+(?:feet|met(?:er|re)s)(?:\s+of)?)\s+(?:(?:elevation|climbing|climb|height)\s+)?"# + haveIWords, with: "climbed|climb|gained|gain|done")
                .replacingOccurrences(of: #"^\s*"#, with: #"^(?=.*(?:climb|elevation|height))\s*"#)
        ], handler: liveClimbed),
        Pattern(id: "live_zone", triggers: [
            namingNumber("zone(?:\\s+am\\s+i\\s+in)?", with: #"heart|rate|hr|which|still|in"#), #"^\s*am\s+i\s+(?:still\s+)?in\s+zone\s+(?:[1-5]|one|two|three|four|five)(?:\s+(?:right\s+)?now)?\s*$"#
        ], handler: liveZone)
    ]

    // MARK: Handlers

    static func livePace(_: String, _ ctx: MatchContext) -> String? {
        guard let live = ctx.liveWorkout, live.workoutPaused != true, let pace = paceText(live.currentPaceSecPerKm) else { return nil }
        return String(localized: "Your pace is \(pace).", bundle: LanguageManager.appBundle)
    }

    static func liveAveragePace(_: String, _ ctx: MatchContext) -> String? {
        guard let live = ctx.liveWorkout,
              let pace = UnitsPreferenceStore.current.formatPace(elapsedSec: live.elapsedSeconds, distanceMeters: live.distanceMeters) else { return nil }
        return String(localized: "Your average pace is \(pace).", bundle: LanguageManager.appBundle)
    }

    /// "How fast am I going" is a speed on a bike and a pace on foot.
    static func liveSpeed(_ utterance: String, _ ctx: MatchContext) -> String? {
        guard let live = ctx.liveWorkout, live.workoutPaused != true else { return nil }
        let rides = [Sport.bike, .indoorBike].map(\.displayName)
        guard rides.contains(live.sport) || utterance.contains("speed") else { return livePace(utterance, ctx) }
        guard let speed = live.currentSpeedMS, speed > 0 else { return nil }
        return String(localized: "Your speed is \(UnitDisplay.unitSpeedText(speed, length: UnitsPreferenceStore.current)).", bundle: LanguageManager.appBundle)
    }

    static func liveDistance(_: String, _ ctx: MatchContext) -> String? {
        guard let live = ctx.liveWorkout, live.distanceMeters > 0 else { return nil }
        return String(localized: "You've gone \(UnitsPreferenceStore.current.formatDistance(meters: live.distanceMeters)).", bundle: LanguageManager.appBundle)
    }

    static func liveTime(_: String, _ ctx: MatchContext) -> String? {
        guard let live = ctx.liveWorkout, live.elapsedSeconds >= 60 else { return nil }
        return String(localized: "Your workout time is \(spokenDuration(minutes: live.elapsedSeconds / 60)).", bundle: LanguageManager.appBundle)
    }

    static func liveCadence(_: String, _ ctx: MatchContext) -> String? {
        guard let cadence = ctx.liveWorkout?.cadenceStepsPerMin, cadence > 0 else { return nil }
        return String(localized: "Your cadence is \(Int(cadence.rounded())).", bundle: LanguageManager.appBundle)
    }

    static func liveClimbed(_: String, _ ctx: MatchContext) -> String? {
        guard let live = ctx.liveWorkout, live.gpsFixCount > 0 else { return nil }
        return String(localized: "You've climbed \(UnitsPreferenceStore.current.formatElevation(meters: live.elevationGainMeters)).", bundle: LanguageManager.appBundle)
    }

    static func liveZone(_: String, _ ctx: MatchContext) -> String? {
        guard let live = ctx.liveWorkout, let hr = live.heartRate, let zone = HRZone.classify(hr: hr, userMaxHR: live.userMaxHR) else { return nil }
        return String(localized: "You're in zone \(zone.rawValue), heart rate \(hr).", bundle: LanguageManager.appBundle)
    }

    // MARK: The last split

    /// The last whole mile or kilometre, whichever was asked for; "split"
    /// means the user's own unit.
    static func liveLastSplit(_ utterance: String, _ ctx: MatchContext) -> String? {
        let imperial = UnitsPreferenceStore.current.resolved == .imperial
        let asksKilometer = utterance.range(of: #"\b"# + kilometerWords + #"\b"#, options: .regularExpression) != nil
        let asksMile = utterance.contains("mile") || (imperial && !asksKilometer)
        let unit = asksMile ? UnitConstants.metersPerMile : 1_000
        guard let seconds = lastSplitSeconds(of: unit, in: ctx.liveSamples) else { return nil }
        let time = Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
        return asksMile
            ? String(localized: "Your last mile was \(time).", bundle: LanguageManager.appBundle)
            : String(localized: "Your last kilometer was \(time).", bundle: LanguageManager.appBundle)
    }

    /// The seconds between the samples that first reached the last two whole
    /// multiples of `unit` metres; nil before the first is complete.
    static func lastSplitSeconds(of unit: Double, in samples: [WorkoutSample]) -> Int? {
        let reached = samples.compactMap(\.distanceMeters).max() ?? 0
        let whole = (reached / unit).rounded(.down)
        guard whole >= 1, let end = samples.first(where: { ($0.distanceMeters ?? 0) >= whole * unit }) else { return nil }
        let start = whole == 1 ? 0 : samples.first { ($0.distanceMeters ?? 0) >= (whole - 1) * unit }?.offsetSec ?? 0
        return end.offsetSec > start ? end.offsetSec - start : nil
    }
}
