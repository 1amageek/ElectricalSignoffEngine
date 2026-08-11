import Foundation
import Testing
@testable import ElectricalSignoffCore
@testable import PowerIntegrityEngine
@testable import ERCEngine
@testable import ESDEngine
@testable import LatchUpEngine
@testable import AgingEngine
@testable import ElectricalSignoffEngine

@Suite("ElectricalSignoffEngine contract")
struct ContractTests {
    @Test("run result schema matches the current request contract")
    func runResultSchemaVersion() {
        #expect(ElectricalSignoffRunResult.currentSchemaVersion == 2)
        #expect(
            ElectricalSignoffRunResult.currentSchemaVersion
                == ElectricalSignoffRequest.currentSchemaVersion
        )
    }

    @Test("capability snapshot reflects the concrete engine")
    func capabilitySnapshot() throws {
        let snapshot = ElectricalSignoffEngine.capability

        #expect(snapshot.schemaVersion == 2)
        #expect(snapshot.engineID == "ElectricalSignoffEngine")
        #expect(snapshot.supportedAxes == ElectricalSignoffEngine.supportedAxes)
        #expect(snapshot.nativeTopologyFormats == ["JSON", "SPEF"])

        let encoded = try JSONEncoder().encode(snapshot)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["externalAdapterBoundary"] == nil)
    }
}
