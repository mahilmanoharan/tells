import AppKit
import Observation
import SwiftUI
import TellsCore

/// Where the 7 items sit (design/experiences.md Section 2, D-022).
public enum RadialMenuLayout {
    public static let itemDiameter: CGFloat = 28
    public static let radius: CGFloat = 76
    public static let panelSize = CGSize(width: 580, height: 400)

    /// Item centers relative to the companion center. y points up (AppKit). Item 1 is at 12 o'clock,
    /// and the items follow clockwise. If an item would leave `bounds`, all items share a 180 degree arc
    /// that points to the middle of `bounds`.
    public static func offsets(count: Int, companionCenter: CGPoint, bounds: CGRect?,
                               radius: CGFloat = RadialMenuLayout.radius) -> [CGPoint] {
        guard count > 0 else { return [] }
        let full = (0..<count).map { point(angle: Double($0) * 2 * .pi / Double(count), radius: radius) }
        guard let bounds, full.contains(where: { !isInside(companionCenter, $0, bounds) }) else { return full }
        let toCenter = atan2(Double(bounds.midX - companionCenter.x), Double(bounds.midY - companionCenter.y))
        guard count > 1 else { return [point(angle: toCenter, radius: radius)] }
        let step = Double.pi / Double(count - 1)
        return (0..<count).map { point(angle: toCenter - .pi / 2 + Double($0) * step, radius: radius) }
    }

    /// `angle` is clockwise from 12 o'clock.
    private static func point(angle: Double, radius: CGFloat) -> CGPoint {
        CGPoint(x: radius * CGFloat(sin(angle)), y: radius * CGFloat(cos(angle)))
    }

    private static func isInside(_ center: CGPoint, _ offset: CGPoint, _ bounds: CGRect) -> Bool {
        let half = itemDiameter / 2
        let rect = CGRect(x: center.x + offset.x - half, y: center.y + offset.y - half, width: itemDiameter, height: itemDiameter)
        return bounds.contains(rect)
    }

    public enum LabelSide: Equatable, Sendable {
        case left, right, top, bottom
    }

