import CoreLocation
@testable import Emuqu
import XCTest

/// Tests for sustained elevation gain/loss accumulation.
///
/// This produces the elevation gain shown on
/// every workout and feeds grade-adjusted pace, so it changes the effort a run
/// is credited with.
///
/// The threshold exists to reject DEM noise: a 10 m dataset wobbles by a few
/// metres between samples, and counting that wobble inflates gain badly over a
/// long route. What it must NOT do is reject real climbs.
final class TopoElevationServiceTests: XCTestCase {
    private func gainLoss(_ elevations: [Double], threshold: Double = 10) -> (gain: Double, loss: Double) {
        TopoElevationService.sustainedClimb(in: elevations, threshold: threshold)
    }

    // MARK: - Quantised elevations inside a climb

    func testQuantisedClimbIsNotDiscarded() {
        // DEM elevations are quantised — OpenTopoData returns discrete metres
        // — so equal consecutive samples are routine mid-climb. Treating a
        // flat step as a direction reversal would chop this 20 m climb into
        // four 5 m fragments and the threshold would discard every one,
        // reporting a gain of ZERO.
        let climb: [Double] = [0, 0, 5, 5, 10, 10, 15, 15, 20, 20]
        let result = gainLoss(climb)
        XCTAssertEqual(result.gain, 20, accuracy: 0.001, "a quantised 20 m climb is still 20 m")
        XCTAssertEqual(result.loss, 0, accuracy: 0.001)
    }

    func testQuantisedDescentIsNotDiscarded() {
        let descent: [Double] = [20, 20, 15, 15, 10, 10, 5, 5, 0, 0]
        let result = gainLoss(descent)
        XCTAssertEqual(result.loss, 20, accuracy: 0.001)
        XCTAssertEqual(result.gain, 0, accuracy: 0.001)
    }

    func testLongFlatSectionMidClimbDoesNotSplitIt() {
        // Crossing a plateau partway up a hill is one climb, not two.
        let climb: [Double] = [0, 4, 8, 8, 8, 8, 8, 12, 16, 20]
        XCTAssertEqual(gainLoss(climb).gain, 20, accuracy: 0.001)
    }

    // MARK: - The threshold still rejects noise

    func testNoiseBelowThresholdIsRejected() {
        // Sensor wobble: repeated 2-3 m bumps that are not real terrain.
        // Counting these is what the threshold exists to prevent.
        let noise: [Double] = [0, 2, 0, 3, 0, 2, 0, 3, 0]
        let result = gainLoss(noise)
        XCTAssertEqual(result.gain, 0, accuracy: 0.001, "sub-threshold wobble must not count")
        XCTAssertEqual(result.loss, 0, accuracy: 0.001)
    }

    func testRunExactlyAtThresholdCounts() {
        XCTAssertEqual(gainLoss([0, 10]).gain, 10, accuracy: 0.001)
    }

    func testRunJustUnderThresholdDoesNot() {
        XCTAssertEqual(gainLoss([0, 9.99]).gain, 0, accuracy: 0.001)
    }

    // MARK: - Ordinary terrain

    func testClimbThenDescentCountsBoth() {
        let hill: [Double] = [0, 10, 20, 30, 20, 10, 0]
        let result = gainLoss(hill)
        XCTAssertEqual(result.gain, 30, accuracy: 0.001)
        XCTAssertEqual(result.loss, 30, accuracy: 0.001)
    }

    func testRollingTerrainAccumulatesEachSustainedRun() {
        let rolling: [Double] = [0, 15, 0, 15, 0]
        let result = gainLoss(rolling)
        XCTAssertEqual(result.gain, 30, accuracy: 0.001)
        XCTAssertEqual(result.loss, 30, accuracy: 0.001)
    }

    func testEntirelyFlatTerrainHasNoGain() {
        let result = gainLoss([10, 10, 10, 10, 10])
        XCTAssertEqual(result.gain, 0, accuracy: 0.001)
        XCTAssertEqual(result.loss, 0, accuracy: 0.001)
    }

    // MARK: - Degenerate input

    func testSingleSampleIsSafe() {
        let result = gainLoss([5])
        XCTAssertEqual(result.gain, 0, accuracy: 0.001)
        XCTAssertEqual(result.loss, 0, accuracy: 0.001)
    }

    func testEmptyInputIsSafe() {
        let result = gainLoss([])
        XCTAssertEqual(result.gain, 0, accuracy: 0.001)
        XCTAssertEqual(result.loss, 0, accuracy: 0.001)
    }

    // MARK: - Downsampling

    func testDownsampleKeepsFirstAndLast() {
        // The endpoints anchor the route; losing either shifts total gain.
        let idx = TopoElevationService.downsampleIndices(count: 1_000, target: 100)
        XCTAssertEqual(idx.first, 0)
        XCTAssertEqual(idx.last, 999)
        XCTAssertEqual(idx.count, 100)
    }

