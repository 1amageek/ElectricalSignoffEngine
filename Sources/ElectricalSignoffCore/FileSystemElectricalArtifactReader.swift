import CircuiteFoundation
import CircuiteFoundationCrypto
import CircuiteFoundationFileSystem
import Foundation

public struct FileSystemElectricalArtifactReader: ElectricalArtifactReading, Sendable {
    public let rootURL: URL
    public let rootID: ArtifactRootID
    public let readBudget: ArtifactAccessBudget

    public init(
        rootURL: URL,
        rootID: ArtifactRootID = FileSystemElectricalArtifactReader.defaultRootID,
        readBudget: ArtifactAccessBudget = FileSystemElectricalArtifactReader.defaultReadBudget
    ) {
        self.rootURL = rootURL.standardizedFileURL
        self.rootID = rootID
        self.readBudget = readBudget
    }

    public func data(for binding: ElectricalArtifactBinding) async throws -> Data {
        let access: ArtifactRootCapability
        do {
            access = try ArtifactRootCapability(
                rootID: rootID,
                directoryURL: rootURL,
                digester: SHA256ContentDigester()
            )
        } catch {
            throw ElectricalArtifactAccessError.invalidBinding(
                identity: binding.logicalID,
                reason: String(describing: error)
            )
        }

        let data: Data
        do {
            data = try await read(binding, using: access)
        } catch let primaryError {
            do {
                _ = try await access.close().wait()
            } catch let closeError {
                throw ElectricalArtifactAccessError.closeFailed(
                    materialization: binding.materializationDescription,
                    reason: "read failed: \(primaryError); close failed: \(closeError)"
                )
            }
            throw primaryError
        }
        do {
            _ = try await access.close().wait()
        } catch {
            throw ElectricalArtifactAccessError.closeFailed(
                materialization: binding.materializationDescription,
                reason: String(describing: error)
            )
        }
        return data
    }

    private func read(
        _ binding: ElectricalArtifactBinding,
        using access: ArtifactRootCapability
    ) async throws -> Data {
        let intent: ArtifactAccessIntent
        do {
            intent = try ArtifactAccessIntent(
                expectedReference: binding.reference,
                availability: binding.availability,
                operation: .read,
                budget: readBudget
            )
        } catch {
            throw ElectricalArtifactAccessError.invalidBinding(
                identity: binding.logicalID,
                reason: String(describing: error)
            )
        }

        let session: any ArtifactReadSession
        do {
            session = try await access.open(intent)
        } catch {
            throw ElectricalArtifactAccessError.readFailed(
                materialization: binding.materializationDescription,
                reason: String(describing: error)
            )
        }

        var data = Data()
        var offset: UInt64 = 0
        do {
            while true {
                let page = try await session.readPage(
                    ArtifactReadPageRequest(
                        offset: offset,
                        maximumByteCount: readBudget.maximumPageByteCount
                    )
                )
                page.bytes.withUnsafeBytes { bytes in
                    data.append(contentsOf: bytes)
                }
                offset = page.cumulativeByteCount
                if page.completion == .complete {
                    break
                }
            }
        } catch let primaryError {
            do {
                _ = try await session.close().wait()
            } catch let closeError {
                throw ElectricalArtifactAccessError.closeFailed(
                    materialization: binding.materializationDescription,
                    reason: "read failed: \(primaryError); close failed: \(closeError)"
                )
            }
            throw ElectricalArtifactAccessError.readFailed(
                materialization: binding.materializationDescription,
                reason: String(describing: primaryError)
            )
        }
        do {
            _ = try await session.close().wait()
        } catch {
            throw ElectricalArtifactAccessError.closeFailed(
                materialization: binding.materializationDescription,
                reason: String(describing: error)
            )
        }
        return data
    }

    public static let defaultRootID: ArtifactRootID = {
        do {
            return try ArtifactRootID(rawValue: "electrical-project")
        } catch {
            preconditionFailure("The static electrical artifact root ID is invalid: \(error)")
        }
    }()

    public static let defaultReadBudget: ArtifactAccessBudget = {
        do {
            return try ArtifactAccessBudget(
                maximumPageByteCount: 1_048_576,
                maximumTotalByteCount: 1_073_741_824,
                maximumPageCount: 1_024,
                maximumWorkUnitCount: 4_096,
                maximumDurationNanoseconds: 60_000_000_000
            )
        } catch {
            preconditionFailure("The static electrical artifact read budget is invalid: \(error)")
        }
    }()
}
