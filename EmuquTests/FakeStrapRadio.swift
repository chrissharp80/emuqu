@testable import Emuqu
import Foundation
import PolarBleSdk

/// A strap that isn't there.
///
/// Answers the twenty calls the app makes on the strap (`StrapRadio`) from
/// a script, so the sequences that only ever ran on a chest — arming the H10's
/// overnight recording, the morning fetch, a Verity night — can be driven in a
/// test. It records what was asked of it, in order, so a test can assert the
/// app did not, say, clear a recording before reading it.
///
/// Every stored property is behind one lock: the app calls these from the main
/// actor, from detached tasks, and from stream consumers, and a fake that races
/// would fail for reasons that have nothing to do with the code under test.
final class FakeStrapRadio: StrapRadio, @unchecked Sendable {
    /// One call the app made.
    enum Call: Equatable {
        case connect(String)
        case disconnect(String)
        case startHrStreaming
        case startPpiStreaming
        case startRecording(exerciseId: String)
        case stopRecording
        case requestRecordingStatus
        case listExercises
        case fetchExercise(entryId: String)
        case removeExercise(entryId: String)
        case startOfflineRecording
        case stopOfflineRecording
        case offlineRecordingStatus
        case availableOfflineTypes
        case listOfflineRecordings
        case getOfflineRecord(path: String)
        case removeOfflineRecord(path: String)
    }

    /// A listing row, in Sendable pieces. `PolarOfflineRecordingEntry` is not
    /// Sendable, so the entry is built where it is handed over.
    private struct OfflineRow: Sendable {
        let path: String
        let date: Date
        var size: UInt = 1024
    }

    private struct State {
        var calls: [Call] = []
        var recordingOngoing = false
        var recordingEntryId = ""
        var exercises: [PolarExerciseEntry] = []
        var exerciseData: [String: PolarExerciseData] = [:]
        var offlineEntries: [OfflineRow] = []
        var offlineData: [String: PolarOfflineRecordingData] = [:]
        /// Sub-files whose read comes back empty, which the SDK skips with
        /// only a trace.
        var emptySubFiles: Set<String> = []
        var offlineOngoing: [PolarDeviceDataType: Bool] = [:]
        /// What the strap's feature list answers; nil throws, as a strap
        /// whose measurement service is not up does.
        var offlineTypes: Set<PolarDeviceDataType>?
        var hrSamples: [[StrapHRSample]] = []
        var hrPeripheralIds: [UUID?] = []
        var ppiSamples: [PolarPpiData] = []
        /// Refusals to serve before each call type starts succeeding — the
        /// SDK's "not ready yet" answer while the strap finishes its setup.
        var refusalsLeft: [String: Int] = [:]
        /// Calls that never answer, the way the SDK's continuations never
        /// fire on a stale link.
        var hanging: Set<String> = []
        /// The calls held by `hanging`, answered by `release`.
        var held: [String: [UnsafeContinuation<Void, Never>]] = [:]
        /// What a lookup by advertised name finds, and how many were made.
        var namedPeripheral: UUID?
        var peripheralLookups = 0
        /// How long a lookup takes to answer, so a test can act while one is
        /// in flight.
        var lookupDelay: TimeInterval = 0
        var heartRateReleases = 0
        /// Whether the app's own Heart Rate Service connection holds the
        /// strap; it never does unless a test says so.
        var holdsHeartRateLink = false
        /// A scan runs until it is cancelled, as the SDK's does while no
        /// strap answers, instead of ending at once.
        var searchStaysOpen = false
        /// The offline entries are listed from this listing on (1: always).
        var entriesListedFrom = 1
        var listingsServed = 0
    }

    /// Runs as each exercise fetch is served, so a test can act mid-transfer.
    var onFetchExercise: (@Sendable () -> Void)?

    private let state = NSLock()
    private var value = State()

    private func withState<T>(_ body: (inout State) -> T) -> T {
        state.lock()
        defer { state.unlock() }
        return body(&value)
    }

    // MARK: - Scripting

    var calls: [Call] { withState { $0.calls } }
    /// The peripheral each heart-rate subscription was asked to attach to.
    var hrPeripheralIds: [UUID?] { withState { $0.hrPeripheralIds } }
    /// How many times the strap was looked up by its advertised name.
    var peripheralLookups: Int { withState { $0.peripheralLookups } }

    /// How many times the Heart Rate Service's connection was let go.
    var heartRateReleases: Int { withState { $0.heartRateReleases } }

