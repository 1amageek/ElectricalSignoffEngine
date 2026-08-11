import Foundation
import CircuiteFoundation

public struct ElectricalSignoffInput: Sendable, Hashable, Codable {
    public var request: ElectricalSignoffRequest
    public var topology: ElectricalTopology
    public var verifiedBindings: [ElectricalArtifactBinding]

    public init(
        request: ElectricalSignoffRequest,
        topology: ElectricalTopology,
        verifiedBindings: [ElectricalArtifactBinding]
    ) {
        self.request = request
        self.topology = topology
        self.verifiedBindings = verifiedBindings
    }

    public var verifiedReferences: [ArtifactReference] {
        verifiedBindings.map(\.reference)
    }
}
