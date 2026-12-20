import Foundation
#if canImport(PolarBleSdk)
    import PolarBleSdk
#endif

/// One heart-rate sample from the strap's HR service.
struct StrapHRSample: Equatable, Sendable {
    let hr: Int
    let rrsMs: [Int]
    let rrAvailable: Bool
    /// What the sample says about the sensor touching the skin.
    var skinContact: StrapSkinContact = .notReported
}

/// What a sample says about the sensor touching the skin. A strap that does
/// not report contact says nothing either way, which is not "no contact".
enum StrapSkinContact: Equatable, Sendable {
    case notReported
    case touching
    case notTouching

    /// From the strap's two contact answers: whether it reports contact at
    /// all, and whether it detects it.
    static func reported(supported: Bool, detected: Bool) -> StrapSkinContact {
        guard supported else { return .notReported }
        return detected ? .touching : .notTouching
    }
}

/// One optical interval from a Verity Sense PPI stream.
struct StrapPPIReading: Equatable, Sendable {
    let ppInMs: Int
    let ppErrorEstimate: Int
    let blockerBit: Int
    let hr: Int
    /// The SDK's `skinContactSupported` / `skinContactStatus` for the sample.
    var skinContact: StrapSkinContact = .notReported
}

/// The strap's heart-rate subscription: one per link, opened as soon as the
/// link exists and kept open for the life of the link.
///
/// ## Why one long-lived subscription
///
/// SDK 8.x shares one upstream per device between subscribers and tears it down
/// when the last subscriber leaves; cancelling one subscriber and opening
/// another in the same breath can race that teardown and end the new stream.
/// A single subscription has nothing to race. Sessions do not subscribe: they
/// start buffering the beats this feed already delivers.
///
/// ## Where the beats come from
///
/// Heart rate is read from the strap's standard Heart Rate Service through
/// `StandardHeartRateLink`, not from the SDK: the SDK delivers heart rate only
/// once its whole setup of the strap is done, which on a slow link can take
/// the better part of a minute. The subscription is opened as soon as the SDK
/// reports the link, on the peripheral the SDK named; if it ends, the feed
/// re-opens it on a short schedule and on every link change.
///
/// A Verity Sense switches to its PPI stream for a session (PPI carries the
/// intervals), and back to HR afterwards.
@MainActor
struct StrapHeartRateFeed {
    let link: StrapLinkControl
    let stream: StrapStreamSession

    enum Kind: Equatable, Sendable {
        case heartRate
        case ppi
    }

    /// The task holds the feed's parts strongly. They live as long as the
    /// manager that owns them, and the loop ends as soon as its link
    /// generation is superseded or the task is cancelled, which releases them.
    func start(generation: Int) {
        let feed = self
        link.runtime.feedTask?.cancel()
        link.runtime.feedTask = Task {
            await Self.run(generation: generation, feed: feed)
        }
    }

    /// Re-open the subscription on the current link.
    func restart() {
        guard link.state.readiness.isLinked else { return }
        start(generation: link.state.readiness.generation)
    }

    static func desiredKind(deviceType: PolarDeviceType?, sessionActive: Bool) -> Kind {
        deviceType == .veritySense && sessionActive ? .ppi : .heartRate
    }

    private func isCurrent(generation: Int) -> Bool {
        link.state.readiness.isLinked && link.state.readiness.generation == generation
    }

    private static func run(generation: Int, feed: StrapHeartRateFeed) async {
        var failures = 0
        var lastFailure = ""
        let openedAt = Date()
        while !Task.isCancelled, feed.isCurrent(generation: generation) {
            let kind = await feed.resolveKind(generation: generation)
            guard !Task.isCancelled, feed.isCurrent(generation: generation) else { return }
            let pass = await feed.openAndDrain(kind: kind)
            guard !Task.isCancelled else { return }
            failures = pass.samples > 0 ? 0 : failures + 1
            let failure = pass.error.map { "\($0)" } ?? "stream ended"
            if failure != lastFailure || failures % 10 == 0 {
                logPass(kind, pass, failure: failure, attempt: failures, since: openedAt)
                lastFailure = failure
            }
            _ = await feed.link.runtime.signal.wait(timeout: StrapFeedHealth.resubscribeDelay(afterFailures: failures))
        }
    }

