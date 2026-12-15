import AppKit
import SpriteKit

/// RGB color that can be blended between two poses.
struct RGB: Equatable {
    var r: CGFloat, g: CGFloat, b: CGFloat

    init(_ hex: UInt32) {
        r = CGFloat((hex >> 16) & 0xFF) / 255
        g = CGFloat((hex >> 8) & 0xFF) / 255
        b = CGFloat(hex & 0xFF) / 255
    }

    var color: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }

    func blended(to other: RGB, _ t: CGFloat) -> RGB {
        var result = self
        result.r += (other.r - r) * t
        result.g += (other.g - g) * t
        result.b += (other.b - b) * t
        return result
    }
}

/// Everything that differs between states. Points use the SVG mock-up space (96 x 96, y down).
struct SproutPose {
    var stemControl: CGPoint
    var stemTop: CGPoint
    var leafBase: CGPoint
    /// Clockwise degrees on screen. 0 is the open leaf of the Normal mock-up.
    var leftLeafAngle: CGFloat
    var rightLeafAngle: CGFloat
    var leafColor: RGB
    var potColor: RGB
    var flowerScale: CGFloat
    /// Alpha of the marks: tilde, sparkles, "z z". Scattered has no mark, only its leaf pose and fast sway.
    var markAlpha: [CGFloat]
    /// Alpha of the pot facial expressions: normal, drifting, scattered, social, asleep.
    var faceAlpha: [CGFloat]

    static func target(for state: CompanionState) -> SproutPose {
        switch state {
        case .normal:
            SproutPose(stemControl: CGPoint(x: 48, y: 51), stemTop: CGPoint(x: 48, y: 40), leafBase: CGPoint(x: 48, y: 42),
                       leftLeafAngle: 0, rightLeafAngle: 0, leafColor: RGB(0x5DBB63), potColor: RGB(0xC8724F),
                       flowerScale: 0, markAlpha: [0, 0, 0], faceAlpha: [1, 0, 0, 0, 0])
        case .drifting:
            SproutPose(stemControl: CGPoint(x: 50, y: 50), stemTop: CGPoint(x: 58, y: 44), leafBase: CGPoint(x: 58, y: 44),
                       leftLeafAngle: -55, rightLeafAngle: 65, leafColor: RGB(0x8DAA5A), potColor: RGB(0xC8724F),
                       flowerScale: 0, markAlpha: [1, 0, 0], faceAlpha: [0, 1, 0, 0, 0])
        case .scattered:
            SproutPose(stemControl: CGPoint(x: 46, y: 52), stemTop: CGPoint(x: 48, y: 40), leafBase: CGPoint(x: 48, y: 42),
                       leftLeafAngle: 22, rightLeafAngle: 32, leafColor: RGB(0x5DBB63), potColor: RGB(0xC8724F),
                       flowerScale: 0, markAlpha: [0, 0, 0], faceAlpha: [0, 0, 1, 0, 0])
        case .social:
            SproutPose(stemControl: CGPoint(x: 48, y: 48), stemTop: CGPoint(x: 48, y: 34), leafBase: CGPoint(x: 48, y: 46),
                       leftLeafAngle: -24, rightLeafAngle: 24, leafColor: RGB(0x4FC768), potColor: RGB(0xC8724F),
                       flowerScale: 1, markAlpha: [0, 1, 0], faceAlpha: [0, 0, 0, 1, 0])
        case .asleep:
            SproutPose(stemControl: CGPoint(x: 48, y: 52), stemTop: CGPoint(x: 48, y: 42), leafBase: CGPoint(x: 48, y: 44),
                       leftLeafAngle: 62, rightLeafAngle: -62, leafColor: RGB(0x5E8F62), potColor: RGB(0xA9654C),
                       flowerScale: 0, markAlpha: [0, 0, 1], faceAlpha: [0, 0, 0, 0, 1])
        }
    }

