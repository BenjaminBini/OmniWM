// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM

struct LaptopBelowTwoDisplays {
    let left: Monitor
    let right: Monitor
    let laptop: Monitor

    var displays: [Monitor] {
        [left, right, laptop]
    }

    init(external: CGSize = CGSize(width: 2560, height: 1440), arranged: Bool = false) {
        let laptopSize = CGSize(width: 1512, height: 982)
        func display(_ id: CGDirectDisplayID, _ name: String, _ desk: CGRect) -> Monitor {
            let step = CGFloat(id - 1)
            let frame = arranged
                ? CGRect(origin: CGPoint(x: step * external.width, y: step * external.height), size: desk.size) : desk
            return Monitor(
                id: .init(displayId: id), displayId: id, frame: frame, deskFrame: desk, visibleFrame: frame,
                hasNotch: false, name: name
            )
        }
        left = display(1, "Left", CGRect(origin: .zero, size: external))
        right = display(2, "Right", CGRect(origin: CGPoint(x: external.width, y: 0), size: external))
        laptop = display(3, "Laptop", CGRect(
            origin: CGPoint(x: external.width - laptopSize.width / 2, y: -laptopSize.height), size: laptopSize
        ))
    }

    @MainActor
    func pointerTopology(alignment: MouseWarpAlignment = .proportional) -> PointerEdgeTopology {
        .leading(between: displays, alignment: alignment)
    }
}

extension PointerEdgeTopology {
    @MainActor
    static func leading(
        between displays: [Monitor], alignment: MouseWarpAlignment = .proportional,
        configure: (SettingsStore) -> Void = { _ in }
    ) -> PointerEdgeTopology {
        let controller = WindowAdmissionTestSupport.controller(prefix: "PointerEdgeTopology")
        controller.settings.pointer.enabled = true
        controller.settings.pointer.crossingAlignment = alignment
        configure(controller.settings)
        controller.workspaceManager.applyMonitorConfigurationChange(displays)
        return controller.pointerEdgeTopology
    }
}
