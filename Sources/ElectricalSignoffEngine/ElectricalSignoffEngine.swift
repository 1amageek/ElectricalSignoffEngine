import Foundation
import ElectricalSignoffCore
import PowerIntegrityEngine
import ERCEngine
import ESDEngine
import LatchUpEngine
import AgingEngine
import CircuiteFoundation

public struct ElectricalSignoffEngine: ElectricalSignoffExecuting {
    public static let implementationVersion = "1.0.0"
    public static let supportedAxes = ElectricalSignoffAnalysisAxis.executableCases
    public static let capability = ElectricalSignoffCapabilitySnapshot(
        supportedAxes: supportedAxes
    )

    public let powerIntegrity: any PowerIntegrityAnalyzing
    public let erc: any ERCExecuting
    public let esd: any ESDExecuting
    public let latchUp: any LatchUpExecuting
    public let aging: any AgingAnalyzing

    public init(
        powerIntegrity: any PowerIntegrityAnalyzing,
        erc: any ERCExecuting,
        esd: any ESDExecuting,
        latchUp: any LatchUpExecuting,
        aging: any AgingAnalyzing
    ) {
        self.powerIntegrity = powerIntegrity
        self.erc = erc
        self.esd = esd
        self.latchUp = latchUp
        self.aging = aging
    }

    public init(support: ElectricalSignoffExecutionSupport = ElectricalSignoffExecutionSupport()) {
        self.init(
            powerIntegrity: DefaultPowerIntegrityEngine(support: support),
            erc: DefaultERCEngine(support: support),
            esd: DefaultESDEngine(support: support),
            latchUp: DefaultLatchUpEngine(support: support),
            aging: DefaultAgingEngine(support: support)
        )
    }

    public func execute(
        _ request: ElectricalSignoffRequest
    ) async throws -> ElectricalSignoffRunResult {
        try await execute(request, axes: request.configuration.requiredAxes)
    }

    public func execute(
        _ request: ElectricalSignoffRequest,
        axes: [ElectricalSignoffAnalysisAxis] = Self.supportedAxes
    ) async throws -> ElectricalSignoffRunResult {
        try request.validate()
        guard !axes.isEmpty else {
            throw ElectricalSignoffError.invalidConfiguration("at least one analysis axis is required")
        }
        guard axes.allSatisfy({ $0 != .aggregate }) else {
            throw ElectricalSignoffError.invalidConfiguration("aggregate cannot be executed as an individual axis")
        }
        guard Set(axes).count == axes.count else {
            throw ElectricalSignoffError.invalidConfiguration("analysis axes must be unique")
        }
        let uniqueAxes = axes
        var cornerResults: [String: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult]] = [:]
        for condition in request.configuration.operatingConditions {
            try Task.checkCancellation()
            var cornerRequest = request
            var cornerConfiguration = request.configuration
            cornerConfiguration.operatingConditions = [condition]
            cornerRequest.configuration = cornerConfiguration
            cornerResults[condition.id] = try await executeSingle(cornerRequest, axes: uniqueAxes)
        }