    func blended(to other: SproutPose, _ t: CGFloat) -> SproutPose {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: mix(a.x, b.x), y: mix(a.y, b.y)) }
        return SproutPose(
            stemControl: mix(stemControl, other.stemControl),
            stemTop: mix(stemTop, other.stemTop),
            leafBase: mix(leafBase, other.leafBase),
            leftLeafAngle: mix(leftLeafAngle, other.leftLeafAngle),
            rightLeafAngle: mix(rightLeafAngle, other.rightLeafAngle),
            leafColor: leafColor.blended(to: other.leafColor, t),
            potColor: potColor.blended(to: other.potColor, t),
            flowerScale: mix(flowerScale, other.flowerScale),
            markAlpha: zip(markAlpha, other.markAlpha).map { mix($0, $1) },
            faceAlpha: zip(faceAlpha, other.faceAlpha).map { mix($0, $1) }
        )
    }
}

/// The Sprout companion (design/companion-concepts.md, Concept C), built from SpriteKit shapes.
/// It has no text node and no number. It draws in SVG space (y down) inside a flipped root node.
final class SproutScene: SKScene {
    static let side: CGFloat = 96
    static let outline = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    // DEFAULT: D-085
    static let transitionSeconds: TimeInterval = 0.45
    static let burstClickThreshold = 5
    static let burstWindowSeconds: TimeInterval = 1.5

    private(set) var state: CompanionState = .normal
    /// Called when the scene pauses or resumes itself, so the view can stop its render loop (D-040).
    /// Called at each `setState`, so the view can lower its frame rate for slow states.
    var onStateChange: ((CompanionState) -> Void)?
    var onPauseChange: ((Bool) -> Void)?

    private static let pivotCenter = CGPoint(x: 48, y: 60)

    private let root = SKNode()
    private let pivot = SKNode()
    private let content = SKNode()
    private let stem = SKShapeNode()
    private let stemGroup = SKEffectNode()
    private let potGroup = SKEffectNode()
    private let potBody = SKShapeNode()
    private let potRim = SKShapeNode()
    private let leafSway = SKNode()
    private let leftLeaf = SKNode()
    private let rightLeaf = SKNode()
    private var leafShapes: [SKShapeNode] = []
    let flower = SKEffectNode()
    /// Marks in the order of `SproutPose.markAlpha`.
    private(set) var marks: [SKEffectNode] = []
    /// Expressions on the pot in the order of `SproutPose.faceAlpha`: normal, drifting, scattered, social, asleep.
    private(set) var faces: [SKEffectNode] = []
    private var markMotion: [SKNode] = []

    private var pose = SproutPose.target(for: .normal)
    private var transition: (from: SproutPose, to: SproutPose, start: TimeInterval?)?
    private var recentClickTimes: [TimeInterval] = []

