import Foundation
#if canImport(PolarBleSdk)
    import PolarBleSdk
#endif

#if canImport(PolarBleSdk)

    /// Everything the app asks the strap's radio to do.
    ///
    /// The Polar SDK is the one part of the recording path that cannot run in a
    /// test: it needs a strap on a chest and a radio. Without a seam, the paths
    /// this product exists for — arming the H10's overnight recording, fetching
    /// it in the morning, a Verity Sense night — are provable only by wearing
    /// the strap overnight and looking at the result the next day. A night is a
    /// slow unit test, and a wrong answer costs the user the night.
    ///
    /// Nineteen calls is the app's entire surface on the strap. Behind this
    /// protocol, `StrapAPI` forwards live heart rate to the standard Heart Rate
    /// Service and every other call to Polar; in tests a fake strap answers
    /// them, so the sequencing around them — readiness, retries, date
    /// validation, sub-file grouping, the morning fetch — is exercised for
    /// real.
    ///
    /// The protocol deliberately speaks the SDK's own types. Translating them
    /// would mean a second model to keep in step with Polar's, and the bugs
    /// worth catching here live in the sequence, not in the field names. Heart
    /// rate is the exception because it does not come from the SDK.
    protocol StrapRadio: Sendable {
        // MARK: Connection
        func connectToDevice(_ identifier: String) throws
        func disconnectFromDevice(_ identifier: String) throws
        func searchForDevice() -> AsyncThrowingStream<PolarDeviceInfo, Error>

        // MARK: Online streaming
        /// Live heart rate, from the strap's standard Heart Rate Service — not
        /// the SDK's, which delivers only after its full setup of the strap
        /// (`StandardHeartRateLink`). `peripheralId` is the strap's
        /// CoreBluetooth identifier: reported with the SDK's connection, saved
        /// from an earlier one, or found by the strap's advertised name.
        @MainActor func startHrStreaming(
            _ identifier: String, peripheralId: UUID?
        ) -> AsyncThrowingStream<[StrapHRSample], Error>
        func startPpiStreaming(_ identifier: String) -> AsyncThrowingStream<PolarPpiData, Error>
        /// The CoreBluetooth identifier of the strap `identifier`, found by its
        /// advertised name, for a strap with none saved from an earlier link;
        /// nil after `seconds` without it (`StandardHeartRateLink.findPeripheral`).
        @MainActor func findHeartRatePeripheral(_ identifier: String, within seconds: TimeInterval) async -> UUID?
        /// Lets go of the strap on the Heart Rate Service's own connection:
        /// its subscription, a connect still pending and a lookup still
        /// scanning (`StandardHeartRateLink.releaseAll`).
        @MainActor func releaseHeartRate()
        /// Whether the Heart Rate Service's own connection holds the strap
        /// `peripheralId` now (`StandardHeartRateLink.holdsConnection`).
        @MainActor func heartRateLinkHolds(_ peripheralId: UUID?) -> Bool

        // MARK: H10 exercise recording
        func startRecording(
            _ identifier: String, exerciseId: String, interval: RecordingInterval, sampleType: SampleType
        ) async throws
        func stopRecording(_ identifier: String) async throws
        func requestRecordingStatus(_ identifier: String) async throws -> PolarRecordingStatus
        func listExercises(_ identifier: String) -> AsyncThrowingStream<PolarExerciseEntry, Error>
        func fetchExercise(_ identifier: String, entry: PolarExerciseEntry) async throws -> PolarExerciseData
        func removeExercise(_ identifier: String, entry: PolarExerciseEntry) async throws

        // MARK: Verity Sense offline recording
        func startOfflineRecording(
            _ identifier: String, feature: PolarDeviceDataType,
            settings: PolarSensorSetting?, secret: PolarRecordingSecret?
        ) async throws
        func stopOfflineRecording(_ identifier: String, feature: PolarDeviceDataType) async throws
        func getOfflineRecordingStatus(_ identifier: String) async throws -> [PolarDeviceDataType: Bool]
        /// The data types the strap says it can record offline: a read of the
        /// strap's own feature list, not a lookup by its advertised name.
        func getAvailableOfflineRecordingDataTypes(_ identifier: String) async throws -> Set<PolarDeviceDataType>
        func listOfflineRecordings(_ identifier: String) -> AsyncThrowingStream<PolarOfflineRecordingEntry, Error>
        /// The recording with the progress the SDK reports while reading it,
        /// from which the app counts the bytes that arrived.
        func getOfflineRecordWithProgress(
            _ identifier: String, entry: PolarOfflineRecordingEntry, secret: PolarRecordingSecret?
        ) -> AsyncThrowingStream<PolarOfflineRecordingResult, Error>
        func removeOfflineRecord(_ identifier: String, entry: PolarOfflineRecordingEntry) async throws
    }

    /// The Polar SDK, and the standard Heart Rate Service for live heart rate,
    /// behind the protocol.
    ///
    /// `@unchecked Sendable`: the SDK object is thread-safe by contract (every
    /// call is marshalled onto its own queues) but Polar does not declare it
    /// `Sendable`. This wrapper is the one place that assertion is made, so the
    /// coordinators' async helpers can hold it across suspension points.
    struct StrapAPI: StrapRadio, @unchecked Sendable {
        let sdk: PolarBleApi
        let heartRate: StandardHeartRateLink

        func connectToDevice(_ identifier: String) throws { try sdk.connectToDevice(identifier) }
        func disconnectFromDevice(_ identifier: String) throws { try sdk.disconnectFromDevice(identifier) }
        func searchForDevice() -> AsyncThrowingStream<PolarDeviceInfo, Error> { sdk.searchForDevice() }

        @MainActor func startHrStreaming(
            _ identifier: String, peripheralId: UUID?
        ) -> AsyncThrowingStream<[StrapHRSample], Error> {
            heartRate.samples(peripheralId: peripheralId)
        }

        func startPpiStreaming(_ identifier: String) -> AsyncThrowingStream<PolarPpiData, Error> {
            sdk.startPpiStreaming(identifier)
        }

        @MainActor func findHeartRatePeripheral(_ identifier: String, within seconds: TimeInterval) async -> UUID? {
            await heartRate.findPeripheral(deviceId: identifier, within: seconds)
        }

        @MainActor func releaseHeartRate() { heartRate.releaseAll() }

        @MainActor func heartRateLinkHolds(_ peripheralId: UUID?) -> Bool {
            guard let peripheralId else { return false }
            return heartRate.holdsConnection(to: peripheralId)
        }

        func startRecording(
            _ identifier: String, exerciseId: String, interval: RecordingInterval, sampleType: SampleType
        ) async throws {
            try await sdk.startRecording(identifier, exerciseId: exerciseId, interval: interval, sampleType: sampleType)
        }

        func stopRecording(_ identifier: String) async throws { try await sdk.stopRecording(identifier) }

        func requestRecordingStatus(_ identifier: String) async throws -> PolarRecordingStatus {
            try await sdk.requestRecordingStatus(identifier)
        }

        func listExercises(_ identifier: String) -> AsyncThrowingStream<PolarExerciseEntry, Error> {
            sdk.listExercises(identifier)
        }

        func fetchExercise(_ identifier: String, entry: PolarExerciseEntry) async throws -> PolarExerciseData {
            try await sdk.fetchExercise(identifier, entry: entry)
        }

        func removeExercise(_ identifier: String, entry: PolarExerciseEntry) async throws {
            try await sdk.removeExercise(identifier, entry: entry)
        }

        func startOfflineRecording(
            _ identifier: String, feature: PolarDeviceDataType,
            settings: PolarSensorSetting?, secret: PolarRecordingSecret?
        ) async throws {
            try await sdk.startOfflineRecording(identifier, feature: feature, settings: settings, secret: secret)
        }

        func stopOfflineRecording(_ identifier: String, feature: PolarDeviceDataType) async throws {
            try await sdk.stopOfflineRecording(identifier, feature: feature)
        }

        func getOfflineRecordingStatus(_ identifier: String) async throws -> [PolarDeviceDataType: Bool] {
            try await sdk.getOfflineRecordingStatus(identifier)
        }

        func getAvailableOfflineRecordingDataTypes(_ identifier: String) async throws -> Set<PolarDeviceDataType> {
            try await sdk.getAvailableOfflineRecordingDataTypes(identifier)
        }

        func listOfflineRecordings(_ identifier: String) -> AsyncThrowingStream<PolarOfflineRecordingEntry, Error> {
            sdk.listOfflineRecordings(identifier)
        }

        func getOfflineRecordWithProgress(
            _ identifier: String, entry: PolarOfflineRecordingEntry, secret: PolarRecordingSecret?
        ) -> AsyncThrowingStream<PolarOfflineRecordingResult, Error> {
            sdk.getOfflineRecordWithProgress(identifier, entry: entry, secret: secret)
        }

        func removeOfflineRecord(_ identifier: String, entry: PolarOfflineRecordingEntry) async throws {
            try await sdk.removeOfflineRecord(identifier, entry: entry)
        }
    }

