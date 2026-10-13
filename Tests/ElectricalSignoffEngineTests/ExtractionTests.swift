import Foundation
import Testing
import CircuiteFoundation
import CircuiteFoundationCrypto
import CircuiteFoundationFoundation
import LogicIR
import LogicDesignSerialization
import PowerIntent
import PDKCore
import PhysicalDesignCore
import PEXCore
import PowerIntegrityEngine
import ElectricalSignoffEngine
@testable import ElectricalSignoffCore

@Suite("Electrical topology extraction")
struct ExtractionTests {
    @Test("short series wires retain distinct DBU nodes and independent IR", .timeLimit(.minutes(1)))
    func shortSeriesEndpointsPreserveNativeResistanceAndIR() throws {
        var sources = try ExtractionFixture.make(widthDBU: 100).sources
        sources.physicalDesign.pins[0].x = 300
        sources.physicalDesign.pins.append(.init(id: "p-source", name: "SUP", x: 0, y: 0,
            netID: "VDD", direction: "output"))
        // Same coordinates on another net must not join this supply chain.
        sources.physicalDesign.pins[2].x = 0
        sources.physicalDesign.pins[2].y = 0
        sources.physicalDesign.routes[0].segments = (0..<3).map { index in
            .init(id: "series-\(index)", layer: 1, x1: Int64(index * 100), y1: 0,
                  x2: Int64((index + 1) * 100), y2: 0, widthDBU: 100)
        }
        sources.profile.sourceRules[0].nodeID = "pin:top:SUP:p-source"
        let topology = try NativeElectricalTopologyExtractor().extract(sources)
        let wires = topology.segments.filter { $0.netID == "VDD" }
        #expect(wires.count == 3)
        #expect(wires.allSatisfy { $0.fromNodeID != $0.toNodeID })
        #expect(topology.nodes.filter { $0.netID == "VDD" }.count == 4)
        #expect(Set(wires.flatMap { [$0.fromNodeID, $0.toNodeID] }).count == 4)
        #expect(topology.nodes.contains { $0.id == "pin:top:SUP:p-source" && $0.netID == "VDD" })
        #expect(topology.nodes.contains { $0.id == "pin:U1:Y:p-y" && $0.netID == "Y" })
        let expectedResistance = 0.002 * 0.3 / 0.1
        #expect(abs(wires.reduce(0) { $0 + $1.resistanceOhm } - expectedResistance) < 8 * Double.ulpOfOne)
        let loadID = try #require(topology.loads.first { $0.netID == "VDD" }?.nodeID)
        #expect(loadID == "pin:U1:VDD:p-vdd")
        let solver = PowerIntegrityNetworkSolver()
        let staticResult = try solver.solve(topology: topology, dynamic: false, activityScale: 0)
        let dynamicResult = try solver.solve(topology: topology, dynamic: true, activityScale: 1)
        let voltageBudget = 16 * 4 * Double.ulpOfOne * 1.8
        #expect(abs(1.8 - (try #require(staticResult.nodeVoltages[loadID])) - 0.01 * expectedResistance) <= voltageBudget)
        #expect(abs(1.8 - (try #require(dynamicResult.nodeVoltages[loadID])) - 0.03 * expectedResistance) <= voltageBudget)
        #expect(wires.allSatisfy { abs((dynamicResult.segmentCurrentsA[$0.id] ?? -1) - 0.03) < voltageBudget / $0.resistanceOhm })
        Attachment.record(Array(try JSONEncoder().encode(topology)), named: "short-series-exact-topology.json")
    }

