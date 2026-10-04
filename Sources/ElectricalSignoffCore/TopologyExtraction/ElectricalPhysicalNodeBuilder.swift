struct ElectricalPhysicalNodeBuilder: Sendable {
    struct Point: Sendable, Hashable {
        let x: Int64
        let y: Int64
    }

    private struct Key: Sendable, Hashable {
        let netID: String
        let point: Point
    }

    private(set) var nodes: [String: ElectricalTopology.Node] = [:]
    private var nodeIDByPoint: [Key: String] = [:]
    let unitsPerMicron: Double

    mutating func add(id: String, netID: String, point: Point? = nil) throws {
        if let point {
            let key = Key(netID: netID, point: point)
            // FIXME(INCOMPLETE_IMPLEMENTATION): The canonical extraction path cannot
            // represent multiple declared pin identities at one physical node. A
            // public alias contract and success/failure behavior proof are required
            // before such inputs may be admitted as complete electrical topology.
            if let existingID = nodeIDByPoint[key], existingID != id {
                throw ElectricalSignoffError.insufficientTopology(
                    "multiple declared pin identities share net \(netID) at DBU (\(point.x), \(point.y)); pin aliases are unsupported"
                )
            }
            nodeIDByPoint[key] = id
        }
        if nodes[id] == nil {
            nodes[id] = ElectricalTopology.Node(id: id, netID: netID,
                xMicron: point.map { Double($0.x) / unitsPerMicron },
                yMicron: point.map { Double($0.y) / unitsPerMicron })
        }
    }

    mutating func resolve(netID: String, point: Point, fallbackID: String) throws -> String {
        if let id = nodeIDByPoint[Key(netID: netID, point: point)] {
            return id
        }
        try add(id: fallbackID, netID: netID, point: point)
        return fallbackID
    }
}
