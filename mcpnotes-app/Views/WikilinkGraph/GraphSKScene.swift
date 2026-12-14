import SpriteKit

/// SpriteKit scene that renders and animates the wikilink graph as a force-directed layout.
///
/// Hosted by ``GraphSKView`` inside ``WikilinkGraphView`` (**macOS-only**). Each note is a node
/// (gray dot + filename label); each wikilink is a straight white edge between two dots.
///
/// ## Simulation
/// A simple damped, semi-implicit Euler force simulation runs in ``update(_:)`` once per frame while
/// the "temperature" `simAlpha` is above 0.005. Per frame:
/// 1. **Repulsion** (O(n²), every node pair): Coulomb-like force `repulsion / d²` pushing nodes
///    apart (`d²` clamped to ≥ 1 to avoid blow-ups when nodes overlap).
/// 2. **Springs** (every edge): Hooke's law `springK · (d − springRest)` pulling linked nodes
///    toward a rest length of `springRest` points (pushing apart if closer).
/// 3. **Center gravity**: `centerK · (center − position)` toward the scene center, keeping
///    disconnected components from drifting away.
/// 4. **Integration**: `velocity = (velocity + force · simAlpha) · damping`, then
///    `position += velocity`, skipping pinned (dragged) nodes.
/// 5. **Cooling**: `simAlpha *= 0.992`, so a fresh layout (`simAlpha = 1`) settles after roughly
///    660 frames (~11 s at 60 fps) and then stops costing CPU. Dragging a node re-heats it to at
///    least 0.1.
///
/// ## Interaction
/// Pan on a node drags (pins) it; pan on empty space moves the camera. Click selects the nearest
/// node within 40 screen points (or deselects) via ``onTap``. Scroll wheel zooms around the
/// cursor (camera scale 0.125…8). Labels fade out when zoomed out (scale ≥ 1.25) and nodes
/// without any edge fade out at scale ≥ 2.0.
///
/// ## Selection effects
/// The node matching ``selectedID`` turns white with a breathing glow and expanding rings, its
/// edges pulse and carry particles flowing toward its neighbors, and only its and its
/// neighbors' labels stay visible. With nothing selected, a random node "flickers" every 4 s.
///
/// Sprite children are looked up by name: `"glow"`, `"ring0"`…`"ring2"`, `"dot"`, `"lbl"`.
final class GraphSKScene: SKScene {

    /// Repulsion strength between every pair of nodes (force = `repulsion / d²`).
    private let repulsion: Double = 8000
    /// Rest length (scene points) of an edge spring.
    private let springRest: Double = 180
    /// Spring stiffness for edges (force = `springK · (d − springRest)`).
    private let springK: Double = 0.02
    /// Strength of the pull toward the scene center (force = `centerK · offset`).
    private let centerK: Double = 0.02
    /// Per-frame velocity retention factor (friction); 0.78 keeps 78 % of the velocity.
    private let damping: Double = 0.78

    /// Physics state of one note in the simulation.
    private struct SimNode {
        /// The note's id (``NoteMetadata/id``).
        let id: UUID
        /// Displacement applied per frame, in scene points.
        var velocity: CGPoint = .zero
        /// `true` while the user drags the node; pinned nodes ignore forces.
        var isPinned: Bool = false
        /// Root sprite; its `position` is the node's simulated position.
        var sprite: SKNode?
    }

    /// All nodes, in the order of the notes passed to ``load(notes:rawEdges:)``. Edge endpoints
    /// and other index-based state refer to positions in this array.
    private var simNodes: [SimNode] = []
    /// Edges as index pairs into ``simNodes`` (direction = link source → target).
    private var edges: [(from: Int, to: Int)] = []
    /// Simulation "temperature": scales forces each frame and decays by 0.992 per frame.
    /// The simulation is idle when it drops to ≤ 0.005.
    private var simAlpha: Double = 0
    /// One line shape per entry in ``edges`` (same index); paths are rebuilt every simulated frame.
    private var edgeNodes: [SKShapeNode] = []
    /// Particle dots currently animating along each edge (same index as ``edges``); only
    /// non-empty for edges touching the selected node.
    private var edgeParticles: [[SKShapeNode]] = []
    /// Camera used for panning and zooming; its scale is the zoom level (larger = zoomed out).
    private let cam = SKCameraNode()