    override init(size: CGSize) {
        super.init(size: size)
        scaleMode = .aspectFill
        backgroundColor = .clear
        buildNodes()
        applyPose(pose)
        startIdleMotion(for: .normal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: State

    var sceneRootPosition: CGPoint { root.position }
    var pivotPosition: CGPoint { pivot.position }
    var pivotRotation: CGFloat { pivot.zRotation }

    /// Moves to `newState`. `animated: false` jumps to the final pose and settles at once.
    func setState(_ newState: CompanionState, animated: Bool = true) {
        state = newState
        onStateChange?(newState)
        root.removeAction(forKey: Self.noticeKey)
        root.position = CGPoint(x: 0, y: Self.side)
        root.zRotation = 0
        pivot.removeAction(forKey: Self.clickKey)
        pivot.removeAction(forKey: Self.burstKey)
        pivot.position = Self.pivotCenter
        pivot.zRotation = 0
        stopIdleMotion()
        setScenePaused(false)
        let target = SproutPose.target(for: newState)
        if animated {
            transition = (pose, target, nil)
        } else {
            transition = nil
            pose = target
            applyPose(target)
            settle()
        }
    }

    /// A short hop for a click (D-021). Clicking rapidly triggers a burst spin and sparkles.
    // DEFAULT: D-093
    func playClickReaction(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        recentClickTimes = recentClickTimes.filter { time - $0 <= Self.burstWindowSeconds && time >= $0 }
        recentClickTimes.append(time)
        if recentClickTimes.count >= Self.burstClickThreshold {
            recentClickTimes = []
            playBurstReaction()
            return
        }

        guard !isPlayingBurst else { return }
        let hop = SKAction.sequence([
            .moveTo(y: Self.pivotCenter.y - 5, duration: 0.1),
            .moveTo(y: Self.pivotCenter.y, duration: 0.1),
        ])
        pivot.removeAction(forKey: Self.clickKey)
        pivot.zRotation = 0
        pivot.run(hop, withKey: Self.clickKey)
    }

    private static let clickKey = "click"
    private static let noticeKey = "notice"
    private static let burstKey = "burst"

    var isPlayingBurst: Bool { pivot.action(forKey: Self.burstKey) != nil }

    private func playBurstReaction() {
        let dance = SKAction.sequence([
            .group([.moveTo(y: Self.pivotCenter.y - 6, duration: 0.12), .rotate(toAngle: Self.radians(-7), duration: 0.12)]),
            .group([.moveTo(y: Self.pivotCenter.y, duration: 0.12), .rotate(toAngle: Self.radians(7), duration: 0.12)]),
            .group([.moveTo(y: Self.pivotCenter.y - 4, duration: 0.12), .rotate(toAngle: Self.radians(-5), duration: 0.12)]),
            .group([.moveTo(y: Self.pivotCenter.y, duration: 0.14), .rotate(toAngle: 0, duration: 0.14)]),
        ])
        pivot.removeAction(forKey: Self.clickKey)
        pivot.removeAction(forKey: Self.burstKey)
        pivot.run(dance, withKey: Self.burstKey)

        let starFill = NSColor(srgbRed: 1, green: 0xC8 / 255, blue: 0x3D / 255, alpha: 1)
        let offsets: [(CGFloat, CGFloat)] = [(-24, -12), (-14, -18), (0, -20), (14, -18), (24, -12)]
        for (dx, dy) in offsets {
            let path = CGMutablePath()
            Self.addStar(to: path, cx: 0, cy: 0, r: 4.5)
            let star = SKShapeNode(path: path)
            star.position = CGPoint(x: 48, y: 36)
            star.fillColor = starFill
            styleStroke(star, width: 0.9)
            content.addChild(star)
            let pop = SKAction.sequence([
                .group([
                    .moveBy(x: dx, y: dy, duration: 0.45),
                    .rotate(byAngle: .pi, duration: 0.45),
                    .fadeOut(withDuration: 0.45),
                ]),
                .removeFromParent(),
            ])
            star.run(pop)
        }
    }

    /// The nudge notice motion (design/experiences.md Section 9): a side-to-side wobble that takes 1.5 s.
    /// It plays only in the Drifting state. A new state ends it.
    // DEFAULT: D-108
    static let noticeSeconds: TimeInterval = 1.5

    var isPlayingNotice: Bool { root.action(forKey: Self.noticeKey) != nil }
    var noticeDuration: TimeInterval? { root.action(forKey: Self.noticeKey)?.duration }

    func playNotice() {
        guard state == .drifting else { return }
        let wobble = SKAction.sequence([
            .moveTo(x: 5, duration: 0.15),
            .moveTo(x: -5, duration: 0.3),
            .moveTo(x: 4, duration: 0.3),
            .moveTo(x: -4, duration: 0.3),
            .moveTo(x: 0, duration: 0.45),
        ])
        root.removeAction(forKey: Self.noticeKey)
        root.run(wobble, withKey: Self.noticeKey)
    }

    /// The transition runs in `update`, so it needs no closure and stops when the scene pauses.
    override func update(_ currentTime: TimeInterval) {
        guard var running = transition else { return }
        let start = running.start ?? currentTime
        running.start = start
        let t = min(1, (currentTime - start) / Self.transitionSeconds)
        let eased = t * t * (3 - 2 * t)
        pose = running.from.blended(to: running.to, CGFloat(eased))
        applyPose(pose)
        if t >= 1 {
            transition = nil
            settle()
        } else {
            transition = running
        }
    }

    private func settle() {
        if state == .asleep {
            setScenePaused(true) // D-040
        } else {
            startIdleMotion(for: state)
        }
    }

    private func setScenePaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        onPauseChange?(paused)
    }

    // MARK: Drawing

    private func buildNodes() {
        root.position = CGPoint(x: 0, y: Self.side)
        root.yScale = -1
        addChild(root)

        pivot.position = Self.pivotCenter
        root.addChild(pivot)
        content.position = CGPoint(x: -Self.pivotCenter.x, y: -Self.pivotCenter.y)
        pivot.addChild(content)

        let shadow = SKShapeNode(ellipseOf: CGSize(width: 40, height: 6))
        shadow.position = CGPoint(x: 48, y: 88)
        shadow.fillColor = NSColor.black.withAlphaComponent(0.18)
        shadow.lineWidth = 0
        content.addChild(shadow)

        styleStroke(stem, width: 2.5)
        stem.fillColor = .clear
        stemGroup.shouldRasterize = true
        stemGroup.addChild(stem)
        content.addChild(stemGroup)

        content.addChild(leafSway)
        for (leaf, direction) in [(leftLeaf, CGFloat(-1)), (rightLeaf, 1)] {
            let shape = SKShapeNode(path: Self.leafPath(direction: direction))
            styleStroke(shape, width: 2)
            let vein = SKShapeNode(path: Self.veinPath(direction: direction))
            vein.strokeColor = Self.outline.withAlphaComponent(0.5)
            vein.lineWidth = 1
            leaf.addChild(shape)
            leaf.addChild(vein)
            leafShapes.append(shape)
            leafSway.addChild(leaf)
        }

        buildFlower()
        buildPot()
        buildFaces()
        buildMarks()
    }

    private func styleStroke(_ node: SKShapeNode, width: CGFloat) {
        node.strokeColor = Self.outline
        node.lineWidth = width
        node.lineCap = .round
        node.lineJoin = .round
    }

    private static func leafPath(direction: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: .zero)
        path.addQuadCurve(to: CGPoint(x: 28 * direction, y: -10), control: CGPoint(x: 14 * direction, y: -18))
        path.addQuadCurve(to: .zero, control: CGPoint(x: 18 * direction, y: 4))
        path.closeSubpath()
        return path
    }

