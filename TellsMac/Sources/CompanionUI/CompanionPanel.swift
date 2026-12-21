import AppKit
import SpriteKit

/// User-selectable companion sizes (D-110).
// DEFAULT: D-110
public enum CompanionSize: String, Sendable, CaseIterable {
    case small, medium, large

    public var side: CGFloat {
        switch self {
        case .small: 64
        case .medium: 96
        case .large: 128
        }
    }

    public var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }
}

/// A floating panel for the companion. It never takes key focus (SPEC.md Section 5).
public final class CompanionPanel: NSPanel {
    public static let side: CGFloat = CompanionSize.medium.side
    let sceneView: CompanionSKView

    public init() {
        let sceneView = CompanionSKView(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        self.sceneView = sceneView
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.side, height: Self.side),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        setAccessibilityIdentifier("tells.companion.panel")
        sceneView.autoresizingMask = [.width, .height]
        contentView = sceneView
    }

    override public var canBecomeKey: Bool { false }
    override public var canBecomeMain: Bool { false }

    /// Use the display under the pointer, including its menu bar and Dock, to allow crossing displays.
    func drag(to origin: NSPoint, cursor: NSPoint) {
        let target = NSScreen.screens.first { $0.frame.contains(cursor) } ?? screen ?? NSScreen.main
        guard let area = target?.visibleFrame else { return }
        setFrameOrigin(NSRect(origin: origin, size: frame.size).originInside(area))
    }
}

private extension NSRect {
    func originInside(_ area: NSRect) -> NSPoint {
        NSPoint(x: max(area.minX, min(minX, area.maxX - width)),
                y: max(area.minY, min(minY, area.maxY - height)))
    }
}

private final class NotificationToken: @unchecked Sendable {
    private let token: any NSObjectProtocol
    private let center: NotificationCenter

    init(token: any NSObjectProtocol, center: NotificationCenter = .default) {
        self.token = token
        self.center = center
    }

    deinit {
        center.removeObserver(token)
    }
}

/// The one SKView of the companion. It draws at 30 fps at most (D-040) and can be dragged.
final class CompanionSKView: SKView {
    let sprout = SproutScene(size: CGSize(width: SproutScene.side, height: SproutScene.side))
    private var isSuspendedByHost = false
    private var isOccluded = false
    private var occlusionObserver: NotificationToken?

    /// Calm states: Normal, Drifting and Asleep. The sway is slow, so a low rate looks the same. Idle CPU cost.
    // DEFAULT: D-089
    static let calmFramesPerSecond = 8
    static let livelyFramesPerSecond = 30

    override init(frame: NSRect) {
        super.init(frame: frame)
        allowsTransparency = true
        preferredFramesPerSecond = Self.calmFramesPerSecond // Normal state; DEFAULT: D-040, D-085, D-089
        ignoresSiblingOrder = true
        presentScene(sprout)
        sprout.onPauseChange = { [weak self] _ in self?.refreshPause() }
        sprout.onStateChange = { [weak self] state in
            // DEFAULT: D-085, D-089
            self?.preferredFramesPerSecond = state == .scattered || state == .social
                ? Self.livelyFramesPerSecond : Self.calmFramesPerSecond
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The render loop also stops while the panel is fully covered, on another Space, or the screen is off.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        occlusionObserver = nil
        guard let window else { return }
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated { self?.setOccluded(!window.occlusionState.contains(.visible)) }
        }
        occlusionObserver = NotificationToken(token: token)
    }

    private func setOccluded(_ occluded: Bool) {
        isOccluded = occluded
        refreshPause()
    }

    /// The view moves the panel itself, so it can tell a click from a drag (D-021).
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Called for a press that ends with no drag.
    var onClick: (() -> Void)?

    /// Movement under this many points is still a click.
    // DEFAULT: D-093
    static let dragThreshold: CGFloat = 4
    private var press: (startMouse: NSPoint, startOrigin: NSPoint, isDrag: Bool)?

    override func mouseDown(with event: NSEvent) {
        beginPress(atScreenPoint: NSEvent.mouseLocation)
    }

    override func mouseDragged(with event: NSEvent) {
        continuePress(toScreenPoint: NSEvent.mouseLocation)
    }

    override func mouseUp(with event: NSEvent) {
        endPress()
    }

    func beginPress(atScreenPoint point: NSPoint) {
        guard let origin = window?.frame.origin else { return }
        press = (point, origin, false)
    }

    func continuePress(toScreenPoint point: NSPoint) {
        guard var current = press else { return }
        let dx = point.x - current.startMouse.x, dy = point.y - current.startMouse.y
        if !current.isDrag, hypot(dx, dy) >= Self.dragThreshold { current.isDrag = true }
        press = current
        if current.isDrag, let panel = window as? CompanionPanel {
            panel.drag(to: NSPoint(x: current.startOrigin.x + dx, y: current.startOrigin.y + dy), cursor: point)
        }
    }

    func endPress() {
        guard let finished = press else { return }
        press = nil
        if !finished.isDrag {
            sprout.playClickReaction()
            onClick?()
        }
    }

    /// The host stops the render loop while the panel is hidden.
    func setSuspendedByHost(_ suspended: Bool) {
        isSuspendedByHost = suspended
        refreshPause()
    }

