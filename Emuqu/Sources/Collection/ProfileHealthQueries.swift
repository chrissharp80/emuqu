import Foundation
import HealthKit

/// The biometric profile Apple Health holds: body mass, date of birth and
/// biological sex, for the "Fill from Apple Health" button and the
/// assistant's facts.
///
/// A value over the part it uses: queries run through `access`.
@MainActor
struct ProfileHealthQueries {
    let access: HealthKitAccess

    /// The profile alone, for callers that do not report unanswered fields.
    func fetchBiometricProfile() async -> HealthKitManager.BiometricProfile {
        await fetchBiometricProfileRead().profile
    }

    /// The profile with the fields Apple Health did not answer. A field read
    /// that Health answered with none (`TrainingHealthQueries.answersAsNone`)
    /// is nil and answered; any other failure, and a body-mass query that
    /// timed out, is nil and listed in `unanswered`.
    func fetchBiometricProfileRead() async -> BiometricProfileRead {
        async let weight = bodyMassRead()
        let sex = Self.fieldRead { try access.store.biologicalSex().biologicalSex }
        let birth = Self.fieldRead { try Self.gregorianDate(access.store.dateOfBirthComponents()) }
        let mass = await weight
        let profile = HealthKitManager.BiometricProfile(bodyWeightKg: mass.value, biologicalSex: sex.value, dateOfBirth: birth.value)
        let reads: [(BiometricField, Bool)] = [(.weight, mass.isUnanswered), (.sex, sex.isUnanswered), (.dateOfBirth, birth.isUnanswered)]
        return BiometricProfileRead(profile: profile, unanswered: Set(reads.filter(\.1).map(\.0)))
    }

    /// Latest body-mass sample in kg, or nil if none / not authorized /
    /// unanswered.
    func fetchLatestBodyMassKg() async -> Double? {
        await bodyMassRead().value
    }

    /// The latest body-mass sample in kg, with a failed or timed-out query
    /// kept apart from "none".
    private func bodyMassRead() async -> HealthFieldRead<Double> {
        guard let type = HKQuantityType.quantityType(forIdentifier: .bodyMass) else { return .answered(nil) }
        do {
            let kg = try await access.runBoundedThrowingQuery(
                timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec,
                makeQuery: { resolve in Self.latestBodyMassQuery(type, resolve: resolve) },
                onTimeout: { .failure(HealthKitManager.HealthKitError.queryTimedOut("body mass")) }
            )
            return .answered(kg)
        } catch {
            return Self.classified(error)
        }
    }

    /// The newest body-mass sample, answered through `resolve`.
    nonisolated private static func latestBodyMassQuery(
        _ type: HKQuantityType, resolve: @escaping @Sendable (Result<Double?, any Error>) -> Void
    ) -> HKQuery {
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        return HKSampleQuery(sampleType: type, predicate: nil, limit: 1, sortDescriptors: [sort]) { _, samples, error in
            resolve(bodyMassResult(samples, error))
        }
    }

    /// A characteristic read: its value, or how its error classifies.
    private static func fieldRead<T: Sendable>(_ read: () throws -> T?) -> HealthFieldRead<T> {
        do {
            return .answered(try read())
        } catch {
            return classified(error)
        }
    }

    private static func classified<T: Sendable>(_ error: any Error) -> HealthFieldRead<T> {
        guard TrainingHealthQueries.answersAsNone(error) else {
            debugLog("[ProfileHealthQueries] profile field unanswered: \(error.localizedDescription)", level: .warning)
            return .unanswered
        }
        return .answered(nil)
    }

    /// HealthKit's birth-date components are Gregorian; building them with
    /// the user's calendar (Buddhist, Japanese) would give the wrong year.
    private static func gregorianDate(_ components: DateComponents) -> Date? {
        Calendar(identifier: .gregorian).date(from: components)
    }

    nonisolated private static func bodyMassResult(_ samples: [HKSample]?, _ error: (any Error)?) -> Result<Double?, any Error> {
        guard let error else { return .success(firstBodyMassKg(samples)) }
        return .failure(error)
    }

    nonisolated private static func firstBodyMassKg(_ samples: [HKSample]?) -> Double? {
        guard let sample = samples?.first as? HKQuantitySample else { return nil }
        return sample.quantity.doubleValue(for: .gramUnit(with: .kilo))
    }
}

/// A field of the Apple Health biometric profile.
enum BiometricField: Sendable, CaseIterable {
    case weight, sex, dateOfBirth
}

/// The biometric profile and the fields Apple Health did not answer.
struct BiometricProfileRead {
    let profile: HealthKitManager.BiometricProfile
    let unanswered: Set<BiometricField>
}

/// One profile field's read: answered (with a value or none), or
/// unanswered (failed or timed out).
enum HealthFieldRead<T: Sendable>: Sendable {
    case answered(T?)
    case unanswered

    var value: T? {
        if case let .answered(value) = self { return value }
        return nil
    }

    var isUnanswered: Bool {
        if case .unanswered = self { return true }
        return false
    }
}