    /// Called for a changed outcome, every tenth identical failure, and every
    /// pass that delivered samples (`run` resets the failure count to 0
    /// then, which the every-tenth test also passes): a working feed ending
    /// is worth a line each time, and a strap that keeps refusing shows up as
    /// a count and a duration rather than going silent.
    private static func logPass(_ kind: Kind, _ pass: Pass, failure: String, attempt: Int, since openedAt: Date) {
        let elapsed = Int(Date().timeIntervalSince(openedAt))
        debugLog("[PolarManager] \(kind) subscription ended after \(pass.samples) sample(s): \(failure) — attempt \(attempt), \(elapsed) s since the link came up; re-opening")
    }

    /// PPI needs the measurement service; a strap that does not offer it is
    /// served from HR.
    private func resolveKind(generation: Int) async -> Kind {
        let kind = Self.desiredKind(deviceType: link.state.connectedDeviceType, sessionActive: stream.isStreaming)
        guard kind == .ppi else { return .heartRate }
        let outcome = await link.awaitFeature(
            .onlineStreaming, until: nil, while: { isCurrent(generation: generation) }
        )
        return outcome == .unavailable ? .heartRate : .ppi
    }

    /// What one opened subscription delivered before it ended.
    struct Pass {
        var samples = 0
        var error: Error?
    }

    private func openAndDrain(kind: Kind) async -> Pass {
        #if canImport(PolarBleSdk)
            guard let api = link.radio.strapAPI, let deviceId = link.state.connectedDeviceId else { return Pass() }
            switch kind {
            case .heartRate:
                let peripheralId = link.runtime.linkedPeripheralId
                return await Self.drain(api.startHrStreaming(deviceId, peripheralId: peripheralId)) { stream.ingestHeartRate($0) }
            case .ppi:
                return await Self.drain(api.startPpiStreaming(deviceId)) { stream.ingestPpi(Self.ppiReadings($0)) }
            }
        #else
            return Pass()
        #endif
    }

    #if canImport(PolarBleSdk)
        private static func ppiReadings(_ data: PolarPpiData) -> [StrapPPIReading] {
            data.samples.map {
                StrapPPIReading(
                    ppInMs: Int($0.ppInMs), ppErrorEstimate: Int($0.ppErrorEstimate),
                    blockerBit: $0.blockerBit, hr: Int($0.hr),
                    skinContact: .reported(supported: $0.skinContactSupported != 0, detected: $0.skinContactStatus != 0)
                )
            }
        }
    #endif

    /// Deliver every element of `stream` to `handle` in order until the stream
    /// ends, fails, or the task is cancelled, and report how it went.
    ///
    /// Takes the stream rather than the SDK so ordering, cancellation and
    /// failure handling are testable with a synthetic stream; what only a strap
    /// proves is that the SDK's radio code emits samples. The stream type is
    /// concrete because on iOS 17 iteration calls the iterator off this actor,
    /// which the compiler allows only for an iterator it knows is not isolated.
    static func drain<Element>(
        _ stream: AsyncThrowingStream<Element, Error>,
        _ handle: (Element) -> Void
    ) async -> Pass {
        var pass = Pass()
        do {
            try await forward(stream, counting: &pass.samples, handle)
        } catch {
            pass.error = error
        }
        return pass
    }

    private static func forward<Element>(
        _ stream: AsyncThrowingStream<Element, Error>,
        counting count: inout Int,
        _ handle: (Element) -> Void
    ) async throws {
        for try await element in stream {
            guard !Task.isCancelled else { return }
            count += 1
            handle(element)
        }
    }
}
