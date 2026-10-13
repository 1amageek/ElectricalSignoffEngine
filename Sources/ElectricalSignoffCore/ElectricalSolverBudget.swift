import Foundation

public struct ElectricalSolverBudget: Sendable, Hashable, Codable {
    public var maximumMatrixByteCount: Int
    public var maximumWorkUnitCount: Int

    public init(maximumMatrixByteCount: Int = 67_108_864, maximumWorkUnitCount: Int = 100_000_000) {
        self.maximumMatrixByteCount = maximumMatrixByteCount
        self.maximumWorkUnitCount = maximumWorkUnitCount
    }

    public func validate() throws {
        guard maximumMatrixByteCount > 0, maximumWorkUnitCount > 0 else {
            throw ElectricalSignoffError.invalidConfiguration("solver budgets must be positive")
        }
    }
}
