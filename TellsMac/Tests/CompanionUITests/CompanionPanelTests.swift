import AppKit
import SpriteKit
import Testing
@testable import CompanionUI

@MainActor
struct CompanionPanelTests {
    @Test func panelHasTheSpecifiedShape() {
        let panel = CompanionPanel()
        #expect(panel.frame.size == NSSize(width: 96, height: 96))
        #expect(panel.level == .floating)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(!panel.isOpaque)
        #expect(panel.isMovableByWindowBackground)
    }

    @Test func panelNeverTakesFocus() {
        let panel = CompanionPanel()
        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
    }

    @Test func draggingAcrossScreensToEachCornerKeepsSproutReachable() throws {
        let panel = CompanionPanel()
        let main = try #require(NSScreen.main?.visibleFrame)
        let start = NSPoint(x: main.midX.rounded(), y: main.midY.rounded())
        let view = panel.sceneView
        for size in CompanionSize.allCases {
            let half = size.side / 2
            panel.setFrame(NSRect(x: start.x - half, y: start.y - half, width: size.side, height: size.side),
                           display: false)
            for screen in NSScreen.screens {
                let area = screen.visibleFrame
                for x in [screen.frame.minX + 1, screen.frame.maxX - 1] {
                    for y in [screen.frame.minY + 1, screen.frame.maxY - 1] {
                        view.beginPress(atScreenPoint: start)
                        view.continuePress(toScreenPoint: NSPoint(x: x, y: y))
                        view.endPress()
                        #expect(area.contains(panel.frame))

                        view.beginPress(atScreenPoint: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
                        view.continuePress(toScreenPoint: start)
                        view.endPress()
                        #expect(panel.frame.midX == start.x && panel.frame.midY == start.y)
                    }
                }
            }
        }
    }

    @Test func restoreAndDisplayChangeRepairPartlyHiddenPositions() throws {
        let area = try #require(NSScreen.main?.visibleFrame)
        let suite = "tells.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = CompanionPanelController.positionKey
        defaults.set(NSStringFromPoint(NSPoint(x: area.midX, y: area.maxY - 8)), forKey: key)
        let controller = CompanionPanelController(defaults: defaults)
        controller.setVisible(true, animated: false)
        defer { controller.setVisible(false, animated: false) }
        let panel = controller.panel
        #expect(panel.frame.maxY == area.maxY)
        #expect(defaults.string(forKey: key) == NSStringFromPoint(panel.frame.origin))

        panel.setFrameOrigin(NSPoint(x: area.midX, y: area.minY - 40))
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        #expect(panel.frame.minY == area.minY)
        #expect(defaults.string(forKey: key) == NSStringFromPoint(panel.frame.origin))
    }

    @Test func disconnectedDisplayAndManualResetUseTheSameDefaultPosition() throws {
        let area = try #require(NSScreen.main?.visibleFrame)
        let suite = "tells.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = CompanionPanelController.positionKey
        defaults.set(NSStringFromPoint(NSPoint(x: -100_000, y: -100_000)), forKey: key)
        let controller = CompanionPanelController(defaults: defaults)
        controller.setVisible(true, animated: false)
        defer { controller.setVisible(false, animated: false) }
        let panel = controller.panel
        let initial = panel.frame
        #expect(initial.maxX == area.maxX - 24 && initial.minY == area.minY + 24)
        panel.setFrameOrigin(NSPoint(x: area.midX, y: area.midY))
        controller.resetPosition()
        #expect(panel.frame == initial)
        #expect(defaults.string(forKey: key) == NSStringFromPoint(initial.origin))
    }

    @Test func sceneViewReleasesOcclusionObserverOnDeallocation() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 96, height: 96),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false

        weak var weakView: CompanionSKView?
        autoreleasepool {
            let view = CompanionSKView(frame: NSRect(x: 0, y: 0, width: 96, height: 96))
            weakView = view
            window.contentView = view
            window.close()
            window.contentView = nil
        }

        #expect(weakView == nil)
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }
}

@MainActor
struct SproutSceneTests {
    private func makeScene() -> SproutScene {
        SproutScene(size: CGSize(width: 96, height: 96))
    }

    private func allNodes(_ node: SKNode) -> [SKNode] {
        [node] + node.children.flatMap(allNodes)
    }

    @Test func startsInNormal() {
        let scene = makeScene()
        #expect(scene.state == .normal)
        #expect(scene.flower.isHidden)
        #expect(scene.marks.allSatisfy { $0.isHidden })
        #expect(!scene.isPaused)
    }

    @Test func eachStateShowsItsLook() {
        let scene = makeScene()
        // Order of marks: tilde, sparkles, "z z". Scattered shows no mark.
        let expectedMark: [CompanionState: Int?] = [.normal: nil, .drifting: 0, .scattered: nil, .social: 1, .asleep: 2]
        for state in CompanionState.allCases {
            scene.setState(state, animated: false)
            #expect(scene.state == state)
            #expect(scene.flower.isHidden == (state != .social))
            for (index, mark) in scene.marks.enumerated() {
                #expect(mark.isHidden == (expectedMark[state]! != index))
            }
            #expect(scene.faces.count == CompanionState.allCases.count)
            for (index, face) in scene.faces.enumerated() {
                #expect(face.isHidden == (CompanionState.allCases[index] != state))
            }
            #expect(scene.isPaused == (state == .asleep))
        }
    }

