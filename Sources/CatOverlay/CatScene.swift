import Foundation
import Metal
import SceneKit
import UIKit

// MARK: - Look & proportions
//
// A deliberately tiny cat, seven primitives and nothing else: a squashed sphere
// for the loaf body, a smaller sphere for the head, two flattened ellipsoids
// that poke out of the head as rounded ears, a capsule stub tail, two sphere
// paws tucked in front of the face — plus one very flat sphere as a soft blob
// shadow. Everything is flat and matte: `.lambert` shading under a dominant
// ambient light. No textures, no PBR, no real shadows.
//
// The whole silhouette is designed for a straight-down orthographic camera: the
// ears only read because the head sphere clips their inner half, and the paws
// only read because they sit just outside the head's circular outline.

private enum CatLook {
    // Soft grey-beige palette — a shade darker than the parchment behind it so
    // the little silhouette always reads, board tiles or not.
    static let furBody = UIColor(red: 0.720, green: 0.680, blue: 0.620, alpha: 1)
    static let furHead = UIColor(red: 0.770, green: 0.735, blue: 0.675, alpha: 1)
    static let furPaw = UIColor(red: 0.800, green: 0.770, blue: 0.715, alpha: 1)
    static let furEar = UIColor(red: 0.660, green: 0.610, blue: 0.570, alpha: 1)
    static let furTail = UIColor(red: 0.690, green: 0.650, blue: 0.590, alpha: 1)
    static let blob = UIColor(red: 0.235, green: 0.185, blue: 0.130, alpha: 1)
    static let blobOpacity: CGFloat = 0.18

    /// One scene-world unit equals this many screen points (world plane is the
    /// screen plane, so screen mapping stays trivial).
    static let pointsPerUnit: CGFloat = 100
    /// Paw-tip-to-tail-tip length of the model in model units, before `rootScale`.
    static let modelLength: CGFloat = 1.75
    /// Desired on-screen length of the whole cat, in points.
    static let onScreenLength: CGFloat = 46
    /// Uniform scale applied to the cat root so the model hits `onScreenLength`.
    /// One model unit therefore measures `onScreenLength / modelLength` ≈ 26 pt.
    static var rootScale: CGFloat { onScreenLength / pointsPerUnit / modelLength }

    // Head sphere: ear and paw placement are all relative to this.
    static let headRadius: CGFloat = 0.31
    static let headCentre = SCNVector3(0, 0.42, -0.58)
    /// How far an ear's centre sits from the head centre, and at what angle from
    /// straight-out-sideways toward the front.
    static let earOffset: CGFloat = 0.295
    static let earAngle: CGFloat = 32 * .pi / 180
}

/// Motion tuning — all durations in seconds, distances in world units.
private enum CatMotion {
    static let walkSpeed: Float = 0.40          // world units per second (≈40 pt/s)
    static let minLeg: Float = 0.55
    static let maxLeg: Float = 2.10
    static let boundsInset: Float = 0.30        // keeps the cat fully on screen
    static let groomChance: Float = 0.30

    static let bobAmplitude: CGFloat = 0.115    // model units (≈3 pt)
    static let bobHalfPeriod: TimeInterval = 0.30
    static let rollAmplitude: CGFloat = 0.09    // radians
    static let hopHeight: CGFloat = 0.46        // model units (≈12 pt)
}

// MARK: - Primitive helpers

private func matte(_ color: UIColor, lighting: SCNMaterial.LightingModel = .lambert) -> SCNMaterial {
    let material = SCNMaterial()
    material.lightingModel = lighting
    material.diffuse.contents = color
    material.specular.contents = UIColor.black
    material.locksAmbientWithDiffuse = true
    material.isLitPerPixel = false
    material.isDoubleSided = false
    return material
}

// MARK: - Controller

/// Owns the SceneKit scene and the cat's little brain.
///
/// Main-thread only. Every SceneKit action completion is bounced back onto the
/// main queue before it touches any state. There is no per-frame Swift callback:
/// behaviour is a chain of `SCNAction`s whose completion handlers plan the next
/// beat, so a paused scene freezes the brain too.
final class CatSceneController {

    // MARK: Scene graph (13 nodes total: 10 cat + camera + 2 lights)

