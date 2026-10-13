import CircuiteFoundation
import Foundation
import LogicIR
import LogicDesignSerialization
import PDKCore
import PhysicalDesignCore
import PowerIntent

public struct ElectricalSignoffRequest: Sendable, Hashable, Codable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var runID: String
    public var inputBindings: [ElectricalArtifactBinding]

    public var design: LogicDesignReference
    public var physicalDesign: PhysicalDesignReference
    public var pdk: PDKReference
    public var powerIntent: PowerIntentReference?
    public var parasitics: ArtifactReference?
    public var topologyArtifact: ArtifactReference?
    public var topologyProfileArtifact: ArtifactReference?
    public var processRuleArtifact: ArtifactReference?
    public var configuration: ElectricalSignoffConfiguration

    public init(
        runID: String,
        inputBindings: [ElectricalArtifactBinding],
        design: LogicDesignReference,
        physicalDesign: PhysicalDesignReference,
        pdk: PDKReference,
        powerIntent: PowerIntentReference? = nil,
        parasitics: ArtifactReference? = nil,
        topologyArtifact: ArtifactReference? = nil,
        topologyProfileArtifact: ArtifactReference? = nil,
        processRuleArtifact: ArtifactReference? = nil,
        configuration: ElectricalSignoffConfiguration = ElectricalSignoffConfiguration()
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.runID = runID
        self.inputBindings = inputBindings
        self.design = design
        self.physicalDesign = physicalDesign
        self.pdk = pdk
        self.powerIntent = powerIntent
        self.parasitics = parasitics
        self.topologyArtifact = topologyArtifact
        self.topologyProfileArtifact = topologyProfileArtifact
        self.processRuleArtifact = processRuleArtifact
        self.configuration = configuration
    }

    public var inputs: [ArtifactReference] {
        inputBindings.map(\.reference)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ElectricalSignoffError.schemaVersionUnsupported(schemaVersion)
        }
        self.init(
            runID: try container.decode(String.self, forKey: .runID),
            inputBindings: try container.decode(
                [ElectricalArtifactBinding].self,
                forKey: .inputBindings
            ),
            design: try container.decode(LogicDesignReference.self, forKey: .design),
            physicalDesign: try container.decode(
                PhysicalDesignReference.self,
                forKey: .physicalDesign
            ),
            pdk: try container.decode(PDKReference.self, forKey: .pdk),
            powerIntent: try container.decodeIfPresent(
                PowerIntentReference.self,
                forKey: .powerIntent
            ),
            parasitics: try container.decodeIfPresent(
                ArtifactReference.self,
                forKey: .parasitics
            ),
            topologyArtifact: try container.decodeIfPresent(
                ArtifactReference.self,
                forKey: .topologyArtifact
            ),
            topologyProfileArtifact: try container.decodeIfPresent(
                ArtifactReference.self,
                forKey: .topologyProfileArtifact
            ),
            processRuleArtifact: try container.decodeIfPresent(
                ArtifactReference.self,
                forKey: .processRuleArtifact
            ),
            configuration: try container.decode(
                ElectricalSignoffConfiguration.self,
                forKey: .configuration
            )
        )
        try validate()
    }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ElectricalSignoffError.schemaVersionUnsupported(schemaVersion)
        }
        guard isSafePathComponent(runID) else {
            throw ElectricalSignoffError.invalidRequest(
                "runID must be a non-empty path-safe component"
            )
        }
        guard !design.topDesignName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !design.designDigest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !physicalDesign.topCell.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !physicalDesign.layoutDigest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !pdk.processID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !pdk.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !pdk.digest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ElectricalSignoffError.invalidRequest(
                "design, physical design and PDK identities are required"
            )
        }
        if let powerIntent {
            guard powerIntent.designDigest == design.designDigest else {
                throw ElectricalSignoffError.digestMismatch(
                    kind: "power-intent design",
                    expected: design.designDigest,
                    actual: powerIntent.designDigest
                )
            }
        }
        do {
            try pdk.validate()
        } catch {
            throw ElectricalSignoffError.invalidRequest(
                "PDK reference identity is invalid: \(error.localizedDescription)"
            )
        }

        var bindingsByReference: [ArtifactReference: ElectricalArtifactBinding] = [:]
        var bindingsByLogicalID: [String: ElectricalArtifactBinding] = [:]
        var identitiesByMaterialization: [MaterializationKey: ArtifactID] = [:]
        for binding in inputBindings {
            if let existing = bindingsByLogicalID[binding.logicalID], existing != binding {
                throw ElectricalSignoffError.conflictingArtifactBindings(
                    identity: binding.logicalID
                )
            }
            if let existing = bindingsByReference[binding.reference], existing != binding {
                throw ElectricalSignoffError.conflictingArtifactBindings(
                    identity: binding.reference.id.description
                )
            }
            let materialization = materializationKey(for: binding.availability)
            if let existing = identitiesByMaterialization[materialization],
               existing != binding.reference.id {
                throw ElectricalSignoffError.conflictingArtifactBindings(
                    identity: binding.materializationDescription
                )
            }
            bindingsByLogicalID[binding.logicalID] = binding
            bindingsByReference[binding.reference] = binding
            identitiesByMaterialization[materialization] = binding.reference.id
        }
        for reference in requiredReferences {
            guard bindingsByReference[reference] != nil else {
                throw ElectricalSignoffError.missingArtifactBinding(
                    identity: reference.id.description
                )
            }
        }
        try configuration.validate()
    }

    public func requireBinding(
        for reference: ArtifactReference
    ) throws -> ElectricalArtifactBinding {
        let matches = inputBindings.filter { $0.reference == reference }
        guard let binding = matches.first else {
            throw ElectricalSignoffError.missingArtifactBinding(
                identity: reference.id.description
            )
        }
        guard matches.allSatisfy({ $0 == binding }) else {
            throw ElectricalSignoffError.conflictingArtifactBindings(
                identity: reference.id.description
            )
        }
        return binding
    }

    public var referencedArtifacts: [ArtifactReference] {
        inputs + requiredReferences
    }

    public var executionInputArtifacts: [ArtifactReference] {
        Array(Set(referencedArtifacts)).sorted { lhs, rhs in
            let left = (
                lhs.id.description,
                lhs.descriptor.role.rawValue,
                lhs.descriptor.kind.rawValue,
                lhs.descriptor.format.rawValue
            )
            let right = (
                rhs.id.description,
                rhs.descriptor.role.rawValue,
                rhs.descriptor.kind.rawValue,
                rhs.descriptor.format.rawValue
            )
            return left < right
        }
    }

    private var requiredReferences: [ArtifactReference] {
        var references = [
            design.artifact,
            physicalDesign.layoutArtifact.reference,
            pdk.manifest,
        ]
        if let powerIntent {
            references.append(powerIntent.artifact)
        }
        if let parasitics {
            references.append(parasitics)
        }
        if let topologyArtifact {
            references.append(topologyArtifact)
        }
        if let topologyProfileArtifact {
            references.append(topologyProfileArtifact)
        }
        if let processRuleArtifact {
            references.append(processRuleArtifact)
        }
        return references
    }

    private enum MaterializationKey: Hashable {
        case local(ArtifactRootID, ArtifactRelativePath)
        case service(ArtifactResourceReference)
    }

    private func materializationKey(
        for availability: ArtifactAvailability
    ) -> MaterializationKey {
        switch availability {
        case .local(_, let rootID, let relativePath):
            return .local(rootID, relativePath)
        case .service(_, let resource):
            return .service(resource)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case runID
        case inputBindings
        case design
        case physicalDesign
        case pdk
        case powerIntent
        case parasitics
        case topologyArtifact
        case topologyProfileArtifact
        case processRuleArtifact
        case configuration
    }

    private func isSafePathComponent(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != ".." else {
            return false
        }
        return value.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || scalar == "-"
                || scalar == "_"
                || scalar == "."
        }
    }
}
