import Foundation

extension VO2MaxCoordinator {
    /// Section 10: the live reading for the workout so far, built and solved
    /// off the main thread from the state stored before the workout, carried
    /// to the workout's date, so nothing is counted twice. Nil until the
    /// estimate has been built once, and while a heart-rate-limiting
    /// medication applies, as on the card.
    func liveReading(_ snapshot: VO2LiveSnapshot) async -> VO2LiveReading? {
        guard let estimate = lastEstimate, let person = lastPerson else { return nil }
        let start = snapshot.session.startDate
        guard !person.isOnMedication(start), !person.isExcludedByMedication(start) else { return nil }
        let resting = VO2RestingSwitch(person: person).resting(on: start, state: estimate.state.advanced(to: start))
        guard let restingValue = resting.value,
              let maximum = VO2MaxHeartRatePolicy.value(person.maxHeartRate, birthday: person.birthday, on: start, calendar: calendar) else { return nil }
        let context = VO2WorkoutContext(
            bodyMassKg: resting.state.weightInUse, restingHeartRate: restingValue, maxHeartRate: maximum,
            highestRefusedReading: person.maxHeartRate.highestRefused
        )
        return await Self.solveLive(snapshot, state: resting.state, context: context, calendar: calendar)
    }

    nonisolated static func solveLive(_ snapshot: VO2LiveSnapshot, state: VO2State, context: VO2WorkoutContext, calendar: Calendar) async -> VO2LiveReading? {
        await Task.detached(priority: .utility) {
            guard let input = snapshot.input() else { return nil }
            return VO2LiveEstimate(state: state, context: context, calendar: calendar).reading(for: input, at: snapshot.now)
        }.value
    }
}