    /// The highlighted note, kept in sync with ``NoteStore/selectedNoteID`` by the representable.
    /// Setting a different value updates highlight, edge animations and label visibility.
    var selectedID: UUID? { didSet { guard oldValue != selectedID else { return }; syncSelection(oldID: oldValue) } }
    /// Called on click with the nearest node's id, or `nil` when clicking empty space.
    var onTap: ((UUID?) -> Void)?

    /// Index of the node being dragged, or `nil` while panning the camera.
    private var dragNodeIndex: Int?
    /// Camera position at the start of a camera pan.
    private var cameraAnchor: CGPoint = .zero
    /// Whether labels are shown at the current zoom level (camera scale < 1.25).
    private var labelsVisible: Bool = true
    /// Indices of nodes with no edges at all.
    private var isolatedIndices: Set<Int> = []
    /// Whether isolated nodes are shown at the current zoom level (camera scale < 2.0).
    private var isolatedDotsVisible: Bool = true

    // MARK: Lifecycle

    /// Sets a bottom-left anchor point, installs the camera (once) and centers it.
    override func didMove(to view: SKView) {
        anchorPoint = .zero

        if camera == nil {
            addChild(cam)
            camera = cam
        }

        cam.position = CGPoint(x: size.width / 2, y: size.height / 2)
    }

    /// Re-centers the camera when the window (and thus the `.resizeFill` scene) is resized.
    override func didChangeSize(_ oldSize: CGSize) {
        cam.position = CGPoint(x: size.width / 2, y: size.height / 2)
    }

    // MARK: Data

    /// Removes all nodes, edges and particles and stops the simulation and idle flicker.
    /// Called synchronously before an asynchronous reload so stale content disappears at once.
    func clearImmediate() {
        stopIdleFlicker()
        simNodes.forEach { $0.sprite?.removeFromParent() }
        simNodes = []
        edges = []
        simAlpha = 0
        edgeNodes.forEach { $0.removeFromParent() }
        edgeNodes = []
        edgeParticles.forEach { $0.forEach { $0.removeFromParent() } }
        edgeParticles = []
        isolatedIndices = []
        isolatedDotsVisible = true
    }

    /// Replaces the graph with the given notes and links and restarts the simulation.
    ///
    /// Nodes start on a jittered grid (±30 % of a cell) sized to the scene's aspect ratio, with
    /// dots fading in over 2 s and labels over 3 s. Edges whose endpoints aren't both in `notes`
    /// are dropped. Sets `simAlpha` to 1, resets the camera to the center at scale 3
    /// (zoomed out), and re-applies selection and zoom-dependent visibility. Also unpauses
    /// the scene and its view.
    /// - Parameters:
    ///   - notes: All notes to show as nodes.
    ///   - rawEdges: Wikilinks as (source note id, target note id) pairs.
    func load(notes: [NoteMetadata], rawEdges: [(source: UUID, target: UUID)]) {
        isPaused = false
        view?.isPaused = false
        simNodes.forEach { $0.sprite?.removeFromParent() }
        simNodes = []
        edges = []
        simAlpha = 0
        edgeNodes.forEach { $0.removeFromParent() }
        edgeNodes = []
        edgeParticles.forEach { $0.forEach { $0.removeFromParent() } }
        edgeParticles = []

        let n = notes.count
        guard n > 0 else { return }

        let sz = size == .zero ? CGSize(width: 800, height: 600) : size
        let cols = max(1, Int((Double(n) * sz.width / sz.height).squareRoot().rounded()))
        let rows = max(1, Int((Double(n) / Double(cols)).rounded(.up)))
        let cellW = sz.width / Double(cols + 1)
        let cellH = sz.height / Double(rows + 1)

        var idToIdx: [UUID: Int] = [:]
        simNodes = notes.enumerated().map { i, note in
            let x = cellW * Double(i % cols + 1) + Double.random(in: -cellW * 0.3 ... cellW * 0.3)
            let y = cellH * Double(i / cols + 1) + Double.random(in: -cellH * 0.3 ... cellH * 0.3)
            let sprite = makeSprite(note)
            sprite.position = CGPoint(x: x, y: y)
            (sprite.childNode(withName: "dot") as? SKShapeNode).map {
                $0.alpha = 0; $0.run(.fadeIn(withDuration: 2.0))
            }
            (sprite.childNode(withName: "lbl") as? SKLabelNode).map {
                $0.alpha = 0; $0.run(.fadeIn(withDuration: 3.0), withKey: "labelFade")
            }
            addChild(sprite)
            idToIdx[note.id] = i
            return SimNode(id: note.id, sprite: sprite)
        }

        edges = rawEdges.compactMap { e in
            guard let f = idToIdx[e.source], let t = idToIdx[e.target] else { return nil }
            return (from: f, to: t)
        }

        edgeNodes = edges.map { _ in
            let shape = SKShapeNode()
            shape.strokeColor = .white
            shape.lineWidth = 1
            shape.zPosition = -1
            shape.alpha = 0
            shape.run(.fadeAlpha(to: 0.4, duration: 2.0))
            addChild(shape)
            return shape
        }
        edgeParticles = Array(repeating: [], count: edges.count)
        let connected = Set(edges.flatMap { [$0.from, $0.to] })
        isolatedIndices = Set(simNodes.indices).subtracting(connected)
        isolatedDotsVisible = true
        simAlpha = 1.0
        labelsVisible = true
        cam.position = CGPoint(x: sz.width / 2, y: sz.height / 2)
        cam.setScale(3.0)
        syncSelection()
        syncLabelScale()
    }