    let scene = SCNScene()
    private let cameraNode = SCNNode()
    private let cameraLens = SCNCamera()
    private let catRoot = SCNNode()
    private let shadowNode = SCNNode()
    private let bobPivot = SCNNode()
    private let bodyNode = SCNNode()
    private let headPivot = SCNNode()
    private let earLeft = SCNNode()
    private let earRight = SCNNode()
    private let tailNode = SCNNode()
    private let pawLeft = SCNNode()
    private let pawRight = SCNNode()

    // MARK: Action keys

    private enum Key {
        static let beat = "beat"
        static let walk = "walk"
        static let bob = "bob"
        static let settle = "settle"
        static let hop = "hop"
        static let tail = "tail"
        static let groomHead = "groomHead"
        static let groomPaw = "groomPaw"
        static let hopHead = "hopHead"
        static let blobHop = "blobHop"
    }

    /// Rest pose of the front paws (mirrored on x). Sits just outside the head's
    /// circular outline so both paws stay visible from straight above.
    private static let pawRest = SCNVector3(0.175, 0.105, -0.885)
    /// Tail rest rotation: pitched back and up off the body.
    private static let tailRest = SCNVector3(0.62, 0, 0)

    // MARK: Brain state (never read back off the scene graph)

    private var halfWidth: Float = 1.5
    private var halfHeight: Float = 3.0
    private var catPosition = SCNVector3Zero
    private var catYaw: Float = 0
    private var hasPlaced = false
    private var isWalking = false
    private var alive = false
    /// Bumped whenever the brain is stopped or replanned; stale completions bail.
    private var generation = 0

    // MARK: - Construction

    private init() {}

    /// Builds the whole scene. Returns `nil` if anything at all looks wrong so
    /// the overlay can quietly fall back to `EmptyView`.
    static func make() -> CatSceneController? {
        // No Metal device → no SceneKit rendering worth attempting.
        guard MTLCreateSystemDefaultDevice() != nil else { return nil }

        let controller = CatSceneController()
        controller.buildScene()

        // Sanity-check the graph actually assembled the way we expect.
        guard controller.catRoot.parent === controller.scene.rootNode,
              controller.bobPivot.parent === controller.catRoot,
              controller.headPivot.parent === controller.bobPivot,
              controller.bodyNode.geometry != nil,
              controller.headPivot.geometry != nil,
              controller.shadowNode.geometry != nil,
              controller.cameraNode.camera != nil
        else { return nil }

        return controller
    }

    private func buildScene() {
        scene.background.contents = UIColor.clear

        buildCamera()
        buildLights()
        buildCat()

        scene.rootNode.addChildNode(catRoot)
    }

    private func buildCamera() {
        cameraLens.usesOrthographicProjection = true
        // Pin the projection so `orthographicScale` always means half the view
        // height, whatever the aspect ratio.
        cameraLens.projectionDirection = .vertical
        cameraLens.orthographicScale = Double(halfHeight)
        cameraLens.zNear = 0.1
        cameraLens.zFar = 40
        cameraLens.wantsHDR = false
        cameraLens.wantsDepthOfField = false

        cameraNode.camera = cameraLens
        cameraNode.position = SCNVector3(0, 12, 0)
        // Straight down: view direction (0, -1, 0), screen-up == world -Z.
        cameraNode.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        scene.rootNode.addChildNode(cameraNode)
    }

    private func buildLights() {
        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.color = UIColor(red: 1.0, green: 0.98, blue: 0.94, alpha: 1)
        ambient.intensity = 620
        ambient.castsShadow = false
        let ambientNode = SCNNode()
        ambientNode.light = ambient
        scene.rootNode.addChildNode(ambientNode)

        let key = SCNLight()
        key.type = .directional
        key.color = UIColor(red: 1.0, green: 0.96, blue: 0.90, alpha: 1)
        key.intensity = 460
        key.castsShadow = false
        let keyNode = SCNNode()
        keyNode.light = key
        // Travels down and toward +Z, i.e. arrives from above and screen-top.
        // No yaw: a symmetric cat must have symmetrically lit ears.
        keyNode.eulerAngles = SCNVector3(-2.2, 0, 0)
        scene.rootNode.addChildNode(keyNode)
    }

