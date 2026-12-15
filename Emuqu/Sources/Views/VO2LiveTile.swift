import SwiftUI

/// Section 10: every 15 s the live estimate is worked out again on the whole
/// workout so far, and the tile shows it, or the stored estimate and
/// "collecting" until enough blocks qualify.
struct VO2LiveTile<Content: View>: View {
    @Environment(\.dependencies) var dependencies
    let recorder: WorkoutRecorder
    let content: (VO2LiveReading?) -> Content
    @State private var reading: VO2LiveReading?

    static var interval: Duration { .seconds(15) }

    var body: some View {
        content(reading).task { await refreshEvery15Seconds() }
    }

    private func refreshEvery15Seconds() async {
        let coordinator = dependencies.analysis.vo2MaxCoordinator
        while !Task.isCancelled {
            if let snapshot = VO2LiveSnapshot(recorder: recorder, now: Date()) { reading = await coordinator.liveReading(snapshot) }
            do { try await Task.sleep(for: Self.interval) } catch { return }
        }
    }
}