    /// Computes screen-safe orb offsets and outward label sides so neither icons nor labels leave `bounds`.
    /// When Sprout moves near an edge or corner, items deflect inward like bubbles and separate cleanly.
    public static func bubbleLayout(
        count: Int,
        companionCenter: CGPoint,
        bounds: CGRect?,
        radius: CGFloat = RadialMenuLayout.radius,
        orbSize: CGFloat = 34,
        estimatedLabelWidth: CGFloat = 92
    ) -> (offsets: [CGPoint], labelSides: [LabelSide]) {
        guard count > 0 else { return ([], []) }
        let full = (0..<count).map { point(angle: Double($0) * 2 * .pi / Double(count), radius: radius) }
        guard let bounds else {
            let sides: [LabelSide] = full.map { offset in
                if abs(offset.x) <= 14 { return offset.y >= 0 ? .top : .bottom }
                return offset.x < 0 ? .left : .right
            }
            return (full, sides)
        }

        let safe = bounds.insetBy(dx: 10, dy: 10)
        let pad = orbSize / 2 + 6
        let fullFits = full.allSatisfy { offset in
            let side: LabelSide = abs(offset.x) <= 14 ? (offset.y >= 0 ? .top : .bottom) : (offset.x < 0 ? .left : .right)
            return itemRect(center: companionCenter, offset: offset, side: side, orbSize: orbSize, labelWidth: estimatedLabelWidth)
                .containedIn(safe)
        }

        var working: [CGPoint]
        if fullFits {
            working = full
        } else {
            let toCenter = atan2(Double(safe.midX - companionCenter.x), Double(safe.midY - companionCenter.y))
            if count == 1 {
                working = [point(angle: toCenter, radius: radius)]
            } else {
                let step = Double.pi / Double(count - 1)
                working = (0..<count).map { point(angle: toCenter - .pi / 2 + Double($0) * step, radius: radius) }
            }
        }

        // First clamp orbs away from screen edges so they bounce cleanly inward.
        let orbHalf = orbSize / 2
        for index in working.indices {
            working[index].x = min(max(working[index].x, safe.minX + orbHalf - companionCenter.x),
                                   safe.maxX - orbHalf - companionCenter.x)
            working[index].y = min(max(working[index].y, safe.minY + orbHalf - companionCenter.y),
                                   safe.maxY - orbHalf - companionCenter.y)
        }

        // Gentle bubble repulsion passes keep deflected items separated.
        let minDistance: CGFloat = 46
        for _ in 0..<5 {
            for i in 0..<working.count {
                for j in (i + 1)..<working.count {
                    let dx = working[j].x - working[i].x
                    let dy = working[j].y - working[i].y
                    let dist = hypot(dx, dy)
                    if dist > 0.01 && dist < minDistance {
                        let push = (minDistance - dist) / 2
                        let nx = dx / dist, ny = dy / dist
                        working[i].x -= nx * push
                        working[i].y -= ny * push
                        working[j].x += nx * push
                        working[j].y += ny * push
                    }
                }
            }
            for index in working.indices {
                working[index].x = min(max(working[index].x, safe.minX + orbHalf - companionCenter.x),
                                       safe.maxX - orbHalf - companionCenter.x)
                working[index].y = min(max(working[index].y, safe.minY + orbHalf - companionCenter.y),
                                       safe.maxY - orbHalf - companionCenter.y)
            }
        }

        // Pick the side for each label and clamp its full box inside `safe`.
        var sides: [LabelSide] = []
        for index in working.indices {
            let offset = working[index]
            let x = companionCenter.x + offset.x
            let y = companionCenter.y + offset.y
            var side: LabelSide
            if abs(offset.x) <= 14 {
                let halfLabel = estimatedLabelWidth / 2
                if x - halfLabel < safe.minX {
                    side = .right
                } else if x + halfLabel > safe.maxX {
                    side = .left
                } else {
                    side = offset.y >= 0 ? .top : .bottom
                }
            } else {
                let wantsLeft = offset.x < 0
                if wantsLeft && (x - pad - estimatedLabelWidth < safe.minX) {
                    side = .right
                } else if !wantsLeft && (x + pad + estimatedLabelWidth > safe.maxX) {
                    side = .left
                } else {
                    side = wantsLeft ? .left : .right
                }
            }

            // Final hard clamp so neither the orb nor its pill label can escape `safe`.
            switch side {
            case .left:
                working[index].x = min(max(offset.x, safe.minX + pad + estimatedLabelWidth - companionCenter.x),
                                       safe.maxX - orbHalf - companionCenter.x)
                working[index].y = min(max(offset.y, safe.minY + orbHalf - companionCenter.y),
                                       safe.maxY - orbHalf - companionCenter.y)
            case .right:
                working[index].x = min(max(offset.x, safe.minX + orbHalf - companionCenter.x),
                                       safe.maxX - pad - estimatedLabelWidth - companionCenter.x)
                working[index].y = min(max(offset.y, safe.minY + orbHalf - companionCenter.y),
                                       safe.maxY - orbHalf - companionCenter.y)
            case .top:
                working[index].x = min(max(offset.x, safe.minX + estimatedLabelWidth / 2 - companionCenter.x),
                                       safe.maxX - estimatedLabelWidth / 2 - companionCenter.x)
                working[index].y = min(max(offset.y, safe.minY + orbHalf - companionCenter.y),
                                       safe.maxY - 40 - companionCenter.y)
            case .bottom:
                working[index].x = min(max(offset.x, safe.minX + estimatedLabelWidth / 2 - companionCenter.x),
                                       safe.maxX - estimatedLabelWidth / 2 - companionCenter.x)
                working[index].y = min(max(offset.y, safe.minY + 40 - companionCenter.y),
                                       safe.maxY - orbHalf - companionCenter.y)
            }
            sides.append(side)
        }
        return (working, sides)
    }