    private func refreshPause() {
        isPaused = isSuspendedByHost || isOccluded || sprout.isPaused
    }
}

/// Owns the panel, shows or hides it, and remembers where the user put it.
@MainActor
public final class CompanionPanelController: NSObject, NSWindowDelegate {
    static let positionKey = "companion.panelOrigin"
    static let sizeKey = "companion.size"

    let panel = CompanionPanel()
    private let defaults: UserDefaults
    private var hasPlacedPanel = false
    private var visibilityGeneration = 0
    private var spaceObserver: NotificationToken?
    private var screenObserver: NotificationToken?
    public private(set) var size: CompanionSize

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        size = defaults.string(forKey: Self.sizeKey).flatMap(CompanionSize.init(rawValue:)) ?? .medium
        super.init()
        panel.delegate = self
        applyPanelSize(size, recenter: false)
        let workspace = NSWorkspace.shared.notificationCenter
        let token = workspace.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.fadeInOnSpaceChange() }
        }
        spaceObserver = NotificationToken(token: token, center: workspace)
        screenObserver = NotificationToken(token: NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.hasPlacedPanel else { return }
                self.placePanel(at: self.panel.frame.origin)
            }
        })
    }

    /// Resizes the companion panel and saves the choice in `UserDefaults`.
    public func setSize(_ newSize: CompanionSize) {
        size = newSize
        defaults.set(newSize.rawValue, forKey: Self.sizeKey)
        applyPanelSize(newSize, recenter: hasPlacedPanel)
    }

    private func applyPanelSize(_ target: CompanionSize, recenter: Bool) {
        let side = target.side
        var frame = panel.frame
        if recenter {
            let center = NSPoint(x: frame.midX, y: frame.midY)
            frame = NSRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
            if let screen = (panel.screen ?? NSScreen.main)?.visibleFrame {
                frame.origin = frame.originInside(screen)
            }
        } else {
            frame.size = NSSize(width: side, height: side)
        }
        panel.setFrame(frame, display: panel.isVisible)
        panel.sceneView.frame = NSRect(origin: .zero, size: NSSize(width: side, height: side))
        if hasPlacedPanel { savePosition() }
    }

    public var isShown: Bool { panel.isVisible }

    /// A click on the companion (not a drag). The radial menu uses it.
    public var onClick: (() -> Void)? {
        get { panel.sceneView.onClick }
        set { panel.sceneView.onClick = newValue }
    }

    /// The state the scene shows. Default is Normal. P4.2 connects real data.
    public var state: CompanionState { panel.sceneView.sprout.state }

    public func setState(_ state: CompanionState, animated: Bool = true) {
        panel.sceneView.sprout.setState(state, animated: animated)
    }

    /// Plays the nudge notice motion. It plays only in the Drifting state, while the panel shows and the
    /// scene runs, and not when the user asks the Mac to reduce motion.
    // DEFAULT: D-108
    @discardableResult
    public func playNotice() -> Bool {
        guard state == .drifting, panel.isVisible, !panel.sceneView.isPaused,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }
        panel.sceneView.sprout.playNotice()
        return true
    }

    public func setVisible(_ isVisible: Bool, animated: Bool = true) {
        visibilityGeneration += 1
        let generation = visibilityGeneration
        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if isVisible {
            if !hasPlacedPanel {
                placePanel(at: defaults.string(forKey: Self.positionKey).map(NSPointFromString))
            }
            panel.sceneView.setSuspendedByHost(false)
            if !shouldAnimate {
                panel.alphaValue = 1
                panel.orderFrontRegardless()
                return
            }
            if !panel.isVisible {
                panel.alphaValue = 0
                panel.orderFrontRegardless()
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.28
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        } else {
            savePosition()
            if !shouldAnimate || !panel.isVisible {
                panel.orderOut(nil)
                panel.alphaValue = 1
                panel.sceneView.setSuspendedByHost(true)
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.visibilityGeneration == generation else { return }
                    self.panel.orderOut(nil)
                    self.panel.alphaValue = 1
                    self.panel.sceneView.setSuspendedByHost(true)
                }
            }
        }
    }

    private func fadeInOnSpaceChange() {
        guard panel.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        panel.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    public func windowDidMove(_ notification: Notification) {
        savePosition()
    }

    private func savePosition() {
        guard hasPlacedPanel else { return }
        defaults.set(NSStringFromPoint(panel.frame.origin), forKey: Self.positionKey)
    }

    /// Return Sprout to the default location on the main display.
    // DEFAULT: D-115
    public func resetPosition() {
        placePanel(at: nil)
    }

    // DEFAULT: D-084
    private func placePanel(at origin: NSPoint?) {
        if let frame = origin.map({ NSRect(origin: $0, size: panel.frame.size) }),
           let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(frame) }) {
            panel.setFrameOrigin(frame.originInside(screen.visibleFrame))
        } else if let area = NSScreen.main?.visibleFrame {
            let margin: CGFloat = 24 // DEFAULT: D-057
            var frame = panel.frame
            frame.origin = NSPoint(x: area.maxX - frame.width - margin, y: area.minY + margin)
            panel.setFrameOrigin(frame.originInside(area))
        } else { return }
        hasPlacedPanel = true
        savePosition()
    }
}