    func testDownsampleIsMonotonic() {
        let idx = TopoElevationService.downsampleIndices(count: 500, target: 60)
        XCTAssertEqual(idx, idx.sorted(), "indices must not go backwards along the route")
    }

    func testDownsampleShorterThanTargetIsUnchanged() {
        XCTAssertEqual(TopoElevationService.downsampleIndices(count: 5, target: 100), Array(0 ..< 5))
    }

    // MARK: - Request

    /// The operator of the public endpoint can only tell the app apart, and
    /// reach its author, through the User-Agent.
    func testRequestIdentifiesTheAppWithAContact() throws {
        let url = try XCTUnwrap(URL(string: "https://api.opentopodata.org/v1/srtm30m?locations=0,0"))
        let request = TopoElevationService.request(for: url)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), TopoElevationService.userAgent)
        XCTAssertTrue(TopoElevationService.userAgent.hasPrefix("Emuqu/\(Bundle.main.appVersion) "))
        XCTAssertTrue(TopoElevationService.userAgent.contains("@"), "Operators need a contact to reach the author.")
        XCTAssertEqual(request.timeoutInterval, 20)
    }

    // MARK: - Lookup

    /// One request over the NED-then-SRTM cascade, through the injected
    /// transport, with four-decimal coordinates, and the reply's elevations
    /// become gain and loss.
    func testLookupAsksTheCascadeThroughTheTransportAndParsesTheReply() async throws {
        let body = reply([(10, "srtm30m"), (30, "srtm30m"), (12, "srtm30m")])
        let stub = StubHTTPTransport(body: body)
        let track = [
            CLLocation(latitude: 51.5, longitude: -0.12),
            CLLocation(latitude: 51.51, longitude: -0.121),
            CLLocation(latitude: 51.52, longitude: -0.122)
        ]
        let result = try await TopoElevationService.elevations(for: track, transport: stub.transport)
        let sent = await stub.requests
        let url = try XCTUnwrap(sent.first?.url)
        let locations = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "locations" }?.value
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(url.host, "api.opentopodata.org")
        XCTAssertEqual(url.path, "/v1/ned10m,srtm30m")
        XCTAssertEqual(locations, "51.5000,-0.1200|51.5100,-0.1210|51.5200,-0.1220")
        XCTAssertEqual(result.elevations, [10, 30, 12])
        XCTAssertEqual(result.sampledIndices, [0, 1, 2])
        XCTAssertEqual(result.gainMeters, 20)
        XCTAssertEqual(result.lossMeters, 18)
    }

    /// A track near the US border (Toronto) is one request; the service picks
    /// the dataset per point.
    func testBorderTrackMakesOneRequest() async throws {
        let stub = StubHTTPTransport(body: reply([(80, "ned10m"), (100, "srtm30m")]))
        let track = [CLLocation(latitude: 43.65, longitude: -79.38), CLLocation(latitude: 43.66, longitude: -79.39)]
        _ = try await TopoElevationService.elevations(for: track, transport: stub.transport)
        let sent = await stub.requests
        XCTAssertEqual(sent.count, 1)
    }

    /// The step between two datasets is an offset between models, not climb.
    func testStepAcrossDatasetsIsNotCounted() {
        let points = [("ned10m", 0.0), ("ned10m", 20.0), ("srtm30m", 60.0), ("srtm30m", 80.0)]
            .map { TopoElevationService.ElevationPoint(elevation: $0.1, dataset: $0.0) }
        let climb = TopoElevationService.sustainedClimbPerDataset(in: points, threshold: 15)
        XCTAssertEqual(climb.gain, 40, accuracy: 0.001)
        XCTAssertEqual(climb.loss, 0, accuracy: 0.001)
    }

    /// A point neither dataset covers is a typed failure, not a dropped point.
    func testNullElevationThrowsNoElevation() {
        let body = Data(#"{"results": [{"elevation": 10.0, "dataset": "srtm30m"}, {"elevation": null, "dataset": null}]}"#.utf8)
        XCTAssertThrowsError(try TopoElevationService.decodeOpenTopoData(body, expecting: 2, dataset: "ned10m,srtm30m")) { error in
            guard case TopoElevationService.ServiceError.noElevation = error else {
                return XCTFail("expected noElevation, got \(error)")
            }
        }
    }

    private func reply(_ points: [(Double, String)]) -> Data {
        let results = points.map { #"{"elevation": \#($0.0), "dataset": "\#($0.1)"}"# }.joined(separator: ", ")
        return Data(#"{"results": [\#(results)], "status": "OK"}"#.utf8)
    }
}