    /// Shortens a label to at most `limit` characters, preferring to cut at the last space,
    /// and appends "…".
    private func truncated(_ text: String, limit: Int = 30) -> String {
        guard text.count > limit else { return text }
        let prefix = text.prefix(limit)
        if let lastSpace = prefix.lastIndex(of: " ") {
            return String(prefix[..<lastSpace]) + "…"
        }
        return String(prefix) + "…"
    }

    /// Builds a node sprite named after the note's UUID, with children (back to front):
    /// `"glow"` (r 18, hidden), `"ring0"`–`"ring2"` (r 8, hidden; used by ripple/flicker effects),
    /// `"dot"` (r 6, gray) and `"lbl"` (truncated filename, 13 pt, below the dot).
    private func makeSprite(_ note: NoteMetadata) -> SKNode {
        let root = SKNode()
        root.name = note.id.uuidString

        let glow = SKShapeNode(circleOfRadius: 18)
        glow.name = "glow"
        glow.fillColor = .white
        glow.strokeColor = .clear
        glow.lineWidth = 0
        glow.alpha = 0
        glow.zPosition = -1
        root.addChild(glow)

        for i in 0..<3 {
            let ring = SKShapeNode(circleOfRadius: 8)
            ring.name = "ring\(i)"
            ring.fillColor = .clear
            ring.strokeColor = .white
            ring.lineWidth = 1.5
            ring.alpha = 0
            ring.zPosition = -0.5
            root.addChild(ring)
        }

        let dot = SKShapeNode(circleOfRadius: 6)
        dot.name = "dot"
        dot.fillColor = NSColor(white: 0.5, alpha: 1.0)
        dot.strokeColor = .clear
        root.addChild(dot)

        let lbl = SKLabelNode(text: truncated(note.filename))
        lbl.name = "lbl"
        lbl.fontName = NSFont.systemFont(ofSize: 0, weight: .medium).fontName
        lbl.fontSize = 13
        lbl.fontColor = NSColor.white.withAlphaComponent(0.3)
        lbl.position = CGPoint(x: 0, y: -20)
        lbl.horizontalAlignmentMode = .center
        lbl.verticalAlignmentMode = .top
        root.addChild(lbl)

        return root
    }

    /// Starts the repeating "idleFlicker" action: every 4 s, ``flickerRandomNode()``.
    private func startIdleFlicker() {
        let seq = SKAction.sequence([
            .wait(forDuration: 4.0),
            .run { [weak self] in self?.flickerRandomNode() }
        ])
        run(.repeatForever(seq), withKey: "idleFlicker")
    }

    /// Cancels the "idleFlicker" action.
    private func stopIdleFlicker() {
        removeAction(forKey: "idleFlicker")
    }