    private static func veinPath(direction: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: .zero)
        path.addQuadCurve(to: CGPoint(x: 22 * direction, y: -9), control: CGPoint(x: 12 * direction, y: -8))
        return path
    }

    private func buildFlower() {
        flower.shouldRasterize = true
        flower.position = CGPoint(x: 48, y: 31)
        for index in 0..<5 {
            let holder = SKNode()
            holder.zRotation = CGFloat(index) * 2 * .pi / 5
            let petal = SKShapeNode(ellipseOf: CGSize(width: 7.2, height: 12))
            petal.position = CGPoint(x: 0, y: -6)
            petal.fillColor = NSColor(srgbRed: 1, green: 0xB6 / 255, blue: 0xC9 / 255, alpha: 1)
            styleStroke(petal, width: 1)
            holder.addChild(petal)
            flower.addChild(holder)
        }
        let center = SKShapeNode(circleOfRadius: 3)
        center.fillColor = NSColor(srgbRed: 1, green: 0xC8 / 255, blue: 0x3D / 255, alpha: 1)
        styleStroke(center, width: 1)
        flower.addChild(center)
        content.addChild(flower)
    }

    private func buildPot() {
        let body = CGMutablePath()
        body.move(to: CGPoint(x: 30, y: 66))
        body.addLine(to: CGPoint(x: 66, y: 66))
        body.addLine(to: CGPoint(x: 62, y: 86))
        body.addQuadCurve(to: CGPoint(x: 34, y: 86), control: CGPoint(x: 48, y: 89))
        body.closeSubpath()
        potBody.path = body
        styleStroke(potBody, width: 2.5)
        potRim.path = CGPath(roundedRect: CGRect(x: 27, y: 60, width: 42, height: 9), cornerWidth: 3, cornerHeight: 3, transform: nil)
        styleStroke(potRim, width: 2.5)
        let shine = CGMutablePath()
        shine.move(to: CGPoint(x: 36, y: 72))
        shine.addLine(to: CGPoint(x: 37, y: 82))
        let shineNode = SKShapeNode(path: shine)
        shineNode.strokeColor = NSColor.white.withAlphaComponent(0.35)
        shineNode.lineWidth = 2
        shineNode.lineCap = .round
        potGroup.shouldRasterize = true
        potGroup.addChild(potBody)
        potGroup.addChild(potRim)
        potGroup.addChild(shineNode)
        content.addChild(potGroup)
    }

    private func buildFaces() {
        let ink = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)

        func makeFace(_ build: (SKEffectNode) -> Void) -> SKEffectNode {
            let face = SKEffectNode()
            face.shouldRasterize = true
            build(face)
            return face
        }

        func addEyeDot(to parent: SKNode, x: CGFloat, y: CGFloat, r: CGFloat) {
            let dot = SKShapeNode(circleOfRadius: r)
            dot.position = CGPoint(x: x, y: y)
            dot.fillColor = ink
            dot.lineWidth = 0
            parent.addChild(dot)
        }

        func addStroke(to parent: SKNode, width: CGFloat = 1.65, color: NSColor = ink, build: (CGMutablePath) -> Void) {
            let path = CGMutablePath()
            build(path)
            let node = SKShapeNode(path: path)
            node.strokeColor = color
            node.fillColor = .clear
            node.lineWidth = width
            node.lineCap = .round
            node.lineJoin = .round
            parent.addChild(node)
        }

        // 0: Normal — cute round eyes and smile (DEC-20).
        let normal = makeFace { face in
            addEyeDot(to: face, x: 42.5, y: 76.2, r: 2.0)
            addEyeDot(to: face, x: 53.5, y: 76.2, r: 2.0)
            addStroke(to: face) { p in
                p.move(to: CGPoint(x: 45.2, y: 79.4))
                p.addQuadCurve(to: CGPoint(x: 50.8, y: 79.4), control: CGPoint(x: 48, y: 83.2))
            }
        }

        // 1: Drifting — relaxed half-lidded eyes and soft wavy mouth.
        let drifting = makeFace { face in
            addStroke(to: face, width: 1.6) { p in
                p.move(to: CGPoint(x: 40.3, y: 76.2))
                p.addQuadCurve(to: CGPoint(x: 44.7, y: 76.2), control: CGPoint(x: 42.5, y: 77.7))
                p.move(to: CGPoint(x: 51.3, y: 76.2))
                p.addQuadCurve(to: CGPoint(x: 55.7, y: 76.2), control: CGPoint(x: 53.5, y: 77.7))
            }
            addStroke(to: face, width: 1.55) { p in
                p.move(to: CGPoint(x: 45.4, y: 80.5))
                p.addQuadCurve(to: CGPoint(x: 48, y: 80.5), control: CGPoint(x: 46.7, y: 79.4))
                p.addQuadCurve(to: CGPoint(x: 50.6, y: 80.5), control: CGPoint(x: 49.3, y: 81.6))
            }
        }

        // 2: Scattered — wide eyes with highlights and small surprised "o" mouth.
        let scattered = makeFace { face in
            for (ex, hx) in [(CGFloat(42), CGFloat(42.7)), (54, 54.7)] {
                addEyeDot(to: face, x: ex, y: 75.8, r: 2.35)
                let sparkle = SKShapeNode(circleOfRadius: 0.7)
                sparkle.position = CGPoint(x: hx, y: 75.1)
                sparkle.fillColor = .white
                sparkle.lineWidth = 0
                face.addChild(sparkle)
            }
            let mouth = SKShapeNode(circleOfRadius: 1.55)
            mouth.position = CGPoint(x: 48, y: 81.2)
            mouth.strokeColor = ink
            mouth.fillColor = .clear
            mouth.lineWidth = 1.6
            face.addChild(mouth)
        }

        // 3: Social — joyful squint eyes, rosy cheeks, and wide smile.
        let social = makeFace { face in
            for cx in [CGFloat(38.8), 57.2] {
                let cheek = SKShapeNode(ellipseOf: CGSize(width: 3.4, height: 2.0))
                cheek.position = CGPoint(x: cx, y: 78.8)
                cheek.fillColor = NSColor(srgbRed: 0xF4 / 255, green: 0x8F / 255, blue: 0xB1 / 255, alpha: 0.65)
                cheek.lineWidth = 0
                face.addChild(cheek)
            }
            addStroke(to: face, width: 1.65) { p in
                p.move(to: CGPoint(x: 40, y: 77))
                p.addQuadCurve(to: CGPoint(x: 45, y: 77), control: CGPoint(x: 42.5, y: 73.8))
                p.move(to: CGPoint(x: 51, y: 77))
                p.addQuadCurve(to: CGPoint(x: 56, y: 77), control: CGPoint(x: 53.5, y: 73.8))
            }
            addStroke(to: face, width: 1.7) { p in
                p.move(to: CGPoint(x: 44.2, y: 79))
                p.addQuadCurve(to: CGPoint(x: 51.8, y: 79), control: CGPoint(x: 48, y: 84))
            }
        }

        // 4: Asleep — peaceful closed eyes and tiny calm mouth.
        let asleep = makeFace { face in
            addStroke(to: face, width: 1.6) { p in
                p.move(to: CGPoint(x: 40.2, y: 76.4))
                p.addQuadCurve(to: CGPoint(x: 44.8, y: 76.4), control: CGPoint(x: 42.5, y: 78.6))
                p.move(to: CGPoint(x: 51.2, y: 76.4))
                p.addQuadCurve(to: CGPoint(x: 55.8, y: 76.4), control: CGPoint(x: 53.5, y: 78.6))
            }
            let mouth = SKShapeNode(circleOfRadius: 1.1)
            mouth.position = CGPoint(x: 48, y: 81)
            mouth.strokeColor = ink
            mouth.fillColor = .clear
            mouth.lineWidth = 1.4
            face.addChild(mouth)
        }

        faces = [normal, drifting, scattered, social, asleep]
        faces.forEach(content.addChild)
    }

    private func buildMarks() {
        let tilde = CGMutablePath()
        tilde.move(to: CGPoint(x: 20, y: 30))
        tilde.addQuadCurve(to: CGPoint(x: 26, y: 30), control: CGPoint(x: 23, y: 27))
        tilde.addQuadCurve(to: CGPoint(x: 32, y: 30), control: CGPoint(x: 29, y: 33))

        let sparks = CGMutablePath()
        for (cx, cy, r) in [(CGFloat(18), CGFloat(22), CGFloat(4)), (80, 22, 5), (84, 62, 3)] {
            Self.addStar(to: sparks, cx: cx, cy: cy, r: r)
        }
        let zz = CGMutablePath()
        Self.addZ(to: zz, x: 64, y: 23, size: 8)
        Self.addZ(to: zz, x: 73, y: 16, size: 6)

        marks = [
            makeMark(stroked: tilde, haloed: true, fill: nil),
            makeMark(stroked: sparks, haloed: false, fill: NSColor(srgbRed: 1, green: 0xC8 / 255, blue: 0x3D / 255, alpha: 1)),
            makeMark(stroked: zz, haloed: true, fill: nil),
        ]
        marks.forEach(content.addChild)
    }

    /// A mark is a parent (alpha from the pose) and a motion child (idle animation).
    private func makeMark(stroked path: CGPath, haloed: Bool, fill: NSColor?) -> SKEffectNode {
        let mark = SKEffectNode()
        mark.shouldRasterize = true
        let motion = SKNode()
        if haloed {
            let halo = SKShapeNode(path: path)
            halo.strokeColor = NSColor.white.withAlphaComponent(0.85)
            halo.lineWidth = 4.3
            halo.lineCap = .round
            halo.lineJoin = .round
            motion.addChild(halo)
        }
        let line = SKShapeNode(path: path)
        styleStroke(line, width: haloed ? 1.8 : 0.8)
        if let fill { line.fillColor = fill }
        motion.addChild(line)
        mark.addChild(motion)
        markMotion.append(motion)
        return mark
    }

    private static func addStar(to path: CGMutablePath, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let k = r * 0.3
        let points = [(0, -r), (k, -k), (r, 0), (k, k), (0, r), (-k, k), (-r, 0), (-k, -k)]
        for (index, p) in points.enumerated() {
            let point = CGPoint(x: cx + p.0, y: cy + p.1)
            index == 0 ? path.move(to: point) : path.addLine(to: point)
        }
        path.closeSubpath()
    }

    private static func addZ(to path: CGMutablePath, x: CGFloat, y: CGFloat, size: CGFloat) {
        path.move(to: CGPoint(x: x, y: y))
        path.addLine(to: CGPoint(x: x + size, y: y))
        path.addLine(to: CGPoint(x: x, y: y + size))
        path.addLine(to: CGPoint(x: x + size, y: y + size))
    }

    // MARK: Pose

    private func applyPose(_ pose: SproutPose) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 48, y: 62))
        path.addQuadCurve(to: pose.stemTop, control: pose.stemControl)
        stem.path = path

        leafSway.position = pose.leafBase
        leftLeaf.zRotation = Self.radians(pose.leftLeafAngle)
        rightLeaf.zRotation = Self.radians(pose.rightLeafAngle)
        leafShapes.forEach { $0.fillColor = pose.leafColor.color }
        potBody.fillColor = pose.potColor.color
        potRim.fillColor = pose.potColor.color

        flower.setScale(max(pose.flowerScale, 0.001))
        flower.isHidden = pose.flowerScale < 0.01
        for (mark, alpha) in zip(marks, pose.markAlpha) {
            mark.alpha = alpha
            mark.isHidden = alpha < 0.01
        }
        for (face, alpha) in zip(faces, pose.faceAlpha) {
            face.alpha = alpha
            face.isHidden = alpha < 0.01
        }
    }

    private static func radians(_ degrees: CGFloat) -> CGFloat { degrees * .pi / 180 }

    // MARK: Idle motion

    private func stopIdleMotion() {
        leafSway.removeAllActions()
        leafSway.zRotation = 0
        for motion in markMotion {
            motion.removeAllActions()
            motion.position = .zero
            motion.alpha = 1
            motion.setScale(1)
        }
    }

    /// Slow actions only. The view caps the frame rate at 30 (D-040).
    private func startIdleMotion(for state: CompanionState) {
        switch state {
        case .normal:
            sway(degrees: 3, period: 4)
        case .drifting:
            sway(degrees: 1.5, period: 6)
            let drift = SKAction.sequence([
                .group([.moveBy(x: 0, y: -6, duration: 3), .fadeAlpha(to: 0.2, duration: 3)]),
                .group([.move(to: .zero, duration: 0), .fadeAlpha(to: 1, duration: 0)]),
            ])
            markMotion[0].run(.repeatForever(drift))
        case .scattered:
            sway(degrees: 8, period: 0.6)
        case .social:
            sway(degrees: 4, period: 2)
            let twinkle = SKAction.sequence([.scale(to: 0.7, duration: 0.5), .scale(to: 1.1, duration: 0.5)])
            markMotion[1].run(.repeatForever(twinkle))
        case .asleep:
            break
        }
    }

    private func sway(degrees: CGFloat, period: TimeInterval) {
        let angle = Self.radians(degrees)
        let half = period / 2
        let there = SKAction.rotate(toAngle: angle, duration: half / 2, shortestUnitArc: true)
        let back = SKAction.rotate(toAngle: -angle, duration: half, shortestUnitArc: true)
        let home = SKAction.rotate(toAngle: 0, duration: half / 2, shortestUnitArc: true)
        for action in [there, back, home] { action.timingMode = .easeInEaseOut }
        leafSway.run(.repeatForever(.sequence([there, back, home])))
    }
}