    @Test("approximate profile schemas and obsolete policy keys fail explicitly", .timeLimit(.minutes(1)))
    func approximateProfilesCannotDecodeAsExactConnectivity() async throws {
        let profile = try ExtractionFixture.make().sources.profile
        let bytes = try JSONEncoder().encode(profile)
        #expect(try JSONDecoder().decode(ElectricalTopologyExtractionProfile.self, from: bytes) == profile)
        var legacy = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(legacy["connectivityToleranceMicron"] == nil)
        legacy["schemaVersion"] = 2
        legacy["connectivityToleranceMicron"] = 0.5
        let legacyBytes = try JSONSerialization.data(withJSONObject: legacy)
        #expect(throws: ElectricalSignoffError.schemaVersionUnsupported(2)) {
            try JSONDecoder().decode(ElectricalTopologyExtractionProfile.self, from: legacyBytes)
        }
        legacy["schemaVersion"] = ElectricalTopologyExtractionProfile.currentSchemaVersion
        let obsoleteBytes = try JSONSerialization.data(withJSONObject: legacy)
        #expect(throws: ElectricalSignoffError.malformedTopology("connectivityToleranceMicron is not supported by the exact DBU extraction profile")) {
            try JSONDecoder().decode(ElectricalTopologyExtractionProfile.self, from: obsoleteBytes)
        }
        let fixtureURL = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/electrical-topology-extraction-profile-v3.json")
        let declared = try JSONDecoder().decode(ElectricalTopologyExtractionProfile.self,
            from: Data(contentsOf: fixtureURL))
        #expect(declared.schemaVersion == 3 && declared.layerRules[0].sheetResistanceOhmsPerSquare == 0.002)
        let root = URL(filePath: NSTemporaryDirectory()).appending(path: "electrical-schema-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Failed to remove schema fixture: \(error)") }
        }
        let request = try ExtractionFixture.capturedWidthRequest(widthDBU: 100, root: root)
        for (bytes, name, expected) in [
            (legacyBytes, "legacy-schema", ElectricalSignoffError.schemaVersionUnsupported(2)),
            (obsoleteBytes, "obsolete-policy", ElectricalSignoffError.malformedTopology(
                "connectivityToleranceMicron is not supported by the exact DBU extraction profile"))
        ] {
            let binding = try ExtractionFixture.write(data: bytes, path: "\(name).json",
                kind: .other, root: root, artifactID: name)
            var rejected = request
            rejected.topologyProfileArtifact = binding.reference
            rejected.inputBindings.append(binding)
            await #expect(throws: expected) {
                try await LocalElectricalTopologySourceLoader(projectRoot: root).load(request: rejected)
            }
        }
    }

    @Test("unsupported coincident pin identities and wire self-edges are rejected", .timeLimit(.minutes(1)))
    func exactConnectivityCannotDropPinIdentityOrAdmitSelfEdges() throws {
        var sources = try ExtractionFixture.make().sources
        sources.physicalDesign.pins.append(.init(id: "p-alias", name: "ALIAS", x: 0, y: 0,
            netID: "VDD", direction: "input"))
        #expect(throws: ElectricalSignoffError.insufficientTopology("multiple declared pin identities share net VDD at DBU (0, 0); pin aliases are unsupported")) {
            try NativeElectricalTopologyExtractor().extract(sources)
        }
        var topology = try NativeElectricalTopologyExtractor().extract(ExtractionFixture.make().sources)
        topology.segments[0].toNodeID = topology.segments[0].fromNodeID
        #expect(throws: ElectricalSignoffError.malformedTopology("segment seg-vdd is a positive-resistance self-edge")) {
            try ElectricalTopologyValidator().validate(topology)
        }
    }

    @Test("actual route widths drive independent sheet R, native IR and EM", .timeLimit(.minutes(1)), arguments: [Int64(1_000), 2_000])
    func actualRouteWidthControlsNativeElectricalResults(widthDBU: Int64) async throws {
        let root = URL(filePath: NSTemporaryDirectory()).appending(path: "electrical-width-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Failed to remove width fixture: \(error)") }
        }
        let request = try ExtractionFixture.capturedWidthRequest(widthDBU: widthDBU, root: root)
        let topology = try await ElectricalTopologyExtractionService(projectRoot: root).extract(request: request)
        let segment = try #require(topology.segments.first { $0.id == "seg-vdd" })
        let widthMicron = Double(widthDBU) / 1_000
        // Synthetic uniform sheet: 0.002 ohms/square, length 10 um, thickness 0.2 um.
        let expectedResistance = 0.002 * 10 / widthMicron
        #expect(segment.widthMicron == widthMicron && segment.thicknessMicron == 0.2)
        #expect(segment.resistanceOhm == expectedResistance)
        #expect(segment.netID == "VDD" && segment.layer == "1")
        #expect(segment.fromNodeID == "pin:U1:VDD:p-vdd")
        #expect(segment.toNodeID == "route:route-vdd:seg-vdd:to")
        let topologyBytes = try JSONEncoder().encode(topology)
        let topologyBinding = try ExtractionFixture.write(data: topologyBytes, path: "electrical-topology.json",
            kind: .other, root: root, artifactID: "electrical-topology")
        var analysisRequest = request
        analysisRequest.topologyArtifact = topologyBinding.reference
        analysisRequest.inputBindings.append(topologyBinding)
        let result = try await ElectricalSignoffEngine(support: .init(projectRoot: root))
            .execute(analysisRequest, axes: [.powerIntegrity])
        let axis = try #require(result.axisResults[.powerIntegrity])
        #expect(axis.status == .completed && result.status == .completed)
        let metrics = Dictionary(uniqueKeysWithValues: axis.payload.metrics.map { ($0.name, $0.value) })
        let expectedStaticDrop = 0.01 * expectedResistance
        let expectedDynamicDrop = 0.03 * expectedResistance
        let expectedDensity = 0.03 / (widthMicron * 0.2)
        // The single-node solve subtracts from the 1.8 V source; propagate its
        // floating-point roundoff through current and cross-section, without fitting.
        let voltageBudget = 16 * Double.ulpOfOne * 1.8
        let densityBudget = voltageBudget / expectedResistance / (widthMicron * 0.2)
        #expect(abs(try #require(metrics["static-ir-drop"]) - expectedStaticDrop) <= voltageBudget)
        #expect(abs(try #require(metrics["dynamic-ir-drop"]) - expectedDynamicDrop) <= voltageBudget)
        #expect(abs(try #require(metrics["segment-current-density"]) - expectedDensity) <= densityBudget)
        let findingCodes = Set(axis.payload.findings.map(\.code))
        #expect(findingCodes == (widthDBU == 1_000 ? ["electrical.ir.dynamic-drop", "electrical.em.segment-density"] : []))
        #expect(axis.provenance.inputs == analysisRequest.executionInputArtifacts)
        #expect(axis.provenance.invocation?.mode == .inProcess)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        Attachment.record(Array(topologyBytes), named: "width-\(widthDBU)-topology.json")
        Attachment.record(Array(try encoder.encode(result)), named: "width-\(widthDBU)-result.json")
        Attachment.record(Array(try encoder.encode(analysisRequest)), named: "width-\(widthDBU)-request.json")
        for binding in request.inputBindings {
            Attachment.record(Array(try Data(contentsOf: root.appending(path: binding.sourcePath))),
                named: "width-\(widthDBU)-\(binding.sourcePath)")
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ElectricalSignoffEngine(support: .init(projectRoot: root))
                .execute(analysisRequest, axes: [.powerIntegrity])
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test("unknown and invalid source widths are rejected", .timeLimit(.minutes(1)),
        arguments: [nil, Int64(0), -1, .max, 9_007_199_254_740_993] as [Int64?])
    func routeWidthAdmissionRejectsUnavailableOrInexactGeometry(widthDBU: Int64?) throws {
        let fixture = try ExtractionFixture.make(widthDBU: widthDBU)
        var sources = fixture.sources
        if widthDBU == nil {
            // Source endpoint subtraction must not trap before the typed width rejection.
            sources.physicalDesign.routes[0].segments[0].x1 = .min
            sources.physicalDesign.routes[0].segments[0].x2 = .max
        }
        let expected: ElectricalSignoffError = widthDBU == nil
            ? .insufficientTopology("route segment seg-vdd has unqualified width")
            : .malformedTopology("route segment seg-vdd width must be positive and exactly representable")
        #expect(throws: expected) { try NativeElectricalTopologyExtractor().extract(sources) }
    }

    @Test("artifact-bound unknown width cannot be inferred by the native source path", .timeLimit(.minutes(1)))
    func actualSourceUnknownWidthRemainsTypedUnavailable() async throws {
        let root = URL(filePath: NSTemporaryDirectory()).appending(path: "electrical-unknown-width-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Failed to remove unknown-width fixture: \(error)") }
        }
        let request = try ExtractionFixture.capturedWidthRequest(widthDBU: nil, root: root)
        let loaded = try await LocalElectricalTopologySourceLoader(projectRoot: root).load(request: request)
        #expect(loaded.physicalDesign.routes[0].segments[0].widthDBU == nil)
        await #expect(throws: ElectricalSignoffError.insufficientTopology("route segment seg-vdd has unqualified width")) {
            try await ElectricalTopologyExtractionService(projectRoot: root).extract(request: request)
        }
    }

    @Test("units require positive exactly representable integers", .timeLimit(.minutes(1)), arguments: [0, -1, 9_007_199_254_740_993])
    func routeWidthAdmissionRejectsInvalidUnits(units: Int) throws {
        var sources = try ExtractionFixture.make().sources
        sources.physicalDesign.unitsPerMicron = units
        #expect(throws: ElectricalSignoffError.malformedTopology("physical design unitsPerMicron must be positive and exactly representable")) {
            try NativeElectricalTopologyExtractor().extract(sources)
        }
    }

    @Test("positive exact width boundaries retain source values", .timeLimit(.minutes(1)), arguments: [Int64(1), 9_007_199_254_740_992])
    func routeWidthAdmissionRetainsExactPositiveBoundaries(widthDBU: Int64) throws {
        let topology = try NativeElectricalTopologyExtractor().extract(ExtractionFixture.make(widthDBU: widthDBU).sources)
        #expect(topology.segments.allSatisfy { $0.widthMicron == Double(widthDBU) / 1_000 && $0.resistanceOhm.isFinite && $0.resistanceOhm > 0 })
    }

    @Test("material and schema semantics have no legacy fallback", .timeLimit(.minutes(1)))
    func explicitSheetMaterialRejectsLegacyAndInvalidProfiles() throws {
        var sources = try ExtractionFixture.make().sources
        sources.profile.schemaVersion = 1
        #expect(throws: ElectricalSignoffError.schemaVersionUnsupported(1)) {
            try NativeElectricalTopologyExtractor().extract(sources)
        }
        let legacyLayer = Data("{\"layer\":1,\"widthMicron\":2,\"thicknessMicron\":0.2,\"resistanceOhmPerMicron\":0.001}".utf8)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ElectricalTopologyExtractionProfile.LayerRule.self, from: legacyLayer)
        }
        sources.profile.schemaVersion = ElectricalTopologyExtractionProfile.currentSchemaVersion
        for invalid in [0, -1, Double.infinity, Double.nan] {
            sources.profile.layerRules[0].sheetResistanceOhmsPerSquare = invalid
            #expect(throws: ElectricalSignoffError.malformedTopology("layer 1 has invalid electrical geometry")) {
                try NativeElectricalTopologyExtractor().extract(sources)
            }
        }
        sources.profile.layerRules[0].sheetResistanceOhmsPerSquare = 0.002
        sources.physicalDesign.routes[0].segments[0].widthDBU = 1
        sources.profile.layerRules[0].thicknessMicron = .leastNonzeroMagnitude
        #expect(throws: ElectricalSignoffError.malformedTopology("route segment seg-vdd has an unrepresentable cross-section")) {
            try NativeElectricalTopologyExtractor().extract(sources)
        }
    }

    @Test("native extractor binds logic pins to routed physical topology", .timeLimit(.minutes(1)))
    func nativeExtractorBindsSourceArtifacts() throws {
        let fixture = try ExtractionFixture.make()
        let topology = try NativeElectricalTopologyExtractor().extract(fixture.sources)

        #expect(topology.topCell == "top")
        #expect(topology.designDigest == fixture.request.design.designDigest)
        #expect(topology.nets.first(where: { $0.id == "VDD" })?.kind == .power)
        #expect(topology.segments.count == 2)
        #expect(topology.sources.count == 2)
        #expect(topology.loads.count == 1)
        #expect(topology.loads[0].nodeID == "pin:U1:VDD:p-vdd")
        #expect(topology.devices.first?.model == "INV_MODEL")
        #expect(topology.devices.first?.terminalDirections == ["VDD": .input, "VSS": .input, "Y": .output])
    }

    @Test("missing characterization blocks extraction instead of inventing current", .timeLimit(.minutes(1)))
    func missingCharacterizationBlocksExtraction() throws {
        let fixture = try ExtractionFixture.make()
        var sources = fixture.sources
        sources.profile.sourceRules = []

        #expect(throws: ElectricalSignoffError.self) {
            _ = try NativeElectricalTopologyExtractor().extract(sources)
        }
    }

    @Test("local source loader verifies and decodes extraction inputs", .timeLimit(.minutes(1)))
    func localSourceLoaderDecodesInputs() async throws {
        let fixture = try ExtractionFixture.make()
        let root = URL(filePath: NSTemporaryDirectory()).appending(path: "electrical-extraction-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let designBinding = try ExtractionFixture.write(
            data: try LogicDesignSnapshotCodec.encode(fixture.sources.design),
            path: "design.json",
            kind: .netlist,
            root: root,
            artifactID: "design"
        )
        let physicalBinding = try ExtractionFixture.write(
            data: try PhysicalDesignJSONCodec().encode(fixture.sources.physicalDesign),
            path: "physical.json",
            kind: .layout,
            root: root,
            artifactID: "physical"
        )
        let pdkBinding = try ExtractionFixture.write(
            data: try PDKManifestCodec.encode(fixture.sources.pdk),
            path: "pdk.json",
            kind: .technology,
            root: root,
            artifactID: "pdk"
        )
        let processRules = ElectricalProcessRuleSet(
            pdkDigest: pdkBinding.reference.digest.hexadecimalValue,
            processID: "fixture",
            pdkVersion: "1",
            cornerRules: fixture.sources.processRules?.cornerRules ?? []
        )
        let processRuleBinding = try ExtractionFixture.write(
            data: try JSONEncoder().encode(processRules),
            path: "process-rules.json",
            kind: .technology,
            root: root,
            artifactID: "process-rules"
        )
        let powerIntent = PowerIntentDesign(
            format: .upf,
            domains: [PowerDomain(id: "core", name: "core", primarySupplyNet: "VDD")],
            supplySets: [PowerSupplySet(id: "core-supply", name: "core-supply", supplyNets: ["VDD", "VSS"])]
        )
        let powerIntentBinding = try ExtractionFixture.write(
            data: try JSONEncoder().encode(powerIntent),
            path: "power-intent.json",
            kind: .powerIntent,
            root: root,
            artifactID: "power-intent"
        )
        let parasitic = ParasiticIR(
            version: ParasiticIR.currentVersion,
            cornerID: "typical",
            units: .canonical,
            nets: [],
            elements: [],
            metadata: [:]
        )
        let parasiticBinding = try ExtractionFixture.write(
            data: try JSONEncoder().encode(parasitic),
            path: "parasitics.json",
            kind: .parasitics,
            root: root,
            artifactID: "parasitics"
        )
        let profileBinding = try ExtractionFixture.write(
            data: try JSONEncoder().encode(fixture.sources.profile),
            path: "topology-profile.json",
            kind: .other,
            root: root,
            artifactID: "topology-profile"
        )
        let request = ElectricalSignoffRequest(
            runID: fixture.request.runID,
            inputBindings: [
                designBinding,
                physicalBinding,
                pdkBinding,
                powerIntentBinding,
                parasiticBinding,
                profileBinding,
                processRuleBinding,
            ],
            design: LogicDesignReference(
                artifact: designBinding.reference,
                topDesignName: "top",
                designDigest: fixture.request.design.designDigest
            ),
            physicalDesign: PhysicalDesignReference(
                layoutArtifact: try PhysicalDesignArtifactBinding(
                    logicalID: physicalBinding.logicalID,
                    reference: physicalBinding.reference,
                    availability: physicalBinding.availability
                ),
                topCell: "top",
                layoutDigest: fixture.request.physicalDesign.layoutDigest
            ),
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
            powerIntent: PowerIntentReference(
                artifact: powerIntentBinding.reference,
                designDigest: fixture.request.design.designDigest
            ),
            parasitics: parasiticBinding.reference,
            topologyProfileArtifact: profileBinding.reference,
            processRuleArtifact: processRuleBinding.reference
        )

        let loaded = try await LocalElectricalTopologySourceLoader(projectRoot: root).load(request: request)
        let topology = try NativeElectricalTopologyExtractor().extract(loaded)
        #expect(topology.designDigest == request.design.designDigest)
        #expect(topology.segments.count == 2)
        #expect(loaded.sourceReferences.count == 7)
        #expect(topology.parasiticDigest == parasiticBinding.reference.digest.hexadecimalValue)
        #expect(topology.powerIntentDigest == powerIntentBinding.reference.digest.hexadecimalValue)

        let spef = """
        *SPEF \"IEEE 1481-1998\"
        *DESIGN \"top\"
        *DIVIDER /
        *DELIMITER :
        *BUS_DELIMITER [ ]
        *T_UNIT 1 NS
        *C_UNIT 1 PF
        *R_UNIT 1 OHM
        *L_UNIT 1 HENRY

        *D_NET VDD 0.150000
        *CONN
        *I top:VDD I
        *CAP
        1 VDD:1 0.100000
        *RES
        1 VDD:1 VDD:2 10.0000
        *END
        """
        let spefBinding = try ExtractionFixture.write(
            data: Data(spef.utf8),
            path: "parasitics.spef",
            kind: .parasitics,
            format: .spef,
            root: root,
            artifactID: "parasitics-spef"
        )
        var spefRequest = request
        spefRequest.parasitics = spefBinding.reference
        spefRequest.inputBindings.append(spefBinding)
        let spefLoaded = try await LocalElectricalTopologySourceLoader(projectRoot: root).load(request: spefRequest)
        #expect(spefLoaded.parasitic?.nets.first?.name.value == "VDD")
        #expect(spefLoaded.parasitic?.nets.first?.totalResistanceOhm == 10)
        var narrowSPEF = spefLoaded
        narrowSPEF.physicalDesign.routes[0].segments[0].widthDBU = 100
        let spefTopology = try NativeElectricalTopologyExtractor().extract(narrowSPEF)
        #expect(spefTopology.parasiticDigest == spefBinding.reference.digest.hexadecimalValue)
        #expect(spefTopology.segments.first {
            $0.id == "seg-vdd"
        }?.resistanceOhm == 10)
        #expect(spefTopology.segments.first { $0.id == "seg-vdd" }?.widthMicron == 0.1)
        #expect(spefTopology.nodes.contains {
            $0.id == "pin:U1:VDD:p-vdd" && $0.netID == "VDD"
        })

        let malformedSPEFBinding = try ExtractionFixture.write(
            data: Data("*SPEF \"IEEE 1481-1998\"\n*D_NET".utf8),
            path: "malformed-parasitics.spef",
            kind: .parasitics,
            format: .spef,
            root: root,
            artifactID: "malformed-parasitics-spef"
        )
        var malformedSPEFRequest = request
        malformedSPEFRequest.parasitics = malformedSPEFBinding.reference
        malformedSPEFRequest.inputBindings.append(malformedSPEFBinding)
        await #expect(throws: ElectricalSignoffError.self) {
            _ = try await LocalElectricalTopologySourceLoader(
                projectRoot: root
            ).load(request: malformedSPEFRequest)
        }
    }
}

