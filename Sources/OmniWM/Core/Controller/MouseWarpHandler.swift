// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

struct ExternalDisplayBounds: Equatable, Sendable {
    let appKit: CGRect
    let windowServer: CGRect
}

@MainActor
final class MouseWarpHandler: NSObject {
    struct State {
        var cooldownTimer: Timer?
        var isWarping = false
        var lastMonitorId: Monitor.ID?
        var lastSampleAt: Date?
        var arrival: PointerArrival?
    }

    static let cooldownSeconds: TimeInterval = 0.05

    weak var controller: WMController?
    var state = State()
    private var externalDisplays: [ExternalDisplayBounds] = []
    private var hasClaimedDisplays = false
    var activeDisplayBounds: (CGDirectDisplayID) -> CGRect? = { displayId in
        guard CGDisplayIsActive(displayId) == 1 else { return nil }
        let bounds = CGDisplayBounds(displayId)
        guard !bounds.isNull,
              !bounds.isEmpty,
              bounds.origin.x.isFinite,
              bounds.origin.y.isFinite,
              bounds.width.isFinite,
              bounds.height.isFinite
        else { return nil }
        return bounds
    }

    var warpCursor: (CGPoint) -> CGError = { CGWarpMouseCursorPosition($0) }
    var postMouseMovedEvent: (CGPoint) -> Void = { point in
        if let moveEvent = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        ) {
            moveEvent.post(tap: .cghidEventTap)
        }
    }

    init(controller: WMController) {
        self.controller = controller
        super.init()
    }

    func setup() {
        if let source = CGEventSource(stateID: .combinedSessionState) {
            source.localEventsSuppressionInterval = 0.0
        }
    }

    func cleanup() {
        state.cooldownTimer?.invalidate()
        state.cooldownTimer = nil
        state.isWarping = false
        state.lastMonitorId = nil
        state.lastSampleAt = nil
        state.arrival = nil
    }

    func resetTransientState() {
        state.cooldownTimer?.invalidate()
        state.cooldownTimer = nil
        state.isWarping = false
        state.lastMonitorId = nil
        state.lastSampleAt = nil
        state.arrival = nil
    }

    func publishExternalDisplays(_ bounds: [ExternalDisplayBounds], claimed: Bool) {
        guard externalDisplays != bounds || hasClaimedDisplays != claimed else { return }
        externalDisplays = bounds
        hasClaimedDisplays = claimed
        resetTransientState()
        controller?.pointerEdgeBarrier.publishExternalDisplays(bounds, claimed: claimed)
    }

    func handleMouseWarpMoved(at location: CGPoint) {
        guard let controller else { return }
        guard !state.isWarping else { return }
        guard controller.isEnabled else { return }
        guard controller.warpsPointer else { return }

        let monitors = controller.workspaceManager.monitors
        guard monitors.count > 1 else { return }

        let margin = CGFloat(controller.settings.pointer.margin)

        if attemptContainment(location: location, monitors: monitors, margin: margin, aligningCrossings: true) { return
        }

        if let currentMonitor = monitors.first(where: { $0.frame.contains(location) }) {
            let previousMonitorId = state.lastMonitorId
            state.lastMonitorId = currentMonitor.id
            state.lastSampleAt = Date()
            if previousMonitorId != currentMonitor.id,
               let previousMonitor = previousMonitorId.flatMap(controller.workspaceManager.monitor(byId:))
            {
                state.arrival = PointerArrival(on: currentMonitor.id, from: previousMonitor.frame, at: location)
                alignNativeCrossing(from: previousMonitor, to: currentMonitor, location: location, margin: margin)
            } else {
                attemptWarp(from: currentMonitor, location: location, margin: margin)
            }
            return
        }

        if externalDisplays.contains(where: { $0.appKit.contains(location) }) {
            state.lastMonitorId = nil
            state.lastSampleAt = nil
            return
        }
        guard let lastMonitorId = state.lastMonitorId,
              let lastMonitor = controller.workspaceManager.monitor(byId: lastMonitorId)
        else { return }
        attemptWarp(from: lastMonitor, location: location, margin: margin)
    }

    func notePointerEdgeCrossing(to target: Monitor.ID) {
        guard let controller else { return }
        state.lastMonitorId = target
        state.lastSampleAt = Date()
        _ = controller.workspaceManager.setInteractionMonitor(target)
    }

    private func attemptWarp(from sourceMonitor: Monitor, location: CGPoint, margin: CGFloat) {
        let crossing = MouseWarpGeometry.crossing(location: location, frame: sourceMonitor.frame, margin: margin)
        guard !state.arrival.keeps(crossing, on: sourceMonitor.id, at: location), let controller, let crossing,
              let landing = controller.pointerEdgeTopology.landing(for: crossing, from: sourceMonitor)
        else { return }
        warp(from: sourceMonitor, to: landing.target, at: landing.point, direction: crossing.direction)
    }

    private func alignNativeCrossing(
        from source: Monitor,
        to current: Monitor,
        location: CGPoint,
        margin: CGFloat
    ) {
        guard let controller, controller.settings.pointer.crossingAlignmentUntracked != .proportional else { return }
        let topology = controller.pointerEdgeTopology
        let exit = PointerEdgeRecognizer.exitDirection(of: location, from: source.frame)
        guard !topology.isSplit(source.id, toward: exit),
              let direction = PointerEdgeRecognizer.routedDirection(
                  into: current.id,
                  from: source.id,
                  preferring: exit,
                  via: { topology.edges[.init(monitorId: source.id, direction: $0)]?.target?.id }
              )
        else { return }
        let destination = MouseWarpGeometry.destinationPoint(
            from: source, to: current,
            crossing: MouseWarpGeometry.crossing(toward: direction, location: location, frame: source.frame),
            alignment: topology.alignment, margin: margin
        )
        warp(from: source, to: current, at: destination, direction: direction)
    }

    private func warp(
        from sourceMonitor: Monitor,
        to target: Monitor,
        at destination: CGPoint,
        direction: Direction
    ) {
        guard let controller else { return }
        let warpPoint = ScreenCoordinateSpace.toWindowServer(point: destination)

        guard let targetBounds = activeDisplayBounds(target.displayId),
              targetBounds.contains(warpPoint)
        else {
            MouseTrace.record(
                "edge-warp suppressed (invalid-target-bounds) from=\(sourceMonitor.id) to=\(target.id) dir=\(direction) dest=\(TraceFormat.point(destination)) warp=\(TraceFormat.point(warpPoint))"
            )
            return
        }

        let error = warpCursor(warpPoint)
        guard error == .success else {
            MouseTrace.record(
                "edge-warp failed (cursor-warp raw=\(error.rawValue)) from=\(sourceMonitor.id) to=\(target.id) dir=\(direction) dest=\(TraceFormat.point(destination)) warp=\(TraceFormat.point(warpPoint))"
            )
            return
        }

        state.isWarping = true
        state.lastMonitorId = target.id
        _ = controller.workspaceManager.setInteractionMonitor(target.id)
        MouseTrace.record(
            "edge-warp from=\(sourceMonitor.id) to=\(target.id) dir=\(direction) dest=\(TraceFormat.point(destination)) warp=\(TraceFormat.point(warpPoint))"
        )
        postMouseMovedEvent(warpPoint)
        scheduleWarpCooldownReset()
    }

    private func attemptContainment(
        location: CGPoint,
        monitors: [Monitor],
        margin: CGFloat,
        aligningCrossings: Bool = false
    ) -> Bool {
        guard let controller else { return false }
        guard controller.settings.pointer.constrainToArrangement else { return false }
        guard controller.settings.monitors.routingMode == .custom else { return false }
        guard let sourceMonitorId = state.lastMonitorId,
              let source = controller.workspaceManager.monitor(byId: sourceMonitorId)
        else { return false }
        guard !source.frame.contains(location) else { return false }
        guard let destination = monitors.first(where: { $0.id != source.id && $0.frame.contains(location) }) else {
            return false
        }

        let now = Date()
        guard let lastSampleAt = state.lastSampleAt,
              now.timeIntervalSince(lastSampleAt) <= 1
        else {
            adoptContainmentDestination(destination, from: source, at: location, sampledAt: now)
            return true
        }

        switch MouseContainment(
            layout: MonitorRouting.layout(for: monitors, in: controller.settings.monitors.arrangements),
            monitors: monitors
        ).evaluate(
            location: location,
            source: source,
            destination: destination,
            margin: margin
        ) {
        case .allow:
            adoptContainmentDestination(destination, from: source, at: location, sampledAt: now)
            if aligningCrossings {
                alignNativeCrossing(from: source, to: destination, location: location, margin: margin)
            }
        case let .wall(clamped):
            applyContainmentWall(clamped, source: source, destination: destination, sampledAt: now)
        }
        return true
    }

    private func applyContainmentWall(
        _ clamped: CGPoint,
        source: Monitor,
        destination: Monitor,
        sampledAt: Date
    ) {
        state.lastSampleAt = sampledAt
        let warpPoint = ScreenCoordinateSpace.toWindowServer(point: clamped)

        guard let sourceBounds = activeDisplayBounds(source.displayId),
              sourceBounds.contains(warpPoint)
        else {
            MouseTrace.record(
                "containment-wall suppressed (invalid-source-bounds) from=\(source.id) blocked=\(destination.id) dest=\(TraceFormat.point(clamped)) warp=\(TraceFormat.point(warpPoint))"
            )
            return
        }

        let error = warpCursor(warpPoint)
        guard error == .success else {
            MouseTrace.record(
                "containment-wall failed (cursor-warp raw=\(error.rawValue)) from=\(source.id) blocked=\(destination.id) dest=\(TraceFormat.point(clamped)) warp=\(TraceFormat.point(warpPoint))"
            )
            return
        }

        state.isWarping = true
        MouseTrace.record(
            "containment-wall from=\(source.id) blocked=\(destination.id) dest=\(TraceFormat.point(clamped)) warp=\(TraceFormat.point(warpPoint))"
        )
        postMouseMovedEvent(warpPoint)
        scheduleWarpCooldownReset()
    }

    private func adoptContainmentDestination(
        _ destination: Monitor, from source: Monitor, at location: CGPoint, sampledAt: Date
    ) {
        state.lastMonitorId = destination.id
        state.lastSampleAt = sampledAt
        state.arrival = PointerArrival(on: destination.id, from: source.frame, at: location)
    }

    func noteProgrammaticCursorMove(to location: CGPoint) {
        guard let controller else { return }
        controller.pointerEdgeBarrier.noteProgrammaticMove(to: location)
        guard let monitor = controller.workspaceManager.monitors.first(where: { $0.frame.contains(location) }) else {
            return
        }
        state.lastMonitorId = monitor.id
        state.lastSampleAt = Date()
        state.isWarping = true
        scheduleWarpCooldownReset()
    }

    private func scheduleWarpCooldownReset() {
        state.cooldownTimer?.invalidate()
        state.cooldownTimer = Timer(
            fireAt: Date(timeIntervalSinceNow: MouseWarpHandler.cooldownSeconds),
            interval: 0,
            target: self,
            selector: #selector(handleWarpCooldownTimer(_:)),
            userInfo: nil,
            repeats: false
        )

        if let cooldownTimer = state.cooldownTimer {
            RunLoop.main.add(cooldownTimer, forMode: .common)
        }
    }

    @objc private func handleWarpCooldownTimer(_ timer: Timer) {
        timer.invalidate()
        guard state.cooldownTimer === timer else { return }
        handleCooldownExpiry()
    }

    func handleCooldownExpiry() {
        state.cooldownTimer?.invalidate()
        state.cooldownTimer = nil
        state.isWarping = false
        guard let controller else { return }
        guard controller.isEnabled else { return }
        guard controller.warpsPointer else { return }
        let monitors = controller.workspaceManager.monitors
        guard monitors.count > 1 else { return }
        let margin = CGFloat(controller.settings.pointer.margin)
        _ = attemptContainment(
            location: controller.currentMouseLocation(),
            monitors: monitors,
            margin: margin
        )
    }
}