    /// Ambient effect while nothing is selected: briefly brightens a random node's label for 2 s
    /// and plays a single glow flash and expanding ring on it. No-op when a node is selected.
    private func flickerRandomNode() {
        guard selectedID == nil, !simNodes.isEmpty,
              let node = simNodes.randomElement(),
              let sprite = node.sprite else { return }

        if let lbl = sprite.childNode(withName: "lbl") as? SKLabelNode {
            lbl.removeAction(forKey: "labelFade")
            lbl.fontColor = .white
            lbl.run(.sequence([
                .fadeIn(withDuration: 0.15),
                .wait(forDuration: 2.0),
                .run { [weak self, weak lbl] in
                    guard let self, let lbl else { return }
                    lbl.fontColor = NSColor.white.withAlphaComponent(0.3)
                    lbl.run(.fadeAlpha(to: self.labelsVisible ? 1.0 : 0.0, duration: 0.3), withKey: "labelFade")
                }
            ]), withKey: "labelFlicker")
        }

        if let glow = sprite.childNode(withName: "glow") {
            glow.setScale(1.0)
            glow.alpha = 0
            glow.run(SKAction.sequence([
                SKAction.group([
                    .scale(to: 2.2, duration: 0.5),
                    .sequence([.fadeAlpha(to: 0.22, duration: 0.15), .fadeOut(withDuration: 0.35)])
                ]),
                SKAction.group([.scale(to: 1.0, duration: 0), .fadeOut(withDuration: 0)])
            ]), withKey: "idleGlow")
        }

        if let ring = sprite.childNode(withName: "ring0") {
            ring.setScale(1.0)
            ring.alpha = 0
            ring.run(SKAction.sequence([
                SKAction.group([
                    .scale(to: 4.0, duration: 1.2),
                    .sequence([.fadeAlpha(to: 0.45, duration: 0.1), .fadeOut(withDuration: 1.1)])
                ]),
                SKAction.group([.scale(to: 1.0, duration: 0), .fadeOut(withDuration: 0)])
            ]), withKey: "idleRing")
        }
    }

    /// Selection highlight: a slowly breathing glow plus three rings expanding in a staggered,
    /// endless loop (1 s apart).
    private func startRipple(on sprite: SKNode) {
        if let glow = sprite.childNode(withName: "glow") {
            glow.removeAllActions()
            glow.setScale(1.0)
            glow.alpha = 0.12
            let breathe = SKAction.sequence([
                SKAction.group([.scale(to: 1.5, duration: 2.8), .fadeAlpha(to: 0.20, duration: 2.8)]),
                SKAction.group([.scale(to: 1.0, duration: 2.8), .fadeAlpha(to: 0.12, duration: 2.8)])
            ])
            glow.run(.repeatForever(breathe), withKey: "glow")
        }

        for i in 0..<3 {
            guard let ring = sprite.childNode(withName: "ring\(i)") else { continue }
            ring.removeAllActions()
            ring.setScale(1.0)
            ring.alpha = 0
            let fire = SKAction.sequence([
                SKAction.group([
                    .scale(to: 5.0, duration: 2.2),
                    .sequence([.fadeAlpha(to: 0.7, duration: 0.1), .fadeOut(withDuration: 2.1)])
                ]),
                SKAction.group([.scale(to: 1.0, duration: 0), .fadeOut(withDuration: 0)]),
                .wait(forDuration: 1.0)
            ])
            ring.run(.sequence([.wait(forDuration: Double(i) * 1.0), .repeatForever(fire)]), withKey: "ring")
        }
    }

    /// Stops the selection highlight and fades the glow and rings out.
    private func stopRipple(on sprite: SKNode) {
        sprite.childNode(withName: "glow").map {
            $0.removeAllActions(); $0.run(.fadeOut(withDuration: 0.3))
        }
        for i in 0..<3 {
            guard let ring = sprite.childNode(withName: "ring\(i)") else { continue }
            ring.removeAllActions()
            ring.run(.fadeOut(withDuration: 0.2))
        }
    }

