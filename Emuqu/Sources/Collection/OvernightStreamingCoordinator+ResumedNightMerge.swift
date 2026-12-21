// Folding a resumed segment's beats into its parent night, re-anchored to the
// parent's start.

import Foundation
import UIKit

extension OvernightStreamingCoordinator {
    /// Merge parent session RR data with current child session's data when resumed.
    func mergeParentSessionData(data: OvernightDataResult) -> (points: [RRPoint], baseSession: HRVSession) {
        guard let parentIds = data.baseSession.linkedSessionIds,
              let parentId = parentIds.first,
              let parentSession = archive.retrieveOrLog(parentId),
              let parentSeries = parentSession.rrSeries,
              !parentSeries.points.isEmpty
        else {
            return (data.points, data.baseSession)
        }
        debugLog("[RRCollector] Merging parent session \(parentId.uuidString.prefix(8)): \(parentSeries.points.count) parent beats + \(data.points.count) resumed beats")
        guard let offsetChildPoints = Self.childPointsOffsetToParent(data: data, parentSession: parentSession) else {
            return (data.points, data.baseSession)
        }
        return (parentSeries.points + offsetChildPoints, Self.mergedBaseSession(data: data, parentSession: parentSession))
    }

    /// Offset the child (resumed) session's timestamps so they are relative
    /// to the parent's startDate. Without this, the child's t_ms starts from 0
    /// and overlaps with the parent's data instead of appearing after the gap.
    ///
    /// A non-positive offset means the child's `startDate` is at or before
    /// the parent's — impossible under normal pause/resume (the resume
    /// action has to happen after the pause). Returning nil (skipping the merge
    /// entirely) is safer than silently dropping the offset and overlapping the
    /// two segments, which silently corrupts the chart and the analysis.
    /// Re-anchors a child segment onto its parent's timeline. See `MillisecondOffset` for why the conversion is guarded.
    static func childPointsOffsetToParent(data: OvernightDataResult, parentSession: HRVSession) -> [RRPoint]? {
        guard let offsetMs = MillisecondOffset.between(data.baseSession.startDate, and: parentSession.startDate), offsetMs > 0 else {
            debugLog("[RRCollector] Refusing merge: child startDate \(data.baseSession.startDate) is not after parent startDate \(parentSession.startDate), or the interval is unrepresentable. Using child segment alone.", level: .warning)
            return nil
        }
        debugLog("[RRCollector] Offset child timestamps by \(offsetMs / 60000) minutes")
        return data.points.map { $0.shifted(by: offsetMs) }
    }

    /// The child's identity and metadata, re-anchored to the parent's start.
    private static func mergedBaseSession(data: OvernightDataResult, parentSession: HRVSession) -> HRVSession {
        HRVSession(
            id: data.baseSession.id,
            startDate: parentSession.startDate,
            endDate: data.baseSession.endDate ?? Date(),
            state: .analyzing,
            sessionType: data.baseSession.sessionType,
            rrSeries: nil,
            analysisResult: nil,
            artifactFlags: nil,
            deviceProvenance: data.baseSession.deviceProvenance,
            linkedSessionIds: data.baseSession.linkedSessionIds,
            pausedDate: data.baseSession.pausedDate
        )
    }
}
