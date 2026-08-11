import Foundation
import ElectricalSignoffCore
import CircuiteFoundation

public struct ElectricalSignoffCorpusReport: Sendable, Hashable, Codable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var corpusID: String
    public var corpusVersion: String
    public var pdkDigest: String
    public var runID: String?
    public var implementationID: String
    public var generatedAt: Date
    public var completed: Bool
    public var passed: Bool
    public var observationMaturity: ElectricalSignoffObservationMaturity
    public var caseResults: [ElectricalSignoffCorpusCaseResult]
    public var failureCodes: [String]

    public init(
        corpusID: String,
        corpusVersion: String,
        pdkDigest: String,
        runID: String? = nil,
        implementationID: String,
        generatedAt: Date,
        completed: Bool,
        passed: Bool,
        observationMaturity: ElectricalSignoffObservationMaturity,
        caseResults: [ElectricalSignoffCorpusCaseResult],
        failureCodes: [String] = [],
        schemaVersion: Int = Self.currentSchemaVersion
    ) {
        self.schemaVersion = schemaVersion
        self.corpusID = corpusID
        self.corpusVersion = corpusVersion
        self.pdkDigest = pdkDigest
        self.runID = runID
        self.implementationID = implementationID
        self.generatedAt = generatedAt
        self.completed = completed
        self.passed = passed
        self.observationMaturity = observationMaturity
        self.caseResults = caseResults
        self.failureCodes = failureCodes.sorted()
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            corpusID: try container.decode(String.self, forKey: .corpusID),
            corpusVersion: try container.decode(String.self, forKey: .corpusVersion),
            pdkDigest: try container.decode(String.self, forKey: .pdkDigest),
            runID: try container.decodeIfPresent(String.self, forKey: .runID),
            implementationID: try container.decode(String.self, forKey: .implementationID),
            generatedAt: try container.decode(Date.self, forKey: .generatedAt),
            completed: try container.decode(Bool.self, forKey: .completed),
            passed: try container.decode(Bool.self, forKey: .passed),
            observationMaturity: try container.decode(
                ElectricalSignoffObservationMaturity.self,
                forKey: .observationMaturity
            ),
            caseResults: try container.decode(
                [ElectricalSignoffCorpusCaseResult].self,
                forKey: .caseResults
            ),
            failureCodes: try container.decode([String].self, forKey: .failureCodes),
            schemaVersion: try container.decode(Int.self, forKey: .schemaVersion)
        )
        try validate()
    }

    public var caseCount: Int { caseResults.count }
    public var matchedCaseCount: Int { caseResults.filter(\.passed).count }
    public var oracleCaseCount: Int { caseResults.filter { $0.oracle != nil }.count }
    public var oracleAgreementCount: Int { caseResults.filter { $0.oracleAgreementPassed == true }.count }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ElectricalSignoffCorpusError.invalidSpec(
                "unsupported corpus report schema version \(schemaVersion)"
            )
        }
        guard !corpusID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !corpusVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !pdkDigest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !implementationID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ElectricalSignoffCorpusError.invalidSpec("corpus report identity is incomplete")
        }
        guard Set(caseResults.map(\.caseID)).count == caseResults.count,
              caseResults.allSatisfy({
                  !$0.caseID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      && $0.axis != .aggregate
                      && $0.nativeViolationCount >= 0
                      && Set($0.nativeDiagnosticCodes).count == $0.nativeDiagnosticCodes.count
                      && Set($0.nativeMetrics.map(\.name)).count == $0.nativeMetrics.count
                      && $0.nativeMetrics.allSatisfy {
                          !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              && !$0.unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              && $0.value.isFinite
                      }
                      && Set($0.metricComparisons.map(\.name)).count == $0.metricComparisons.count
              }) else {
            throw ElectricalSignoffCorpusError.invalidSpec("corpus report case results are malformed")
        }
        guard Set(failureCodes).count == failureCodes.count else {
            throw ElectricalSignoffCorpusError.invalidSpec("corpus report failure codes must be unique")
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case corpusID
        case corpusVersion
        case pdkDigest
        case runID
        case implementationID
        case generatedAt
        case completed
        case passed
        case observationMaturity
        case caseResults
        case failureCodes
    }
}
