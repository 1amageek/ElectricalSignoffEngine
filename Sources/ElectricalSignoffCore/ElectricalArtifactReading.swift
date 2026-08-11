import Foundation

public protocol ElectricalArtifactReading: Sendable {
    func data(for binding: ElectricalArtifactBinding) async throws -> Data
}
