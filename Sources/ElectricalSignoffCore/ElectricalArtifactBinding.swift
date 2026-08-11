import CircuiteFoundation
import Foundation

public enum ElectricalArtifactBindingError: Error, Sendable, Equatable {
    case emptyLogicalID
    case availabilityIdentityMismatch
    case missingBinding(ArtifactID)
}

/// Binds location-independent content identity to one execution-scoped availability.
public struct ElectricalArtifactBinding: Sendable, Hashable, Codable {
    public let logicalID: String
    public let reference: ArtifactReference
    public let availability: ArtifactAvailability

    public init(
        logicalID: String,
        reference: ArtifactReference,
        availability: ArtifactAvailability
    ) throws {
        guard !logicalID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ElectricalArtifactBindingError.emptyLogicalID
        }
        guard reference.id == availability.artifactID else {
            throw ElectricalArtifactBindingError.availabilityIdentityMismatch
        }
        self.logicalID = logicalID
        self.reference = reference
        self.availability = availability
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            logicalID: container.decode(String.self, forKey: .logicalID),
            reference: container.decode(ArtifactReference.self, forKey: .reference),
            availability: container.decode(ArtifactAvailability.self, forKey: .availability)
        )
    }

    public var descriptor: ArtifactDescriptor { reference.descriptor }

    public var sourcePath: String {
        switch availability {
        case .local(_, _, let relativePath):
            relativePath.stringValue
        case .service(_, let resource):
            String(describing: resource)
        }
    }

    public var materializationDescription: String {
        switch availability {
        case .local(_, let rootID, let relativePath):
            "local:\(rootID.rawValue)/\(relativePath.stringValue)"
        case .service(_, let resource):
            "service:\(resource)"
        }
    }
}
