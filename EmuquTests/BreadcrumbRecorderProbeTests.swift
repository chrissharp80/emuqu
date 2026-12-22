@testable import Emuqu
import XCTest

/// Probe: is a `BreadcrumbRecorder` constructible outside the app?
///
/// Written because `GetMeBackView` — the safety screen a lost user
/// opens — crashed when rendered by the snapshot harness. Constructing
/// the view builds a recorder, which builds a `CLLocationManager`. This
/// narrows crash-in-the-view from crash-in-the-location-stack.
///
/// Each test builds its own recorder over a trail store in its own folder,
/// so the host's recorder and its saved trail are never read or resumed.
@MainActor
final class BreadcrumbRecorderProbeTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("BreadcrumbRecorderProbeTests-\(UUID().uuidString)", isDirectory: true)

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    /// A recorder over an empty trail store in this test's folder.
    private func makeRecorder() -> BreadcrumbRecorder {
        let dependencies = AppDependencies()
        dependencies.overrides.breadcrumbStore = BreadcrumbStore(fileURL: directory.appendingPathComponent("Breadcrumbs/active.json"))
        return BreadcrumbRecorder(services: BreadcrumbServices(dependencies))
    }

    func testRecorderIsConstructible() {
        let recorder = makeRecorder()
        XCTAssertNotNil(recorder, "the breadcrumb recorder must be constructible")
    }

    func testAuthorizationStatusIsAKnownCase() {
        let status = makeRecorder().authorizationStatus
        XCTAssertTrue([.notDetermined, .restricted, .denied, .authorizedAlways, .authorizedWhenInUse].contains(status),
                      "authorizationStatus must be one of CoreLocation's cases, got \(status.rawValue)")
    }

    func testActiveTrailIsNilBeforeAnyRecording() {
        XCTAssertNil(makeRecorder().activeTrail, "no trail is active until a recording starts")
    }
}