    @Test func theNoticeMotionPlaysOnlyInDriftingAndTakesOnePointFiveSeconds() {
        let scene = makeScene()
        scene.playNotice()
        #expect(!scene.isPlayingNotice)
        scene.setState(.drifting, animated: false)
        scene.playNotice()
        #expect(scene.isPlayingNotice)
        #expect(scene.noticeDuration == SproutScene.noticeSeconds)
        #expect(SproutScene.noticeSeconds == 1.5)
    }

    @Test func aNewStateEndsTheNoticeMotion() {
        let scene = makeScene()
        scene.setState(.drifting, animated: false)
        scene.playNotice()
        scene.setState(.scattered)
        #expect(!scene.isPlayingNotice)
        scene.setState(.drifting, animated: false)
        scene.playNotice()
        scene.setState(.normal, animated: false)
        #expect(!scene.isPlayingNotice)
    }

    @Test func asleepPausesAfterTheTransition() {
        let scene = makeScene()
        scene.setState(.asleep, animated: true)
        #expect(!scene.isPaused)
        scene.update(10)
        #expect(!scene.isPaused)
        scene.update(10 + SproutScene.transitionSeconds + 0.1)
        #expect(scene.isPaused)
        scene.setState(.normal, animated: false)
        #expect(!scene.isPaused)
    }

    @Test func viewRunsAtMost30FpsAndStopsInAsleep() {
        let panel = CompanionPanel()
        let view = panel.sceneView
        #expect(view.preferredFramesPerSecond <= 30)
        #expect(!view.isPaused)
        view.sprout.setState(.asleep, animated: false)
        #expect(view.isPaused)
        view.sprout.setState(.social, animated: false)
        #expect(!view.isPaused)
        view.setSuspendedByHost(true)
        #expect(view.isPaused)
    }

    @Test func sceneHasNoTextNode() {
        let scene = makeScene()
        #expect(!allNodes(scene).contains { $0 is SKLabelNode })
        #expect(SproutScene.outline == NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
    }

    @Test func rapidClicksTriggerBurstAnimationWithoutLeavingTextNodes() {
        let scene = makeScene()
        for step in 0..<4 {
            scene.playClickReaction(at: 100 + Double(step) * 0.2)
            #expect(!scene.isPlayingBurst)
        }
        scene.playClickReaction(at: 100.8)
        #expect(scene.isPlayingBurst)
        #expect(!allNodes(scene).contains { $0 is SKLabelNode })
    }

    @Test func rapidClicksNeverDriftPositionOrRotation() {
        let view = CompanionSKView(frame: NSRect(x: 0, y: 0, width: 96, height: 96))
        let scene = view.sprout
        for step in 0..<20 {
            scene.playClickReaction(at: 200 + Double(step) * 0.05)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            #expect(scene.sceneRootPosition == CGPoint(x: 0, y: 96))
            #expect(abs(scene.pivotPosition.x - 48) < 0.001)
            #expect(scene.pivotPosition.y >= 53.9 && scene.pivotPosition.y <= 60.1)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        #expect(scene.sceneRootPosition == CGPoint(x: 0, y: 96))
        #expect(abs(scene.pivotPosition.x - 48) < 0.001)
        #expect(abs(scene.pivotPosition.y - 60) < 0.01)
        #expect(abs(scene.pivotRotation) < 0.001)

        scene.playClickReaction(at: 300)
        scene.setState(.scattered, animated: false)
        #expect(scene.sceneRootPosition == CGPoint(x: 0, y: 96))
        #expect(scene.pivotPosition == CGPoint(x: 48, y: 60))
        #expect(abs(scene.pivotRotation) < 0.0001)
    }

    @Test func panelHoldsOneSKViewAndCanBeDragged() {
        let panel = CompanionPanel()
        #expect(panel.contentView is SKView)
        #expect(!panel.sceneView.mouseDownCanMoveWindow) // the view drags the panel itself (D-021)
    }

    @Test func positionSurvivesRestart() throws {
        guard let area = NSScreen.main?.visibleFrame else { return }
        let suite = "tells.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let place = NSPoint(x: area.minX + 120, y: area.minY + 140)
        let first = CompanionPanelController(defaults: defaults)
        first.setVisible(true, animated: false)
        first.panel.setFrameOrigin(place)
        first.setVisible(false, animated: false)
        #expect(!first.isShown)
        let second = CompanionPanelController(defaults: defaults)
        second.setVisible(true, animated: false)
        #expect(second.panel.frame.origin == place)
        second.setVisible(false, animated: false)
    }

    @Test func sizeChangesPanelFrameAndPersistsAcrossRestart() throws {
        let suite = "tells.size.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = CompanionPanelController(defaults: defaults)
        #expect(first.size == .medium)
        #expect(first.panel.frame.size == NSSize(width: 96, height: 96))
        first.setSize(.large)
        #expect(first.size == .large)
        #expect(first.panel.frame.size == NSSize(width: 128, height: 128))
        first.setSize(.small)
        #expect(first.panel.frame.size == NSSize(width: 64, height: 64))

        let second = CompanionPanelController(defaults: defaults)
        #expect(second.size == .small)
        #expect(second.panel.frame.size == NSSize(width: 64, height: 64))
    }
}
