// The ranges a split night shows: the session's own stretch, then each linked
// segment, with recording artifacts dropped, near-identical or contained ranges
// collapsed to the longer, and adjacent ranges merged.

import CryptoKit
import Foundation
import os

extension ArchiveStore {
    /// Segments shorter than this are recording artifacts, not sleep.
    private static let minMeaningfulSegment: TimeInterval = 10 * 60

    /// Two ranges whose ends are within this of each other are the same range.
    private static let duplicateTolerance: TimeInterval = 5 * 60

    /// Normalize split-night ranges by:
    /// - deriving the current session's unique segment
    /// - dropping tiny artifacts (<10m)
    /// - collapsing near-identical and fully-contained overlaps
    /// Returns all meaningful segments, including the current session segment.
    static func normalizedSplitNightSegments(
        currentSessionId: UUID,
        currentStartDate: Date,
        currentEndDate: Date,
        linkedSegments: [LinkedSegmentInfo]
    ) -> [LinkedSegmentInfo] {
        guard currentEndDate > currentStartDate else { return [] }
        let currentSegment = ownSegment(
            id: currentSessionId,
            start: currentStartDate,
            end: currentEndDate,
            linkedSegments: linkedSegments
        )
        let rawSegments = ((currentSegment.map { [$0] } ?? []) + linkedSegments)
            .filter { $0.endDate.timeIntervalSince($0.startDate) >= minMeaningfulSegment }
            .sorted { $0.startDate < $1.startDate }
        return mergeAdjacent(dedupeOverlaps(rawSegments))
    }

    /// The stretch of the night that belongs to THIS session rather than to
    /// one of its linked segments. Nil when that stretch is too short to
    /// count. Linked segments ending before the current one ends is the
    /// child/merged case; linked segments starting after the current start is
    /// the parent case; anything else falls back to the current boundaries.
    private static func ownSegment(
        id: UUID, start: Date, end: Date, linkedSegments: [LinkedSegmentInfo]
    ) -> LinkedSegmentInfo? {
        let segmentStart: Date
        let segmentEnd: Date
        if let linkedEnd = linkedSegments.map(\.endDate).max(), linkedEnd > start, linkedEnd < end {
            segmentStart = linkedEnd
            segmentEnd = end
        } else if let linkedStart = linkedSegments.map(\.startDate).min(), linkedStart > start {
            segmentStart = start
            segmentEnd = min(end, linkedStart)
        } else {
            segmentStart = start
            segmentEnd = end
        }
        guard segmentEnd.timeIntervalSince(segmentStart) >= minMeaningfulSegment else { return nil }
        return LinkedSegmentInfo(id: id, startDate: segmentStart, endDate: segmentEnd)
    }

    /// Collapse near-identical and fully-contained ranges, keeping the longer
    /// of each pair. `segments` must be sorted by start date.
    private static func dedupeOverlaps(_ segments: [LinkedSegmentInfo]) -> [LinkedSegmentInfo] {
        var deduped: [LinkedSegmentInfo] = []
        for candidate in segments {
            guard let last = deduped.last else {
                deduped.append(candidate)
                continue
            }
            switch overlapVerdict(candidate: candidate, last: last) {
            case .keepLonger: replaceIfLonger(&deduped, with: candidate, over: last)
            case .distinct: deduped.append(candidate)
            }
        }
        return deduped
    }

    private static func replaceIfLonger(
        _ deduped: inout [LinkedSegmentInfo],
        with candidate: LinkedSegmentInfo,
        over last: LinkedSegmentInfo
    ) {
        guard duration(candidate) > duration(last) else { return }
        deduped[deduped.count - 1] = candidate
    }

    /// Whether two ranges describe the same segment (so only the longer
    /// survives) or two genuinely different ones.
    private enum OverlapVerdict {
        case keepLonger
        case distinct
    }

    /// Legacy duplicate ranges may drift by more than `duplicateTolerance`
    /// while still representing the same segment, so a mostly-overlapping pair
    /// counts as duplicate too, as does either range containing the other.
    private static func overlapVerdict(
        candidate: LinkedSegmentInfo, last: LinkedSegmentInfo
    ) -> OverlapVerdict {
        let startsClose = abs(candidate.startDate.timeIntervalSince(last.startDate)) <= duplicateTolerance
        let endsClose = abs(candidate.endDate.timeIntervalSince(last.endDate)) <= duplicateTolerance
        if startsClose, endsClose { return .keepLonger }
        if mostlyOverlapping(candidate, last) { return .keepLonger }
        let candidateInsideLast =
            candidate.startDate >= last.startDate.addingTimeInterval(-duplicateTolerance) &&
            candidate.endDate <= last.endDate.addingTimeInterval(duplicateTolerance)
        let lastInsideCandidate =
            last.startDate >= candidate.startDate.addingTimeInterval(-duplicateTolerance) &&
            last.endDate <= candidate.endDate.addingTimeInterval(duplicateTolerance)
        return candidateInsideLast || lastInsideCandidate ? .keepLonger : .distinct
    }

    private static func mostlyOverlapping(_ a: LinkedSegmentInfo, _ b: LinkedSegmentInfo) -> Bool {
        let overlapStart = max(a.startDate, b.startDate)
        let overlapEnd = min(a.endDate, b.endDate)
        let overlapSeconds = overlapEnd.timeIntervalSince(overlapStart)
        guard overlapSeconds > 0 else { return false }
        let shorterDuration = min(duration(a), duration(b))
        guard shorterDuration > 0 else { return false }
        return overlapSeconds / shorterDuration >= SessionArchive.Tuning.duplicateContainmentRatio
    }

    private static func duration(_ segment: LinkedSegmentInfo) -> TimeInterval {
        segment.endDate.timeIntervalSince(segment.startDate)
    }

    /// Merge temporally-adjacent segments. A pause/resume during a single
    /// continuous night of sleep produces N linked recording segments with
    /// sub-minute gaps between them — that's one sleep segment, not N. A
    /// true split-night requires the user to have actually been up for a
    /// while (same threshold the sleep-stage merger uses for awake gaps).
    private static func mergeAdjacent(_ segments: [LinkedSegmentInfo]) -> [LinkedSegmentInfo] {
        let continuityThreshold = Double(SleepConstants.defaultSplitGapMinutes) * 60
        var merged: [LinkedSegmentInfo] = []
        for segment in segments {
            guard let last = merged.last else {
                merged.append(segment)
                continue
            }
            guard segment.startDate.timeIntervalSince(last.endDate) < continuityThreshold else {
                merged.append(segment)
                continue
            }
            // Extend the previous segment's end to cover this one.
            merged[merged.count - 1] = LinkedSegmentInfo(
                id: last.id,
                startDate: last.startDate,
                endDate: max(last.endDate, segment.endDate)
            )
        }
        return merged
    }
}