private struct ExtractionFixture: Sendable {
    let request: ElectricalSignoffRequest
    let sources: ElectricalTopologySourceBundle

    static func capturedWidthRequest(widthDBU: Int64?, root: URL) throws -> ElectricalSignoffRequest {
        let fixture = try make(widthDBU: widthDBU)
        var profile = fixture.sources.profile
        profile.sourceRules[0].nodeID = "route:route-vdd:seg-vdd:to"
        profile.rules.maximumIRDropV = 0.00045
        profile.rules.maximumCurrentDensityAperSquareMicron = 0.1
        let design = try write(data: LogicDesignSnapshotCodec.encode(fixture.sources.design),
            path: "design.json", kind: .netlist, root: root, artifactID: "design")
        let physical = try write(data: PhysicalDesignJSONCodec().encode(fixture.sources.physicalDesign),
            path: "physical.json", kind: .layout, root: root, artifactID: "physical")
        let pdk = try write(data: PDKManifestCodec.encode(fixture.sources.pdk),
            path: "pdk.json", kind: .technology, root: root, artifactID: "pdk")
        let rules = ElectricalProcessRuleSet(pdkDigest: pdk.reference.digest.hexadecimalValue,
            processID: "fixture", pdkVersion: "1", cornerRules: [.init(cornerID: "typical", rules: profile.rules)])
        let processRules = try write(data: JSONEncoder().encode(rules), path: "process-rules.json",
            kind: .technology, root: root, artifactID: "process-rules")
        let profileBinding = try write(data: JSONEncoder().encode(profile), path: "topology-profile.json",
            kind: .other, root: root, artifactID: "profile")
        // An explicit empty canonical PEX fixture selects the declared sheet-model
        // resistance branch; no measured net resistance is invented or rescaled.
        let parasitic = ParasiticIR(version: ParasiticIR.currentVersion, cornerID: "typical",
            units: .canonical, nets: [], elements: [], metadata: [:])
        let parasitics = try write(data: JSONEncoder().encode(parasitic), path: "parasitics.json",
            kind: .parasitics, root: root, artifactID: "parasitics")
        var request = fixture.request
        request.inputBindings = [design, physical, pdk, profileBinding, processRules, parasitics]
        request.design.artifact = design.reference
        request.physicalDesign.layoutArtifact = try PhysicalDesignArtifactBinding(
            logicalID: physical.logicalID, reference: physical.reference, availability: physical.availability)
        request.pdk = try PDKReference(manifest: pdk.reference,
            manifestLocator: ArtifactLocator(location: try ArtifactLocation(workspaceRelativePath: pdk.sourcePath),
                role: pdk.reference.descriptor.role, kind: pdk.reference.descriptor.kind, format: pdk.reference.descriptor.format),
            processID: fixture.sources.pdk.processID, version: fixture.sources.pdk.version)
        request.parasitics = parasitics.reference
        request.topologyProfileArtifact = profileBinding.reference
        request.processRuleArtifact = processRules.reference
        request.configuration.requiredAxes = [.powerIntegrity]
        return request
    }

