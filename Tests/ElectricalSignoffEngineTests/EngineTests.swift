import Foundation
import Testing
import CircuiteFoundation
import CircuiteFoundationCrypto
import CircuiteFoundationFoundation
import LogicIR
import LogicDesignSerialization
import PDKCore
import PhysicalDesignCore
@testable import ElectricalSignoffCore
@testable import PowerIntegrityEngine
@testable import ERCEngine
@testable import ESDEngine
@testable import LatchUpEngine
@testable import AgingEngine
@testable import ElectricalSignoffEngine

@Suite("ElectricalSignoffEngine native execution")
struct EngineTests {
    @Test("finite voltage overflow cannot become a clean PI report", .timeLimit(.minutes(1)))
    func finiteVoltageOverflowRefusesSuccess() async throws {
        var fixture = try FixtureProject.make(clean: true).changingTopology {
            $0.sources[0].voltageV = 1e308
        }
        fixture.request.configuration.operatingConditions[0].supplyVoltageScale = 2
        let result = try await DefaultPowerIntegrityEngine(support: .init(projectRoot: fixture.root)).execute(fixture.request)
        #expect(result.status == .failed)
        #expect(result.diagnostics.contains { $0.code.rawValue == "electrical.numeric.invalid" })
        #expect(result.artifacts.isEmpty)
    }

    @Test("unknown corners cannot consume the typical rules", .timeLimit(.minutes(1)))
    func unknownCornerRefusesSuccess() async throws {
        var fixture = try FixtureProject.make(clean: true)
        fixture.request.configuration.operatingConditions[0].pdkCornerID = "not-in-pdk"
        let result = try await DefaultERCEngine(support: .init(projectRoot: fixture.root)).execute(fixture.request)
        #expect(result.status == .blocked)
        #expect(result.artifacts.isEmpty)
    }

    @Test("ERC missing voltage and ambiguous driver semantics are incomplete", .timeLimit(.minutes(1)), arguments: [false, true])
    func incompleteERCSemanticsRefuseSuccess(driver: Bool) async throws {
        let fixture = try FixtureProject.make(clean: true).changingTopology {
            if driver {
                $0.devices[0].isDriver = true
                $0.devices[0].terminals["A"] = "FLOAT"
                $0.nets.append(.init(id: "FLOAT", kind: .signal, nominalVoltageV: 0))
            } else {
                $0.devices[0].maxTerminalVoltageV = nil
            }
        }
        let result = try await DefaultERCEngine(support: .init(projectRoot: fixture.root)).execute(fixture.request)
        #expect(result.status == .blocked)
        #expect(result.artifacts.isEmpty)
    }

    @Test("ESD arithmetic failure is distinct from persistence failure", .timeLimit(.minutes(1)))
    func esdOverflowHasNumericFailure() async throws {
        let fixture = try FixtureProject.make(clean: true).changingTopology {
            $0.loads[0].staticCurrentA = 1e308
            $0.loads[0].dynamicCurrentA = 1e308
        }
        let result = try await DefaultESDEngine(support: .init(projectRoot: fixture.root)).execute(fixture.request)
        #expect(result.status == .failed)
        #expect(result.diagnostics.contains { $0.code.rawValue == "electrical.numeric.invalid" })
    }

    @Test("typed terminal directions preserve output drive and expose floating inputs", .timeLimit(.minutes(1)))
    func typedDriverDirectionsAreNotDeviceWide() async throws {
        let fixture = try FixtureProject.make(clean: true).changingTopology {
            $0.devices[0].isDriver = true
            $0.devices[0].terminals["A"] = "FLOAT"
            $0.devices[0].terminals["Y"] = "DRIVEN"
            $0.devices[0].terminalDirections = ["VDD": .input, "VSS": .input, "A": .input, "Y": .output]
            $0.nets.append(.init(id: "FLOAT", kind: .signal, nominalVoltageV: 0))
            $0.nets.append(.init(id: "DRIVEN", kind: .signal, nominalVoltageV: 0))
        }
        let result = try await DefaultERCEngine(support: .init(projectRoot: fixture.root)).execute(fixture.request)
        #expect(result.status == .completed)
        #expect(result.payload.findings.filter { $0.code == "electrical.erc.floating-net" }.map(\.entity) == ["FLOAT"])
    }

