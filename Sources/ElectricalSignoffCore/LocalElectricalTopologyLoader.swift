import CircuiteFoundation
import Foundation

public actor LocalElectricalTopologyLoader: ElectricalTopologyLoading {
    private let artifactReader: any ElectricalArtifactReading

    public init(artifactReader: any ElectricalArtifactReading) {
        self.artifactReader = artifactReader
    }

    public init(projectRoot: URL) {
        self.init(
            artifactReader: FileSystemElectricalArtifactReader(rootURL: projectRoot)
        )
    }

    public func load(request: ElectricalSignoffRequest) async throws -> ElectricalSignoffInput {
        try request.validate()
        guard let topologyReference = request.topologyArtifact else {
            throw ElectricalSignoffError.missingTopologyArtifact
        }
        guard topologyReference.descriptor.format == .json else {
            throw ElectricalSignoffError.unsupportedTopologyFormat(
                topologyReference.descriptor.format.rawValue
            )
        }
        let binding = try request.requireBinding(for: topologyReference)
        var verifiedData: [ArtifactReference: Data] = [:]
        for inputBinding in request.inputBindings where verifiedData[inputBinding.reference] == nil {
            do {
                verifiedData[inputBinding.reference] = try await artifactReader.data(for: inputBinding)
            } catch {
                throw ElectricalSignoffError.artifactIntegrity(
                    path: inputBinding.materializationDescription,
                    status: "verified-read-failed",
                    message: error.localizedDescription
                )
            }
        }
        guard let data = verifiedData[binding.reference] else {
            throw ElectricalSignoffError.missingArtifactBinding(
                identity: binding.reference.id.description
            )
        }

        let topology: ElectricalTopology
        do {
            topology = try JSONDecoder().decode(ElectricalTopology.self, from: data)
        } catch {
            throw ElectricalSignoffError.malformedTopology(error.localizedDescription)
        }
        try ElectricalTopologyValidator().validate(topology)
        try validateDigests(topology: topology, request: request)

        return ElectricalSignoffInput(
            request: request,
            topology: topology,
            verifiedBindings: request.inputBindings
        )
    }

    private func validateDigests(
        topology: ElectricalTopology,
        request: ElectricalSignoffRequest
    ) throws {
        guard topology.designDigest.caseInsensitiveCompare(request.design.designDigest) == .orderedSame else {
            throw ElectricalSignoffError.digestMismatch(
                kind: "design",
                expected: request.design.designDigest,
                actual: topology.designDigest
            )
        }
        guard topology.layoutDigest.caseInsensitiveCompare(request.physicalDesign.layoutDigest) == .orderedSame else {
            throw ElectricalSignoffError.digestMismatch(
                kind: "layout",
                expected: request.physicalDesign.layoutDigest,
                actual: topology.layoutDigest
            )
        }
        guard topology.pdkDigest.caseInsensitiveCompare(request.pdk.digest) == .orderedSame else {
            throw ElectricalSignoffError.digestMismatch(
                kind: "PDK",
                expected: request.pdk.digest,
                actual: topology.pdkDigest
            )
        }
        if let parasiticDigest = topology.parasiticDigest {
            guard let reference = request.parasitics else {
                throw ElectricalSignoffError.missingParasitics
            }
            guard reference.digest.algorithm == .sha256,
                  reference.digest.hexadecimalValue.caseInsensitiveCompare(parasiticDigest) == .orderedSame else {
                throw ElectricalSignoffError.digestMismatch(
                    kind: "parasitic",
                    expected: parasiticDigest,
                    actual: reference.digest.hexadecimalValue
                )
            }
        } else if let parasitics = request.parasitics {
            throw ElectricalSignoffError.digestMismatch(
                kind: "parasitic",
                expected: parasitics.digest.hexadecimalValue,
                actual: "missing-from-topology"
            )
        }
        if let powerIntent = request.powerIntent {
            let reference = powerIntent.artifact
            guard powerIntent.designDigest.caseInsensitiveCompare(request.design.designDigest) == .orderedSame else {
                throw ElectricalSignoffError.digestMismatch(
                    kind: "power-intent design",
                    expected: request.design.designDigest,
                    actual: powerIntent.designDigest
                )
            }
            guard let topologyDigest = topology.powerIntentDigest else {
                throw ElectricalSignoffError.digestMismatch(
                    kind: "power-intent",
                    expected: reference.digest.hexadecimalValue,
                    actual: "missing-from-topology"
                )
            }
            guard reference.digest.algorithm == .sha256,
                  topologyDigest.caseInsensitiveCompare(reference.digest.hexadecimalValue) == .orderedSame else {
                throw ElectricalSignoffError.digestMismatch(
                    kind: "power-intent",
                    expected: topologyDigest,
                    actual: reference.digest.hexadecimalValue
                )
            }
        } else if let topologyDigest = topology.powerIntentDigest {
            throw ElectricalSignoffError.digestMismatch(
                kind: "power-intent",
                expected: topologyDigest,
                actual: "missing-from-request"
            )
        }
    }
}