    private static func itemRect(center: CGPoint, offset: CGPoint, side: LabelSide, orbSize: CGFloat, labelWidth: CGFloat) -> CGRect {
        let x = center.x + offset.x
        let y = center.y + offset.y
        let half = orbSize / 2
        let gap: CGFloat = 6
        switch side {
        case .left:
            return CGRect(x: x - half - gap - labelWidth, y: y - half, width: labelWidth + gap + orbSize, height: orbSize)
        case .right:
            return CGRect(x: x - half, y: y - half, width: orbSize + gap + labelWidth, height: orbSize)
        case .top:
            return CGRect(x: x - labelWidth / 2, y: y - half, width: labelWidth, height: half + 40)
        case .bottom:
            return CGRect(x: x - labelWidth / 2, y: y - 40, width: labelWidth, height: half + 40)
        }
    }
}

private extension CGRect {
    func containedIn(_ outer: CGRect) -> Bool {
        minX >= outer.minX && maxX <= outer.maxX && minY >= outer.minY && maxY <= outer.maxY
    }
}

/// One menu item: an experience with its current state.
public struct RadialMenuItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let glyph: String
    public var state: ExperienceState

    public init(id: String, name: String, glyph: String, state: ExperienceState = .ready) {
        self.id = id
        self.name = name
        self.glyph = glyph
        self.state = state
    }

    /// Not enough data shows at 50% opacity. The item still opens.
    public var isDimmed: Bool {
        if case .notEnoughData = state { return true }
        return false
    }

    public var accessibilityLabel: String { "\(name), \(Self.words(for: state))" }

    static func words(for state: ExperienceState) -> String {
        switch state {
        case .ready: "ready"
        case .practice: "practice mode"
        case .notEnoughData: "not enough data"
        case .permissionDenied: "needs permission"
        case .notOnThisMac: "not on this Mac"
        }
    }
}

public enum RadialMenuKey: Sendable, Equatable {
    case next, previous, choose, close

    public init?(keyCode: UInt16, shift: Bool) {
        switch keyCode {
        case 124: self = .next            // Right arrow
        case 123: self = .previous        // Left arrow
        case 48: self = shift ? .previous : .next   // Tab, Shift-Tab
        case 36, 76, 49: self = .choose   // Return, Enter, Space
        case 53: self = .close            // Esc
        default: return nil
        }
    }
}

/// The items, the focus and the hover. The view reads it.
@MainActor
@Observable
public final class RadialMenuModel {
    public private(set) var items: [RadialMenuItem]
    public private(set) var focusIndex = 0     // item 1 has the focus when the menu opens
    public private(set) var usedKeyboard = false
    public var hoveredID: String?
    public var offsets: [CGPoint]
    public var labelSides: [RadialMenuLayout.LabelSide]
    /// Center of the ring in `RadialMenuView` coordinates (SwiftUI top-left origin).
    public var center: CGPoint
    /// Hit area matching Sprout's current panel size so dragging Sprout works even while the menu is open.
    public var companionSize: CGSize

    @ObservationIgnored public var onChoose: ((String) -> Void)?
    @ObservationIgnored public var onClose: (() -> Void)?
    @ObservationIgnored public var onCompanionDragChanged: (() -> Void)?
    @ObservationIgnored public var onCompanionDragEnded: (() -> Void)?

    public init(items: [RadialMenuItem], offsets: [CGPoint],
                labelSides: [RadialMenuLayout.LabelSide] = [],
                center: CGPoint = CGPoint(x: RadialMenuLayout.panelSize.width / 2,
                                          y: RadialMenuLayout.panelSize.height / 2),
                companionSize: CGSize = CGSize(width: 96, height: 96)) {
        self.items = items
        self.offsets = offsets
        self.labelSides = labelSides
        self.center = center
        self.companionSize = companionSize
    }

    public var focusedItem: RadialMenuItem? { items.indices.contains(focusIndex) ? items[focusIndex] : nil }

