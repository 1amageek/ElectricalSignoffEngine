import CircuiteFoundation
import ElectricalSignoffCore
import Foundation

public struct ElectricalSignoffOracleObservation: Sendable, Hashable, Codable {
    public var oracleID: String
    public var toolVersion: String
    public var pdkDigest: String
    public var status: ElectricalSignoffExecutionStatus
    public var violationCount: Int
    public var diagnosticCodes: [String]
    public var metrics: [ElectricalSignoffPayload.Metric]
    public var inputBindings: [ElectricalArtifactBinding]
    public var artifactBindings: [ElectricalArtifactBinding]
    public var evidenceBinding: ElectricalArtifactBinding

    public init(
        oracleID: String,
        toolVersion: String,
        pdkDigest: String,
        status: ElectricalSignoffExecutionStatus,
        violationCount: Int,
        diagnosticCodes: [String] = [],
        metrics: [ElectricalSignoffPayload.Metric] = [],
        inputBindings: [ElectricalArtifactBinding],
        artifactBindings: [ElectricalArtifactBinding],
        evidenceBinding: ElectricalArtifactBinding
    ) {
        self.oracleID = oracleID
        self.toolVersion = toolVersion
        self.pdkDigest = pdkDigest
        self.status = status
        self.violationCount = violationCount
        self.diagnosticCodes = diagnosticCodes.sorted()
        self.metrics = metrics
        self.inputBindings = inputBindings
        self.artifactBindings = artifactBindings
        self.evidenceBinding = evidenceBinding
    }

    public var inputArtifacts: [ArtifactReference] {
        inputBindings.map(\.reference)
    }

    public var artifacts: [ArtifactReference] {
        artifactBindings.map(\.reference)
    }

    public var evidenceArtifact: ArtifactReference {
        evidenceBinding.reference
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            oracleID: try container.decode(String.self, forKey: .oracleID),
            toolVersion: try container.decode(String.self, forKey: .toolVersion),
            pdkDigest: try container.decode(String.self, forKey: .pdkDigest),
            status: try container.decode(
                ElectricalSignoffExecutionStatus.self,
                forKey: .status
            ),
            violationCount: try container.decode(Int.self, forKey: .violationCount),
            diagnosticCodes: try container.decode(
                [String].self,
                forKey: .diagnosticCodes
            ),
            metrics: try container.decode(
                [ElectricalSignoffPayload.Metric].self,
                forKey: .metrics
            ),
            inputBindings: try container.decode(
                [ElectricalArtifactBinding].self,
                forKey: .inputBindings
            ),
            artifactBindings: try container.decode(
                [ElectricalArtifactBinding].self,
                forKey: .artifactBindings
            ),
            evidenceBinding: try container.decode(
                ElectricalArtifactBinding.self,
                forKey: .evidenceBinding
            )
        )
        try validate()
    }

    public var hasEvidenceBinding: Bool {
        !inputBindings.isEmpty
            && artifactBindings.contains(evidenceBinding)
            && Self.isValidBinding(evidenceBinding)
    }

    public func validate() throws {
        guard !oracleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !toolVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !pdkDigest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              hasEvidenceBinding,
              violationCount >= 0 else {
            throw ElectricalSignoffCorpusError.invalidSpec(
                "oracle observation identity or violation count is invalid"
            )
        }
        guard Set(diagnosticCodes).count == diagnosticCodes.count else {
            throw ElectricalSignoffCorpusError.invalidSpec(
                "oracle diagnostic codes must be unique"
            )
        }
        guard metrics.allSatisfy({
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && $0.value.isFinite
        }), Set(metrics.map(\.name)).count == metrics.count else {
            throw ElectricalSignoffCorpusError.invalidSpec(
                "oracle metrics must have unique finite names and units"
            )
        }
        guard !inputBindings.isEmpty,
              inputBindings.allSatisfy(Self.isValidBinding),
              !artifactBindings.isEmpty,
              artifactBindings.allSatisfy(Self.isValidBinding) else {
            throw ElectricalSignoffCorpusError.invalidSpec(
                "oracle input and output artifact bindings are invalid"
            )
        }
    }

    private static func isValidBinding(
        _ binding: ElectricalArtifactBinding
    ) -> Bool {
        binding.reference.id == binding.availability.artifactID
            && binding.reference.byteCount > 0
            && binding.reference.digest.algorithm == .sha256
            && binding.reference.digest.hexadecimalValue.utf8.count == 64
    }

    private enum CodingKeys: String, CodingKey {
        case oracleID
        case toolVersion
        case pdkDigest
        case status
        case violationCount
        case diagnosticCodes
        case metrics
        case inputBindings
        case artifactBindings
        case evidenceBinding
    }
}