    static func make(widthDBU: Int64? = 2_000) throws -> ExtractionFixture {
        let gate = GateDesign(
            topModuleName: "top",
            modules: [GateModule(
                id: "top-module",
                name: "top",
                ports: [],
                cells: [GateCell(
                    id: "U1",
                    type: "INV",
                    instanceName: "U1",
                    pins: [
                        GatePin(id: "U1-VDD", name: "VDD", direction: .input, netID: "VDD"),
                        GatePin(id: "U1-VSS", name: "VSS", direction: .input, netID: "VSS"),
                        GatePin(id: "U1-Y", name: "Y", direction: .output, netID: "Y"),
                    ]
                )],
                nets: [
                    GateNet(id: "VDD", name: "VDD"),
                    GateNet(id: "VSS", name: "VSS"),
                    GateNet(id: "Y", name: "Y"),
                ]
            )]
        )
        let design = try LogicDesignSnapshotCodec.finalized(
            LogicDesignSnapshot(
                rtl: RTLDesign(topModuleName: "top"),
                gate: gate
            )
        )
        let physical = PhysicalDesignSnapshot(
            topCell: "top",
            unitsPerMicron: 1_000,
            cells: [PhysicalDesignSnapshot.Cell(id: "U1", master: "INV", x: 0, y: 0, width: 10_000, height: 10_000, placed: true)],
            pins: [
                PhysicalDesignSnapshot.Pin(id: "p-vdd", cellID: "U1", name: "VDD", x: 0, y: 0, netID: "VDD", direction: "input"),
                PhysicalDesignSnapshot.Pin(id: "p-vss", cellID: "U1", name: "VSS", x: 0, y: 1_000, netID: "VSS", direction: "input"),
                PhysicalDesignSnapshot.Pin(id: "p-y", cellID: "U1", name: "Y", x: 0, y: 2_000, netID: "Y", direction: "output"),
            ],
            nets: [
                PhysicalDesignSnapshot.Net(id: "VDD", pinIDs: ["p-vdd"]),
                PhysicalDesignSnapshot.Net(id: "VSS", pinIDs: ["p-vss"]),
                PhysicalDesignSnapshot.Net(id: "Y", pinIDs: ["p-y"]),
            ],
            routes: [
                PhysicalDesignSnapshot.Route(
                    id: "route-vdd",
                    netID: "VDD",
                    segments: [PhysicalDesignSnapshot.RouteSegment(id: "seg-vdd", layer: 1, x1: 0, y1: 0, x2: 10_000, y2: 0, widthDBU: widthDBU)]
                ),
                PhysicalDesignSnapshot.Route(
                    id: "route-vss",
                    netID: "VSS",
                    segments: [PhysicalDesignSnapshot.RouteSegment(id: "seg-vss", layer: 1, x1: 0, y1: 1_000, x2: 10_000, y2: 1_000, widthDBU: widthDBU)]
                ),
            ]
        )
        let pdk = PDKManifest(
            processID: "fixture",
            version: "1",
            corners: [PDKCornerDefinition(
                cornerID: "typical",
                pvt: PDKPVTCondition(
                    process: PDKProcessCorner(name: "typical", nominal: true),
                    voltage: 1.8,
                    temperatureCelsius: 25
                )
            )]
        )
        let profile = ElectricalTopologyExtractionProfile(
            netRules: [
                .init(netID: "VDD", kind: .power, nominalVoltageV: 1.8, domainID: "core"),
                .init(netID: "VSS", kind: .ground, nominalVoltageV: 0, domainID: "ground"),
                .init(netID: "Y", kind: .signal),
            ],
            sourceRules: [
                .init(id: "source-vdd", netID: "VDD", nodeID: "pin:U1:VDD:p-vdd", voltageV: 1.8, maxCurrentA: 0.1),
                .init(id: "source-vss", netID: "VSS", nodeID: "pin:U1:VSS:p-vss", voltageV: 0, maxCurrentA: 0.1),
            ],
            loadRules: [
                .init(id: "load-vdd", deviceType: "INV", netID: "VDD", staticCurrentA: 0.01, dynamicCurrentA: 0.02),
            ],
            layerRules: [
                .init(layer: 1, thicknessMicron: 0.2, sheetResistanceOhmsPerSquare: 0.002),
            ],
            deviceRules: [
                .init(master: "INV", model: "INV_MODEL", domainID: "core", maxTerminalVoltageV: 1.8),
            ],
            domains: [
                .init(id: "core", nominalVoltageV: 1.8, maximumVoltageV: 1.98, minimumVoltageV: 1.62),
                .init(id: "ground", nominalVoltageV: 0, maximumVoltageV: 0.1, minimumVoltageV: -0.1),
            ],
            rules: .init(
                maximumIRDropV: 0.18,
                maximumCurrentDensityAperSquareMicron: 1,
                maximumViaCurrentDensityAperSquareMicron: 1,
                minimumESDResistanceOhm: 1
            )
        )
        let designBinding = try ExtractionFixture.reference(path: "design.json", kind: .netlist, format: .json)
        let physicalBinding = try ExtractionFixture.reference(path: "physical.json", kind: .layout, format: .json)
        let pdkBinding = try ExtractionFixture.reference(path: "pdk.json", kind: .technology, format: .json)
        let profileBinding = try ExtractionFixture.reference(
            path: "topology-profile.json",
            kind: .other,
            format: .json
        )
        let processRuleBinding = try ExtractionFixture.reference(
            path: "process-rules.json",
            kind: .technology,
            format: .json
        )
        let request = ElectricalSignoffRequest(
            runID: "extraction-fixture",
            inputBindings: [
                designBinding,
                physicalBinding,
                pdkBinding,
                profileBinding,
                processRuleBinding,
            ],
            design: LogicDesignReference(
                artifact: designBinding.reference,
                topDesignName: "top",
                designDigest: design.designDigest ?? ""
            ),
            physicalDesign: PhysicalDesignReference(
                layoutArtifact: try PhysicalDesignArtifactBinding(
                    logicalID: physicalBinding.logicalID,
                    reference: physicalBinding.reference,
                    availability: physicalBinding.availability
                ),
                topCell: "top",
                layoutDigest: "layout-fixture"
            ),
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
            topologyProfileArtifact: profileBinding.reference,
            processRuleArtifact: processRuleBinding.reference
        )
        let processRules = ElectricalProcessRuleSet(
            pdkDigest: String(repeating: "a", count: 64),
            processID: "fixture",
            pdkVersion: "1",
            cornerRules: [ElectricalProcessRuleSet.CornerRule(
                cornerID: "typical",
                rules: profile.rules
            )]
        )
        let sources = ElectricalTopologySourceBundle(
            request: request,
            design: design,
            physicalDesign: physical,
            powerIntent: nil,
            pdk: pdk,
            parasitic: nil,
            profile: profile,
            processRules: processRules,
            sourceBindings: []
        )
        return ExtractionFixture(request: request, sources: sources)
    }

    fileprivate static func write(
        data: Data,
        path: String,
        kind: ArtifactKind,
        format: ArtifactFormat = .json,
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

    fileprivate static func reference(
        path: String,
        kind: ArtifactKind,
        format: ArtifactFormat
    ) throws -> ElectricalArtifactBinding {
        let reference = try ArtifactReference(
            digest: ContentDigest(
                algorithm: .sha256,
                hexadecimalValue: String(repeating: "a", count: 64)
            ),
            byteCount: 1,
            descriptor: ArtifactDescriptor(role: .input, kind: kind, format: format)
        )
        return try ElectricalArtifactBinding(
            logicalID: path.replacingOccurrences(of: ".", with: "-"),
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
