import CircuiteFoundation
import CircuiteFoundationCrypto
import CircuiteFoundationFoundation
import Foundation

public actor InMemoryElectricalArtifactStore: ElectricalArtifactStoring {
    private var valuesByPath: [String: Data] = [:]
    private var valuesByIdentity: [ArtifactID: Data] = [:]
    public nonisolated let rootID: ArtifactRootID
    public let namespace: ElectricalArtifactNamespace

    public init(namespace: ElectricalArtifactNamespace = .electricalSignoff) {
        do {
            self.rootID = try ArtifactRootID(rawValue: "electrical-memory")
        } catch {
            preconditionFailure("The static electrical in-memory root ID is invalid: \(error)")
        }
        self.namespace = namespace
    }

    public func store(
        data: Data,
        artifactID: String,
        runID: String,
        axis: ElectricalSignoffAnalysisAxis
    ) async throws -> ElectricalArtifactBinding {
        let runSegment = try ElectricalArtifactPathSegment(validating: runID)
        let axisSegment = try ElectricalArtifactPathSegment(validating: axis.rawValue)
        let artifactSegment = try ElectricalArtifactPathSegment(validating: artifactID)
        let path = "\(namespace.relativePath)/\(runSegment.rawValue)/\(axisSegment.rawValue)/\(artifactSegment.rawValue).json"
        let reference = try ArtifactReference(
            digest: try SHA256ContentDigester().digest(data: data),
            byteCount: UInt64(data.count),
            descriptor: ArtifactDescriptor(
                role: .output,
                kind: .report,
                format: .json
            )
        )
        if let existingData = valuesByPath[path] {
            throw existingData == data
                ? ElectricalArtifactStoreError.duplicateArtifact(path)
                : ElectricalArtifactStoreError.conflictingArtifact(path)
        }
        valuesByPath[path] = data
        valuesByIdentity[reference.id] = data
        return try ElectricalArtifactBinding(
            logicalID: artifactID,
            reference: reference,
            availability: .local(
                artifactID: reference.id,
                rootID: rootID,
                relativePath: ArtifactRelativePath(
                    segments: path.split(separator: "/").map(String.init)
                )
            )
        )
    }

    public func data(for binding: ElectricalArtifactBinding) async throws -> Data {
        guard case .local(let artifactID, let bindingRootID, let relativePath)
                = binding.availability,
              artifactID == binding.reference.id,
              bindingRootID == rootID else {
            throw ElectricalArtifactAccessError.readFailed(
                materialization: binding.materializationDescription,
                reason: "artifact availability does not belong to this store"
            )
        }
        guard let data = valuesByIdentity[binding.reference.id] else {
            throw ElectricalArtifactAccessError.readFailed(
                materialization: binding.materializationDescription,
                reason: "artifact is not registered in this store"
            )
        }
        guard valuesByPath[relativePath.stringValue] == data else {
            throw ElectricalArtifactAccessError.readFailed(
                materialization: binding.materializationDescription,
                reason: "artifact path does not resolve to the registered content identity"
            )
        }
        let digest = try SHA256ContentDigester().digest(data: data)
        guard UInt64(data.count) == binding.reference.byteCount,
              digest == binding.reference.digest else {
            throw ElectricalArtifactAccessError.readFailed(
                materialization: binding.materializationDescription,
                reason: "registered bytes do not match content identity"
            )
        }
        return data
    }
}
