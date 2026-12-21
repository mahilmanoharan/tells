import AppKit
import SwiftUI
import Testing
import TellsCore
@testable import CompanionUI

private func nearlyEqual(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.001 }

@MainActor
struct RadialMenuLayoutTests {
    private let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    private let middle = CGPoint(x: 800, y: 500)

    @Test func sevenItemsOnA76PointCircleClockwiseFromTwelve() {
        let offsets = RadialMenuLayout.offsets(count: 7, companionCenter: middle, bounds: screen)
        #expect(offsets.count == 7)
        #expect(offsets.allSatisfy { nearlyEqual(hypot($0.x, $0.y), 76) })
        #expect(nearlyEqual(offsets[0].x, 0) && nearlyEqual(offsets[0].y, 76))   // 12 o'clock
        #expect(offsets[1].x > 0 && offsets[6].x < 0)                              // clockwise
        let step = 2 * Double.pi / 7
        for index in 1..<7 {
            let a = atan2(Double(offsets[index - 1].y), Double(offsets[index - 1].x))
            let b = atan2(Double(offsets[index].y), Double(offsets[index].x))
            var delta = a - b                                                       // clockwise is a falling angle
            if delta < 0 { delta += 2 * .pi }
            #expect(abs(delta - step) < 0.001)
        }
    }

    @Test func itemsAndGlyphsFollowTheDesignTable() {
        #expect(RadialMenuLayout.itemDiameter == 28 && RadialMenuLayout.radius == 76)
        let all = PlaceholderExperienceTable.rows
        #expect(all.map(\.name) == ["You vs. your Mac", "Typing rhythm sound", "Typing pace test", "What-if sliders",
                                    "Haptic week", "Experiment", "In-the-moment nudge"])
        #expect(all.map(\.glyph) == ["questionmark.circle", "waveform", "keyboard", "slider.horizontal.3",
                                     "hand.point.up.left", "flask", "bell"])
        #expect(all.map(\.order) == Array(1...7))
    }

    @Test func atTheLeftEdgeTheItemsUseA180DegreeArcToTheScreenCenter() {
        let edge = CGPoint(x: 30, y: 500)
        let offsets = RadialMenuLayout.offsets(count: 7, companionCenter: edge, bounds: screen)
        #expect(offsets.allSatisfy { nearlyEqual(hypot($0.x, $0.y), 76) })
        #expect(offsets.allSatisfy { edge.x + $0.x - 14 >= screen.minX - 0.001 })   // all on screen
        #expect(offsets.allSatisfy { $0.x >= -0.001 })                               // the arc points right
        #expect(nearlyEqual(offsets[0].x, 0) && nearlyEqual(offsets[0].y, 76))      // arc starts at 12
        #expect(nearlyEqual(offsets[6].x, 0) && nearlyEqual(offsets[6].y, -76))      // and ends at 6
        #expect(nearlyEqual(offsets[3].x, 76) && nearlyEqual(offsets[3].y, 0))
    }

    @Test func atTheBottomEdgeTheArcPointsUp() {
        let edge = CGPoint(x: 800, y: 30)
        let offsets = RadialMenuLayout.offsets(count: 7, companionCenter: edge, bounds: screen)
        #expect(offsets.allSatisfy { $0.y >= -0.001 })
        #expect(nearlyEqual(offsets[0].x, -76) && nearlyEqual(offsets[6].x, 76))
    }

    @Test func edgeMenusKeepEveryIconAndExpandedLabelSeparate() {
        let bounds = CGRect(x: -1440, y: 25, width: 1440, height: 875)
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let widths = PlaceholderExperienceTable.rows.map { row in
            ceil((row.name as NSString).size(withAttributes: [.font: font]).width) + 16
        }
        for size in CompanionSize.allCases {
            let half = size.side / 2
            for dx in [CGFloat(0), 8, 24, 96, 320, 500, bounds.width / 2 - half] {
                for dy in [CGFloat(0), 8, 32] {
                    for right in [false, true] {
                        for top in [false, true] {
                            let center = CGPoint(x: right ? bounds.maxX - half - dx : bounds.minX + half + dx,
                                                 y: top ? bounds.maxY - half - dy : bounds.minY + half + dy)
                            let opensLeft = center.x > bounds.midX
                            let layout = RadialMenuLayout.bubbleLayout(count: 7, companionCenter: center,
                                                                       bounds: bounds, radius: max(92, half + 44))
                            let panel = CGRect(origin: .zero, size: RadialMenuLayout.panelSize)
                                .offsetBy(dx: center.x - 300, dy: center.y - 280)
                            let sprout = CGRect(x: center.x - half, y: center.y - half, width: size.side, height: size.side)
                            var previous = [CGRect]()
                            for (index, offset) in layout.offsets.enumerated() {
                                let x = center.x + offset.x
                                let y = center.y + offset.y
                                let reach = (23 + widths[index]) * 1.07
                                let item = CGRect(x: opensLeft ? x - reach : x - 19, y: y - 19,
                                                  width: reach + 19, height: 38)
                                guard layout.labelSides[index] == (opensLeft ? .left : .right),
                                      bounds.contains(item), panel.contains(item), !sprout.intersects(item),
                                      previous.allSatisfy({ !$0.intersects(item) }) else {
                                    Issue.record("Menu item \(index) does not fit at \(center) for \(size). Frame \(item)")
                                    return
                                }
                                previous.append(item)
                            }
                            #expect(previous.count == 7)
                        }
                    }
                }
            }
        }
    }

    @Test func bubbleLayoutKeepsTheCircleAwayFromEdges() {
        let layout = RadialMenuLayout.bubbleLayout(count: 7, companionCenter: middle, bounds: screen, radius: 92)
        #expect(layout.offsets.allSatisfy { nearlyEqual(hypot($0.x, $0.y), 92) })
        #expect(layout.labelSides == [.top, .right, .right, .right, .left, .left, .left])
    }

    @Test func noBoundsKeepsTheFullCircle() {
        let offsets = RadialMenuLayout.offsets(count: 7, companionCenter: .zero, bounds: nil)
        #expect(offsets.contains { $0.y < 0 })
    }
}

