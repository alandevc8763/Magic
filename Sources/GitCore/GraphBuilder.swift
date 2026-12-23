/// One line fragment inside a single row of the commit graph.
public struct GraphEdge: Sendable, Equatable {
    public enum Kind: UInt8, Sendable {
        /// Top of the row to the bottom, not touching the node.
        case through
        /// Top of the row to the node.
        case incoming
        /// The node to the bottom of the row.
        case outgoing
    }
    public let lane: Int32
    public let color: Int32
    public let kind: Kind
}

public struct GraphRow: Sendable, Equatable {
    public let lane: Int
    public let color: Int
    public let edges: [GraphEdge]
    public let laneCount: Int
}

/// Assigns lanes one commit at a time, so rows can be displayed while git is still writing the log.
///
/// A lane never moves while it is in use. This keeps rows final once emitted: later commits cannot
/// invalidate them, and no part of the graph has to be sorted or rebuilt.
public struct GraphBuilder: Sendable {
    private struct Lane { var target: ObjectID; var color: Int }
    private var lanes: [Lane?] = []
    private var seen: Set<ObjectID> = []
    private var nextColor = 0

    public init() {}

    public mutating func add(id: ObjectID, parents: [ObjectID]) -> GraphRow {
        seen.insert(id)
        var edges: [GraphEdge] = []
        edges.reserveCapacity(lanes.count + parents.count)
        var own: Int?
        var ownColor = 0
        var width = lanes.count

        for i in lanes.indices {
            guard let lane = lanes[i] else { continue }
            if lane.target == id {
                if own == nil { own = i; ownColor = lane.color }
                edges.append(GraphEdge(lane: Int32(i), color: Int32(lane.color), kind: .incoming))
                lanes[i] = nil
            } else {
                edges.append(GraphEdge(lane: Int32(i), color: Int32(lane.color), kind: .through))
            }
        }

        let nodeLane: Int
        if let own {
            nodeLane = own
        } else {
            nodeLane = lanes.firstIndex { $0 == nil } ?? lanes.count
            ownColor = takeColor()
        }

        for (index, parent) in parents.enumerated() {
            // With commit dates out of order git can list a parent before its child. That lane would never end.
            if seen.contains(parent) { continue }
            if let existing = lanes.firstIndex(where: { $0?.target == parent }) {
                edges.append(GraphEdge(lane: Int32(existing), color: Int32(lanes[existing]!.color), kind: .outgoing))
                continue
            }
            let color = index == 0 ? ownColor : takeColor()
            let slot = lanes.indices.contains(nodeLane) && lanes[nodeLane] == nil || nodeLane == lanes.count
                ? nodeLane
                : lanes.firstIndex { $0 == nil } ?? lanes.count
            if slot == lanes.count { lanes.append(nil) }
            lanes[slot] = Lane(target: parent, color: color)
            edges.append(GraphEdge(lane: Int32(slot), color: Int32(color), kind: .outgoing))
        }

        while let last = lanes.last, last == nil { lanes.removeLast() }
        width = max(width, lanes.count, nodeLane + 1)
        return GraphRow(lane: nodeLane, color: ownColor, edges: edges, laneCount: width)
    }

    private mutating func takeColor() -> Int {
        defer { nextColor += 1 }
        return nextColor
    }
}
