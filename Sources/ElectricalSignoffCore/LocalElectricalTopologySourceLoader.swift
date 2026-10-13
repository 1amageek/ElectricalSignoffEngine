import CircuiteFoundation
import CircuiteFoundationCrypto
import CircuiteFoundationFoundation
import Foundation
import LogicIR
import LogicDesignSerialization
import PDKCore
import PEXCore
import PEXParsers
import PhysicalDesignCore
import PowerIntent

public actor LocalElectricalTopologySourceLoader: ElectricalTopologySourceLoading {
    private let artifactReader: any ElectricalArtifactReading

    public init(artifactReader: any ElectricalArtifactReading) {
        self.artifactReader = artifactReader
    }

    public init(projectRoot: URL) {
        self.init(
            artifactReader: FileSystemElectricalArtifactReader(rootURL: projectRoot)
        )
    }

    public func load(request: ElectricalSignoffRequest) async throws -> ElectricalTopologySourceBundle {
        try Task.checkCancellation()
        try request.validate()
        guard let profileReference = request.topologyProfileArtifact else {
            throw ElectricalSignoffError.insufficientTopology(
                "canonical extraction requires topologyProfileArtifact with electrical characterization rules"
            )
        }
        guard let processRuleReference = request.processRuleArtifact else {
            throw ElectricalSignoffError.insufficientTopology(
                "canonical extraction requires a PDK-scoped processRuleArtifact"
            )
        }

        let sourceData = try await readAll(request.inputBindings)
        let designData = try read(
            request.design.artifact,
            source: "design",
            from: sourceData
        )
        let physicalData = try read(
            request.physicalDesign.layoutArtifact.reference,
            source: "physical-design",
            from: sourceData
        )
        let pdkData = try read(request.pdk.manifest, source: "pdk", from: sourceData)
        let profileData = try read(profileReference, source: "topology-profile", from: sourceData)
        let processRuleData = try read(processRuleReference, source: "process-rules", from: sourceData)

        let design: LogicDesignSnapshot
        do {
            design = try LogicDesignSnapshotCodec.decode(designData)
        } catch {
            throw ElectricalSignoffError.malformedTopology(
                "design snapshot decode failed: \(error.localizedDescription)"
            )
        }
        let physicalDesign: PhysicalDesignSnapshot
        do {
            physicalDesign = try PhysicalDesignJSONCodec().decode(
                PhysicalDesignSnapshot.self,
                from: physicalData
            )
        } catch {
            throw ElectricalSignoffError.malformedTopology(
                "physical design snapshot decode failed: \(error.localizedDescription)"
            )
        }
        let pdk: PDKManifest
        do {
            pdk = try PDKManifestCodec.decode(data: pdkData)
        } catch {
            throw ElectricalSignoffError.malformedTopology(
                "PDK manifest decode failed: \(error.localizedDescription)"
            )
        }
        let profile: ElectricalTopologyExtractionProfile
        do {
            profile = try JSONDecoder().decode(
                ElectricalTopologyExtractionProfile.self,
                from: profileData
            )
        } catch let error as ElectricalSignoffError {
            throw error
        } catch {
            throw ElectricalSignoffError.malformedTopology(
                "topology extraction profile decode failed: \(error.localizedDescription)"
            )
        }
        let processRules: ElectricalProcessRuleSet
        do {
            processRules = try JSONDecoder().decode(
                ElectricalProcessRuleSet.self,
                from: processRuleData
            )
        } catch {
            throw ElectricalSignoffError.malformedTopology(
                "process rule set decode failed: \(error.localizedDescription)"
            )
        }

        let powerIntent = try loadPowerIntent(request: request, from: sourceData)
        let parasitic = try loadParasitic(request: request, from: sourceData)
        try validateSourceIdentity(
            request: request,
            design: design,
            physicalDesign: physicalDesign,
            pdk: pdk,
            powerIntent: powerIntent,
            profile: profile,
            processRules: processRules
        )

        return ElectricalTopologySourceBundle(
            request: request,
            design: design,
            physicalDesign: physicalDesign,
            powerIntent: powerIntent,
            pdk: pdk,
            parasitic: parasitic,
            profile: profile,
            processRules: processRules,
            sourceBindings: request.inputBindings
        )
    }

    private func readAll(
        _ bindings: [ElectricalArtifactBinding]
    ) async throws -> [ArtifactReference: Data] {
        var result: [ArtifactReference: Data] = [:]
        for binding in bindings where result[binding.reference] == nil {
            do {
                result[binding.reference] = try await artifactReader.data(for: binding)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ElectricalSignoffError.artifactIntegrity(
                    path: binding.materializationDescription,
                    status: "verified-read-failed",
                    message: error.localizedDescription
                )
            }
        }
        return result
    }

    private func read(
        _ reference: ArtifactReference,
        source: String,
        from sourceData: [ArtifactReference: Data]
    ) throws -> Data {
        guard reference.descriptor.format == .json else {
            throw ElectricalSignoffError.unsupportedSourceFormat(
                source: source,
                format: reference.descriptor.format.rawValue
            )
        }
        guard let data = sourceData[reference] else {
            throw ElectricalSignoffError.missingArtifactBinding(
                identity: reference.id.description
            )
        }
        return data
    }

    private func loadPowerIntent(
        request: ElectricalSignoffRequest,
        from sourceData: [ArtifactReference: Data]
    ) throws -> PowerIntentDesign? {
        guard let powerIntent = request.powerIntent else {
            return nil
        }
        let data = try read(powerIntent.artifact, source: "power-intent", from: sourceData)
        do {
            return try JSONDecoder().decode(PowerIntentDesign.self, from: data)
        } catch let directError {
            do {
                let payload = try JSONDecoder().decode(PowerIntentParsingPayload.self, from: data)
                guard let intent = payload.intent else {
                    throw ElectricalSignoffError.malformedTopology(
                        "power-intent payload contains no parsed design"
                    )
                }
                return intent
            } catch {
                throw ElectricalSignoffError.malformedTopology(
                    "power-intent decode failed: \(directError.localizedDescription)"
                )
            }
        }
    }

    private func loadParasitic(
        request: ElectricalSignoffRequest,
        from sourceData: [ArtifactReference: Data]
    ) throws -> ParasiticIR? {
        guard let reference = request.parasitics else {
            return nil
        }
        guard let data = sourceData[reference] else {
            throw ElectricalSignoffError.missingArtifactBinding(
                identity: reference.id.description
            )
        }
        switch reference.descriptor.format {
        case .json:
            do {
                return try JSONDecoder().decode(ParasiticIR.self, from: data)
            } catch {
                throw ElectricalSignoffError.malformedTopology(
                    "canonical ParasiticIR decode failed: \(error.localizedDescription)"
                )
            }
        case .spef:
            return try parseSPEF(data, request: request)
        default:
            throw ElectricalSignoffError.unsupportedSourceFormat(
                source: "parasitic",
                format: reference.descriptor.format.rawValue
            )
        }
    }

    private func parseSPEF(
        _ data: Data,
        request: ElectricalSignoffRequest
    ) throws -> ParasiticIR {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "electrical-spef-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        let fileURL = directory.appending(path: "input.spef")
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: false
            )
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw ElectricalSignoffError.malformedTopology(
                "verified SPEF snapshot creation failed: \(error.localizedDescription)"
            )
        }

        do {
            let raw = PEXRawOutput(
                format: .spef,
                fileURLs: [fileURL],
                metadata: ["source": "electrical-signoff-verified-snapshot"]
            )
            let context = PEXParseContext(
                cornerID: PEXCornerID(request.configuration.operatingCondition.pdkCornerID),
                runID: try deterministicPEXRunID(for: request.runID),
                topCell: request.physicalDesign.topCell,
                technology: nil,
                options: .default
            )
            let ir = try SPEFPEXParser().parse(raw, context: context)
            let validation = ParasiticIRValidator().validate(ir)
            guard validation.isValid else {
                throw ElectricalSignoffError.malformedTopology(
                    "SPEF lowered to invalid ParasiticIR: \(validation.errors.map { String(describing: $0) }.joined(separator: "; "))"
                )
            }
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                throw ElectricalSignoffError.malformedTopology(
                    "verified SPEF snapshot cleanup failed: \(error.localizedDescription)"
                )
            }
            return ir
        } catch let primaryError {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch let cleanupError {
                throw ElectricalSignoffError.malformedTopology(
                    "SPEF processing failed: \(primaryError); snapshot cleanup failed: \(cleanupError)"
                )
            }
            if let electricalError = primaryError as? ElectricalSignoffError {
                throw electricalError
            }
            throw ElectricalSignoffError.malformedTopology(
                "SPEF parse or lowering failed: \(primaryError.localizedDescription)"
            )
        }
    }

    private func validateSourceIdentity(
        request: ElectricalSignoffRequest,
        design: LogicDesignSnapshot,
        physicalDesign: PhysicalDesignSnapshot,
        pdk: PDKManifest,
        powerIntent: PowerIntentDesign?,
        profile: ElectricalTopologyExtractionProfile,
        processRules: ElectricalProcessRuleSet
    ) throws {
        let designDigest = try LogicDesignSnapshotCodec.digest(design)
        guard design.designDigest?.caseInsensitiveCompare(request.design.designDigest) == .orderedSame,
              designDigest.caseInsensitiveCompare(request.design.designDigest) == .orderedSame else {
            throw ElectricalSignoffError.digestMismatch(
                kind: "design",
                expected: request.design.designDigest,
                actual: design.designDigest ?? designDigest
            )
        }
        guard physicalDesign.topCell == request.physicalDesign.topCell else {
            throw ElectricalSignoffError.malformedTopology(
                "physical top cell \(physicalDesign.topCell) does not match request \(request.physicalDesign.topCell)"
            )
        }
        guard pdkIdentityMatches(request: request, pdk: pdk) else {
            throw ElectricalSignoffError.digestMismatch(
                kind: "PDK",
                expected: request.pdk.digest,
                actual: request.pdk.manifest.digest.hexadecimalValue
            )
        }
        guard profile.schemaVersion == ElectricalTopologyExtractionProfile.currentSchemaVersion else {
            throw ElectricalSignoffError.schemaVersionUnsupported(profile.schemaVersion)
        }
        guard processRules.schemaVersion == ElectricalProcessRuleSet.currentSchemaVersion else {
            throw ElectricalSignoffError.schemaVersionUnsupported(processRules.schemaVersion)
        }
        guard processRules.pdkDigest.caseInsensitiveCompare(request.pdk.digest) == .orderedSame,
              processRules.processID == request.pdk.processID,
              processRules.pdkVersion == request.pdk.version else {
            throw ElectricalSignoffError.digestMismatch(
                kind: "process rules",
                expected: request.pdk.digest,
                actual: processRules.pdkDigest
            )
        }
        let manifestCornerIDs = Set(pdk.corners.map(\.cornerID))
        guard !manifestCornerIDs.isEmpty else {
            throw ElectricalSignoffError.insufficientTopology(
                "PDK manifest contains no declared electrical corners"
            )
        }
        guard Set(processRules.cornerRules.map(\.cornerID)).count == processRules.cornerRules.count,
              processRules.cornerRules.allSatisfy({ manifestCornerIDs.contains($0.cornerID) }) else {
            throw ElectricalSignoffError.insufficientTopology(
                "process rules are outside the declared PDK corner scope"
            )
        }
        for condition in request.configuration.operatingConditions {
            guard processRules.ruleSet(for: condition.pdkCornerID) != nil else {
                throw ElectricalSignoffError.insufficientTopology(
                    "no process rule exists for PDK corner \(condition.pdkCornerID)"
                )
            }
        }
        if let powerIntent {
            guard let reference = request.powerIntent,
                  reference.designDigest == request.design.designDigest else {
                throw ElectricalSignoffError.digestMismatch(
                    kind: "power-intent design",
                    expected: request.design.designDigest,
                    actual: request.powerIntent?.designDigest ?? "missing"
                )
            }
            guard !powerIntent.domains.isEmpty || !powerIntent.supplySets.isEmpty else {
                throw ElectricalSignoffError.insufficientTopology(
                    "power-intent artifact contains no domains or supply sets"
                )
            }
        }
    }

    private func pdkIdentityMatches(
        request: ElectricalSignoffRequest,
        pdk: PDKManifest
    ) -> Bool {
        request.pdk.manifest.digest.algorithm == .sha256
            && request.pdk.manifest.digest.hexadecimalValue.caseInsensitiveCompare(
                request.pdk.digest
            ) == .orderedSame
            && pdk.processID == request.pdk.processID
            && pdk.version == request.pdk.version
    }

    private func deterministicPEXRunID(for runID: String) throws -> PEXRunID {
        let digest = try SHA256ContentDigester().digest(data: Data(runID.utf8))
        let hexadecimal = digest.hexadecimalValue
        let uuidText = [
            String(hexadecimal.prefix(8)),
            String(hexadecimal.dropFirst(8).prefix(4)),
            "4\(String(hexadecimal.dropFirst(12).prefix(3)))",
            "8\(String(hexadecimal.dropFirst(15).prefix(3)))",
            String(hexadecimal.dropFirst(18).prefix(12)),
        ].joined(separator: "-")
        guard let uuid = UUID(uuidString: uuidText) else {
            throw ElectricalSignoffError.invalidConfiguration(
                "deterministic PEX run identity could not be formed"
            )
        }
        return PEXRunID(uuid)
    }
}
