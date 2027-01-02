// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

struct PointerEdgeTopology: Sendable {
    struct EdgeKey: Hashable, Sendable {
        let monitorId: Monitor.ID
        let direction: Direction
    }

    struct Edge: Sendable {
        let target: Monitor?
        let finSpan: CGRect?
    }

    struct Route: Sendable {
        let target: Monitor
        private let leaving: ClosedRange<CGFloat>
        private let entering: ClosedRange<CGFloat>

        init(_ part: MonitorRouting.FacingPart, from source: Monitor, direction: Direction) {
            target = part.monitor
            leaving = Self.ratios(of: part.span, along: source.deskFrame, direction)
            entering = Self.ratios(of: part.span, along: target.deskFrame, direction)
        }

        func distance(to ratio: CGFloat) -> CGFloat {
            max(leaving.lowerBound - ratio, ratio - leaving.upperBound, 0)
        }

        func landing(_ crossing: MouseWarpGeometry.Crossing, margin: CGFloat) -> CGPoint {
            let way = (crossing.ratio - leaving.lowerBound) / (leaving.upperBound - leaving.lowerBound)
            return MouseWarpGeometry.destinationPoint(
                on: target.frame, entryEdge: crossing.entryEdge,
                ratio: entering.lowerBound + min(max(way, 0), 1) * (entering.upperBound - entering.lowerBound),
                margin: margin
            )
        }

        private static func ratios(
            of span: ClosedRange<CGFloat>, along frame: CGRect, _ direction: Direction
        ) -> ClosedRange<CGFloat> {
            switch direction {
            case .left,
                 .right:
                (frame.maxY - span.upperBound) / frame.height ... (frame.maxY - span.lowerBound) / frame.height
            case .up,
                 .down:
                (span.lowerBound - frame.minX) / frame.width ... (span.upperBound - frame.minX) / frame.width
            }
        }
    }

    static let pushDistance: CGFloat = 96
    static let warpCooldownNs: UInt64 = 50_000_000
    static let containmentFreshnessNs: UInt64 = 1_000_000_000

    var isEnabled = false
    var warpsPointer = true
    var margin: CGFloat = 1
    var alignment = MouseWarpAlignment.proportional
    var flipY: CGFloat = 0
    var followsDesk = false
    var monitors: [Monitor] = []
    var edges: [EdgeKey: Edge] = [:]
    var splits: [EdgeKey: [Route]] = [:]
    var containment: MouseContainment?

    func monitor(_ id: Monitor.ID) -> Monitor? {
        monitors.first { $0.id == id }
    }

    func monitor(containing point: CGPoint) -> Monitor? {
        monitors.first { $0.frame.contains(point) }
    }

    func isSplit(_ source: Monitor.ID, toward direction: Direction?) -> Bool {
        guard !splits.isEmpty, let direction else { return false }
        return splits[.init(monitorId: source, direction: direction)] != nil
    }

    func route(for crossing: MouseWarpGeometry.Crossing, from source: Monitor.ID) -> Route? {
        guard !splits.isEmpty else { return nil }
        return splits[.init(monitorId: source, direction: crossing.direction)]?
            .min { $0.distance(to: crossing.ratio) < $1.distance(to: crossing.ratio) }
    }

    func landing(
        for crossing: MouseWarpGeometry.Crossing, from source: Monitor
    ) -> (target: Monitor, point: CGPoint)? {
        if let route = route(for: crossing, from: source.id) {
            return (route.target, route.landing(crossing, margin: margin))
        }
        guard let target = edges[.init(monitorId: source.id, direction: crossing.direction)]?.target
        else { return nil }
        return (target, MouseWarpGeometry.destinationPoint(
            from: source, to: target, crossing: crossing, alignment: alignment, margin: margin
        ))
    }
}

struct PointerArrival: Sendable {
    private let edge: PointerEdgeTopology.EdgeKey
    private var outward: CGFloat

    init?(on monitor: Monitor.ID, from source: CGRect, at location: CGPoint) {
        guard let exit = PointerEdgeRecognizer.exitDirection(of: location, from: source) else { return nil }
        edge = .init(monitorId: monitor, direction: exit.opposite)
        outward = PointerEdgeRecognizer.outward(location, edge.direction)
    }

    fileprivate func isBehind(_ zone: MouseWarpGeometry.Crossing?, on monitor: Monitor.ID) -> Bool {
        edge.monitorId == monitor && edge.direction == zone?.direction
    }

    fileprivate mutating func turnsBack(at location: CGPoint) -> Bool {
        let previous = outward
        outward = PointerEdgeRecognizer.outward(location, edge.direction)
        return outward > previous
    }
}

extension PointerArrival? {
    mutating func keeps(_ zone: MouseWarpGeometry.Crossing?, on monitor: Monitor.ID, at location: CGPoint) -> Bool {
        guard var arrival = self, arrival.isBehind(zone, on: monitor), !arrival.turnsBack(at: location) else {
            self = nil
            return false
        }
        self = arrival
        return true
    }
}