        var results: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult] = [:]
        for axis in uniqueAxes {
            try Task.checkCancellation()
            let candidates = cornerResults.values.compactMap { $0[axis] }
            var worst: ElectricalSignoffResult?
            for candidate in candidates {
                guard let current = worst else {
                    worst = candidate
                    continue
                }
                if isMoreSevere(candidate, than: current) {
                    worst = candidate
                }
            }
            if let worst {
                results[axis] = worst
            }
        }
        let statuses = cornerResults.values.flatMap { $0.values }.map(\.status)
        let result = try ElectricalSignoffRunResult(
            runID: request.runID,
            status: aggregateStatus(statuses),
            axisResults: results,
            cornerResults: cornerResults,
            provenance: try makeRunProvenance(request: request, results: cornerResults)
        )
        try result.validate()
        return result
    }

    private func makeRunProvenance(
        request: ElectricalSignoffRequest,
        results: [String: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult]]
    ) throws -> ExecutionProvenance {
        let childProvenance = results.values.flatMap(\.values).map(\.provenance)
        guard !childProvenance.isEmpty,
              childProvenance.allSatisfy({
                  $0.invocation != nil
                      && $0.environment != nil
                      && $0.producer.build != nil
                      && $0.inputs == request.executionInputArtifacts
              }) else {
            throw ElectricalSignoffError.invalidExecutionResult(
                "electrical signoff child results must retain complete execution lineage"
            )
        }
        guard let startedAt = childProvenance.map(\.startedAt).min(),
              let completedAt = childProvenance.map(\.completedAt).max() else {
            throw ElectricalSignoffError.invalidExecutionResult(
                "electrical signoff child execution timestamps are missing"
            )
        }
        return try ExecutionProvenance(
            producer: ProducerIdentity(
                kind: .engine,
                identifier: "native-electrical-signoff",
                version: Self.implementationVersion,
                build: ElectricalSignoffRuntimeIdentity.currentExecutableDigest()
            ),
            supportingTools: Array(Set(childProvenance.map(\.producer))).sorted {
                ($0.identifier, $0.version, $0.build ?? "")
                    < ($1.identifier, $1.version, $1.build ?? "")
            },
            inputs: request.executionInputArtifacts,
            invocation: ExecutionInvocation.inProcess(
                entryPoint: "ElectricalSignoffEngine.execute"
            ),
            environment: try ElectricalSignoffRuntimeIdentity.environmentFingerprint(
                toolchain: "native-electrical-signoff-\(Self.implementationVersion)"
            ),
            startedAt: startedAt,
            completedAt: completedAt
        )
    }

    private func executeSingle(
        _ request: ElectricalSignoffRequest,
        axes: [ElectricalSignoffAnalysisAxis]
    ) async throws -> [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult] {
        var results: [ElectricalSignoffAnalysisAxis: ElectricalSignoffResult] = [:]
        for axis in axes {
            try Task.checkCancellation()
            let result: ElectricalSignoffResult
            switch axis {
            case .powerIntegrity:
                result = try await powerIntegrity.execute(request)
            case .erc:
                result = try await erc.execute(request)
            case .esd:
                result = try await esd.execute(request)
            case .latchUp:
                result = try await latchUp.execute(request)
            case .aging:
                result = try await aging.execute(request)
            case .aggregate:
                continue
            }
            guard result.schemaVersion == ElectricalSignoffRequest.currentSchemaVersion,
                  result.runID == request.runID,
                  result.payload.axis == axis,
                  result.payload.cornerID == request.configuration.operatingCondition.id else {
                throw ElectricalSignoffError.invalidExecutionResult(
                    "axis \(axis.rawValue) returned mismatched run, schema, axis or corner identity"
                )
            }
            results[axis] = result
        }
        return results
    }

    private func isMoreSevere(
        _ candidate: ElectricalSignoffResult,
        than current: ElectricalSignoffResult
    ) -> Bool {
        let candidateRank = statusRank(candidate.status)
        let currentRank = statusRank(current.status)
        if candidateRank != currentRank {
            return candidateRank > currentRank
        }
        if candidate.payload.violationCount != current.payload.violationCount {
            return candidate.payload.violationCount > current.payload.violationCount
        }
        if candidate.payload.findings.count != current.payload.findings.count {
            return candidate.payload.findings.count > current.payload.findings.count
        }
        return (candidate.payload.cornerID ?? "") < (current.payload.cornerID ?? "")
    }

    private func statusRank(_ status: ElectricalSignoffExecutionStatus) -> Int {
        switch status {
        case .completed: return 0
        case .cancelled: return 1
        case .blocked: return 2
        case .failed: return 3
        }
    }

    private func aggregateStatus(_ statuses: some Sequence<ElectricalSignoffExecutionStatus>) -> ElectricalSignoffExecutionStatus {
        let statuses = Array(statuses)
        if statuses.contains(.failed) {
            return .failed
        }
        if statuses.contains(.blocked) {
            return .blocked
        }
        if statuses.contains(.cancelled) {
            return .cancelled
        }
        return .completed
    }
}