    /// Right arrow or Tab is +1 (clockwise). Left arrow or Shift-Tab is -1. The focus wraps.
    public func moveFocus(by step: Int) {
        guard !items.isEmpty else { return }
        usedKeyboard = true
        focusIndex = ((focusIndex + step) % items.count + items.count) % items.count
    }

    public func setStates(_ states: [String: ExperienceState]) {
        for index in items.indices {
            if let state = states[items[index].id] { items[index].state = state }
        }
    }

    public func choose(_ id: String) { onChoose?(id) }

    /// Returns true if the key was used.
    @discardableResult
    public func handle(_ key: RadialMenuKey) -> Bool {
        switch key {
        case .next: moveFocus(by: 1)
        case .previous: moveFocus(by: -1)
        case .choose: if let id = focusedItem?.id { choose(id) }
        case .close: onClose?()
        }
        return true
    }
}

struct RadialMenuView: View {
    static let side = RadialMenuLayout.panelSize
    private static let orbSize: CGFloat = 34
    let model: RadialMenuModel
    @State private var spread = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var center: CGPoint { model.center }

    var body: some View {
        ZStack {
            // A click anywhere else closes the menu. This includes the companion.
            Color.clear.contentShape(Rectangle()).onTapGesture { model.onClose?() }
            // Dragging directly over Sprout moves both Sprout and the open menu together.
            Color.clear
                .frame(width: model.companionSize.width, height: model.companionSize.height)
                .contentShape(Rectangle())
                .position(center)
                .onTapGesture { model.onClose?() }
                .gesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { _ in model.onCompanionDragChanged?() }
                        .onEnded { _ in model.onCompanionDragEnded?() }
                )
            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                itemView(item, index: index)
            }
        }
        .frame(width: Self.side.width, height: Self.side.height)
        .onAppear {
            if reduceMotion {
                spread = true
            } else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) { spread = true }
            }
        }
    }

    private func offset(for index: Int) -> CGPoint {
        model.offsets.indices.contains(index) ? model.offsets[index] : .zero
    }

    private func position(of index: Int) -> CGPoint {
        guard spread, model.offsets.indices.contains(index) else { return center }
        let value = model.offsets[index]
        return CGPoint(x: center.x + value.x, y: center.y - value.y)   // SwiftUI y points down
    }

    private func itemView(_ item: RadialMenuItem, index: Int) -> some View {
        let isFocused = index == model.focusIndex
        let isHovered = model.hoveredID == item.id
        let isHighlighted = isHovered || (model.usedKeyboard && isFocused)
        let label = isHighlighted ? item.name : TellsExperienceTheme.shortLabel(for: item.id, fallback: item.name)
        let itemOffset = offset(for: index)
        let labelSide: RadialMenuLayout.LabelSide = model.labelSides.indices.contains(index)
            ? model.labelSides[index]
            : (abs(itemOffset.x) <= 14 ? (itemOffset.y >= 0 ? .top : .bottom) : (itemOffset.x < 0 ? .left : .right))

        return Button {
            model.choose(item.id)
        } label: {
            itemContent(item: item, label: label, isFocused: isFocused,
                        isHighlighted: isHighlighted, labelSide: labelSide)
        }
        .buttonStyle(.plain)
        .opacity(item.isDimmed ? 0.55 : 1)
        .scaleEffect(spread ? (isHighlighted ? 1.07 : 1) : 0.4)
        .opacity(spread ? 1 : 0)
        .position(position(of: index))
        .animation(.spring(response: 0.36, dampingFraction: 0.56), value: itemOffset)
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isHighlighted)
        .onHover { inside in
            if inside { model.hoveredID = item.id } else if model.hoveredID == item.id { model.hoveredID = nil }
        }
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityIdentifier("tells.radial.item.\(item.id)")
        .accessibilityAddTraits(isFocused ? .isSelected : [])
    }

    @ViewBuilder
    private func itemContent(
        item: RadialMenuItem,
        label: String,
        isFocused: Bool,
        isHighlighted: Bool,
        labelSide: RadialMenuLayout.LabelSide
    ) -> some View {
        let orb = Image(systemName: item.glyph)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isHighlighted ? Color(nsColor: .windowBackgroundColor) : .primary)
            .frame(width: Self.orbSize, height: Self.orbSize)
            .background {
                if isHighlighted {
                    Circle().fill(Color.primary)
                }
            }
            .glassEffect(.regular.interactive(), in: Circle())
            .overlay(
                Circle().strokeBorder(
                    Color.primary.opacity(isHighlighted ? 0.55 : (isFocused ? 0.35 : 0.14)),
                    lineWidth: isHighlighted ? 1.5 : 1
                )
            )
            .shadow(color: .black.opacity(isHighlighted ? 0.24 : 0.12), radius: isHighlighted ? 8 : 5, y: 2)

        let caption = Text(label)
            .font(.system(size: 11, weight: isHighlighted ? .semibold : .medium))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(isHighlighted ? .primary : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .glassEffect(.regular, in: Capsule())
            .shadow(color: .black.opacity(0.1), radius: 4, y: 1)

        switch labelSide {
        case .top, .bottom:
            ZStack {
                orb
                caption.offset(y: labelSide == .top ? -30 : 30)
            }
        case .left, .right:
            let isLeft = labelSide == .left
            ZStack {
                orb
                HStack(spacing: 0) {
                    if isLeft {
                        caption
                            .offset(x: -Self.orbSize / 2 - 6)
                    } else {
                        caption
                            .offset(x: Self.orbSize / 2 + 6)
                    }
                }
                .frame(width: 0, alignment: isLeft ? .trailing : .leading)
            }
        }
    }
}

