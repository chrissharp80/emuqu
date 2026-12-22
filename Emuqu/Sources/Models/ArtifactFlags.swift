// Whether a beat was flagged as an artifact, its type and confidence, and
// whether it was corrected.

import Foundation

/// Artifact classification flags for each RR interval
struct ArtifactFlags: Codable, Equatable {
    /// True if this interval is considered an artifact
    let isArtifact: Bool
    /// Classification of artifact type
    let type: ArtifactType?
    /// Confidence score (0-1)
    let confidence: Double
    /// True if this artifact was corrected/interpolated
    let corrected: Bool
    /// True when the stored type is one a newer build added, which reads
    /// as a nil `type`. Not encoded: the session holding it reads as newer
    /// than this build (`HRVSession.sourceSchemaVersion`), so the archive
    /// refuses a re-save that would write nil over the newer type.
    let holdsUnknownType: Bool

    private enum CodingKeys: String, CodingKey {
        case isArtifact, type, confidence, corrected
    }

    enum ArtifactType: String, Codable {
        case none
        case ectopic // Premature beat
        case missed // Missed beat detection
        case extra // Extra detection (noise)
        case technical // Sensor artifact
    }

    static let clean = ArtifactFlags(isArtifact: false, type: ArtifactType.none, confidence: 1.0, corrected: false)

    /// Legacy initializer for backwards compatibility
    init(isArtifact: Bool, type: ArtifactType?, confidence: Double) {
        self.isArtifact = isArtifact
        self.type = type
        self.confidence = confidence
        corrected = false
        holdsUnknownType = false
    }

    /// Full initializer with corrected flag
    init(isArtifact: Bool, type: ArtifactType?, confidence: Double, corrected: Bool) {
        self.isArtifact = isArtifact
        self.type = type
        self.confidence = confidence
        self.corrected = corrected
        holdsUnknownType = false
    }

    /// A type a newer build added reads as nil, unclassified, instead of
    /// failing the session's whole flag array (and the session with it), and
    /// is marked (`holdsUnknownType`). The beat stays an artifact or not as
    /// `isArtifact` says.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isArtifact = try c.decode(Bool.self, forKey: .isArtifact)
        let rawType = try c.decodeIfPresent(String.self, forKey: .type)
        type = rawType.flatMap(ArtifactType.init(rawValue:))
        holdsUnknownType = rawType != nil && type == nil
        confidence = try c.decode(Double.self, forKey: .confidence)
        corrected = try c.decode(Bool.self, forKey: .corrected)
    }
}