    /// The identifier a lookup by advertised name answers with, after
    /// `delay`; nil finds nothing.
    func advertise(peripheralId: UUID?, after delay: TimeInterval = 0) {
        withState { $0.namedPeripheral = peripheralId; $0.lookupDelay = delay }
    }

    /// The app's own Heart Rate Service connection holds the strap
    /// (`heartRateLinkHolds`), or no longer does.
    func holdHeartRateLink(_ holds: Bool) {
        withState { $0.holdsHeartRateLink = holds }
    }

    /// Scans run until cancelled (`searchStaysOpen`).
    func keepSearchOpen() {
        withState { $0.searchStaysOpen = true }
    }

    func setRecording(ongoing: Bool, entryId: String = "") {
        withState { $0.recordingOngoing = ongoing; $0.recordingEntryId = entryId }
    }

    /// An exercise sitting on the strap, with the beats it holds.
    func addExercise(entryId: String, path: String = "/U/0/E", date: Date = Date(), rrMs: [UInt32]) {
        withState {
            $0.exercises.append((path: path, date: date, entryId: entryId))
            $0.exerciseData[entryId] = (interval: 1, samples: rrMs)
        }
    }

    /// A Verity offline recording. `path` decides how the SDK's listing groups
    /// it: a night split into sub-files lists once per file.
    func addOfflineRecording(path: String, date: Date, ppiMs: [Int]) {
        let samples = ppiMs.map {
            (
                timeStamp: UInt64(0), hr: 60, ppInMs: UInt16($0), ppErrorEstimate: UInt16(0),
                blockerBit: 0, skinContactStatus: 1, skinContactSupported: 1
            )
        }
        withState {
            $0.offlineEntries.append(OfflineRow(path: path, date: date))
            $0.offlineData[path] = .ppiOfflineRecordingData((timeStamp: 0, samples: samples), startTime: date)
        }
    }

    /// What the strap answers when asked which types it records offline;
    /// nil makes the read throw.
    func answerOfflineTypes(_ types: Set<PolarDeviceDataType>?) {
        withState { $0.offlineTypes = types }
    }

    /// The listed size of the sub-file at `path`, as a recording still being
    /// written grows.
    func setOfflineSize(path: String, bytes: UInt) {
        withState { fake in
            guard let index = fake.offlineEntries.firstIndex(where: { $0.path == path }) else { return }
            fake.offlineEntries[index].size = bytes
        }
    }

    /// The sub-file at `path` reads back empty, and the SDK skips it.
    func serveEmpty(path: String) {
        withState { _ = $0.emptySubFiles.insert(path) }
    }

    /// The offline entries are listed only from the `listing`-th listing on,
    /// as a sensor still writing a recording it was just told to stop.
    func listEntries(fromListing listing: Int) {
        withState { $0.entriesListedFrom = listing }
    }

    func setOfflineRecordingOngoing(_ ongoing: Bool, feature: PolarDeviceDataType = .ppi) {
        withState { $0.offlineOngoing[feature] = ongoing }
    }

    func queueHeartRate(bpm: Int, rrsMs: [Int]) {
        withState {
            $0.hrSamples.append([StrapHRSample(hr: bpm, rrsMs: rrsMs, rrAvailable: !rrsMs.isEmpty)])
        }
    }

    /// Make `call` refuse `times` times before it starts working, the way the
    /// SDK refuses locally until the strap's services are up.
    func refuse(_ call: String, times: Int, with error: Error = PolarErrors.notificationNotEnabled) {
        withState { $0.refusalsLeft[call] = times }
        refusalError = error
    }

    private var refusalError: Error = PolarErrors.notificationNotEnabled

    /// Make `call` never answer: not with a value, not with an error, not on
    /// cancellation — a stale BLE link.
    func hang(_ call: String) {
        withState { _ = $0.hanging.insert(call) }
    }

    /// Let `call` answer again, and answer every one held so far: a test that
    /// is done with a silent strap ends what it started instead of leaving it
    /// waiting into the next test.
    func release(_ call: String) {
        let waiting = withState { state -> [UnsafeContinuation<Void, Never>] in
            state.hanging.remove(call)
            return state.held.removeValue(forKey: call) ?? []
        }
        waiting.forEach { $0.resume() }
    }

    private func hangIfDue(_ call: String) async {
        guard withState({ $0.hanging.contains(call) }) else { return }
        await withUnsafeContinuation { (continuation: UnsafeContinuation<Void, Never>) in
            let held = withState { state -> Bool in
                guard state.hanging.contains(call) else { return false }
                state.held[call, default: []].append(continuation)
                return true
            }
            if !held { continuation.resume() }
        }
    }