/// The table, read from the placeholders.
@MainActor
private enum PlaceholderExperienceTable {
    struct Row { let name: String; let glyph: String; let order: Int }
    static var rows: [Row] { PlaceholderExperience.all().map { Row(name: $0.displayName, glyph: $0.glyph, order: $0.menuOrder) } }
}

@MainActor
struct RadialMenuModelTests {
    private func makeModel() -> RadialMenuModel {
        let items = PlaceholderExperience.all().map { RadialMenuItem(id: $0.id, name: $0.displayName, glyph: $0.glyph) }
        return RadialMenuModel(items: items, offsets: RadialMenuLayout.offsets(count: 7, companionCenter: .zero, bounds: nil))
    }

    @Test func itemOneHasTheFocusAtFirst() {
        #expect(makeModel().focusIndex == 0)
    }

    @Test func arrowKeysAndTabMoveTheFocus() {
        let model = makeModel()
        #expect(RadialMenuKey(keyCode: 124, shift: false) == .next)
        #expect(RadialMenuKey(keyCode: 123, shift: false) == .previous)
        #expect(RadialMenuKey(keyCode: 48, shift: false) == .next)
        #expect(RadialMenuKey(keyCode: 48, shift: true) == .previous)
        model.handle(.next)
        model.handle(.next)
        #expect(model.focusIndex == 2)
        model.handle(.previous)
        #expect(model.focusIndex == 1)
        model.handle(.previous)
        model.handle(.previous)
        #expect(model.focusIndex == 6)    // wraps counterclockwise
        model.handle(.next)
        #expect(model.focusIndex == 0)    // wraps clockwise
    }

