import Foundation

/// What a fact says when an Apple Health read did not give data: "none"
/// when Health answered with none (`TrainingHealthQueries.answersAsNone`:
/// access refused or never asked, no data, Health not on this device), and
/// "unanswered" for any other error or a read that timed out, which says
/// nothing about whether there is data.
enum HealthFactAnswer {
    /// The detail every unanswered Apple Health read reports.
    static let unansweredDetail = "Apple Health could not be read just now — this says nothing about whether there is data; try again"

    /// A read that failed for a reason other than "none", or timed out.
    static let unanswered = FactValue.missing(reason: .notYetComputed, detail: unansweredDetail)

    /// The value for a read that threw `error`: `.notRecorded` with
    /// `noneDetail` when the error answers the read with none, else
    /// `unanswered`.
    static func missing(forFailure error: any Error, noneDetail: String) -> FactValue {
        guard TrainingHealthQueries.answersAsNone(error) else {
            debugLog("[HealthFactAnswer] Apple Health read unanswered: \(error.localizedDescription)", level: .warning)
            return unanswered
        }
        return .missing(reason: .notRecorded, detail: noneDetail)
    }

    /// A bounded read of `read`: nil when it did not finish within
    /// `seconds`, else its result.
    static func boundedRead<T: Sendable>(
        within timeout: AssistantTimeout, _ read: @escaping @Sendable () async throws -> T
    ) async -> Result<T, any Error>? {
        await FactResolveTimeout.withTimeout(timeout) {
            do {
                return .success(try await read())
            } catch {
                return .failure(error)
            }
        }
    }
}
