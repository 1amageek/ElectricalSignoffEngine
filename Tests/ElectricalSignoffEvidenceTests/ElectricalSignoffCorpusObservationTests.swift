import Foundation
import Testing
import ElectricalSignoffCore
import ElectricalSignoffEngine
import ElectricalSignoffEvidence
import LogicIR
import LogicDesignSerialization
import PDKCore
import PhysicalDesignCore
import CircuiteFoundation
import CircuiteFoundationCrypto
import CircuiteFoundationFoundation

@Suite("Electrical signoff corpus observations")
struct ElectricalSignoffEvidenceTests {
    @Test("native corpus result records corpus observations", .timeLimit(.minutes(1)))
    func nativeCorpusResult() async throws {
        let testCase = try makeCase()
        let spec = ElectricalSignoffCorpusSpec(
            corpusID: "electrical-fixture",
            corpusVersion: "1",
            pdkDigest: testCase.request.pdk.digest,
            cases: [testCase]
        )
        let report = try await ElectricalSignoffCorpusRunner(
            engine: StubElectricalSignoffEngine()
        ).run(spec: spec, generatedAt: Date(timeIntervalSince1970: 1_000))

        #expect(report.passed)
        #expect(report.observationMaturity == .corpusObserved)
        #expect(report.caseCount == 1)
        #expect(report.matchedCaseCount == 1)
        #expect(report.caseResults.first?.cornerID == "typical")
        #expect(report.caseResults.first?.pdkCornerID == "typical")
    }

    @Test("external oracle agreement records correlated observations", .timeLimit(.minutes(1)))
    func independentOracleAgreement() async throws {
        let testCase = try makeCase()
        let spec = ElectricalSignoffCorpusSpec(
            corpusID: "electrical-fixture",
            corpusVersion: "1",
            pdkDigest: testCase.request.pdk.digest,
            requireExternalOracleEvidence: true,
            cases: [testCase]
        )
        let report = try await ElectricalSignoffCorpusRunner(
            engine: StubElectricalSignoffEngine(),
            oracle: StubElectricalSignoffOracle()
        ).run(spec: spec)

        #expect(report.passed)
        #expect(report.observationMaturity == .oracleCorrelated)
        #expect(report.oracleAgreementCount == 1)
    }

    @Test("required oracle disagreement fails corpus observation matching", .timeLimit(.minutes(1)))
    func oracleDisagreementFailsCorpus() async throws {
        let testCase = try makeCase()
        let spec = ElectricalSignoffCorpusSpec(
            corpusID: "electrical-fixture",
            corpusVersion: "1",
            pdkDigest: testCase.request.pdk.digest,
            requireExternalOracleEvidence: true,
            cases: [testCase]
        )
        let report = try await ElectricalSignoffCorpusRunner(
            engine: StubElectricalSignoffEngine(),
            oracle: DisagreeingElectricalSignoffOracle()
        ).run(spec: spec)

        #expect(!report.passed)
        #expect(report.observationMaturity == .oracleCorrelated)
        #expect(report.failureCodes.contains("oracle-disagreement"))
    }

    @Test("local oracle observation artifacts are integrity-bound and addressable", .timeLimit(.minutes(1)))
    func localOracleObservationArtifact() async throws {
        let testCase = try makeCase()
        let observation = try makeTestOracleObservation(
            oracleID: "commercial-electrical-oracle",
            toolVersion: "fixture-1",
            pdkDigest: testCase.request.pdk.digest,
            status: .completed,
            violationCount: 0,
            metrics: [ElectricalSignoffPayload.Metric(name: "erc-violations", value: 0, unit: "count")]
        )
        let oracle = try LocalElectricalSignoffOracle(
            observationSet: ElectricalSignoffOracleObservationSet(
                oracleID: observation.oracleID,
                toolVersion: observation.toolVersion,
                pdkDigest: observation.pdkDigest,
                observations: [ElectricalSignoffOracleObservationSet.Entry(
                    caseID: testCase.caseID,
                    observation: observation
                )]
            )
        )

        let loaded = try await oracle.evaluate(testCase)
        #expect(loaded == observation)
    }

    private func makeCase() throws -> ElectricalSignoffCorpusCase {
        let reference = try ArtifactReference(
            digest: ContentDigest(
                algorithm: .sha256,
                hexadecimalValue: String(repeating: "a", count: 64)
            ),
            byteCount: 1,
            descriptor: ArtifactDescriptor(
                role: .input,
                kind: .layout,
                format: .json
            )
        )
        let availability = ArtifactAvailability.local(
            artifactID: reference.id,
            rootID: try ArtifactRootID(rawValue: "electrical-signoff-test"),
            relativePath: try ArtifactRelativePath(segments: ["fixture.json"])
        )
        let binding = try ElectricalArtifactBinding(
            logicalID: "fixture",
            reference: reference,
            availability: availability
        )
        let physicalBinding = try PhysicalDesignArtifactBinding(
            logicalID: "fixture-layout",
            reference: reference,
            availability: availability
        )
        let manifestReference = try ArtifactReference(digest: reference.digest, byteCount: reference.byteCount,
            descriptor: ArtifactDescriptor(role: .input, kind: .technology, format: .json))
        let manifestBinding = try ElectricalArtifactBinding(logicalID: "fixture-pdk", reference: manifestReference, availability: availability)
        let request = ElectricalSignoffRequest(
            runID: "corpus-run",
            inputBindings: [binding, manifestBinding],
            design: LogicDesignReference(artifact: reference, topDesignName: "top", designDigest: "design"),
            physicalDesign: PhysicalDesignReference(
                layoutArtifact: physicalBinding,
                topCell: "top",
                layoutDigest: "layout"
            ),
            pdk: try PDKReference(
                manifest: manifestReference,
                manifestLocator: ArtifactLocator(
                    location: try ArtifactLocation(workspaceRelativePath: "fixture.json"),
                    role: .input,
                    kind: .technology,
                    format: .json
                ),
                processID: "fixture",
                version: "1"
            ),
            configuration: ElectricalSignoffConfiguration(requiredAxes: [.erc])
        )
        return ElectricalSignoffCorpusCase(
            caseID: "clean-erc",
            kind: .positive,
            axis: .erc,
            request: request,
            expected: ElectricalSignoffExpectedObservation(
                status: .completed,
                violationCount: 0,
                metrics: [ElectricalSignoffMetricExpectation(name: "erc-violations", expectedValue: 0, unit: "count")]
            )
        )
    }

}