    /// Applies ``selectedID`` to every sprite: dot/label colors, ripple start/stop, idle flicker
    /// (only when nothing is selected), edge animations and label visibility. When isolated
    /// nodes are hidden by zoom, the selected one is faded in and the previously selected one
    /// faded back out.
    /// - Parameter oldID: The previous selection, whose ripple must be stopped; `nil` on load.
    private func syncSelection(oldID: UUID? = nil) {
        for node in simNodes {
            guard let s = node.sprite else { continue }
            let sel = node.id == selectedID
            if let dot = s.childNode(withName: "dot") as? SKShapeNode {
                dot.fillColor = sel ? .white : NSColor(white: 0.5, alpha: 1.0)
                dot.strokeColor = sel ? .white : .clear
                dot.lineWidth = sel ? 2 : 0
            }
            if let lbl = s.childNode(withName: "lbl") as? SKLabelNode {
                lbl.fontColor = sel ? .white : NSColor.white.withAlphaComponent(0.3)
            }
            if sel && node.id != oldID {
                startRipple(on: s)
            } else if !sel && node.id == oldID {
                stopRipple(on: s)
            }
        }

        if selectedID == nil {
            if action(forKey: "idleFlicker") == nil { startIdleFlicker() }
        } else {
            stopIdleFlicker()
        }

        syncEdgeAnimation()
        syncLabelVisibility()

        guard !isolatedDotsVisible else { return }
        if let old = oldID, old != selectedID,
           let idx = simNodes.firstIndex(where: { $0.id == old }),
           isolatedIndices.contains(idx) {
            simNodes[idx].sprite?.run(.fadeOut(withDuration: 0.3), withKey: "isolatedFade")
        }
        if let newID = selectedID,
           let idx = simNodes.firstIndex(where: { $0.id == newID }),
           isolatedIndices.contains(idx) {
            simNodes[idx].sprite?.run(.fadeIn(withDuration: 0.3), withKey: "isolatedFade")
        }
    }

    // MARK: Simulation

    /// One simulation step per frame (see the type-level discussion for the force model).
    ///
    /// Returns immediately once `simAlpha` has cooled to ≤ 0.005, so a settled graph costs no
    /// CPU. Otherwise accumulates repulsion, spring and center forces, integrates velocities
    /// and positions for all unpinned nodes, cools `simAlpha` by 0.992 and redraws the edges.
    override func update(_ currentTime: TimeInterval) {
        guard simAlpha > 0.005 else { simAlpha = 0; return }

        let n = simNodes.count
        var fx = [Double](repeating: 0, count: n)
        var fy = [Double](repeating: 0, count: n)

        for i in 0..<n {
            guard let pi = simNodes[i].sprite?.position else { continue }
            for j in (i + 1)..<n {
                guard let pj = simNodes[j].sprite?.position else { continue }
                let dx = Double(pj.x - pi.x), dy = Double(pj.y - pi.y)
                let d2 = max(dx * dx + dy * dy, 1), d = d2.squareRoot()
                let f = repulsion / d2
                fx[i] -= f * dx / d; fy[i] -= f * dy / d
                fx[j] += f * dx / d; fy[j] += f * dy / d
            }
        }

        for e in edges {
            guard e.from < n, e.to < n,
                  let pf = simNodes[e.from].sprite?.position,
                  let pt = simNodes[e.to].sprite?.position else { continue }
            let dx = Double(pt.x - pf.x), dy = Double(pt.y - pf.y)
            let d = max((dx * dx + dy * dy).squareRoot(), 0.01)
            let f = springK * (d - springRest)
            fx[e.from] += f * dx / d; fy[e.from] += f * dy / d
            fx[e.to]   -= f * dx / d; fy[e.to]   -= f * dy / d
        }

        let cx = Double(size.width / 2), cy = Double(size.height / 2)
        for i in 0..<n {
            guard let p = simNodes[i].sprite?.position else { continue }
            fx[i] += centerK * (cx - Double(p.x))
            fy[i] += centerK * (cy - Double(p.y))
        }

        for i in 0..<n {
            guard !simNodes[i].isPinned else { continue }
            let vx = (Double(simNodes[i].velocity.x) + fx[i] * simAlpha) * damping
            let vy = (Double(simNodes[i].velocity.y) + fy[i] * simAlpha) * damping
            simNodes[i].velocity = CGPoint(x: vx, y: vy)
            simNodes[i].sprite?.position.x += simNodes[i].velocity.x
            simNodes[i].sprite?.position.y += simNodes[i].velocity.y
        }

        simAlpha *= 0.992
        rebuildEdges()
    }

