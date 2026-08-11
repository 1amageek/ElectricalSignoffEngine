import Foundation
import CircuiteFoundation

public protocol ElectricalArtifactStoring: ElectricalArtifactReading {
    func store(
        data: Data,
        artifactID: String,
        runID: String,
        axis: ElectricalSignoffAnalysisAxis
    ) async throws -> ElectricalArtifactBinding
}