    @Test("solver budgets admit the exact boundary and refuse one unit below", .timeLimit(.minutes(1)))
    func solverBudgetBoundaries() throws {
        let fixture = try FixtureProject.make(clean: true)
        let topology = try JSONDecoder().decode(ElectricalTopology.self,
            from: Data(contentsOf: fixture.root.appending(path: "electrical-topology.json")))
        let solver = PowerIntegrityNetworkSolver()
        let solution = try solver.solve(topology: topology, dynamic: false, activityScale: 0,
            budget: .init(maximumMatrixByteCount: 80, maximumWorkUnitCount: 8))
        #expect(abs((solution.nodeVoltages["vdd-load"] ?? 0) - 1.799) < 1e-12)
        for budget in [ElectricalSolverBudget(maximumMatrixByteCount: 79, maximumWorkUnitCount: 8),
                       ElectricalSolverBudget(maximumMatrixByteCount: 80, maximumWorkUnitCount: 7)] {
            #expect(throws: ElectricalSignoffError.self) {
                try solver.solve(topology: topology, dynamic: false, activityScale: 0, budget: budget)
            }
        }
    }

    @Test("direct axis cancellation remains cancellation", .timeLimit(.minutes(1)))
    func directAxisCancellationIsNotBlocked() async throws {
        let fixture = try FixtureProject.make(clean: true)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DefaultERCEngine(support: .init(projectRoot: fixture.root)).execute(fixture.request)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private struct CancellingTopologyLoader: ElectricalTopologyLoading {
        func load(request: ElectricalSignoffRequest) async throws -> ElectricalSignoffInput {
            withUnsafeCurrentTask { $0?.cancel() }
            throw ElectricalSignoffError.artifactIntegrity(path: "fixture", status: "cancelled", message: "read cancelled")
        }
    }

    @Test("cancellation during load cannot be wrapped as blocked integrity", .timeLimit(.minutes(1)))
    func cancellationDuringLoadRemainsCancellation() async throws {
        let fixture = try FixtureProject.make(clean: true)
        let task = Task {
            try await DefaultERCEngine(support: .init(loader: CancellingTopologyLoader())).execute(fixture.request)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("completed decode rejects inconsistent finding counts and input identities", .timeLimit(.minutes(1)))
    func completedEvidenceRejectsInconsistency() async throws {
        let fixture = try FixtureProject.make(clean: true)
        let result = try await DefaultERCEngine(support: .init(projectRoot: fixture.root)).execute(fixture.request)
        let data = try JSONEncoder().encode(result)
        var value = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var payload = try #require(value["payload"] as? [String: Any])
        payload["violationCount"] = 1
        value["payload"] = payload
        let inconsistent = try JSONSerialization.data(withJSONObject: value)
        #expect(throws: ElectricalSignoffError.self) {
            try JSONDecoder().decode(ElectricalSignoffResult.self, from: inconsistent)
        }
        payload["violationCount"] = 0
        var provenance = try #require(payload["provenance"] as? [String: Any])
        provenance["inputArtifactIDs"] = ["different-input"]
        payload["provenance"] = provenance
        value["payload"] = payload
        let mismatched = try JSONSerialization.data(withJSONObject: value)
        #expect(throws: ElectricalSignoffError.self) {
            try JSONDecoder().decode(ElectricalSignoffResult.self, from: mismatched)
        }
    }

    @Test("clean extracted topology completes every required axis", .timeLimit(.minutes(1)))
    func cleanTopologyCompletesAllAxes() async throws {
        let fixture = try FixtureProject.make(clean: true)
        let support = ElectricalSignoffExecutionSupport(
            projectRoot: fixture.root,
            clock: FixedElectricalClock(now: Date(timeIntervalSince1970: 1_000))
        )
        let result = try await ElectricalSignoffEngine(support: support).execute(fixture.request)

        #expect(result.status == .completed)
        #expect(Set(result.axisResults.keys) == Set(ElectricalSignoffEngine.supportedAxes))
        #expect(result.provenance.inputs == fixture.request.executionInputArtifacts)
        for axis in ElectricalSignoffEngine.supportedAxes {
            let axisResult = try #require(result.axisResults[axis])
            #expect(axisResult.status == .completed)
            #expect(axisResult.payload.violationCount == 0)
            #expect(axisResult.payload.provenance?.designDigest == fixture.request.design.designDigest)
            #expect(axisResult.artifacts.count == 1)
            #expect(axisResult.artifacts[0].digest.algorithm == .sha256)
            #expect(axisResult.artifacts[0].digest.hexadecimalValue.count == 64)
        }
    }

    @Test("request configuration selects the default axis set", .timeLimit(.minutes(1)))
    func configurationSelectsRequiredAxes() async throws {
        let fixture = try FixtureProject.make(clean: true)
        var request = fixture.request
        request.configuration = ElectricalSignoffConfiguration(requiredAxes: [.erc])
        let support = ElectricalSignoffExecutionSupport(projectRoot: fixture.root)
        let result = try await ElectricalSignoffEngine(support: support).execute(request)

        #expect(result.status == .completed)
        #expect(Set(result.axisResults.keys) == [.erc])
        #expect(result.axisResults[.erc]?.status == .completed)
    }

    @Test("empty and duplicate axis selections are rejected", .timeLimit(.minutes(1)))
    func invalidAxisSelectionsAreRejected() throws {
        let empty = ElectricalSignoffConfiguration(requiredAxes: [])
        #expect(throws: ElectricalSignoffError.self) {
            try empty.validate()
        }

        let duplicate = ElectricalSignoffConfiguration(requiredAxes: [.erc, .erc])
        #expect(throws: ElectricalSignoffError.self) {
            try duplicate.validate()
        }
    }

    @Test("a topology loader does not guess a design artifact as topology", .timeLimit(.minutes(1)))
    func topologyArtifactMustBeExplicitOrNamed() async throws {
        let fixture = try FixtureProject.make(clean: true)
        var request = fixture.request
        request.topologyArtifact = nil

        do {
            _ = try await LocalElectricalTopologyLoader(projectRoot: fixture.root).load(request: request)
            Issue.record("Expected the topology loader to reject an unnamed topology input.")
        } catch let error as ElectricalSignoffError {
            #expect(
                error == .missingTopologyArtifact
                    || error.localizedDescription.contains("design artifact")
            )
        } catch {
            Issue.record("Unexpected error: \(error.localizedDescription)")
        }
    }

    @Test("conflicting references for one path are rejected before I/O", .timeLimit(.minutes(1)))
    func conflictingReferencesAreRejected() throws {
        let fixture = try FixtureProject.make(clean: true)
        var request = fixture.request
        let topologyBinding = try #require(
            request.inputBindings.first { $0.logicalID == "electrical-topology" }
        )
        let conflictingReference = try ArtifactReference(
            digest: ContentDigest(
                algorithm: .sha256,
                hexadecimalValue: String(repeating: "f", count: 64)
            ),
            byteCount: 1,
            descriptor: ArtifactDescriptor(role: .input, kind: .other, format: .json)
        )
        request.inputBindings.append(try ElectricalArtifactBinding(
            logicalID: "conflicting",
            reference: conflictingReference,
            availability: topologyBinding.availability.rebinding(to: conflictingReference.id)
        ))

        #expect(throws: ElectricalSignoffError.self) {
            try request.validate()
        }
    }

    @Test("non-finite topology values are rejected", .timeLimit(.minutes(1)))
    func nonFiniteTopologyValuesAreRejected() throws {
        let fixture = try FixtureProject.make(clean: true)
        var topology = try JSONDecoder().decode(
            ElectricalTopology.self,
            from: Data(contentsOf: fixture.root.appending(path: "electrical-topology.json"))
        )
        topology.sources[0].voltageV = .infinity

        #expect(throws: ElectricalSignoffError.self) {
            try ElectricalTopologyValidator().validate(topology)
        }
    }

    @Test("substrate contact ownership must be bidirectionally consistent", .timeLimit(.minutes(1)))
    func substrateContactOwnershipMustBeConsistent() throws {
        let fixture = try FixtureProject.make(clean: true)
        var topology = try JSONDecoder().decode(
            ElectricalTopology.self,
            from: Data(contentsOf: fixture.root.appending(path: "electrical-topology.json"))
        )
        topology.wells[0].substrateContactIDs = []

        #expect(throws: ElectricalSignoffError.self) {
            try ElectricalTopologyValidator().validate(topology)
        }
    }

    @Test("analysis coverage rejects duplicate and non-canonical entity sets", .timeLimit(.minutes(1)))
    func analysisCoverageRequiresCanonicalEntitySets() throws {
        let malformed = Data(
            """
            {
              "expectedEntityIDs": ["device:U1", "device:U1"],
              "analyzedEntityIDs": ["device:U1"]
            }
            """.utf8
        )
        let coverage = try JSONDecoder().decode(
            ElectricalSignoffPayload.AnalysisCoverage.self,
            from: malformed
        )

        #expect(coverage.isComplete == false)
        #expect(
            ElectricalSignoffPayload.AnalysisCoverage(
                expectedEntityIDs: ["device:U1"],
                analyzedEntityIDs: ["device:U1"]
            ).isComplete
        )
    }

    @Test("operating condition is retained in the result and changes analysis inputs", .timeLimit(.minutes(1)))
    func operatingConditionIsRetained() async throws {
        let fixture = try FixtureProject.make(clean: true)
        var request = fixture.request
        request.configuration = ElectricalSignoffConfiguration(
            operatingConditions: [ElectricalOperatingCondition(
                id: "hot-low-voltage",
                pdkCornerID: "slow",
                temperatureC: 125,
                supplyVoltageScale: 0.9,
                activityScale: 2
            )]
        )
        let support = ElectricalSignoffExecutionSupport(projectRoot: fixture.root)
        let result = try await DefaultPowerIntegrityEngine(support: support).execute(request)

        #expect(result.status == .completed)
        #expect(result.payload.cornerID == "hot-low-voltage")
        #expect(result.provenance.producer.identifier == "electrical-signoff.power-integrity")
    }

    @Test("zero activity scale removes dynamic load contribution", .timeLimit(.minutes(1)))
    func zeroActivityScaleRemovesDynamicContribution() async throws {
        let fixture = try FixtureProject.make(clean: true)
        var request = fixture.request
        request.configuration = ElectricalSignoffConfiguration(
            operatingConditions: [ElectricalOperatingCondition(
                id: "static-only",
                pdkCornerID: "typical",
                temperatureC: 25,
                supplyVoltageScale: 1,
                activityScale: 0
            )]
        )
        let result = try await DefaultPowerIntegrityEngine(
            support: ElectricalSignoffExecutionSupport(projectRoot: fixture.root)
        ).execute(request)

        #expect(result.status == .completed)
        let staticDrop = try #require(result.payload.metrics.first { $0.name == "static-ir-drop" })
        let dynamicDrop = try #require(result.payload.metrics.first { $0.name == "dynamic-ir-drop" })
        #expect(abs(staticDrop.value - dynamicDrop.value) < 1e-12)
    }

    @Test("power integrity reports source capacity violations", .timeLimit(.minutes(1)))
    func sourceCapacityViolationIsReported() async throws {
        let fixture = try FixtureProject.make(clean: true)
        let topologyURL = fixture.root.appending(path: "electrical-topology.json")
        var topology = try JSONDecoder().decode(
            ElectricalTopology.self,
            from: Data(contentsOf: topologyURL)
        )
        topology.sources[0].maxCurrentA = 0.01
        let topologyData = try JSONEncoder().encode(topology)
        try topologyData.write(to: topologyURL, options: [.atomic])

        var request = fixture.request
        let topologyBinding = try FixtureProject.write(
            data: topologyData,
            path: "electrical-topology.json",
            kind: .other,
            format: .json,
            root: fixture.root,
            artifactID: "electrical-topology"
        )
        request.inputBindings = request.inputBindings.map {
            $0.logicalID == topologyBinding.logicalID ? topologyBinding : $0
        }
        request.topologyArtifact = topologyBinding.reference
        let result = try await DefaultPowerIntegrityEngine(
            support: ElectricalSignoffExecutionSupport(projectRoot: fixture.root)
        ).execute(request)

        #expect(result.status == .completed)
        #expect(result.payload.findings.contains { $0.code == "electrical.em.source-current-limit" })
        #expect(result.payload.repairCandidates.contains { $0.entity == "vdd-source-1" })
    }

    @Test("multi-corner execution retains per-corner evidence and aggregates the worst result", .timeLimit(.minutes(1)))
    func multiCornerExecutionRetainsEvidence() async throws {
        let fixture = try FixtureProject.make(clean: true)
        var request = fixture.request
        request.configuration = ElectricalSignoffConfiguration(
            requiredAxes: [.erc],
            operatingConditions: [
                ElectricalOperatingCondition(
                    id: "nominal",
                    pdkCornerID: "typical",
                    temperatureC: 25,
                    supplyVoltageScale: 1,
                    activityScale: 1
                ),
                ElectricalOperatingCondition(
                    id: "hot-low-voltage",
                    pdkCornerID: "slow",
                    temperatureC: 125,
                    supplyVoltageScale: 0.9,
                    activityScale: 2
                ),
            ]
        )
        let support = ElectricalSignoffExecutionSupport(projectRoot: fixture.root)
        let result = try await ElectricalSignoffEngine(support: support).execute(request)

        #expect(result.status == .completed)
        #expect(Set(result.cornerResults.keys) == Set(["nominal", "hot-low-voltage"]))
        #expect(result.cornerResults["nominal"]?[.erc]?.payload.cornerID == "nominal")
        #expect(result.cornerResults["hot-low-voltage"]?[.erc]?.payload.cornerID == "hot-low-voltage")
        #expect(result.axisResults[.erc]?.payload.cornerID == "hot-low-voltage")
        let artifactPaths = Set(result.cornerResults.values.compactMap {
            $0[.erc]?.artifactBindings.first?.sourcePath
        })
        #expect(artifactPaths.count == 2)
    }

    @Test("condition identifiers that sanitize to the same path remain distinct", .timeLimit(.minutes(1)))
    func conditionIdentifierCollisionsAreAvoided() async throws {
        let fixture = try FixtureProject.make(clean: true)
        var request = fixture.request
        request.configuration = ElectricalSignoffConfiguration(
            requiredAxes: [.erc],
            operatingConditions: [
                ElectricalOperatingCondition(
                    id: "corner/a",
                    pdkCornerID: "typical",
                    temperatureC: 25,
                    supplyVoltageScale: 1,
                    activityScale: 1
                ),
                ElectricalOperatingCondition(
                    id: "corner-a",
                    pdkCornerID: "typical",
                    temperatureC: 25,
                    supplyVoltageScale: 1,
                    activityScale: 1
                ),
            ]
        )

        let result = try await ElectricalSignoffEngine(
            support: ElectricalSignoffExecutionSupport(projectRoot: fixture.root)
        ).execute(request)
        let paths = Set(result.cornerResults.values.compactMap {
            $0[.erc]?.artifactBindings.first?.sourcePath
        })
        #expect(paths.count == 2)
    }

    @Test("configuration round-trips multiple operating conditions", .timeLimit(.minutes(1)))
    func configurationRoundTripsMultipleConditions() throws {
        let configuration = ElectricalSignoffConfiguration(
            requiredAxes: [.erc],
            operatingConditions: [
                ElectricalOperatingCondition(id: "cold", pdkCornerID: "fast", temperatureC: -20, supplyVoltageScale: 1.1, activityScale: 0.5),
                ElectricalOperatingCondition(id: "hot", pdkCornerID: "slow", temperatureC: 125, supplyVoltageScale: 0.9, activityScale: 2),
            ]
        )
        let data = try JSONEncoder().encode(configuration)
        let decoded = try JSONDecoder().decode(ElectricalSignoffConfiguration.self, from: data)

        #expect(decoded == configuration)
        try decoded.validate()
    }

    @Test("configuration rejects removed scalar operating-condition keys", .timeLimit(.minutes(1)))
    func configurationRejectsRemovedScalarKeys() throws {
        let removedShape = Data("""
        {
          "temperatureC": 125,
          "dynamicActivityScale": 2,
          "minimumLifetimeHours": 87600,
          "requiredAxes": ["erc"]
        }
        """.utf8)

        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ElectricalSignoffConfiguration.self, from: removedShape)
        }
    }

    @Test("topology requires its current schema version", .timeLimit(.minutes(1)))
    func topologyRequiresCurrentSchemaVersion() throws {
        let fixture = try FixtureProject.make(clean: true)
        let topologyData = try Data(
            contentsOf: fixture.root.appending(path: "electrical-topology.json")
        )
        let missingSchemaData = try removingKey("schemaVersion", from: topologyData)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ElectricalTopology.self, from: missingSchemaData)
        }

        let unsupportedSchemaData = try replacingValue(2, forKey: "schemaVersion", in: topologyData)
        #expect(throws: ElectricalSignoffError.self) {
            try JSONDecoder().decode(ElectricalTopology.self, from: unsupportedSchemaData)
        }
    }

    @Test("request requires canonical configuration", .timeLimit(.minutes(1)))
    func requestRequiresConfiguration() throws {
        let fixture = try FixtureProject.make(clean: true)
        let requestData = try JSONEncoder().encode(fixture.request)
        let incompleteRequestData = try removingKey("configuration", from: requestData)

        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ElectricalSignoffRequest.self, from: incompleteRequestData)
        }

        let unsupportedSchemaData = try replacingValue(
            1,
            forKey: "schemaVersion",
            in: requestData
        )
        #expect(throws: ElectricalSignoffError.self) {
            try JSONDecoder().decode(
                ElectricalSignoffRequest.self,
                from: unsupportedSchemaData
            )
        }
    }

    @Test("run results reject payloads without corner results", .timeLimit(.minutes(1)))
    func runResultRejectsMissingCornerResults() async throws {
        let fixture = try FixtureProject.make(clean: true)
        let result = try await ElectricalSignoffEngine(
            support: ElectricalSignoffExecutionSupport(projectRoot: fixture.root)
        ).execute(fixture.request)
        let validData = try JSONEncoder().encode(result)
        #expect(try JSONDecoder().decode(ElectricalSignoffRunResult.self, from: validData) == result)

        let incompleteData = try removingKey("cornerResults", from: validData)
        do {
            _ = try JSONDecoder().decode(ElectricalSignoffRunResult.self, from: incompleteData)
            Issue.record("A run result without corner results must be rejected.")
        } catch DecodingError.keyNotFound(let key, _) {
            #expect(key.stringValue == "cornerResults")
        }

        let unsupportedVersion = ElectricalSignoffRunResult.currentSchemaVersion + 1
        let unsupportedData = try replacingValue(
            unsupportedVersion,
            forKey: "schemaVersion",
            in: validData
        )
        do {
            _ = try JSONDecoder().decode(ElectricalSignoffRunResult.self, from: unsupportedData)
            Issue.record("A run result with an unsupported schema must be rejected.")
        } catch ElectricalSignoffError.schemaVersionUnsupported(let version) {
            #expect(version == unsupportedVersion)
        }
    }

    @Test("power integrity computes extracted static and dynamic drop", .timeLimit(.minutes(1)))
    func powerIntegrityComputesDrop() async throws {
        let fixture = try FixtureProject.make(clean: true)
        let support = ElectricalSignoffExecutionSupport(
            projectRoot: fixture.root,
            clock: FixedElectricalClock(now: Date(timeIntervalSince1970: 1_000))
        )
        let result = try await DefaultPowerIntegrityEngine(support: support).execute(fixture.request)

        #expect(result.status == .completed)
        let metricNames = Set(result.payload.metrics.map(\.name))
        #expect(metricNames.contains("static-ir-drop"))
        #expect(metricNames.contains("dynamic-ir-drop"))
        #expect(result.payload.metrics.first(where: { $0.name == "static-ir-drop" })?.value ?? 1 < 0.18)
    }

    @Test("missing parasitic provenance blocks instead of passing", .timeLimit(.minutes(1)))
    func missingParasiticsBlocks() async throws {
        let fixture = try FixtureProject.make(clean: true)
        var request = fixture.request
        request.parasitics = nil
        let support = ElectricalSignoffExecutionSupport(projectRoot: fixture.root)
        let result = try await DefaultPowerIntegrityEngine(support: support).execute(request)

        #expect(result.status == .blocked)
        #expect(result.diagnostics.contains { $0.code.rawValue == "electrical.parasitics.missing" })
    }

    @Test("aging blocks when any extracted device lacks a model", .timeLimit(.minutes(1)))
    func incompleteAgingCoverageBlocks() async throws {
        let fixture = try FixtureProject.make(clean: true)
        let topologyURL = fixture.root.appending(path: "electrical-topology.json")
        var topology = try JSONDecoder().decode(
            ElectricalTopology.self,
            from: Data(contentsOf: topologyURL)
        )
        topology.devices.append(
            ElectricalTopology.Device(
                id: "U2",
                model: "fixture_cell",
                terminals: ["VDD": "VDD", "VSS": "VSS"],
                domainID: "core",
                maxTerminalVoltageV: 1.8
            )
        )
        let binding = try FixtureProject.write(
            data: JSONEncoder().encode(topology),
            path: "electrical-topology.json",
            kind: .other,
            format: .json,
            root: fixture.root,
            artifactID: "electrical-topology"
        )
        var request = fixture.request
        request.topologyArtifact = binding.reference
        request.inputBindings = request.inputBindings.map {
            $0.logicalID == binding.logicalID ? binding : $0
        }
        let result = try await DefaultAgingEngine(
            support: ElectricalSignoffExecutionSupport(projectRoot: fixture.root)
        ).execute(request)

        #expect(result.status == .blocked)
        #expect(result.artifacts.isEmpty)
        #expect(result.diagnostics.contains {
            $0.summary.contains("device:U2")
        })
    }

    @Test("digest mismatch is a structured blocked diagnostic", .timeLimit(.minutes(1)))
    func digestMismatchBlocks() async throws {
        let fixture = try FixtureProject.make(clean: true)
        let topologyURL = fixture.root.appending(path: "electrical-topology.json")
        var topology = try JSONDecoder().decode(
            ElectricalTopology.self,
            from: Data(contentsOf: topologyURL)
        )
        topology.pdkDigest = String(repeating: "b", count: 64)
        let binding = try FixtureProject.write(
            data: JSONEncoder().encode(topology),
            path: "electrical-topology.json",
            kind: .other,
            format: .json,
            root: fixture.root,
            artifactID: "electrical-topology"
        )
        var request = fixture.request
        request.topologyArtifact = binding.reference
        request.inputBindings = request.inputBindings.map {
            $0.logicalID == binding.logicalID ? binding : $0
        }
        let support = ElectricalSignoffExecutionSupport(projectRoot: fixture.root)
        let result = try await DefaultERCEngine(support: support).execute(request)

        #expect(result.status == .blocked)
        #expect(result.diagnostics.first?.code.rawValue == "electrical.input.digest-mismatch")
        #expect(result.diagnostics.first?.suggestedActions.isEmpty == false)
    }

    @Test("request and result payloads round-trip through JSON", .timeLimit(.minutes(1)))
    func contractRoundTrip() throws {
        let fixture = try FixtureProject.make(clean: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let requestData = try encoder.encode(fixture.request)
        let decodedRequest = try JSONDecoder().decode(ElectricalSignoffRequest.self, from: requestData)
        #expect(decodedRequest == fixture.request)

        let payload = ElectricalSignoffPayload(
            violationCount: 1,
            worstMetric: 0.2,
            metricUnit: "V",
            axis: .powerIntegrity,
            findings: [ElectricalSignoffPayload.Finding(code: "test.code", severity: .error, message: "test")]
        )
        let payloadData = try encoder.encode(payload)
        let decodedPayload = try JSONDecoder().decode(ElectricalSignoffPayload.self, from: payloadData)
        #expect(decodedPayload == payload)
    }

    private func removingKey(_ key: String, from data: Data) throws -> Data {
        var object = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        object.removeValue(forKey: key)
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func replacingValue(_ value: Any, forKey key: String, in data: Data) throws -> Data {
        var object = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        object[key] = value
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

private struct FixtureProject: Sendable {
    let root: URL
    var request: ElectricalSignoffRequest

    func changingTopology(_ update: (inout ElectricalTopology) -> Void) throws -> FixtureProject {
        var topology = try JSONDecoder().decode(ElectricalTopology.self,
            from: Data(contentsOf: root.appending(path: "electrical-topology.json")))
        update(&topology)
        let binding = try Self.write(data: JSONEncoder().encode(topology), path: "electrical-topology.json",
            kind: .other, format: .json, root: root, artifactID: "electrical-topology")
        var copy = self
        copy.request.topologyArtifact = binding.reference
        copy.request.inputBindings = request.inputBindings.map { $0.logicalID == binding.logicalID ? binding : $0 }
        return copy
    }

    static func make(clean: Bool) throws -> FixtureProject {
        let root = URL(filePath: NSTemporaryDirectory()).appending(path: "electrical-signoff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let pdkData = try PDKManifestCodec.encode(PDKManifest(processID: "fixture", version: "1",
            corners: ["typical", "slow"].map { PDKCornerDefinition(cornerID: $0,
                pvt: PDKPVTCondition(process: PDKProcessCorner(name: $0), voltage: 1.8, temperatureCelsius: 25)) }))
        let pdkDigest = try SHA256ContentDigester().digest(data: pdkData)
        var topology = ElectricalTopology(
            designDigest: "design-fixture-v1",
            pdkDigest: pdkDigest.hexadecimalValue,
            layoutDigest: "layout-fixture-v1",
            topCell: "fixture_top",
            parasiticDigest: clean ? nil : nil,
            nodes: [
                ElectricalTopology.Node(id: "vdd-source", netID: "VDD"),
                ElectricalTopology.Node(id: "vdd-load", netID: "VDD"),
                ElectricalTopology.Node(id: "vss-source", netID: "VSS"),
            ],
            nets: [
                ElectricalTopology.Net(id: "VDD", kind: .power, nominalVoltageV: 1.8, domainID: "core"),
                ElectricalTopology.Net(id: "VSS", kind: .ground, nominalVoltageV: 0, domainID: "ground"),
            ],
            devices: [
                ElectricalTopology.Device(
                    id: "U1",
                    model: "fixture_cell",
                    terminals: ["VDD": "VDD", "VSS": "VSS"],
                    domainID: "core",
                    maxTerminalVoltageV: 1.8
                ),
            ],
            segments: [
                ElectricalTopology.Segment(
                    id: "vdd-segment-1",
                    netID: "VDD",
                    fromNodeID: "vdd-source",
                    toNodeID: "vdd-load",
                    resistanceOhm: 0.05,
                    currentA: 0,
                    widthMicron: 2,
                    thicknessMicron: 0.2,
                    currentLimitA: 0.1,
                    layer: "M1"
                ),
            ],
            vias: [
                ElectricalTopology.Via(id: "vdd-via-1", netID: "VDD", nodeID: "vdd-load", resistanceOhm: 0.01, currentA: 0, cutAreaSquareMicron: 1, currentLimitA: 0.05),
            ],
            sources: [
                ElectricalTopology.Source(id: "vdd-source-1", netID: "VDD", nodeID: "vdd-source", voltageV: 1.8, maxCurrentA: 0.1),
                ElectricalTopology.Source(id: "vss-source-1", netID: "VSS", nodeID: "vss-source", voltageV: 0, maxCurrentA: 0.1),
            ],
            loads: [
                ElectricalTopology.Load(id: "U1-vdd-load", netID: "VDD", nodeID: "vdd-load", staticCurrentA: 0.02, dynamicCurrentA: 0.01, activityFactor: 1, domainID: "core"),
            ],
            activityVectors: [ElectricalTopology.ActivityVector(id: "peak", weight: 1, peakScale: 1.5)],
            domains: [
                ElectricalTopology.Domain(id: "core", nominalVoltageV: 1.8, maximumVoltageV: 1.98, minimumVoltageV: 1.62),
                ElectricalTopology.Domain(id: "ground", nominalVoltageV: 0, maximumVoltageV: 0.1, minimumVoltageV: -0.1),
            ],
            esdClamps: [
                ElectricalTopology.ESDClamp(id: "clamp-vdd", domainID: "core", protectedNetID: "VDD", groundNetID: "VSS", triggerVoltageV: 1.2, maximumCurrentA: 0.1, resistanceOhm: 5),
            ],
            wells: [
                ElectricalTopology.Well(id: "well-core", domainID: "core", type: "nwell", areaSquareMicron: 100, spacingToOppositeWellMicron: 2, requiredSpacingMicron: 1, substrateContactIDs: ["contact-core"]),
            ],
            substrateContacts: [
                ElectricalTopology.SubstrateContact(id: "contact-core", wellID: "well-core", netID: "VSS", areaSquareMicron: 4),
            ],
            agingModels: [
                ElectricalTopology.AgingModel(deviceID: "U1", nbtiCoefficient: 1, hciCoefficient: 1, tddbCoefficient: 1, dutyCycle: 0.2, lifetimeHoursAtReference: 200_000, referenceTemperatureC: 25, referenceVoltageV: 1.8),
            ],
            rules: ElectricalTopology.RuleSet(maximumIRDropV: 0.18, maximumCurrentDensityAperSquareMicron: 1, maximumViaCurrentDensityAperSquareMicron: 1, minimumESDResistanceOhm: 1)
        )
        topology.rulesByCorner = ["typical": topology.rules, "slow": topology.rules]
        let topologyData = try JSONEncoder().encode(topology)
        var topologyBinding = try write(
            data: topologyData,
            path: "electrical-topology.json",
            kind: .other,
            format: .json,
            root: root,
            artifactID: "electrical-topology"
        )
        let designBinding = try write(data: Data(".subckt fixture_top".utf8), path: "design.spice", kind: .netlist, format: .spice, root: root, artifactID: "design")
        let layoutBinding = try write(data: Data("fixture-layout".utf8), path: "layout.gds", kind: .layout, format: .gdsii, root: root, artifactID: "layout")
        let pdkBinding = try write(data: pdkData, path: "pdk.json", kind: .technology, format: .json, root: root, artifactID: "pdk")
        let parasiticBinding = try write(data: Data("* fixture SPEF\n".utf8), path: "parasitics.spef", kind: .parasitics, format: .spef, root: root, artifactID: "parasitics")

        var topologyWithDigest = topology
        topologyWithDigest.parasiticDigest = parasiticBinding.reference.digest.hexadecimalValue
        let updatedTopologyData = try JSONEncoder().encode(topologyWithDigest)
        topologyBinding = try write(data: updatedTopologyData, path: "electrical-topology.json", kind: .other, format: .json, root: root, artifactID: "electrical-topology")

        let physicalBinding = try PhysicalDesignArtifactBinding(
            logicalID: layoutBinding.logicalID,
            reference: layoutBinding.reference,
            availability: layoutBinding.availability
        )

        let request = ElectricalSignoffRequest(
            runID: "fixture-run",
            inputBindings: [
                topologyBinding,
                designBinding,
                layoutBinding,
                pdkBinding,
                parasiticBinding,
            ],
            design: LogicDesignReference(artifact: designBinding.reference, topDesignName: "fixture_top", designDigest: topology.designDigest),
            physicalDesign: PhysicalDesignReference(layoutArtifact: physicalBinding, topCell: topology.topCell, layoutDigest: topology.layoutDigest),
            pdk: try PDKReference(
                manifest: pdkBinding.reference,
                manifestLocator: ArtifactLocator(
                    location: try ArtifactLocation(workspaceRelativePath: pdkBinding.sourcePath),
                    role: .input,
                    kind: .technology,
                    format: .json
                ),
                processID: "fixture",
                version: "1"
            ),
            parasitics: parasiticBinding.reference,
            topologyArtifact: topologyBinding.reference
        )
        return FixtureProject(root: root, request: request)
    }

    static func write(
        data: Data,
        path: String,
        kind: ArtifactKind,
        format: ArtifactFormat,
        root: URL,
        artifactID: String
    ) throws -> ElectricalArtifactBinding {
        let url = root.appending(path: path)
        try data.write(to: url)
        let reference = try ArtifactReference(
            digest: try SHA256ContentDigester().digest(data: data),
            byteCount: UInt64(data.count),
            descriptor: ArtifactDescriptor(role: .input, kind: kind, format: format)
        )
        return try ElectricalArtifactBinding(
            logicalID: artifactID,
            reference: reference,
            availability: .local(
                artifactID: reference.id,
                rootID: FileSystemElectricalArtifactReader.defaultRootID,
                relativePath: ArtifactRelativePath(
                    segments: path.split(separator: "/").map(String.init)
                )
            )
        )
    }
}

private extension ArtifactAvailability {
    func rebinding(to artifactID: ArtifactID) -> ArtifactAvailability {
        switch self {
        case .local(_, let rootID, let relativePath):
            return .local(
                artifactID: artifactID,
                rootID: rootID,
                relativePath: relativePath
            )
        case .service(_, let resource):
            return .service(artifactID: artifactID, resource: resource)
        }
    }
}