    /// Recomputes each edge line from its endpoints' current positions, trimmed by the dot
    /// radius (6) at both ends; hides edges whose endpoints are closer than two radii.
    private func rebuildEdges() {
        let n = simNodes.count
        let r = CGFloat(6)
        for (idx, e) in edges.enumerated() {
            guard idx < edgeNodes.count else { continue }
            let edgeNode = edgeNodes[idx]
            guard e.from < n, e.to < n,
                  let p0 = simNodes[e.from].sprite?.position,
                  let p1 = simNodes[e.to].sprite?.position else {
                edgeNode.path = nil; continue
            }
            let dx = p1.x - p0.x, dy = p1.y - p0.y
            let d = hypot(dx, dy)
            guard d > r * 2 else { edgeNode.path = nil; continue }
            let nx = dx / d, ny = dy / d
            let path = CGMutablePath()
            path.move(to: CGPoint(x: p0.x + nx * r, y: p0.y + ny * r))
            path.addLine(to: CGPoint(x: p1.x - nx * r, y: p1.y - ny * r))
            edgeNode.path = path
        }
    }

    /// Thickens an edge touching the selected node and pulses its alpha between 0.45 and 0.9.
    private func startEdgePulse(on edge: SKShapeNode) {
        edge.removeAction(forKey: "edgePulse")
        edge.lineWidth = 1.5
        let pulse = SKAction.repeatForever(SKAction.sequence([
            .fadeAlpha(to: 0.9, duration: 1.4),
            .fadeAlpha(to: 0.45, duration: 1.4)
        ]))
        edge.run(pulse, withKey: "edgePulse")
    }

    /// Restores an edge to its resting look (1 pt, alpha 0.4).
    private func stopEdgePulse(on edge: SKShapeNode) {
        edge.removeAction(forKey: "edgePulse")
        edge.lineWidth = 1.0
        edge.run(.fadeAlpha(to: 0.4, duration: 0.3), withKey: "edgePulse")
    }

    /// Spawns three evenly staggered particles that travel along an edge in 3.5 s each (fading in
    /// and out at the ends), following the endpoints' live positions, and briefly enlarge the
    /// target dot on arrival. Replaces any particles already on that edge.
    /// - Parameters:
    ///   - edgeIndex: Index into ``edges``/``edgeParticles``.
    ///   - fromIdx: Start node (the selected node).
    ///   - toIdx: End node (the neighbor).
    private func startEdgeParticles(edgeIndex: Int, from fromIdx: Int, to toIdx: Int) {
        guard edgeIndex < edgeParticles.count else { return }
        stopEdgeParticles(edgeIndex: edgeIndex)

        let count = 3
        let duration: Double = 3.5
        let spacing = duration / Double(count)

        edgeParticles[edgeIndex] = (0..<count).map { i in
            let dot = SKShapeNode(circleOfRadius: 2)
            dot.fillColor = .white
            dot.strokeColor = .clear
            dot.alpha = 0
            dot.zPosition = 1
            addChild(dot)

            let move = SKAction.customAction(withDuration: duration) { [weak self] node, elapsed in
                guard let self,
                      let p0 = self.simNodes[fromIdx].sprite?.position,
                      let p1 = self.simNodes[toIdx].sprite?.position else { return }
                let t = CGFloat(elapsed) / CGFloat(duration)
                node.position = CGPoint(x: p0.x + (p1.x - p0.x) * t,
                                        y: p0.y + (p1.y - p0.y) * t)
                if t < 0.15 {
                    node.alpha = t / 0.15
                } else if t > 0.85 {
                    node.alpha = (1.0 - t) / 0.15
                } else {
                    node.alpha = 1.0
                }
            }
            let arrive = SKAction.run { [weak self] in
                guard let self, let sprite = self.simNodes[toIdx].sprite else { return }
                self.pulseArrive(on: sprite)
            }
            dot.run(.sequence([.wait(forDuration: Double(i) * spacing), .repeatForever(.sequence([move, arrive]))]))
            return dot
        }
    }

