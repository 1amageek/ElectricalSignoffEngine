import Foundation
import LogicIR
import LogicDesignSerialization
import PowerIntent
import PDKCore
import PhysicalDesignCore
import PEXCore
import CircuiteFoundation

public struct ElectricalTopologySourceBundle: Sendable, Hashable {
    public var request: ElectricalSignoffRequest
    public var design: LogicDesignSnapshot
    public var physicalDesign: PhysicalDesignSnapshot
    public var powerIntent: PowerIntentDesign?
    public var pdk: PDKManifest
    public var parasitic: ParasiticIR?
    public var profile: ElectricalTopologyExtractionProfile
    public var processRules: ElectricalProcessRuleSet?
    public var sourceBindings: [ElectricalArtifactBinding]

    public init(
        request: ElectricalSignoffRequest,
        design: LogicDesignSnapshot,
        physicalDesign: PhysicalDesignSnapshot,
        powerIntent: PowerIntentDesign?,
        pdk: PDKManifest,
        parasitic: ParasiticIR?,
        profile: ElectricalTopologyExtractionProfile,
        processRules: ElectricalProcessRuleSet? = nil,
        sourceBindings: [ElectricalArtifactBinding]
    ) {
        self.request = request
        self.design = design
        self.physicalDesign = physicalDesign
        self.powerIntent = powerIntent
        self.pdk = pdk
        self.parasitic = parasitic
        self.profile = profile
        self.processRules = processRules
        self.sourceBindings = sourceBindings
    }

    public var sourceReferences: [ArtifactReference] {
        sourceBindings.map(\.reference)
    }
}