    private func buildCat() {
        catRoot.scale = SCNVector3(Float(CatLook.rootScale), Float(CatLook.rootScale), Float(CatLook.rootScale))

        // --- Blob shadow: a squashed sphere, flat colour, low opacity.
        let blob = SCNSphere(radius: 0.5)
        blob.segmentCount = 28
        blob.firstMaterial = matte(CatLook.blob, lighting: .constant)
        shadowNode.geometry = blob
        shadowNode.scale = SCNVector3(0.98, 0.018, 1.30)
        shadowNode.position = SCNVector3(0, 0.012, -0.10)
        shadowNode.opacity = CatLook.blobOpacity
        shadowNode.renderingOrder = -1
        shadowNode.castsShadow = false
        catRoot.addChildNode(shadowNode)

        // --- Bob pivot: everything that walks, bobs and hops hangs off this.
        bobPivot.position = SCNVector3Zero
        catRoot.addChildNode(bobPivot)

        // --- Body: a loaf. Sphere squashed low and stretched front-to-back.
        let body = SCNSphere(radius: 0.5)
        body.segmentCount = 24
        body.firstMaterial = matte(CatLook.furBody)
        bodyNode.geometry = body
        bodyNode.scale = SCNVector3(0.88, 0.62, 1.0)
        bodyNode.position = SCNVector3(0, 0.31, 0.06)
        bobPivot.addChildNode(bodyNode)

        // --- Head: a smaller ball at the front (-Z is forward).
        let head = SCNSphere(radius: CatLook.headRadius)
        head.segmentCount = 26
        head.firstMaterial = matte(CatLook.furHead)
        headPivot.geometry = head
        headPivot.position = CatLook.headCentre
        bobPivot.addChildNode(headPivot)

        // --- Ears: flattened ellipsoids sunk to the head's equator and pushed
        //     out along a forward diagonal, so the head sphere clips their inner
        //     half and only two rounded lobes survive in the top-down outline.
        let earGeometry = SCNSphere(radius: 0.5)
        earGeometry.segmentCount = 20
        earGeometry.firstMaterial = matte(CatLook.furEar)
        let earAngle = Float(CatLook.earAngle)
        let earOffset = Float(CatLook.earOffset)
        for (node, side) in [(earLeft, Float(-1)), (earRight, Float(1))] {
            node.geometry = earGeometry
            node.scale = SCNVector3(0.42, 0.14, 0.25)
            node.position = SCNVector3(earOffset * cos(earAngle) * side, 0.05,
                                       -earOffset * sin(earAngle))
            // Broad side outward, tipped forward by the same ear angle.
            node.eulerAngles = SCNVector3(0, (Float.pi / 2 - earAngle) * side, 0)
            headPivot.addChildNode(node)
        }

        // --- Tail: a capsule stub pitched back and up.
        let tail = SCNCapsule(capRadius: 0.062, height: 0.60)
        tail.radialSegmentCount = 12
        tail.firstMaterial = matte(CatLook.furTail)
        tailNode.geometry = tail
        tailNode.position = SCNVector3(0, 0.40, 0.52)
        tailNode.eulerAngles = CatSceneController.tailRest
        bobPivot.addChildNode(tailNode)

        // --- Front paws: two little spheres peeking out ahead of the loaf.
        let paw = SCNSphere(radius: 0.105)
        paw.segmentCount = 14
        paw.firstMaterial = matte(CatLook.furPaw)
        let rest = CatSceneController.pawRest
        for (node, side) in [(pawLeft, Float(-1)), (pawRight, Float(1))] {
            node.geometry = paw
            node.position = SCNVector3(rest.x * side, rest.y, rest.z)
            bobPivot.addChildNode(node)
        }
    }

    // MARK: - View

    /// Creates the transparent, non-interactive SceneKit view for this scene.
    func makeView() -> SCNView {
        let view = SCNView(frame: .zero)
        view.scene = scene
        view.pointOfView = cameraNode
        view.backgroundColor = .clear
        view.isOpaque = false
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = false
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 30
        view.rendersContinuously = false
        view.isJitteringEnabled = false
        view.isPlaying = true
        return view
    }

    // MARK: - Lifecycle

