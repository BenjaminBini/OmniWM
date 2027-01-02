// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
final class NiriColumnCrossesDisplaysTests: XCTestCase {
    @MainActor
    private struct Fixture {
        let controller: WMController
        let here: WorkspaceDescriptor.ID
        let there: WorkspaceDescriptor.ID
        let displays: [Monitor]
        private(set) var tokens: [WindowToken] = []

        var engine: NiriLayoutEngine {
            controller.niriEngine!
        }

        init(thereStands direction: Direction, columnsThere: Int = 2) throws {
            controller = WindowAdmissionTestSupport.controller(prefix: "NiriColumnCrossesDisplays")
            controller.motionPolicy.animationsEnabled = false
            controller.settings.focus.moveCrossesMonitorAtEdge = true
            let frame = CGRect(x: 0, y: 0, width: 1600, height: 900)
            let other = switch direction {
            case .left: frame.offsetBy(dx: -frame.width, dy: 0)
            case .right: frame.offsetBy(dx: frame.width, dy: 0)
            case .up: frame.offsetBy(dx: 0, dy: frame.height)
            case .down: frame.offsetBy(dx: 0, dy: -frame.height)
            }
            displays = zip([(CGDirectDisplayID(1), "Here"), (2, "There")], [frame, other]).map { display, frame in
                Monitor(
                    id: .init(displayId: display.0), displayId: display.0, frame: frame, visibleFrame: frame,
                    hasNotch: false, name: display.1, isMain: display.0 == 1
                )
            }
            let manager = controller.workspaceManager
            manager.applyMonitorConfigurationChange(displays)
            here = try XCTUnwrap(manager.activeWorkspaceOrFirst(on: displays[0].id)?.id)
            there = try XCTUnwrap(manager.activeWorkspaceOrFirst(on: displays[1].id)?.id)
            controller.niriLayoutHandler.enableNiriLayout()
            for index in 0 ..< 3 + columnsThere {
                let workspace = index < 3 ? here : there
                let token = WindowToken(pid: pid_t(616_000 + index), windowId: 616_100 + index)
                _ = manager.addWindow(
                    AXWindowRef(element: AXUIElementCreateApplication(token.pid), windowId: token.windowId),
                    pid: token.pid, windowId: token.windowId, to: workspace
                )
                manager.withEngineMutationScope(in: workspace) {
                    let node = engine.addWindow(
                        token: token, to: workspace, afterSelection: nil, focusedToken: index == 3 ? nil : tokens.last
                    )
                    if index == 2, let first = engine.findNode(for: tokens[1], in: workspace),
                       let column = engine.column(of: first), let own = engine.column(of: node)
                    {
                        column.appendChild(node)
                        own.remove()
                        column.displayMode = .tabbed
                    }
                }
                tokens.append(token)
            }
            select(2)
        }

        func select(_ index: Int) {
            let manager = controller.workspaceManager
            let workspace = manager.workspace(for: tokens[index])!
            let node = engine.findNode(for: tokens[index], in: workspace)!
            manager.withEngineMutationScope(in: workspace) { engine.activateWindow(node.id, in: workspace) }
            _ = manager.commitWorkspaceSelection(
                nodeId: node.id, focusedToken: tokens[index], in: workspace,
                onMonitor: manager.monitorId(for: workspace)
            )
            _ = manager.confirmManagedFocus(
                tokens[index], in: workspace, onMonitor: manager.monitorId(for: workspace),
                activateWorkspaceOnMonitor: true
            )
        }

        func swapPlaces(_ direction: Direction) {
            controller.commandHandler.performCommand(.moveColumn(direction))
        }

        func columns(in workspace: WorkspaceDescriptor.ID) -> [[Int]] {
            engine.columns(in: workspace).map { $0.windowNodes.map { tokens.firstIndex(of: $0.token)! } }
        }
    }

    func testAWholeColumnEntersTheNextDisplayOnTheSideItComesFrom() throws {
        for (direction, entered) in [(Direction.right, [[1, 2], [3], [4]]), (.left, [[3], [4], [1, 2]])] {
            let fixture = try Fixture(thereStands: direction)
            if direction == .left { fixture.swapPlaces(.left) }
            XCTAssertEqual(fixture.columns(in: fixture.there), [[3], [4]], "inside the display it swaps first")

            fixture.swapPlaces(direction)

            XCTAssertEqual(fixture.columns(in: fixture.here), [[0]])
            XCTAssertEqual(fixture.columns(in: fixture.there), entered)
            let manager = fixture.controller.workspaceManager
            let moved = try XCTUnwrap(fixture.engine.findNode(for: fixture.tokens[2], in: fixture.there))
            let column = try XCTUnwrap(fixture.engine.column(of: moved))
            XCTAssertEqual(column.displayMode, .tabbed)
            XCTAssertTrue(column.activeWindow === moved)
            XCTAssertEqual(manager.niriViewportState(for: fixture.there).selectedNodeId, moved.id)
            XCTAssertEqual(
                manager.niriViewportState(for: fixture.there).activeColumnIndex, entered.firstIndex(of: [1, 2])
            )
            XCTAssertEqual(manager.lastFocusedToken(in: fixture.there), fixture.tokens[2])
            XCTAssertEqual(manager.interactionMonitorId, fixture.displays[1].id)
        }
    }

