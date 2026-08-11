import Foundation
import ElectricalSignoffCore
import ElectricalSignoffEvidence
import CircuiteFoundation
import CircuiteFoundationFoundation

func makeTestOracleObservation(
    oracleID: String,
    toolVersion: String,
    pdkDigest: String,
    status: ElectricalSignoffExecutionStatus,
    violationCount: Int,
    diagnosticCodes: [String] = [],
    metrics: [ElectricalSignoffPayload.Metric] = []
) throws -> ElectricalSignoffOracleObservation {
    let input = try makeOracleArtifact(
        id: "oracle-input-\(oracleID)",
        path: "observations/oracle-input-\(oracleID).json",
        role: .input
    )
    let output = try makeOracleArtifact(
        id: "oracle-output-\(oracleID)",
        path: "observations/oracle-output-\(oracleID).json",
        role: .output
    )
    return ElectricalSignoffOracleObservation(
        oracleID: oracleID,
        toolVersion: toolVersion,
        pdkDigest: pdkDigest,
        status: status,
        violationCount: violationCount,
        diagnosticCodes: diagnosticCodes,
        metrics: metrics,
        inputBindings: [input],
        artifactBindings: [output],
        evidenceBinding: output
    )
}

private func makeOracleArtifact(
    id: String,
    path: String,
    role: ArtifactRole
) throws -> ElectricalArtifactBinding {
    let reference = try ArtifactReference(
        digest: try ContentDigest(
            algorithm: .sha256,
            hexadecimalValue: String(repeating: "d", count: 64)
        ),
        byteCount: 1,
        descriptor: ArtifactDescriptor(
            role: role,
            kind: .report,
            format: .json
        )
    )
    return try ElectricalArtifactBinding(
        logicalID: id,
        reference: reference,
        availability: .local(
            artifactID: reference.id,
            rootID: ArtifactRootID(rawValue: "electrical-signoff-test"),
            relativePath: ArtifactRelativePath(
                segments: path.split(separator: "/").map(String.init)
            )
        )
    )
}