    /// Short scale bump (1.3×) of a node's dot when a particle arrives.
    private func pulseArrive(on sprite: SKNode) {
        guard let dot = sprite.childNode(withName: "dot") as? SKShapeNode else { return }
        dot.removeAction(forKey: "arrive")
        dot.run(.sequence([
            .scale(to: 1.3, duration: 0.2),
            .scale(to: 1.0, duration: 0.5)
        ]), withKey: "arrive")
    }

    /// Removes all particles from one edge.
    private func stopEdgeParticles(edgeIndex: Int) {
        guard edgeIndex < edgeParticles.count else { return }
        edgeParticles[edgeIndex].forEach { $0.removeFromParent() }
        edgeParticles[edgeIndex] = []
    }

    /// Pulses and animates particles on every edge touching the selected node (particles always
    /// flow away from the selected node, regardless of link direction); resets all other edges.
    private func syncEdgeAnimation() {
        let selIdx = selectedID.flatMap { id in simNodes.firstIndex(where: { $0.id == id }) }
        for (idx, e) in edges.enumerated() {
            guard idx < edgeNodes.count else { continue }
            let connected = selIdx.map { e.from == $0 || e.to == $0 } ?? false
            if connected, let si = selIdx {
                startEdgePulse(on: edgeNodes[idx])
                let (from, to) = (e.from == si) ? (e.from, e.to) : (e.to, e.from)
                startEdgeParticles(edgeIndex: idx, from: from, to: to)
            } else {
                stopEdgePulse(on: edgeNodes[idx])
                stopEdgeParticles(edgeIndex: idx)
            }
        }
    }

    // MARK: Input

    /// Pan gesture target. Starting within 20 screen points of a node drags (pins) that node,
    /// re-heating the simulation; otherwise the camera is panned. Releasing unpins the node
    /// and zeroes its velocity.
    @objc func handlePan(_ g: NSPanGestureRecognizer) {
        guard let v = g.view as? SKView else { return }
        let loc = convertPoint(fromView: g.location(in: v))
        switch g.state {
        case .began:
            if let i = nearestIndex(to: loc, screenRadius: 20) {
                dragNodeIndex = i
                pinNode(i, to: loc)
            } else {
                dragNodeIndex = nil
                cameraAnchor = cam.position
            }
        case .changed:
            if let i = dragNodeIndex {
                pinNode(i, to: loc)
            } else {
                let t = g.translation(in: v)
                let s = cam.xScale
                cam.position = CGPoint(x: cameraAnchor.x - t.x * s,
                                       y: cameraAnchor.y - t.y * s)
            }
        case .ended, .cancelled:
            if let i = dragNodeIndex { unpinNode(i); dragNodeIndex = nil }
        default: break
        }
    }

    /// Click gesture target. Reports the nearest node within 40 screen points (or `nil`) through
    /// ``onTap``; the selection highlight itself follows once the store pushes ``selectedID`` back.
    @objc func handleClick(_ g: NSClickGestureRecognizer) {
        guard let v = g.view as? SKView, g.state == .ended else { return }
        let loc = convertPoint(fromView: g.location(in: v))
        let id = nearestIndex(to: loc, screenRadius: 40).map { simNodes[$0].id }
        onTap?(id)
    }

    /// Zooms the camera around the cursor (the point under the cursor stays fixed).
    ///
    /// Scale changes by `1.005^(−scrollingDeltaY)` and is clamped to 0.125…8; label sizing and
    /// zoom-dependent visibility are updated afterwards. Called from the representable's local
    /// scroll-wheel event monitor.
    /// - Parameters:
    ///   - event: The scroll-wheel event.
    ///   - view: The hosting view, used to convert the cursor location into scene coordinates.
    func handleScroll(event: NSEvent, in view: SKView) {
        let factor = pow(1.005, -event.scrollingDeltaY)
        let newScale = max(0.125, min(8.0, cam.xScale * factor))
        let pivot = convertPoint(fromView: view.convert(event.locationInWindow, from: nil))
        let ratio = newScale / cam.xScale
        cam.position = CGPoint(
            x: pivot.x + (cam.position.x - pivot.x) * ratio,
            y: pivot.y + (cam.position.y - pivot.y) * ratio
        )
        cam.setScale(newScale)
        syncLabelScale()
    }

