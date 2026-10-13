import CircuiteFoundation
import CircuiteFoundationCrypto
import Foundation

/// Domain-specific result for one electrical signoff axis.
public struct ElectricalSignoffResult: Sendable, Hashable, Codable, ArtifactProducing,
    EvidenceProviding, DiagnosticReporting
{
    public static let currentSchemaVersion = ElectricalSignoffRequest.currentSchemaVersion

    public let schemaVersion: Int
    public let runID: String
    public let status: ElectricalSignoffExecutionStatus
    public let diagnostics: [DesignDiagnostic]
    public let artifactBindings: [ElectricalArtifactBinding]
    public let provenance: ExecutionProvenance
    public let payload: ElectricalSignoffPayload
    public let evidence: EvidenceManifest

    public var artifacts: [ArtifactReference] {
        artifactBindings.map(\.reference)
    }

    public init(
        schemaVersion: Int,
        runID: String,
        status: ElectricalSignoffExecutionStatus,
        diagnostics: [DesignDiagnostic] = [],
        artifactBindings: [ElectricalArtifactBinding] = [],
        provenance: ExecutionProvenance,
        payload: ElectricalSignoffPayload
    ) throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ElectricalSignoffError.schemaVersionUnsupported(schemaVersion)
        }
        guard !runID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              runID != ".", runID != "..",
              !runID.contains("/"), !runID.contains("\\") else {
            throw ElectricalSignoffError.invalidExecutionResult(
                "axis result run ID is not path-safe"
            )
        }
        guard payload.axis != .aggregate,
              provenance.invocation != nil,
              provenance.environment != nil,
              Self.isSHA256(provenance.producer.build),
              artifactBindings.allSatisfy({
                  $0.reference.id == $0.availability.artifactID
                      && $0.reference.byteCount > 0
              }) else {
            throw ElectricalSignoffError.invalidExecutionResult(
                "axis result identity, provenance or artifact binding is incomplete"
            )
        }
        if status == .completed {
            try payload.validateCompletedNumerics()
            guard let identity = payload.provenance,
                  Set(identity.inputArtifactIDs) == Set(provenance.inputs.map { $0.id.description }) else {
                throw ElectricalSignoffError.invalidExecutionResult("payload inputs disagree with execution provenance")
            }
            guard payload.analysisCoverage.isComplete,
                  payload.provenance != nil,
                  !artifactBindings.isEmpty else {
                throw ElectricalSignoffError.invalidExecutionResult(
                    "completed axis result requires coverage, payload provenance and retained evidence"
                )
            }
        }
        self.schemaVersion = schemaVersion
        self.runID = runID
        self.status = status
        self.diagnostics = diagnostics
        self.artifactBindings = artifactBindings
        self.provenance = provenance
        self.payload = payload
        self.evidence = try EvidenceManifest.contentAddressed(
            provenance: provenance,
            artifacts: artifactBindings.map(\.reference),
            digester: SHA256ContentDigester()
        )
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        let runID = try container.decode(String.self, forKey: .runID)
        let status = try container.decode(
            ElectricalSignoffExecutionStatus.self,
            forKey: .status
        )
        let diagnostics = try container.decode(
            [DesignDiagnostic].self,
            forKey: .diagnostics
        )
        let bindings = try container.decode(
            [ElectricalArtifactBinding].self,
            forKey: .artifactBindings
        )
        let provenance = try container.decode(
            ExecutionProvenance.self,
            forKey: .provenance
        )
        let payload = try container.decode(
            ElectricalSignoffPayload.self,
            forKey: .payload
        )
        let encodedEvidence = try container.decode(
            EvidenceManifest.self,
            forKey: .evidence
        )
        try self.init(
            schemaVersion: schemaVersion,
            runID: runID,
            status: status,
            diagnostics: diagnostics,
            artifactBindings: bindings,
            provenance: provenance,
            payload: payload
        )
        guard evidence == encodedEvidence else {
            throw DecodingError.dataCorruptedError(
                forKey: .evidence,
                in: container,
                debugDescription: "Electrical signoff evidence identity is not canonical."
            )
        }
    }

    private static func isSHA256(_ value: String?) -> Bool {
        guard let value else {
            return false
        }
        return value.utf8.count == 64 && value.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57)
                || (byte >= 65 && byte <= 70)
                || (byte >= 97 && byte <= 102)
        }
    }
}