/// The panel for the menu. It can be the key window, so it reads the keys, but it does not activate the app.
final class RadialMenuPanel: NSPanel {
    var onKey: ((RadialMenuKey) -> Void)?

    init() {
        let size = RadialMenuView.side
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Transparent padding around the menu may cross the menu bar or Dock while the icons stay centered on Sprout.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func keyDown(with event: NSEvent) {
        if let key = RadialMenuKey(keyCode: event.keyCode, shift: event.modifierFlags.contains(.shift)) {
            onKey?(key)
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onKey?(.close) }
}

/// Opens and closes the menu for the companion (D-021). It keeps no timer.
// DEFAULT: D-093
@MainActor
public final class RadialMenuController: NSObject, NSWindowDelegate {
    private let companion: CompanionPanelController
    private let experiences: [any InsightExperience]
    private let contextProvider: () -> InsightContext?
    private let panel = RadialMenuPanel()
    private var stateTask: Task<Void, Never>?
    private var companionMoveObserver: (any NSObjectProtocol)?
    private var dragState: (startMouse: NSPoint, startOrigin: NSPoint)?
    public private(set) var model: RadialMenuModel?

    /// The user chose an experience. The menu is already closed.
    public var onChoose: ((String) -> Void)?
    /// A click in the Asleep state calls this before the menu opens (D-021).
    public var onWake: (() -> Void)?
    /// The menu closed. The app puts the companion back in its real state.
    public var onClose: (() -> Void)?

    public init(companion: CompanionPanelController, experiences: [any InsightExperience],
                contextProvider: @escaping () -> InsightContext?) {
        self.companion = companion
        self.experiences = experiences.sorted { $0.menuOrder < $1.menuOrder }
        self.contextProvider = contextProvider
        super.init()
        panel.delegate = self
        panel.onKey = { [weak self] key in self?.model?.handle(key) }
    }

    public var isOpen: Bool { model != nil }
    var menuPanel: RadialMenuPanel { panel }

    /// The companion was clicked. A second click closes the menu.
    public func companionClicked() {
        if isOpen { close(); return }
        if companion.state == .asleep { onWake?() }
        open()
    }

    public func open() {
        guard model == nil, !experiences.isEmpty else { return }
        let frame = companion.panel.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        // DEFAULT: D-093
        let bounds = (companion.panel.screen ?? NSScreen.main)?.visibleFrame
        let ringRadius = max(92, frame.width / 2 + 44)
        let layout = RadialMenuLayout.bubbleLayout(count: experiences.count, companionCenter: center,
                                                   bounds: bounds, radius: ringRadius)
        let items = experiences.map { RadialMenuItem(id: $0.id, name: $0.displayName, glyph: $0.glyph) }
        let model = RadialMenuModel(items: items, offsets: layout.offsets,
                                    labelSides: layout.labelSides, companionSize: frame.size)
        model.onChoose = { [weak self] id in self?.choose(id) }
        model.onClose = { [weak self] in self?.close() }
        model.onCompanionDragChanged = { [weak self] in self?.handleCompanionDragChanged() }
        model.onCompanionDragEnded = { [weak self] in self?.dragState = nil }
        self.model = model

        let size = RadialMenuView.side
        let targetFrame = NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                 width: size.width, height: size.height)
        let hosting = NSHostingView(rootView: RadialMenuView(model: model))
        hosting.sizingOptions = []   // D-086: a fixed size, no layout loop
        panel.contentView = hosting
        panel.setFrame(targetFrame, display: false)
        panel.makeKeyAndOrderFront(nil)
        observeCompanionMove()
        syncModelCenter()
        loadStates(into: model)
    }

    private func handleCompanionDragChanged() {
        let mouse = NSEvent.mouseLocation
        let start = dragState ?? (mouse, companion.panel.frame.origin)
        dragState = start
        let next = NSPoint(
            x: start.startOrigin.x + (mouse.x - start.startMouse.x),
            y: start.startOrigin.y + (mouse.y - start.startMouse.y)
        )
        companion.panel.setFrameOrigin(next)
        companionDidMove()
    }

    private func observeCompanionMove() {
        stopObservingCompanionMove()
        companionMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: companion.panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.companionDidMove() }
        }
    }

    private func stopObservingCompanionMove() {
        if let companionMoveObserver {
            NotificationCenter.default.removeObserver(companionMoveObserver)
            self.companionMoveObserver = nil
        }
    }

    /// Moves the open radial menu and recalculates edge-arc offsets whenever Sprout moves.
    func companionDidMove() {
        guard let model else { return }
        let frame = companion.panel.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let bounds = (companion.panel.screen ?? NSScreen.main)?.visibleFrame
        let ringRadius = max(92, frame.width / 2 + 44)
        let layout = RadialMenuLayout.bubbleLayout(count: experiences.count, companionCenter: center,
                                                   bounds: bounds, radius: ringRadius)
        model.companionSize = frame.size
        model.offsets = layout.offsets
        model.labelSides = layout.labelSides
        let size = RadialMenuView.side
        panel.setFrameOrigin(NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
        syncModelCenter()
    }

    private func syncModelCenter() {
        guard let model else { return }
        let companionFrame = companion.panel.frame
        let menuFrame = panel.frame
        model.center = CGPoint(x: companionFrame.midX - menuFrame.minX, y: menuFrame.maxY - companionFrame.midY)
    }

    public func windowDidMove(_ notification: Notification) {
        syncModelCenter()
    }

    public func close() {
        guard model != nil else { return }
        stopObservingCompanionMove()
        dragState = nil
        stateTask?.cancel()
        stateTask = nil
        model = nil
        panel.orderOut(nil)
        onClose?()
        // No hosting view at idle (D-086). Free it one run loop turn later, so a tap handler never frees its own view.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.model == nil else { return }
            self.panel.contentView = nil
        }
    }

    private func choose(_ id: String) {
        close()
        onChoose?(id)
    }

    /// Reads the state of each experience one time, then updates the dimming.
    private func loadStates(into model: RadialMenuModel) {
        guard let context = contextProvider() else { return }
        let experiences = experiences
        stateTask = Task { [weak model] in
            var states: [String: ExperienceState] = [:]
            for experience in experiences {
                if Task.isCancelled { return }
                states[experience.id] = await experience.state(in: context)
            }
            if !Task.isCancelled { model?.setStates(states) }
        }
    }

    /// The user clicked another window.
    public func windowDidResignKey(_ notification: Notification) {
        close()
    }
}
