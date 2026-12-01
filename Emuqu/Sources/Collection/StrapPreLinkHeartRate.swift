import Foundation

#if canImport(PolarBleSdk)

    /// Live heart rate while the SDK is still connecting.
    ///
    /// Connect starts two things at once: the SDK's connect, which waits for
    /// the strap to advertise and then sets every Polar service up, and this,
    /// which asks iOS for the strap's standard Heart Rate Service alone
    /// (`StandardHeartRateLink`) and shows each beat as it arrives. A strap in
    /// reach sends its first beat a few seconds in, whatever the SDK is doing.
    /// Once the SDK's link is up, its heart-rate feed (`StrapHeartRateFeed`)
    /// opens a subscription of its own on the same connection, which ends this
    /// one, and the attempts stop.
    ///
    /// Each attempt subscribes on the strap's CoreBluetooth identifier: the one
    /// saved from an earlier link, or, with none saved or after
    /// `attemptsOnSavedId` silent attempts on it, the one found by the strap's
    /// advertised name. An attempt with no beat inside
    /// `StrapDiscoveryState.preLinkAttemptSec` is ended and another opened,
    /// which connects the Heart Rate Service afresh. The attempts go on for as
    /// long as the connect they were started for is pending, through drops the
    /// SDK retries, and stop when it links, is cancelled or is replaced.
    @MainActor
    struct StrapPreLinkHeartRate {
        let link: StrapLinkControl
        let found: StrapDiscoveryState
        let stream: StrapStreamSession

        /// How long one attempt has for a beat: a strap in reach connects,
        /// offers the service and sends a beat within a few seconds, so ten
        /// keeps the first beat inside fifteen seconds even when the first
        /// attempt is the one that stalls.
        nonisolated static let attemptSec: TimeInterval = 10
        /// How long a lookup by name may scan.
        static let searchSec: TimeInterval = 8
        /// Silent attempts on a saved identifier before the strap is looked up
        /// by name instead: iOS can know a strap paired again by a new one.
        static let attemptsOnSavedId = 2

        private var state: StrapLinkState { link.state }

        /// Starts the attempts for `deviceId`, replacing any already running.
        func start(deviceId: String) {
            found.heartRateFirstTask?.cancel()
            found.heartRateFirstDeviceId = deviceId
            let preLink = self
            found.heartRateFirstTask = Task { await preLink.run(deviceId: deviceId) }
        }

        /// Ends the attempts and lets go of a strap the SDK never took over.
        func end() {
            found.heartRateFirstTask?.cancel()
            found.heartRateFirstTask = nil
            guard found.heartRateFirstDeviceId != nil else { return }
            found.heartRateFirstDeviceId = nil
            link.releaseStandardHeartRate()
        }

        /// The connect these attempts were started for is still waiting on the
        /// SDK's link.
        private func isWaiting(for deviceId: String) -> Bool {
            state.connectionState == .connecting && state.pendingDeviceId == deviceId
        }

        private func run(deviceId: String) async {
            var failures = 0
            while !Task.isCancelled, isWaiting(for: deviceId) {
                let delivered = await attempt(deviceId: deviceId, afterFailures: failures)
                guard !Task.isCancelled else { return }
                failures = delivered ? 0 : failures + 1
                let delay = StrapFeedHealth.resubscribeDelay(afterFailures: failures - 1)
                _ = await link.runtime.signal.wait(timeout: delay)
            }
        }

        /// One subscription, until it ends; true when it delivered a beat. The
        /// check that the connect is still waiting runs after the lookup and
        /// with no suspension before the subscription opens, so a link that
        /// came up meanwhile keeps its feed's subscription.
        private func attempt(deviceId: String, afterFailures failures: Int) async -> Bool {
            guard let peripheralId = await peripheral(for: deviceId, afterFailures: failures),
                  !Task.isCancelled, isWaiting(for: deviceId),
                  let api = link.radio.strapAPI else { return false }
            let beats = api.startHrStreaming(deviceId, peripheralId: peripheralId)
            return await deliver(beats, deviceId: deviceId)
        }

        /// The saved identifier, or the one found by name, which is saved.
        private func peripheral(for deviceId: String, afterFailures failures: Int) async -> UUID? {
            let saved = StrapPairingStore.peripheralId(for: deviceId)
            if let saved, failures < Self.attemptsOnSavedId { return saved }
            guard let api = link.radio.strapAPI,
                  let named = await api.findHeartRatePeripheral(deviceId, within: Self.searchSec)
            else { return saved }
            StrapPairingStore.savePeripheralId(named, for: deviceId)
            return named
        }

        /// Shows each beat until the subscription ends or goes silent. A beat
        /// shown from a subscription that ended while the connect is still
        /// waiting is cleared, so no surface shows a rate the strap is no
        /// longer sending.
        private func deliver(_ beats: AsyncThrowingStream<[StrapHRSample], Error>, deviceId: String) async -> Bool {
            let stream = stream
            let drain = Task { await StrapHeartRateFeed.drain(beats, { stream.ingestHeartRate($0) }).samples }
            let watch = Task { await endWhenSilent(drain) }
            let samples = await withTaskCancellationHandler { await drain.value } onCancel: { drain.cancel() }
            watch.cancel()
            if !Task.isCancelled, isWaiting(for: deviceId) { state.clearHeartRate() }
            return samples > 0
        }

        /// Ends the subscription once a whole attempt window passes without a
        /// beat, from its start or from the last window that had one.
        private func endWhenSilent(_ drain: Task<Int, Never>) async {
            var windowStart = Date()
            while await Self.pause(found.preLinkAttemptSec) {
                guard (state.currentHeartRateAt ?? .distantPast) < windowStart else {
                    windowStart = Date()
                    continue
                }
                debugLog("[PolarManager] No heart rate \(Int(found.preLinkAttemptSec)) s into this attempt; connecting the Heart Rate Service again")
                drain.cancel()
                return
            }
        }

        /// False when cancelled before `seconds` passed.
        private static func pause(_ seconds: TimeInterval) async -> Bool {
            do {
                try await Task.sleep(for: .seconds(max(seconds, 0)))
                return true
            } catch {
                return false
            }
        }
    }

#endif