    func testAColumnReachesUpAndDownToTheNextDisplayAsASingleWindowDoes() throws {
        for direction in [Direction.up, .down] {
            let fixture = try Fixture(thereStands: direction, columnsThere: 0)
            fixture.swapPlaces(direction)
            XCTAssertEqual(fixture.columns(in: fixture.here), [[0]])
            XCTAssertEqual(fixture.columns(in: fixture.there), [[1, 2]])
        }
    }

    func testAColumnStaysWithTheOptionOffWithoutANeighborAndNextToSplits() throws {
        let fixture = try Fixture(thereStands: .right)
        let before = [fixture.columns(in: fixture.here), fixture.columns(in: fixture.there)]
        fixture.swapPlaces(.up)
        fixture.controller.settings.focus.moveCrossesMonitorAtEdge = false
        fixture.swapPlaces(.right)
        XCTAssertEqual([fixture.columns(in: fixture.here), fixture.columns(in: fixture.there)], before)

        fixture.controller.settings.focus.moveCrossesMonitorAtEdge = true
        let there = try XCTUnwrap(fixture.controller.workspaceManager.descriptor(for: fixture.there)?.name)
        XCTAssertEqual(
            fixture.controller.commandHandler.setWorkspaceLayout(.dwindle, forWorkspaceNamed: there), .executed
        )
        fixture.swapPlaces(.right)
        XCTAssertEqual(fixture.columns(in: fixture.here), before[0])
    }

    func testUndoBringsAWholeColumnBackFromTheOtherDisplay() throws {
        let fixture = try Fixture(thereStands: .right)
        let before = fixture.columns(in: fixture.here)
        fixture.swapPlaces(.right)
        XCTAssertEqual(fixture.columns(in: fixture.here), [[0]])

        fixture.controller.commandHandler.performCommand(.sizing(.undo))

        XCTAssertEqual(fixture.columns(in: fixture.here), before)
        XCTAssertEqual(fixture.columns(in: fixture.there), [[3], [4]])
    }

    func testUndoAndRedoKeepTheChosenTab() throws {
        for chosen in [1, 2] {
            let fixture = try Fixture(thereStands: .right)
            fixture.select(chosen)
            fixture.swapPlaces(.right)
            let steps: [(NiriLayoutHistoryDirection, WorkspaceDescriptor.ID)] = [
                (.undo, fixture.here), (.redo, fixture.there), (.undo, fixture.here)
            ]
            for (step, workspace) in steps {
                XCTAssertTrue(fixture.controller.niriLayoutHandler.stepLayoutHistory(step, in: fixture.there))
                let window = try XCTUnwrap(fixture.engine.findNode(for: fixture.tokens[chosen], in: workspace))
                XCTAssertEqual(fixture.columns(in: workspace).filter { $0.contains(chosen) }, [[1, 2]])
                XCTAssertTrue(fixture.engine.column(of: window)?.activeWindow === window, "\(step) \(chosen)")
                XCTAssertEqual(
                    fixture.controller.workspaceManager.niriViewportState(for: workspace).selectedNodeId, window.id
                )
            }
        }
    }

    func testUndoBringsAMinimizedTabBackToo() throws {
        let fixture = try Fixture(thereStands: .right)
        let manager = fixture.controller.workspaceManager
        let before = fixture.columns(in: fixture.here)
        manager.setWindowMinimized(true, token: fixture.tokens[1])
        fixture.select(2)
        fixture.swapPlaces(.right)
        XCTAssertEqual(fixture.columns(in: fixture.there), [[1, 2], [3], [4]])

        fixture.controller.commandHandler.performCommand(.sizing(.undo))

        XCTAssertEqual(fixture.columns(in: fixture.here), before)
        XCTAssertEqual(fixture.columns(in: fixture.there), [[3], [4]])
        XCTAssertTrue(manager.isWindowSuppressedByMacOS(fixture.tokens[1]))
    }

