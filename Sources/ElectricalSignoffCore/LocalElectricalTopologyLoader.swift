import CircuiteFoundation
import Foundation
import PDKCore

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
        try Task.checkCancellation()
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
            } catch is CancellationError {
                throw CancellationError()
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
        guard let pdkData = verifiedData[request.pdk.manifest] else {
            throw ElectricalSignoffError.missingArtifactBinding(identity: request.pdk.manifest.id.description)
        }
        let manifest: PDKManifest
        do { manifest = try PDKManifestCodec.decode(data: pdkData) }
        catch { throw ElectricalSignoffError.malformedTopology("PDK manifest decode failed: \(error.localizedDescription)") }
        guard manifest.processID == request.pdk.processID, manifest.version == request.pdk.version else {
            throw ElectricalSignoffError.insufficientTopology("PDK manifest process/version differs from the retained request")
        }
        let corners = Set(manifest.corners.map(\.cornerID))
        guard !corners.isEmpty, topology.rulesByCorner.keys.allSatisfy({ corners.contains($0) }) else {
            throw ElectricalSignoffError.insufficientTopology("topology rules are outside the declared PDK corner scope")
        }
        for condition in request.configuration.operatingConditions {
            guard corners.contains(condition.pdkCornerID) else {
                throw ElectricalSignoffError.insufficientTopology("PDK corner \(condition.pdkCornerID) is not declared")
            }
            _ = try topology.rules(for: condition)
        }
        try Task.checkCancellation()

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
