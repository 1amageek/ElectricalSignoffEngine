import CircuiteFoundation
import CircuiteFoundationCrypto
import ElectricalSignoffCore
import Foundation

public struct ElectricalSignoffRunResult: Sendable, Hashable, Codable, ArtifactProducing,
    EvidenceProviding, DiagnosticReporting
{
    public static let currentSchemaVersion = 2

    public let schemaVersion: Int
    public let runID: String
    public let status: ElectricalSignoffExecutionStatus
    public let axisResults: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult]
    public let cornerResults: [String: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult]]
    public let provenance: ExecutionProvenance
    public let evidence: EvidenceManifest

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        runID: String,
        status: ElectricalSignoffExecutionStatus,
        axisResults: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult],
        cornerResults: [String: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult]] = [:],
        provenance: ExecutionProvenance
    ) throws {
        self.schemaVersion = schemaVersion
        self.runID = runID
        self.status = status
        self.axisResults = axisResults
        self.cornerResults = cornerResults
        self.provenance = provenance
        self.evidence = try EvidenceManifest.contentAddressed(
            provenance: provenance,
            artifacts: Self.artifacts(
                axisResults: axisResults,
                cornerResults: cornerResults
            ),
            digester: SHA256ContentDigester()
        )
        try validate()
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ElectricalSignoffError.schemaVersionUnsupported(schemaVersion)
        }
        let runID = try container.decode(String.self, forKey: .runID)
        let status = try container.decode(
            ElectricalSignoffExecutionStatus.self,
            forKey: .status
        )
        let axisResults = try container.decode(
            [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult].self,
            forKey: .axisResults
        )
        let cornerResults = try container.decode(
            [String: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult]].self,
            forKey: .cornerResults
        )
        let provenance = try container.decode(
            ExecutionProvenance.self,
            forKey: .provenance
        )
        let encodedEvidence = try container.decode(
            EvidenceManifest.self,
            forKey: .evidence
        )
        try self.init(
            schemaVersion: schemaVersion,
            runID: runID,
            status: status,
            axisResults: axisResults,
            cornerResults: cornerResults,
            provenance: provenance
        )
        guard evidence == encodedEvidence else {
            throw DecodingError.dataCorruptedError(
                forKey: .evidence,
                in: container,
                debugDescription: "Electrical signoff run evidence identity is not canonical."
            )
        }
    }

    public var artifactBindings: [ElectricalArtifactBinding] {
        Self.bindings(axisResults: axisResults, cornerResults: cornerResults)
    }

    public var artifacts: [ArtifactReference] {
        artifactBindings.map(\.reference)
    }

    public var diagnostics: [DesignDiagnostic] {
        allResults.flatMap(\.diagnostics)
    }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ElectricalSignoffError.schemaVersionUnsupported(schemaVersion)
        }
        guard !runID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              runID != ".", runID != "..",
              !runID.contains("/"), !runID.contains("\\") else {
            throw ElectricalSignoffError.invalidRequest(
                "run result run ID is not path-safe"
            )
        }
        let canonicalEvidence = try EvidenceManifest.contentAddressed(
            provenance: provenance,
            artifacts: artifacts,
            digester: SHA256ContentDigester()
        )
        guard evidence == canonicalEvidence else {
            throw ElectricalSignoffError.invalidExecutionResult(
                "run evidence identity does not match run provenance and artifacts"
            )
        }
        guard provenance.invocation != nil,
              provenance.environment != nil,
              isSHA256(provenance.producer.build),
              !provenance.supportingTools.isEmpty,
              provenance.supportingTools.allSatisfy({ isSHA256($0.build) }) else {
            throw ElectricalSignoffError.invalidExecutionResult(
                "run provenance does not retain complete executable and environment identity"
            )
        }
        guard !allResults.isEmpty else {
            throw ElectricalSignoffError.invalidExecutionResult(
                "run result does not contain any axis results"
            )
        }
        let expectedStatus = aggregateStatus(allResults.map(\.status))
        guard status == expectedStatus else {
            throw ElectricalSignoffError.invalidExecutionResult(
                "run status does not match the aggregate axis status"
            )
        }
        for (axis, envelope) in axisResults {
            try validate(envelope, axis: axis, cornerID: nil)
        }
        for (cornerID, results) in cornerResults {
            guard !cornerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ElectricalSignoffError.invalidExecutionResult("corner ID is empty")
            }
            for (axis, envelope) in results {
                try validate(envelope, axis: axis, cornerID: cornerID)
            }
        }
    }

    private static func bindings(
        axisResults: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult],
        cornerResults: [String: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult]]
    ) -> [ElectricalArtifactBinding] {
        let axes = axisResults.sorted { $0.key.rawValue < $1.key.rawValue }.map(\.value)
        let corners = cornerResults.sorted { $0.key < $1.key }.flatMap { _, values in
            values.sorted { $0.key.rawValue < $1.key.rawValue }.map(\.value)
        }
        return Array(Set((axes + corners).flatMap(\.artifactBindings))).sorted {
            ($0.logicalID, $0.reference.id.description, $0.materializationDescription)
                < ($1.logicalID, $1.reference.id.description, $1.materializationDescription)
        }
    }

    private static func artifacts(
        axisResults: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult],
        cornerResults: [String: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult]]
    ) -> [ArtifactReference] {
        bindings(axisResults: axisResults, cornerResults: cornerResults).map(\.reference)
    }

    private var allResults: [ElectricalSignoffResult] {
        let axes = axisResults.sorted { $0.key.rawValue < $1.key.rawValue }.map(\.value)
        let corners = cornerResults.sorted { $0.key < $1.key }.flatMap { _, values in
            values.sorted { $0.key.rawValue < $1.key.rawValue }.map(\.value)
        }
        return axes + corners
    }

    private func validate(
        _ envelope: ElectricalSignoffResult,
        axis: ElectricalSignoffAnalysisAxis,
        cornerID: String?
    ) throws {
        let hasCompletedContract = envelope.status != .completed
            || (
                envelope.payload.analysisCoverage.isComplete
                    && envelope.payload.provenance != nil
                    && !envelope.artifactBindings.isEmpty
            )
        let canonicalEnvelopeEvidence = try EvidenceManifest.contentAddressed(
            provenance: envelope.provenance,
            artifacts: envelope.artifacts,
            digester: SHA256ContentDigester()
        )
        guard axis != .aggregate,
              envelope.schemaVersion == ElectricalSignoffRequest.currentSchemaVersion,
              envelope.runID == runID,
              envelope.payload.axis == axis,
              cornerID.map({ envelope.payload.cornerID == $0 }) ?? true,
              envelope.payload.violationCount >= 0,
              envelope.evidence == canonicalEnvelopeEvidence,
              envelope.provenance.invocation != nil,
              envelope.provenance.environment != nil,
              isSHA256(envelope.provenance.producer.build),
              envelope.provenance.inputs == provenance.inputs,
              provenance.supportingTools.contains(envelope.provenance.producer),
              hasCompletedContract,
              envelope.artifactBindings.allSatisfy({
                  $0.reference.id == $0.availability.artifactID
                      && $0.reference.byteCount > 0
              }) else {
            throw ElectricalSignoffError.invalidExecutionResult(
                "envelope identity or payload contract does not match the run result"
            )
        }
    }

    private func isSHA256(_ value: String?) -> Bool {
        guard let value else {
            return false
        }
        return value.utf8.count == 64 && value.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57)
                || (byte >= 65 && byte <= 70)
                || (byte >= 97 && byte <= 102)
        }
    }

    private func aggregateStatus(
        _ statuses: some Sequence<ElectricalSignoffExecutionStatus>
    ) -> ElectricalSignoffExecutionStatus {
        var result = ElectricalSignoffExecutionStatus.completed
        for status in statuses where statusRank(status) > statusRank(result) {
            result = status
        }
        return result
    }

    private func statusRank(_ status: ElectricalSignoffExecutionStatus) -> Int {
        switch status {
        case .completed: return 0
        case .cancelled: return 1
        case .blocked: return 2
        case .failed: return 3
        }
    }
}