    /// Scales labels with the camera so they keep a constant on-screen size, and applies the
    /// zoom thresholds: labels fade out at camera scale ≥ 1.25 (unless a node is selected, in
    /// which case ``syncLabelVisibility()`` governs them) and isolated nodes fade out at
    /// scale ≥ 2.0 (except the selected one).
    private func syncLabelScale() {
        let s = cam.xScale
        let shouldShow = s < 1.25
        for node in simNodes {
            guard let lbl = node.sprite?.childNode(withName: "lbl") as? SKLabelNode else { continue }
            lbl.xScale = s
            lbl.yScale = s
        }
        if shouldShow != labelsVisible {
            labelsVisible = shouldShow
            if selectedID == nil {
                let action: SKAction = shouldShow ? .fadeIn(withDuration: 0.3) : .fadeOut(withDuration: 0.3)
                for node in simNodes {
                    node.sprite?.childNode(withName: "lbl")?.run(action, withKey: "labelFade")
                }
            }
        }

        let shouldShowIsolated = s < 2.0
        if shouldShowIsolated != isolatedDotsVisible {
            isolatedDotsVisible = shouldShowIsolated
            let action: SKAction = shouldShowIsolated ? .fadeIn(withDuration: 0.3) : .fadeOut(withDuration: 0.3)
            for i in isolatedIndices where i < simNodes.count {
                if !shouldShowIsolated && simNodes[i].id == selectedID { continue }
                simNodes[i].sprite?.run(action, withKey: "isolatedFade")
            }
        }
    }

    /// Indices of all nodes linked to `idx` in either direction.
    private func neighborIndices(of idx: Int) -> Set<Int> {
        var result = Set<Int>()
        for e in edges {
            if e.from == idx { result.insert(e.to) }
            else if e.to == idx { result.insert(e.from) }
        }
        return result
    }

    /// With a selection: shows only the labels of the selected node and its neighbors.
    /// Without: shows or hides all labels according to the zoom level (``labelsVisible``).
    private func syncLabelVisibility() {
        if let selIdx = simNodes.firstIndex(where: { $0.id == selectedID }) {
            let visible = neighborIndices(of: selIdx).union([selIdx])
            for (i, node) in simNodes.enumerated() {
                let show = visible.contains(i)
                node.sprite?.childNode(withName: "lbl")?.run(
                    show ? .fadeIn(withDuration: 0.3) : .fadeOut(withDuration: 0.3),
                    withKey: "labelFade"
                )
            }
        } else {
            let action: SKAction = labelsVisible ? .fadeIn(withDuration: 0.3) : .fadeOut(withDuration: 0.3)
            for node in simNodes {
                node.sprite?.childNode(withName: "lbl")?.run(action, withKey: "labelFade")
            }
        }
    }

    // MARK: Helpers

    /// Hit-tests nodes by distance rather than sprite bounds.
    /// - Parameters:
    ///   - point: Location in scene coordinates.
    ///   - screenRadius: Maximum distance in screen points (converted to scene units via the
    ///     camera scale, so hit targets stay the same size on screen at any zoom).
    /// - Returns: Index into ``simNodes`` of the closest node within the radius, or `nil`.
    private func nearestIndex(to point: CGPoint, screenRadius: CGFloat) -> Int? {
        let worldRadius = screenRadius * cam.xScale
        var best: (Int, CGFloat)?
        for (i, n) in simNodes.enumerated() {
            guard let p = n.sprite?.position else { continue }
            let d = hypot(p.x - point.x, p.y - point.y)
            if d < worldRadius, d < (best?.1 ?? .greatestFiniteMagnitude) { best = (i, d) }
        }
        return best?.0
    }

    /// Moves node `i` to `point`, excludes it from integration, and re-heats the simulation to
    /// at least `simAlpha = 0.1` so the rest of the graph reacts to the drag.
    private func pinNode(_ i: Int, to point: CGPoint) {
        simNodes[i].sprite?.position = point
        simNodes[i].isPinned = true
        simAlpha = max(simAlpha, 0.1)
    }

    /// Releases a dragged node back into the simulation with zero velocity.
    private func unpinNode(_ i: Int) {
        simNodes[i].isPinned = false
        simNodes[i].velocity = .zero
    }
}
