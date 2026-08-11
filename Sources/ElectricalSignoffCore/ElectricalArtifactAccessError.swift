import Foundation

public enum ElectricalArtifactAccessError: Error, Sendable, Hashable, Codable, LocalizedError {
    case invalidBinding(identity: String, reason: String)
    case readFailed(materialization: String, reason: String)
    case closeFailed(materialization: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case let .invalidBinding(identity, reason):
            "Electrical artifact binding is invalid for \(identity): \(reason)"
        case let .readFailed(materialization, reason):
            "Electrical artifact read failed at \(materialization): \(reason)"
        case let .closeFailed(materialization, reason):
            "Electrical artifact reader close failed at \(materialization): \(reason)"
        }
    }
}