    func testUndoNeverChoosesAMinimizedTab() throws {
        let fixture = try Fixture(thereStands: .right)
        let manager = fixture.controller.workspaceManager
        manager.setWindowMinimized(true, token: fixture.tokens[2])
        fixture.select(1)
        fixture.swapPlaces(.right)
        fixture.select(3)

        XCTAssertTrue(fixture.controller.niriLayoutHandler.stepLayoutHistory(.undo, in: fixture.there))

        XCTAssertEqual(fixture.columns(in: fixture.here), [[0], [1, 2]])
        let chosen = try XCTUnwrap(fixture.engine.findNode(for: fixture.tokens[1], in: fixture.here))
        XCTAssertEqual(manager.niriViewportState(for: fixture.here).selectedNodeId, chosen.id)
        XCTAssertNotEqual(manager.pendingFocusedToken, fixture.tokens[2])
        XCTAssertTrue(manager.isWindowSuppressedByMacOS(fixture.tokens[2]))
    }

    func testUndoChoosesTheTabYouCanSeeWhenTheChosenOneWasMinimizedSince() throws {
        for undoneAtHome in [true, false] {
            let fixture = try Fixture(thereStands: .right)
            let manager = fixture.controller.workspaceManager
            fixture.swapPlaces(.right)
            manager.setWindowMinimized(true, token: fixture.tokens[2])
            fixture.select(undoneAtHome ? 0 : 3)

            XCTAssertTrue(fixture.controller.niriLayoutHandler.stepLayoutHistory(
                .undo, in: undoneAtHome ? fixture.here : fixture.there
            ))

            XCTAssertEqual(fixture.columns(in: fixture.here), [[0], [1, 2]])
            let chosen = try XCTUnwrap(fixture.engine.findNode(for: fixture.tokens[1], in: fixture.here))
            XCTAssertEqual(
                manager.niriViewportState(for: fixture.here).selectedNodeId, chosen.id, "at home \(undoneAtHome)"
            )
        }
    }

    func testUndoAtHomeKeepsTheSelectionWhenTheReturningWindowIsMinimized() throws {
        let fixture = try Fixture(thereStands: .left)
        let manager = fixture.controller.workspaceManager
        fixture.select(0)
        fixture.swapPlaces(.left)
        XCTAssertEqual(fixture.columns(in: fixture.there), [[3], [4], [0]])
        manager.setWindowMinimized(true, token: fixture.tokens[0])
        fixture.select(1)

        XCTAssertTrue(fixture.controller.niriLayoutHandler.stepLayoutHistory(.undo, in: fixture.here))

        XCTAssertEqual(fixture.columns(in: fixture.here), [[0], [1, 2]])
        let chosen = try XCTUnwrap(fixture.engine.findNode(for: fixture.tokens[1], in: fixture.here))
        XCTAssertEqual(manager.niriViewportState(for: fixture.here).selectedNodeId, chosen.id)
        XCTAssertTrue(manager.isWindowSuppressedByMacOS(fixture.tokens[0]))
    }

    func testTheColumnThatReachedTheEdgeIsTheOneThatCrosses() throws {
        let fixture = try Fixture(thereStands: .right, columnsThere: 1)
        let manager = fixture.controller.workspaceManager
        fixture.select(3)
        fixture.select(0)
        _ = manager.setInteractionMonitor(fixture.displays[1].id)

        fixture.swapPlaces(.right)
        XCTAssertEqual(fixture.columns(in: fixture.here), [[0], [1, 2]])
        XCTAssertEqual(fixture.columns(in: fixture.there), [[3]])

        fixture.swapPlaces(.left)
        XCTAssertEqual(fixture.columns(in: fixture.here), [[0], [1, 2], [3]])
        XCTAssertEqual(fixture.columns(in: fixture.there), [])
    }

    func testAColumnWaitsUntilADroppedWindowHasSettled() throws {
        for dropped in [0, 3] {
            let fixture = try Fixture(thereStands: .right)
            let manager = fixture.controller.workspaceManager
            let workspace = try XCTUnwrap(manager.workspace(for: fixture.tokens[dropped]))
            let window = try XCTUnwrap(fixture.engine.findNode(for: fixture.tokens[dropped], in: workspace))
            let column = try XCTUnwrap(fixture.engine.column(of: window))
            let before = [fixture.columns(in: fixture.here), fixture.columns(in: fixture.there)]
            fixture.engine.liveStackDrop = .init(
                workspaceId: workspace, windowId: window.id, homeColumnId: column.id, dropSpaceId: nil,
                targetColumnId: column.id
            )

            fixture.swapPlaces(.right)
            XCTAssertEqual([fixture.columns(in: fixture.here), fixture.columns(in: fixture.there)], before)

            fixture.engine.liveStackDrop = nil
            fixture.swapPlaces(.right)
            XCTAssertEqual(fixture.columns(in: fixture.there), [[1, 2], [3], [4]])
        }
    }