    /// Called on every layout pass with the overlay's point size.
    func update(size: CGSize) {
        guard size.width.isFinite, size.height.isFinite,
              size.width >= 1, size.height >= 1 else { return }

        let newHalfWidth = Float(size.width / 2 / CatLook.pointsPerUnit)
        let newHalfHeight = Float(size.height / 2 / CatLook.pointsPerUnit)
        let changed = abs(newHalfWidth - halfWidth) > 0.001 || abs(newHalfHeight - halfHeight) > 0.001
        halfWidth = newHalfWidth
        halfHeight = newHalfHeight
        cameraLens.orthographicScale = Double(halfHeight)

        if !hasPlaced {
            hasPlaced = true
            catPosition = randomPointInBounds()
            catYaw = Float.random(in: -Float.pi ... Float.pi)
            catRoot.position = catPosition
            catRoot.eulerAngles = SCNVector3(0, catYaw, 0)
        } else if changed && !isInBounds(catPosition) {
            // Screen geometry shrank under the cat — snap it back and replan.
            replan(at: clampToBounds(catPosition))
        }
    }

    /// Starts the wander loop. Safe to call repeatedly. Does not touch the
    /// paused flag — the caller owns that, so starting while backgrounded stays
    /// frozen until the scene phase says otherwise.
    func start() {
        guard !alive else { return }
        alive = true
        generation &+= 1
        startTailSwish()
        schedule(after: TimeInterval.random(in: 0.3...1.1), gen: generation) { [weak self] in
            self?.beat()
        }
    }

    /// Stops everything and clears pending actions.
    func stop() {
        guard alive else { return }
        alive = false
        isWalking = false
        generation &+= 1
        for node in [catRoot, bobPivot, headPivot, tailNode, pawLeft, pawRight, shadowNode] {
            node.removeAllActions()
        }
        // Actions were cut mid-flight; adopt wherever the cat actually stands so
        // a later start() plans from the truth rather than a stale destination.
        catPosition = catRoot.position
        catYaw = normalize(catRoot.eulerAngles.y)
        resetPose()
    }

    /// Freezes/thaws every action and animation (used when backgrounding).
    func setPaused(_ paused: Bool) {
        scene.isPaused = paused
    }

    // MARK: - Merge hook