#endif

/// The SDK handle and the radio the strap parts call through. One per
/// `PolarManager`; the handle is created on first use
/// (`PolarManager.ensureApiReady`), unless the source was built over a
/// radio of its own (`init(radio:)`).
@MainActor
final class StrapRadioSource {
    #if canImport(PolarBleSdk)
        var api: PolarBleApi?
        /// Live beats from the standard Heart Rate Service. Lives as long as
        /// its owner; its Bluetooth central is created on the first
        /// subscription.
        lazy var standardHeartRate = StandardHeartRateLink()
        /// The radio this source was built over, answering in place of the
        /// SDK's; nil for the app's, which talks to the SDK.
        private let given: (any StrapRadio)?

        /// A source over the SDK, or over `radio` when one is given (a test's
        /// strap that isn't there).
        init(radio: (any StrapRadio)? = nil) {
            given = radio
        }

        /// What the app asks the strap's radio to do: the radio this source
        /// was built over, else the SDK once its handle exists.
        var strapAPI: (any StrapRadio)? {
            given ?? api.map { StrapAPI(sdk: $0, heartRate: standardHeartRate) }
        }

        /// Whether the app's own Heart Rate Service connection holds the strap
        /// `peripheralId` now. Asked of the Heart Rate Service before the SDK
        /// handle exists, too: that connection is not the SDK's.
        func heartRateLinkHolds(_ peripheralId: UUID?) -> Bool {
            if let given { return given.heartRateLinkHolds(peripheralId) }
            guard let peripheralId else { return false }
            return standardHeartRate.holdsConnection(to: peripheralId)
        }
    #endif
}