    @Test func returnAndSpaceChooseTheFocusedItem() {
        let model = makeModel()
        var chosen: [String] = []
        model.onChoose = { chosen.append($0) }
        model.handle(.next)
        #expect(RadialMenuKey(keyCode: 36, shift: false) == .choose)
        #expect(RadialMenuKey(keyCode: 49, shift: false) == .choose)
        model.handle(.choose)
        #expect(chosen == ["typingSound"])
    }

    @Test func accessibilityLabelHasNameAndState() {
        var item = RadialMenuItem(id: "hapticWeek", name: "Haptic week", glyph: "hand.point.up.left")
        #expect(item.accessibilityLabel == "Haptic week, ready")
        item.state = .notEnoughData(have: 3, need: 7, unit: "days")
        #expect(item.accessibilityLabel == "Haptic week, not enough data")
        #expect(item.isDimmed)
        item.state = .permissionDenied(.inputMonitoring)
        #expect(!item.isDimmed)
    }

    @Test func stateUpdateDimsOneItem() {
        let model = makeModel()
        model.setStates(["experiment": .notEnoughData(have: 1, need: 7, unit: "days")])
        #expect(model.items.filter(\.isDimmed).map(\.id) == ["experiment"])
    }
}

@MainActor
struct RadialMenuControllerTests {
    private func makeRig() -> (RadialMenuController, CompanionPanelController) {
        let companion = CompanionPanelController(defaults: UserDefaults(suiteName: "tells.test.\(UUID().uuidString)") ?? .standard)
        let menu = RadialMenuController(companion: companion, experiences: PlaceholderExperience.all(), contextProvider: { nil })
        return (menu, companion)
    }