private struct StubElectricalSignoffEngine: ElectricalSignoffExecuting {
    func execute(
        _ request: ElectricalSignoffRequest,
        axes: [ElectricalSignoffAnalysisAxis]
    ) async throws -> ElectricalSignoffRunResult {
        let childProducer = try ProducerIdentity(
            kind: .engine,
            identifier: "stub",
            version: "1",
            build: String(repeating: "a", count: 64)
        )
        let environment = try ExecutionEnvironmentFingerprint(
            platform: "test",
            architecture: "test",
            toolchain: "test",
            environmentDigest: ContentDigest(
                algorithm: .sha256,
                hexadecimalValue: String(repeating: "b", count: 64)
            )
        )
        let provenance = try ExecutionProvenance(
            producer: childProducer,
            inputs: request.executionInputArtifacts,
            invocation: try .inProcess(entryPoint: "ElectricalSignoffEvidenceTests.stub"),
            environment: environment,
            startedAt: Date(timeIntervalSince1970: 1),
            completedAt: Date(timeIntervalSince1970: 1)
        )
        let results = try Dictionary(uniqueKeysWithValues: axes.map { axis in
            let payload = ElectricalSignoffPayload(
                violationCount: 0,
                axis: axis,
                metrics: [ElectricalSignoffPayload.Metric(name: "erc-violations", value: 0, unit: "count")],
                provenance: ElectricalSignoffPayload.Provenance(
                    designDigest: request.design.designDigest,
                    layoutDigest: request.physicalDesign.layoutDigest,
                    pdkDigest: request.pdk.digest,
                    parasiticDigest: request.parasitics?.digest.hexadecimalValue,
                    topCell: request.physicalDesign.topCell,
                    inputArtifactIDs: request.executionInputArtifacts.map { $0.id.description }
                ),
                analysisCoverage: .init(
                    expectedEntityIDs: ["net:fixture"],
                    analyzedEntityIDs: ["net:fixture"]
                ),
                cornerID: request.configuration.operatingCondition.id
            )
            let artifactData = try JSONEncoder().encode(payload)
            let artifactReference = try ArtifactReference(
                digest: try SHA256ContentDigester().digest(data: artifactData),
                byteCount: UInt64(artifactData.count),
                descriptor: ArtifactDescriptor(
                    role: .output,
                    kind: .report,
                    format: .json
                )
            )
            let artifactBinding = try ElectricalArtifactBinding(
                logicalID: "stub-\(axis.rawValue)",
                reference: artifactReference,
                availability: .local(
                    artifactID: artifactReference.id,
                    rootID: try ArtifactRootID(rawValue: "electrical-stub"),
                    relativePath: ArtifactRelativePath(
                        segments: ["stub", "\(axis.rawValue).json"]
                    )
                )
            )
            return (axis, try ElectricalSignoffResult(
                schemaVersion: ElectricalSignoffRequest.currentSchemaVersion,
                runID: request.runID,
                status: .completed,
                artifactBindings: [artifactBinding],
                provenance: provenance,
                payload: payload
            ))
        })
        let runProvenance = try ExecutionProvenance(
            producer: try ProducerIdentity(
                kind: .engine,
                identifier: "stub-run",
                version: "1",
                build: String(repeating: "c", count: 64)
            ),
            supportingTools: [childProducer],
            inputs: request.executionInputArtifacts,
            invocation: try .inProcess(entryPoint: "ElectricalSignoffEvidenceTests.stubRun"),
            environment: environment,
            startedAt: Date(timeIntervalSince1970: 1),
            completedAt: Date(timeIntervalSince1970: 1)
        )
        return try ElectricalSignoffRunResult(
            runID: request.runID,
            status: .completed,
            axisResults: results,
            provenance: runProvenance
        )
    }
}

private struct StubElectricalSignoffOracle: ElectricalSignoffOracle {
    func evaluate(_ testCase: ElectricalSignoffCorpusCase) async throws -> ElectricalSignoffOracleObservation {
        try makeTestOracleObservation(
            oracleID: "commercial-electrical-oracle",
            toolVersion: "fixture-1",
            pdkDigest: testCase.request.pdk.digest,
            status: .completed,
            violationCount: 0,
            metrics: [ElectricalSignoffPayload.Metric(name: "erc-violations", value: 0, unit: "count")]
        )
    }
}

private struct DisagreeingElectricalSignoffOracle: ElectricalSignoffOracle {
    func evaluate(_ testCase: ElectricalSignoffCorpusCase) async throws -> ElectricalSignoffOracleObservation {
        try makeTestOracleObservation(
            oracleID: "commercial-electrical-oracle",
            toolVersion: "fixture-1",
            pdkDigest: testCase.request.pdk.digest,
            status: .completed,
            violationCount: 1,
            metrics: [ElectricalSignoffPayload.Metric(name: "erc-violations", value: 1, unit: "count")]
        )
    }
}
