import Foundation

public struct ElectricalTopologyExtractionProfile: Sendable, Hashable, Codable {
    public static let currentSchemaVersion = 3

    public struct NetRule: Sendable, Hashable, Codable {
        public var netID: String
        public var kind: ElectricalTopology.NetKind
        public var nominalVoltageV: Double?
        public var domainID: String?

        public init(
            netID: String,
            kind: ElectricalTopology.NetKind,
            nominalVoltageV: Double? = nil,
            domainID: String? = nil
        ) {
            self.netID = netID
            self.kind = kind
            self.nominalVoltageV = nominalVoltageV
            self.domainID = domainID
        }
    }

    public struct SourceRule: Sendable, Hashable, Codable {
        public var id: String
        public var netID: String
        public var nodeID: String
        public var voltageV: Double
        public var maxCurrentA: Double

        public init(id: String, netID: String, nodeID: String, voltageV: Double, maxCurrentA: Double) {
            self.id = id
            self.netID = netID
            self.nodeID = nodeID
            self.voltageV = voltageV
            self.maxCurrentA = maxCurrentA
        }
    }

    public struct LoadRule: Sendable, Hashable, Codable {
        public var id: String
        public var deviceType: String?
        public var netID: String
        public var staticCurrentA: Double
        public var dynamicCurrentA: Double
        public var activityFactor: Double
        public var domainID: String?

        public init(
            id: String,
            deviceType: String? = nil,
            netID: String,
            staticCurrentA: Double,
            dynamicCurrentA: Double = 0,
            activityFactor: Double = 1,
            domainID: String? = nil
        ) {
            self.id = id
            self.deviceType = deviceType
            self.netID = netID
            self.staticCurrentA = staticCurrentA
            self.dynamicCurrentA = dynamicCurrentA
            self.activityFactor = activityFactor
            self.domainID = domainID
        }
    }

    public struct LayerRule: Sendable, Hashable, Codable {
        public var layer: Int
        public var thicknessMicron: Double
        /// Explicit uniform-sheet characterization; physical route width is a separate input.
        public var sheetResistanceOhmsPerSquare: Double

        public init(layer: Int, thicknessMicron: Double, sheetResistanceOhmsPerSquare: Double) {
            self.layer = layer
            self.thicknessMicron = thicknessMicron
            self.sheetResistanceOhmsPerSquare = sheetResistanceOhmsPerSquare
        }
    }

    public struct ViaRule: Sendable, Hashable, Codable {
        public var resistanceOhm: Double
        public var cutAreaSquareMicron: Double
        public var count: Int

        public init(resistanceOhm: Double, cutAreaSquareMicron: Double, count: Int = 1) {
            self.resistanceOhm = resistanceOhm
            self.cutAreaSquareMicron = cutAreaSquareMicron
            self.count = count
        }
    }

    public struct DeviceRule: Sendable, Hashable, Codable {
        public var master: String
        public var model: String
        public var domainID: String?
        public var maxTerminalVoltageV: Double?
        public var isDriver: Bool
        public var wellID: String?

        public init(
            master: String,
            model: String,
            domainID: String? = nil,
            maxTerminalVoltageV: Double? = nil,
            isDriver: Bool = false,
            wellID: String? = nil
        ) {
            self.master = master
            self.model = model
            self.domainID = domainID
            self.maxTerminalVoltageV = maxTerminalVoltageV
            self.isDriver = isDriver
            self.wellID = wellID
        }
    }

    public var schemaVersion: Int
    public var netRules: [NetRule]
    public var sourceRules: [SourceRule]
    public var loadRules: [LoadRule]
    public var layerRules: [LayerRule]
    public var viaRule: ViaRule
    public var deviceRules: [DeviceRule]
    public var domains: [ElectricalTopology.Domain]
    public var activityVectors: [ElectricalTopology.ActivityVector]
    public var esdClamps: [ElectricalTopology.ESDClamp]
    public var wells: [ElectricalTopology.Well]
    public var substrateContacts: [ElectricalTopology.SubstrateContact]
    public var agingModels: [ElectricalTopology.AgingModel]
    public var rules: ElectricalTopology.RuleSet

    public init(
        netRules: [NetRule] = [],
        sourceRules: [SourceRule] = [],
        loadRules: [LoadRule] = [],
        layerRules: [LayerRule] = [],
        viaRule: ViaRule = ViaRule(resistanceOhm: 0.01, cutAreaSquareMicron: 1),
        deviceRules: [DeviceRule] = [],
        domains: [ElectricalTopology.Domain] = [],
        activityVectors: [ElectricalTopology.ActivityVector] = [],
        esdClamps: [ElectricalTopology.ESDClamp] = [],
        wells: [ElectricalTopology.Well] = [],
        substrateContacts: [ElectricalTopology.SubstrateContact] = [],
        agingModels: [ElectricalTopology.AgingModel] = [],
        rules: ElectricalTopology.RuleSet,
        schemaVersion: Int = Self.currentSchemaVersion
    ) {
        self.schemaVersion = schemaVersion
        self.netRules = netRules
        self.sourceRules = sourceRules
        self.loadRules = loadRules
        self.layerRules = layerRules
        self.viaRule = viaRule
        self.deviceRules = deviceRules
        self.domains = domains
        self.activityVectors = activityVectors
        self.esdClamps = esdClamps
        self.wells = wells
        self.substrateContacts = substrateContacts
        self.agingModels = agingModels
        self.rules = rules
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)
        guard version == Self.currentSchemaVersion else {
            throw ElectricalSignoffError.schemaVersionUnsupported(version)
        }
        let obsolete = try decoder.container(keyedBy: ObsoleteKeys.self)
        guard !obsolete.contains(.connectivityToleranceMicron) else {
            throw ElectricalSignoffError.malformedTopology(
                "connectivityToleranceMicron is not supported by the exact DBU extraction profile"
            )
        }
        self.init(
            netRules: try container.decode([NetRule].self, forKey: .netRules),
            sourceRules: try container.decode([SourceRule].self, forKey: .sourceRules),
            loadRules: try container.decode([LoadRule].self, forKey: .loadRules),
            layerRules: try container.decode([LayerRule].self, forKey: .layerRules),
            viaRule: try container.decode(ViaRule.self, forKey: .viaRule),
            deviceRules: try container.decode([DeviceRule].self, forKey: .deviceRules),
            domains: try container.decode([ElectricalTopology.Domain].self, forKey: .domains),
            activityVectors: try container.decode([ElectricalTopology.ActivityVector].self, forKey: .activityVectors),
            esdClamps: try container.decode([ElectricalTopology.ESDClamp].self, forKey: .esdClamps),
            wells: try container.decode([ElectricalTopology.Well].self, forKey: .wells),
            substrateContacts: try container.decode([ElectricalTopology.SubstrateContact].self, forKey: .substrateContacts),
            agingModels: try container.decode([ElectricalTopology.AgingModel].self, forKey: .agingModels),
            rules: try container.decode(ElectricalTopology.RuleSet.self, forKey: .rules),
            schemaVersion: version
        )
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, netRules, sourceRules, loadRules, layerRules, viaRule
        case deviceRules, domains, activityVectors, esdClamps, wells
        case substrateContacts, agingModels, rules
    }

    private enum ObsoleteKeys: String, CodingKey {
        case connectivityToleranceMicron
    }
}