    private func keyEvent(_ code: UInt16, shift: Bool = false) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0,
                         windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                         isARepeat: false, keyCode: code)
    }

    @Test func clickOpensAndSecondClickCloses() {
        let (menu, companion) = makeRig()
        companion.setVisible(true)
        menu.companionClicked()
        #expect(menu.isOpen)
        #expect(menu.model?.items.count == 7)
        menu.companionClicked()
        #expect(!menu.isOpen)
        companion.setVisible(false)
    }

    @Test func closeFreesTheHostingView() async throws {
        let (menu, companion) = makeRig()
        companion.setVisible(true)
        menu.open()
        #expect(menu.menuPanel.contentView != nil)
        menu.close()
        try await Task.sleep(for: .milliseconds(50))
        #expect(menu.menuPanel.contentView == nil)
        menu.open()                      // a new open builds new content
        #expect(menu.menuPanel.contentView != nil)
        menu.close()
        companion.setVisible(false)
    }

    @Test func escapeClosesTheMenu() throws {
        let (menu, companion) = makeRig()
        companion.setVisible(true)
        menu.open()
        menu.menuPanel.keyDown(with: try #require(keyEvent(53)))
        #expect(!menu.isOpen)
        companion.setVisible(false)
    }

    @Test func arrowKeysMoveTheFocusThroughThePanel() throws {
        let (menu, companion) = makeRig()
        companion.setVisible(true)
        menu.open()
        #expect(menu.model?.focusIndex == 0)
        menu.menuPanel.keyDown(with: try #require(keyEvent(124)))
        menu.menuPanel.keyDown(with: try #require(keyEvent(124)))
        #expect(menu.model?.focusIndex == 2)
        menu.menuPanel.keyDown(with: try #require(keyEvent(123)))
        #expect(menu.model?.focusIndex == 1)
        menu.menuPanel.keyDown(with: try #require(keyEvent(48, shift: true)))
        #expect(menu.model?.focusIndex == 0)
        menu.close()
        companion.setVisible(false)
    }

    @Test func returnChoosesTheFocusedItemAndClosesTheMenu() throws {
        let (menu, companion) = makeRig()
        companion.setVisible(true)
        var chosen: [String] = []
        menu.onChoose = { chosen.append($0) }
        menu.open()
        menu.menuPanel.keyDown(with: try #require(keyEvent(124)))
        menu.menuPanel.keyDown(with: try #require(keyEvent(36)))
        #expect(chosen == ["typingSound"])
        #expect(!menu.isOpen)
        companion.setVisible(false)
    }

    @Test func clickInAsleepWakesBeforeTheMenuOpens() {
        let (menu, companion) = makeRig()
        companion.setVisible(true)
        companion.setState(.asleep, animated: false)
        var openWhenWoken: Bool?
        menu.onWake = { openWhenWoken = menu.isOpen }
        menu.companionClicked()
        #expect(openWhenWoken == false)    // the wake came first
        #expect(menu.isOpen)
        menu.close()
        companion.setState(.normal, animated: false)
        menu.companionClicked()
        #expect(openWhenWoken == false && menu.isOpen)   // no wake outside Asleep: the callback did not run again
        menu.close()
        companion.setVisible(false)
    }

    @Test func menuStaysCenteredOnCompanionNearTopEdge() throws {
        guard let area = NSScreen.main?.visibleFrame else { return }
        let (menu, companion) = makeRig()
        companion.setVisible(true)
        let companionFrame = companion.panel.frame
        companion.panel.setFrameOrigin(NSPoint(
            x: area.maxX - companionFrame.width - 24,
            y: area.maxY - companionFrame.height - 8
        ))

        menu.open()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let panelFrame = menu.menuPanel.frame
        let updatedCompanionFrame = companion.panel.frame
        #expect(abs(panelFrame.midX - updatedCompanionFrame.midX) < 0.01)
        #expect(abs(panelFrame.midY - updatedCompanionFrame.midY) < 0.01)
        let model = try #require(menu.model)
        #expect(abs(model.center.x - RadialMenuLayout.panelSize.width / 2) < 0.01)
        #expect(abs(model.center.y - RadialMenuLayout.panelSize.height / 2) < 0.01)

        menu.menuPanel.setFrameOrigin(NSPoint(x: panelFrame.origin.x - 15, y: panelFrame.origin.y - 40))
        let shifted = menu.menuPanel.frame
        #expect(abs((shifted.minX + model.center.x) - updatedCompanionFrame.midX) < 0.01)
        #expect(abs((shifted.maxY - model.center.y) - updatedCompanionFrame.midY) < 0.01)

        menu.close()
        companion.setVisible(false)
    }

    @Test func bubbleLayoutKeepsAllOrbsAndLabelsInsideScreenBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let rightEdge = CGPoint(x: 1170, y: 400)
        let layout = RadialMenuLayout.bubbleLayout(count: 7, companionCenter: rightEdge, bounds: bounds, radius: 92)
        #expect(layout.offsets.count == 7 && layout.labelSides.count == 7)
        #expect(layout.labelSides.allSatisfy { $0 == .left })
        for (offset, side) in zip(layout.offsets, layout.labelSides) {
            let x = rightEdge.x + offset.x
            let y = rightEdge.y + offset.y
            #expect(x >= bounds.minX + 12 && x <= bounds.maxX - 12)
            #expect(y >= bounds.minY + 12 && y <= bounds.maxY - 12)
            if side == .left {
                #expect(x - 23 - 96 >= bounds.minX + 11.9)
            }
        }
        // Adjacent items along the vertical bow never overlap each other or their pills.
        let sortedY = layout.offsets.map(\.y).sorted()
        for index in 1..<sortedY.count {
            #expect(sortedY[index] - sortedY[index - 1] >= 39.9)
        }

        // All 4 screen corners keep every orb inside both screen bounds and `panelSize`.
        let halfW = RadialMenuLayout.panelSize.width / 2
        let halfH = RadialMenuLayout.panelSize.height / 2
        let corners = [
            CGPoint(x: 48, y: 48),
            CGPoint(x: 1152, y: 48),
            CGPoint(x: 48, y: 752),
            CGPoint(x: 1152, y: 752),
        ]
        for corner in corners {
            let cornerLayout = RadialMenuLayout.bubbleLayout(count: 7, companionCenter: corner, bounds: bounds, radius: 92)
            for offset in cornerLayout.offsets {
                #expect(abs(offset.x) + 17 <= halfW)
                #expect(abs(offset.y) + 17 <= halfH)
                #expect(corner.y + offset.y >= bounds.minY + 12)
                #expect(corner.y + offset.y <= bounds.maxY - 12)
            }
        }
    }

    @Test func dragWithMenuOpenStopsAtMenuBarAndCanMoveBackDown() throws {
        guard let area = NSScreen.main?.visibleFrame else { return }
        let (menu, companion) = makeRig()
        companion.setVisible(true)
        defer {
            menu.close()
            companion.setVisible(false)
        }
        let half = companion.panel.frame.width / 2
        companion.panel.setFrameOrigin(NSPoint(x: area.midX - half, y: area.midY - half))
        menu.open()
        let model = try #require(menu.model)
        let start = NSPoint(x: companion.panel.frame.midX, y: companion.panel.frame.midY)
        menu.handleCompanionDragChanged(at: start)
        menu.handleCompanionDragChanged(at: NSPoint(x: start.x, y: area.maxY - 1))
        #expect(nearlyEqual(companion.panel.frame.maxY, area.maxY))
        #expect(nearlyEqual(menu.menuPanel.frame.midY, companion.panel.frame.midY))
        #expect(Set(model.labelSides).count == 1)

        menu.handleCompanionDragChanged(at: start)
        #expect(nearlyEqual(companion.panel.frame.midY, start.y))
        #expect(nearlyEqual(menu.menuPanel.frame.midY, start.y))
        #expect(model.labelSides.first == .top)
    }

    @Test func openMenuMovesWithCompanionWhenDragged() throws {
        guard let area = NSScreen.main?.visibleFrame else { return }
        let (menu, companion) = makeRig()
        companion.setVisible(true)
        let startOrigin = NSPoint(x: area.midX - 48, y: area.midY - 48)
        companion.panel.setFrameOrigin(startOrigin)

        menu.open()
        let model = try #require(menu.model)
        let movedOrigin = NSPoint(x: startOrigin.x + 120, y: startOrigin.y - 80)
        companion.panel.setFrameOrigin(movedOrigin)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let companionFrame = companion.panel.frame
        let menuFrame = menu.menuPanel.frame
        #expect(abs(menuFrame.midX - companionFrame.midX) < 0.01)
        #expect(abs(menuFrame.midY - companionFrame.midY) < 0.01)
        #expect(abs((menuFrame.minX + model.center.x) - companionFrame.midX) < 0.01)
        #expect(abs((menuFrame.maxY - model.center.y) - companionFrame.midY) < 0.01)

        menu.close()
        companion.setVisible(false)
    }
}

@MainActor
struct CompanionClickTests {
    @Test func aPressWithNoMovementIsAClick() {
        let panel = CompanionPanel()
        var clicks = 0
        panel.sceneView.onClick = { clicks += 1 }
        let start = panel.frame.origin
        panel.sceneView.beginPress(atScreenPoint: NSPoint(x: 100, y: 100))
        panel.sceneView.continuePress(toScreenPoint: NSPoint(x: 102, y: 101))
        panel.sceneView.endPress()
        #expect(clicks == 1)
        #expect(panel.frame.origin == start)
    }

    @Test func aDragMovesThePanelAndIsNotAClick() {
        guard let area = NSScreen.main?.visibleFrame else { return }
        let panel = CompanionPanel()
        panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.midY - panel.frame.height / 2))
        var clicks = 0
        panel.sceneView.onClick = { clicks += 1 }
        let start = panel.frame.origin
        panel.sceneView.beginPress(atScreenPoint: NSPoint(x: area.midX, y: area.midY))
        panel.sceneView.continuePress(toScreenPoint: NSPoint(x: area.midX + 40, y: area.midY - 10))
        panel.sceneView.endPress()
        #expect(clicks == 0)
        #expect(panel.frame.origin == NSPoint(x: start.x + 40, y: start.y - 10))
    }
}