    /// A small, delighted hop. Safe to call at any time, from any state.
    func hop() {
        guard alive, hasPlaced else { return }

        // Bob and hop both drive `bobPivot.position`, so the bob steps aside and
        // is restored when the hop lands.
        bobPivot.removeAction(forKey: Key.bob)
        bobPivot.removeAction(forKey: Key.settle)

        let height = CatMotion.hopHeight
        let up = SCNAction.move(to: SCNVector3(0, Float(height), 0), duration: 0.17)
        up.timingMode = .easeOut
        let down = SCNAction.move(to: SCNVector3Zero, duration: 0.21)
        down.timingMode = .easeIn
        let stretch = SCNAction.scale(to: 1.07, duration: 0.17)
        stretch.timingMode = .easeOut
        let squash = SCNAction.scale(to: 0.94, duration: 0.21)
        squash.timingMode = .easeIn
        let recover = SCNAction.scale(to: 1.0, duration: 0.14)
        recover.timingMode = .easeOut

        let jump = SCNAction.sequence([
            SCNAction.group([up, stretch]),
            SCNAction.group([down, squash]),
            recover
        ])

        let gen = generation
        bobPivot.runAction(jump, forKey: Key.hop) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.alive, self.generation == gen else { return }
                self.bobPivot.position = SCNVector3Zero
                self.bobPivot.scale = SCNVector3(1, 1, 1)
                // Restore the walk cycle, or settle any leftover roll from a
                // bob that the hop interrupted.
                if self.isWalking { self.startBob() } else { self.stopBob() }
            }
        }

        // The blob shadow thins out while the cat is airborne.
        shadowNode.removeAction(forKey: Key.blobHop)
        let dim = SCNAction.fadeOpacity(to: CatLook.blobOpacity * 0.55, duration: 0.17)
        dim.timingMode = .easeOut
        let restore = SCNAction.fadeOpacity(to: CatLook.blobOpacity, duration: 0.21)
        restore.timingMode = .easeIn
        shadowNode.runAction(SCNAction.sequence([dim, restore]), forKey: Key.blobHop)

        // A cheerful little head bounce on top — skipped mid-groom so the two
        // routines never fight over the head's rotation.
        guard headPivot.action(forKey: Key.groomHead) == nil else { return }
        headPivot.removeAction(forKey: Key.hopHead)
        let nodUp = SCNAction.rotateTo(x: -0.16, y: 0, z: 0, duration: 0.17, usesShortestUnitArc: true)
        nodUp.timingMode = .easeOut
        let nodBack = SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: 0.24, usesShortestUnitArc: true)
        nodBack.timingMode = .easeInEaseOut
        headPivot.runAction(SCNAction.sequence([nodUp, nodBack]), forKey: Key.hopHead)
    }

    // MARK: - Brain

    /// One decision: wander somewhere, or stop for a wash.
    private func beat() {
        guard alive else { return }
        // The overlay can start before SwiftUI hands us a real size; retry until
        // the cat has somewhere to stand rather than dropping the loop.
        guard hasPlaced else {
            schedule(after: 0.2, gen: generation) { [weak self] in self?.beat() }
            return
        }
        let gen = generation

        if Float.random(in: 0..<1) < CatMotion.groomChance {
            groom(gen: gen) { [weak self] in
                guard let self else { return }
                self.schedule(after: TimeInterval.random(in: 0.3...1.0), gen: gen) { [weak self] in
                    self?.beat()
                }
            }
        } else {
            walkLeg(gen: gen) { [weak self] in
                guard let self else { return }
                self.schedule(after: TimeInterval.random(in: 0.4...1.6), gen: gen) { [weak self] in
                    self?.beat()
                }
            }
        }
    }

    private func walkLeg(gen: Int, then completion: @escaping () -> Void) {
        let target = pickTarget()
        let dx = target.x - catPosition.x
        let dz = target.z - catPosition.z
        let distance = (dx * dx + dz * dz).squareRoot()

        guard distance > 0.02 else {
            schedule(after: 0.4, gen: gen) { completion() }
            return
        }

        // Model faces -Z, so forward == (-sin yaw, 0, -cos yaw).
        let yaw = atan2(-dx, -dz)
        let turn = abs(shortestDelta(from: catYaw, to: yaw))
        let turnDuration = TimeInterval(0.22 + Double(turn / Float.pi) * 0.5)
        let walkDuration = TimeInterval(min(max(Double(distance / CatMotion.walkSpeed), 0.7), 9.0))

        let rotate = SCNAction.rotateTo(x: 0, y: CGFloat(yaw), z: 0,
                                        duration: turnDuration, usesShortestUnitArc: true)
        rotate.timingMode = .easeInEaseOut
        let move = SCNAction.move(to: target, duration: walkDuration)
        move.timingMode = .easeInEaseOut

        catPosition = target
        catYaw = normalize(yaw)
        isWalking = true
        startBob()

        catRoot.runAction(SCNAction.sequence([rotate, move]), forKey: Key.walk) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.alive, self.generation == gen else { return }
                self.isWalking = false
                self.stopBob()
                completion()
            }
        }
    }

    /// Sit-and-groom: a head tilt plus a few licks of a lifted front paw.
    ///
    /// Continuation is driven by a wait on `catRoot` rather than by the head
    /// action's completion, so an incoming hop can never strand the loop.
    private func groom(gen: Int, then completion: @escaping () -> Void) {
        let side: CGFloat = Bool.random() ? 1 : -1
        let paw = side > 0 ? pawRight : pawLeft

        let settleIn: TimeInterval = 0.42
        let lick: TimeInterval = 0.30
        let lickPairs = 3
        let settleOut: TimeInterval = 0.38
        let total = settleIn + Double(lickPairs) * 2 * lick + settleOut

        let tilt = SCNAction.rotateTo(x: 0.10, y: 0, z: 0.26 * side,
                                      duration: settleIn, usesShortestUnitArc: true)
        tilt.timingMode = .easeInEaseOut
        let lickIn = SCNAction.rotateBy(x: 0.09, y: 0, z: -0.10 * side, duration: lick)
        lickIn.timingMode = .easeInEaseOut
        let lickOut = lickIn.reversed()
        let untilt = SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: settleOut, usesShortestUnitArc: true)
        untilt.timingMode = .easeInEaseOut

        let headRoutine = SCNAction.sequence([
            tilt,
            SCNAction.repeat(SCNAction.sequence([lickIn, lickOut]), count: lickPairs),
            untilt
        ])

        let rest = CatSceneController.pawRest
        let base = SCNVector3(rest.x * Float(side), rest.y, rest.z)
        let lifted = SCNVector3(base.x, base.y + 0.17, base.z - 0.07)
        let higher = SCNVector3(lifted.x, lifted.y + 0.05, lifted.z - 0.03)
        let lift = SCNAction.move(to: lifted, duration: lick)
        lift.timingMode = .easeOut
        let drop = SCNAction.move(to: base, duration: lick)
        drop.timingMode = .easeIn
        let pawRoutine = SCNAction.sequence([
            SCNAction.wait(duration: settleIn),
            lift,
            SCNAction.repeat(SCNAction.sequence([
                SCNAction.move(to: higher, duration: lick),
                SCNAction.move(to: lifted, duration: lick)
            ]), count: 2),
            drop
        ])

        paw.removeAction(forKey: Key.groomPaw)
        paw.runAction(pawRoutine, forKey: Key.groomPaw)
        headPivot.removeAction(forKey: Key.hopHead)
        headPivot.removeAction(forKey: Key.groomHead)
        headPivot.runAction(headRoutine, forKey: Key.groomHead)

        schedule(after: total + 0.05, gen: gen) { completion() }
    }

    // MARK: - Bob / tail

    private func startBob() {
        bobPivot.removeAction(forKey: Key.settle)
        guard bobPivot.action(forKey: Key.hop) == nil else { return }
        bobPivot.removeAction(forKey: Key.bob)
        bobPivot.position = SCNVector3Zero
        // The gait roll is a balanced rotateBy loop; a hop that cut it
        // mid-cycle leaves a residual z-roll, so re-centre before restarting
        // (otherwise repeated merge-hops compound into a visible list).
        bobPivot.eulerAngles = SCNVector3Zero

        let half = CatMotion.bobHalfPeriod
        let up = SCNAction.moveBy(x: 0, y: CatMotion.bobAmplitude, z: 0, duration: half)
        up.timingMode = .easeInEaseOut
        let down = up.reversed()
        let bobCycle = SCNAction.sequence([up, down, up, down])

        let rollRight = SCNAction.rotateBy(x: 0, y: 0, z: CatMotion.rollAmplitude, duration: half)
        rollRight.timingMode = .easeInEaseOut
        let rollLeft = SCNAction.rotateBy(x: 0, y: 0, z: -CatMotion.rollAmplitude * 2, duration: half * 2)
        rollLeft.timingMode = .easeInEaseOut
        let rollBack = SCNAction.rotateBy(x: 0, y: 0, z: CatMotion.rollAmplitude, duration: half)
        rollBack.timingMode = .easeInEaseOut
        let rollCycle = SCNAction.sequence([rollRight, rollLeft, rollBack])

        let gait = SCNAction.group([bobCycle, rollCycle])   // both branches last 4 × half
        bobPivot.runAction(SCNAction.repeatForever(gait), forKey: Key.bob)
    }

    private func stopBob() {
        bobPivot.removeAction(forKey: Key.bob)
        guard bobPivot.action(forKey: Key.hop) == nil else { return }
        let settle = SCNAction.group([
            SCNAction.move(to: SCNVector3Zero, duration: 0.20),
            SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: 0.20, usesShortestUnitArc: true)
        ])
        settle.timingMode = .easeInEaseOut
        bobPivot.runAction(settle, forKey: Key.settle)
    }

    private func startTailSwish() {
        tailNode.removeAction(forKey: Key.tail)
        let swishA = SCNAction.rotateBy(x: 0, y: 0.34, z: 0, duration: 1.15)
        swishA.timingMode = .easeInEaseOut
        let swishB = SCNAction.rotateBy(x: 0, y: -0.68, z: 0, duration: 2.30)
        swishB.timingMode = .easeInEaseOut
        let swishC = SCNAction.rotateBy(x: 0, y: 0.34, z: 0, duration: 1.15)
        swishC.timingMode = .easeInEaseOut
        tailNode.runAction(SCNAction.repeatForever(SCNAction.sequence([swishA, swishB, swishC])),
                           forKey: Key.tail)
    }

    private func resetPose() {
        bobPivot.position = SCNVector3Zero
        bobPivot.eulerAngles = SCNVector3Zero
        bobPivot.scale = SCNVector3(1, 1, 1)
        headPivot.eulerAngles = SCNVector3Zero
        // The swish is a balanced rotateBy loop; cutting it mid-cycle would
        // otherwise leave the tail permanently off-centre.
        tailNode.eulerAngles = CatSceneController.tailRest
        shadowNode.opacity = CatLook.blobOpacity
        let rest = CatSceneController.pawRest
        pawLeft.position = SCNVector3(-rest.x, rest.y, rest.z)
        pawRight.position = rest
    }

    // MARK: - Scheduling

    /// Waits on the scene clock (so pausing the scene pauses the brain), then
    /// hops back to main and runs `body` if nothing has changed underneath us.
    private func schedule(after delay: TimeInterval, gen: Int, body: @escaping () -> Void) {
        catRoot.runAction(SCNAction.wait(duration: max(delay, 0.01)), forKey: Key.beat) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alive, self.generation == gen else { return }
                body()
            }
        }
    }

    /// The screen changed size under the cat: walk it back inside the new bounds
    /// and restart planning from there.
    private func replan(at position: SCNVector3) {
        generation &+= 1
        let gen = generation
        catRoot.removeAction(forKey: Key.walk)
        catRoot.removeAction(forKey: Key.beat)
        catPosition = position
        isWalking = false
        stopBob()
        guard alive else {
            catRoot.position = position
            return
        }
        let recover = SCNAction.move(to: position, duration: 0.4)
        recover.timingMode = .easeInEaseOut
        catRoot.runAction(recover, forKey: Key.walk)
        schedule(after: 0.5, gen: gen) { [weak self] in self?.beat() }
    }

    // MARK: - Geometry helpers

    private var minX: Float { -halfWidth + CatMotion.boundsInset }
    private var maxX: Float { halfWidth - CatMotion.boundsInset }
    private var minZ: Float { -halfHeight + CatMotion.boundsInset }
    private var maxZ: Float { halfHeight - CatMotion.boundsInset }

    private func isInBounds(_ p: SCNVector3) -> Bool {
        p.x >= minX && p.x <= maxX && p.z >= minZ && p.z <= maxZ
    }

    private func clampToBounds(_ p: SCNVector3) -> SCNVector3 {
        SCNVector3(clamp(p.x, minX, maxX), 0, clamp(p.z, minZ, maxZ))
    }

    private func randomPointInBounds() -> SCNVector3 {
        SCNVector3(randomInRange(minX, maxX), 0, randomInRange(minZ, maxZ))
    }

    /// Prefers to keep ambling roughly forward, with the occasional big turn.
    private func pickTarget() -> SCNVector3 {
        let forwardX = -sin(catYaw)
        let forwardZ = -cos(catYaw)

        for _ in 0..<12 {
            var turn = Float.random(in: -1.3...1.3)
            if Float.random(in: 0..<1) < 0.18 {
                turn += Bool.random() ? 2.3 : -2.3
            }
            let distance = Float.random(in: CatMotion.minLeg...CatMotion.maxLeg)
            let c = cos(turn), s = sin(turn)
            let dirX = forwardX * c + forwardZ * s
            let dirZ = -forwardX * s + forwardZ * c
            let candidate = SCNVector3(catPosition.x + dirX * distance, 0, catPosition.z + dirZ * distance)
            if isInBounds(candidate) { return candidate }
        }
        return randomPointInBounds()
    }

    private func randomInRange(_ lo: Float, _ hi: Float) -> Float {
        guard hi > lo else { return (lo + hi) / 2 }
        return Float.random(in: lo...hi)
    }

    private func clamp(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
        guard hi > lo else { return (lo + hi) / 2 }
        return min(max(v, lo), hi)
    }

    private func normalize(_ angle: Float) -> Float {
        var a = angle.truncatingRemainder(dividingBy: 2 * Float.pi)
        if a > Float.pi { a -= 2 * Float.pi }
        if a < -Float.pi { a += 2 * Float.pi }
        return a
    }

    private func shortestDelta(from: Float, to: Float) -> Float {
        normalize(to - from)
    }
}