    func testAColumnWaitsWhileAWindowIsDragged() throws {
        for dragged in [0, 3] {
            let fixture = try Fixture(thereStands: .right)
            let manager = fixture.controller.workspaceManager
            let workspace = try XCTUnwrap(manager.workspace(for: fixture.tokens[dragged]))
            let window = try XCTUnwrap(fixture.engine.findNode(for: fixture.tokens[dragged], in: workspace))
            let context = NiriInteractionContext(
                workspaceId: workspace, motion: .disabled, workingFrame: fixture.displays[0].frame, gaps: 0,
                orientation: .horizontal
            )
            manager.withEngineMutationScope(in: workspace) {
                manager.withNiriViewportState(for: workspace) { state in
                    XCTAssertTrue(fixture.engine.liveColumnMoveBegin(
                        windowId: window.id, windowToken: window.token, context: context, state: &state
                    ))
                }
            }
            fixture.select(2)
            let before = [fixture.columns(in: fixture.here), fixture.columns(in: fixture.there)]

            fixture.swapPlaces(.right)

            XCTAssertEqual([fixture.columns(in: fixture.here), fixture.columns(in: fixture.there)], before)
        }
    }

    func testTheOtherDisplayStaysOnItsColumnWhenOneEntersBeforeIt() throws {
        for (placement, active) in [(NiriColumnPlacement.position(0), 2), (.append, 1)] {
            let engine = NiriLayoutEngine()
            let here = WorkspaceDescriptor.ID(), there = WorkspaceDescriptor.ID()
            let windows = [here, there, there].enumerated().map { index, workspace in
                engine.addWindow(
                    token: WindowToken(pid: pid_t(index + 1), windowId: index + 1), to: workspace,
                    afterSelection: nil, focusedToken: nil
                )
            }
            let stays = engine.columns(in: there)[1]
            var source = ViewportState()
            var target = ViewportState()
            target.activeColumnIndex = 1

            XCTAssertNotNil(try engine.moveColumnToWorkspace(
                XCTUnwrap(engine.column(of: windows[0])), from: here,
                to: NiriWorkspaceDestination(workspaceId: there, orientation: .horizontal),
                placement: placement, sourceState: &source, targetState: &target
            ))

            XCTAssertEqual(target.activeColumnIndex, active)
            XCTAssertTrue(engine.columns(in: there)[active] === stays)
        }
    }

    func testASwapStillRunningEndsWhenTheColumnCrosses() throws {
        let fixture = try Fixture(thereStands: .right)
        fixture.controller.motionPolicy.animationsEnabled = true
        fixture.select(0)
        fixture.swapPlaces(.right)
        let window = try XCTUnwrap(fixture.engine.findNode(for: fixture.tokens[0], in: fixture.here))
        let column = try XCTUnwrap(fixture.engine.column(of: window))
        XCTAssertTrue(column.hasMoveAnimationRunning)

        fixture.swapPlaces(.right)

        XCTAssertEqual(fixture.columns(in: fixture.there), [[0], [3], [4]])
        XCTAssertFalse(column.hasMoveAnimationRunning)
    }

    func testOverviewMovesAWholeColumnAcrossTooUnlessTheOptionIsOff() throws {
        for isOn in [true, false] {
            let fixture = try Fixture(thereStands: .right)
            fixture.controller.settings.focus.moveCrossesMonitorAtEdge = isOn
            var environment = OverviewEnvironment()
            environment.windowTitle = { _ in "Column" }
            environment.windowFrame = { _ in fixture.displays[0].frame }
            let selected = try XCTUnwrap(fixture.controller.workspaceManager.handle(for: fixture.tokens[2]))
            let outcome = OverviewStructuralActions(
                wmController: fixture.controller,
                windowFacts: OverviewWindowFacts(wmController: fixture.controller, environment: environment)
            ).performStructuralHotkey(.moveColumn(.right), selectedHandle: selected)
            if case .changed = outcome { XCTAssertTrue(isOn) } else { XCTAssertFalse(isOn) }
            XCTAssertEqual(fixture.columns(in: fixture.there), isOn ? [[1, 2], [3], [4]] : [[3], [4]])
        }
    }
}