    private func refusalIfDue(_ call: String) -> Error? {
        withState {
            guard let left = $0.refusalsLeft[call], left > 0 else { return nil }
            $0.refusalsLeft[call] = left - 1
            return refusalError
        }
    }

    private func record(_ call: Call) { withState { $0.calls.append(call) } }

    // MARK: - StrapRadio

    func connectToDevice(_ identifier: String) throws { record(.connect(identifier)) }
    func disconnectFromDevice(_ identifier: String) throws { record(.disconnect(identifier)) }

    func searchForDevice() -> AsyncThrowingStream<PolarDeviceInfo, Error> {
        let staysOpen = withState { $0.searchStaysOpen }
        return AsyncThrowingStream { continuation in
            if !staysOpen { continuation.finish() }
        }
    }

    func startHrStreaming(_: String, peripheralId: UUID?) -> AsyncThrowingStream<[StrapHRSample], Error> {
        record(.startHrStreaming)
        withState { $0.hrPeripheralIds.append(peripheralId) }
        if let error = refusalIfDue("startHrStreaming") {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        let queued = withState { $0.hrSamples }
        return AsyncThrowingStream { continuation in
            queued.forEach { continuation.yield($0) }
            // Stays open, like the real subscription: the feed treats a stream
            // that ends as something to re-open.
        }
    }

    func findHeartRatePeripheral(_: String, within _: TimeInterval) async -> UUID? {
        let delay = withState {
            $0.peripheralLookups += 1
            return $0.lookupDelay
        }
        if delay > 0 { await sleepQuietly(UInt64(delay * 1_000_000_000), context: "fake lookup") }
        return withState { $0.namedPeripheral }
    }

    func releaseHeartRate() {
        withState { $0.heartRateReleases += 1 }
    }

    func heartRateLinkHolds(_: UUID?) -> Bool {
        withState { $0.holdsHeartRateLink }
    }

    func startPpiStreaming(_: String) -> AsyncThrowingStream<PolarPpiData, Error> {
        record(.startPpiStreaming)
        if let error = refusalIfDue("startPpiStreaming") {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        let queued = withState { $0.ppiSamples }
        return AsyncThrowingStream { continuation in
            queued.forEach { continuation.yield($0) }
        }
    }

    func startRecording(
        _: String, exerciseId: String, interval _: RecordingInterval, sampleType _: SampleType
    ) async throws {
        record(.startRecording(exerciseId: exerciseId))
        if let error = refusalIfDue("startRecording") { throw error }
        // A real H10 refuses while a recording is already running; overwriting
        // it would be the SDK losing the user's night, which it does not do.
        if withState({ $0.recordingOngoing }) {
            throw PolarErrors.deviceError(description: "recording already running")
        }
        withState { $0.recordingOngoing = true; $0.recordingEntryId = exerciseId }
    }

    func stopRecording(_: String) async throws {
        record(.stopRecording)
        await hangIfDue("stopRecording")
        if let error = refusalIfDue("stopRecording") { throw error }
        withState { $0.recordingOngoing = false }
    }

    func requestRecordingStatus(_: String) async throws -> PolarRecordingStatus {
        record(.requestRecordingStatus)
        await hangIfDue("requestRecordingStatus")
        if let error = refusalIfDue("requestRecordingStatus") { throw error }
        return withState { (ongoing: $0.recordingOngoing, entryId: $0.recordingEntryId) }
    }

    func listExercises(_: String) -> AsyncThrowingStream<PolarExerciseEntry, Error> {
        record(.listExercises)
        if let error = refusalIfDue("listExercises") {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        // Like the H10, a recording still being written is not listed: it
        // appears once it is stopped and finalized.
        let entries = withState { state in
            state.exercises.filter { !(state.recordingOngoing && $0.entryId == state.recordingEntryId) }
        }
        return AsyncThrowingStream { continuation in
            entries.forEach { continuation.yield($0) }
            continuation.finish()
        }
    }

    func fetchExercise(_: String, entry: PolarExerciseEntry) async throws -> PolarExerciseData {
        record(.fetchExercise(entryId: entry.entryId))
        await hangIfDue("fetchExercise")
        if let error = refusalIfDue("fetchExercise") { throw error }
        guard let data = withState({ $0.exerciseData[entry.entryId] }) else {
            throw PolarErrors.deviceError(description: "no such exercise")
        }
        onFetchExercise?()
        return data
    }

    func removeExercise(_: String, entry: PolarExerciseEntry) async throws {
        record(.removeExercise(entryId: entry.entryId))
        withState {
            $0.exercises.removeAll { $0.entryId == entry.entryId }
            $0.exerciseData[entry.entryId] = nil
        }
    }

    func startOfflineRecording(
        _: String, feature: PolarDeviceDataType, settings _: PolarSensorSetting?, secret _: PolarRecordingSecret?
    ) async throws {
        record(.startOfflineRecording)
        if let error = refusalIfDue("startOfflineRecording") { throw error }
        withState { $0.offlineOngoing[feature] = true }
    }

    func stopOfflineRecording(_: String, feature: PolarDeviceDataType) async throws {
        record(.stopOfflineRecording)
        if let error = refusalIfDue("stopOfflineRecording") { throw error }
        withState { $0.offlineOngoing[feature] = false }
    }

    func getOfflineRecordingStatus(_: String) async throws -> [PolarDeviceDataType: Bool] {
        record(.offlineRecordingStatus)
        if let error = refusalIfDue("getOfflineRecordingStatus") { throw error }
        return withState { $0.offlineOngoing }
    }

    func getAvailableOfflineRecordingDataTypes(_: String) async throws -> Set<PolarDeviceDataType> {
        record(.availableOfflineTypes)
        guard let types = withState({ $0.offlineTypes }) else { throw PolarErrors.notificationNotEnabled }
        return types
    }

    func listOfflineRecordings(_: String) -> AsyncThrowingStream<PolarOfflineRecordingEntry, Error> {
        record(.listOfflineRecordings)
        if let error = refusalIfDue("listOfflineRecordings") {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        let rows = withState { state -> [OfflineRow] in
            state.listingsServed += 1
            return state.listingsServed >= state.entriesListedFrom ? state.offlineEntries : []
        }
        return AsyncThrowingStream { continuation in
            for row in rows {
                continuation.yield(PolarOfflineRecordingEntry(
                    path: row.path, size: row.size, date: row.date, type: .ppi
                ))
            }
            continuation.finish()
        }
    }

    /// Reports progress as the SDK does: zero, the bytes of every sub-file
    /// of the recording that did not read back empty, then the listed size
    /// whatever arrived, then the recording.
    func getOfflineRecordWithProgress(
        _: String, entry: PolarOfflineRecordingEntry, secret _: PolarRecordingSecret?
    ) -> AsyncThrowingStream<PolarOfflineRecordingResult, Error> {
        record(.getOfflineRecord(path: entry.path))
        if let error = refusalIfDue("getOfflineRecord") {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        let path = entry.path
        let size = Int64(entry.size)
        return AsyncThrowingStream { continuation in
            // Read where it is handed over: `PolarOfflineRecordingData` is not Sendable.
            let (data, received) = self.withState { fake -> (PolarOfflineRecordingData?, Int64) in
                let key = StrapOfflineRecordingEntries.recordingKey(forPath: path)
                let read = fake.offlineEntries.filter {
                    StrapOfflineRecordingEntries.recordingKey(forPath: $0.path) == key && !fake.emptySubFiles.contains($0.path)
                }
                return (fake.offlineData[path], read.reduce(0) { $0 + Int64($1.size) })
            }
            guard let data else { return continuation.finish(throwing: PolarErrors.deviceError(description: "no such recording")) }
            for bytes in [0, received, size] {
                continuation.yield(.progress(PolarOfflineRecordingProgress(bytesDownloaded: bytes, totalBytes: size, progressPercent: 0)))
            }
            continuation.yield(.complete(data))
            continuation.finish()
        }
    }

    func removeOfflineRecord(_: String, entry: PolarOfflineRecordingEntry) async throws {
        record(.removeOfflineRecord(path: entry.path))
        let removed = withState { fake -> Bool in
            // Removing one sub-file removes the recording's directory: every
            // sub-file goes from the listing and can no longer be read.
            let key = StrapOfflineRecordingEntries.recordingKey(forPath: entry.path)
            let paths = fake.offlineEntries
                .map(\.path)
                .filter { StrapOfflineRecordingEntries.recordingKey(forPath: $0) == key }
            for path in paths {
                fake.offlineData[path] = nil
            }
            fake.offlineEntries.removeAll { paths.contains($0.path) }
            return !paths.isEmpty
        }
        // So a second removal for the same recording finds nothing and fails,
        // as the sensor does — the real failure behind the duplicated-download
        // bug.
        guard removed else { throw PolarErrors.deviceError(description: "no such recording") }
    }
}
