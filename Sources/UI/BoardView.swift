import SwiftUI
import Combine

/// The 5×5 play field: a raised parchment panel with empty cells, the live
/// tiles, all board-local micro-effects, and the swipe gesture.
struct BoardView: View {
    @EnvironmentObject private var store: GameStore

    /// Side length of the square panel (computed by MainView).
    let side: CGFloat

    /// Held in a reference box so re-anchoring the interpreter on every drag
    /// sample does not invalidate the view (the board redraws only on commits).
    @State private var gesture = GestureBox()
    @State private var bump: CGSize = .zero
    @State private var particles: [FloatingScoreItem] = []
    @State private var puffs: [DustPuffItem] = []
    @State private var sweepPhase: CGFloat = 1.6

    /// Resets automatically when a stroke is *cancelled* (app backgrounded, the
    /// recognizer torn down mid-drag) — the one signal `onEnded` withholds.
    @GestureState private var dragging = false

    private let cornerRadius: CGFloat = 20

    private var cellSide: CGFloat { BoardMetrics.cellSide(boardWidth: side) }
    private var boardRect: CGRect { CGRect(x: 0, y: 0, width: side, height: side) }

    var body: some View {
        ZStack {
            panel
            cells
            targetingDim
            tileLayer
            SweepBand(phase: sweepPhase, cornerRadius: cornerRadius)
            effectLayer
            boardStateProbe
        }
        .frame(width: side, height: side)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("board")
        .blur(radius: store.isGameOverShown ? 4 : 0)
        // The bump nudge sits INSIDE the gesture-bearing view: if it were the
        // parent, the 8pt board shift would read as finger travel mid-stroke
        // and could commit a move the user never made.
        .offset(bump)
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .gesture(swipeGesture, including: store.isTargeting ? .subviews : .all)
        .onChange(of: dragging) { _, active in
            // Cancelled strokes never deliver `onEnded`; clearing here keeps a
            // stale anchor from leaking into the next touch.
            if !active { endStroke() }
        }
        .overlay {
            if store.isGameOverShown {
                GameOverOverlay(cornerRadius: cornerRadius)
                    .frame(width: side, height: side)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.28), value: store.isGameOverShown)
        // Hangs just BELOW the panel (in the spacer slack above the bottom
        // bar), so it never occludes bottom-row tiles' number pills — the one
        // mode that asks the player to read them.
        .overlay(alignment: .bottom) { targetingHint }
        .onReceive(store.events, perform: handle)
    }

    // MARK: - Static chrome

    private var panel: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Theme.boardPanel)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.gold, lineWidth: 2)
            )
            .shadow(color: Theme.ink.opacity(0.28), radius: 7, x: 0, y: 5)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.25), lineWidth: 1)
                    .blur(radius: 0.5)
                    .padding(1.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            // Tapping bare board while targeting cancels; disabled otherwise so
            // it never competes with the swipe gesture.
            .gesture(
                TapGesture().onEnded { store.cancelTargeting() },
                including: store.isTargeting ? .all : .none
            )
    }

    private var cells: some View {
        ForEach(0..<BoardMetrics.size, id: \.self) { row in
            ForEach(0..<BoardMetrics.size, id: \.self) { col in
                RoundedRectangle(cornerRadius: cellSide * 0.20, style: .continuous)
                    .fill(Theme.cellColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: cellSide * 0.20, style: .continuous)
                            .strokeBorder(Theme.ink.opacity(0.06), lineWidth: 1)
                    )
                    .frame(width: cellSide, height: cellSide)
                    .position(BoardMetrics.cellCenter(Coord(row, col), boardWidth: side))
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Tiles

    private var tileLayer: some View {
        ForEach(store.displayTiles) { tile in
            TileView(tile: tile, cellSide: cellSide, targeting: store.isTargeting)
                // Insertion is a plain fade — TileView owns the scale-in so a
                // spawn and a merge result each get their own distinct pop.
                // Removal (merge consumption, kill, nuke, new-game sweep)
                // shrinks away. Attached BEFORE .frame/.position: .position
                // fills the whole board, so a transition out there would scale
                // about the board centre and slide dying tiles toward it.
                .transition(
                    .asymmetric(
                        insertion: .opacity,
                        removal: .scale(scale: 0.62).combined(with: .opacity)
                    )
                )
                .frame(width: cellSide, height: cellSide)
                .position(BoardMetrics.cellCenter(tile.coord, boardWidth: side))
                // Masked rather than conditionally attached: the tile keeps a
                // stable identity, and outside targeting mode it is completely
                // gesture-transparent so the board's swipe is never shadowed.
                .gesture(
                    TapGesture().onEnded {
                        Haptics.select()
                        store.killTile(id: tile.id)
                    },
                    including: store.isTargeting ? .all : .none
                )
        }
    }

    // MARK: - Targeting mode

    @ViewBuilder
    private var targetingDim: some View {
        // Stable container carrying the animation: without it the declared
        // .transition never runs (isTargeting is mutated with no transaction).
        // 0.22s matches the Kill card highlight so they move together.
        ZStack {
            if store.isTargeting {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.black.opacity(0.28))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.22), value: store.isTargeting)
    }

    @ViewBuilder
    private var targetingHint: some View {
        ZStack {
            if store.isTargeting {
                // Parchment toast pinned to the board's bottom edge: reads as a
                // designed element and stays off the top row's cat faces.
                Text("Tap a cat to remove it")
                    .font(Theme.labelFont(13))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Theme.cardParchment)
                            .overlay(Capsule(style: .continuous).strokeBorder(Theme.gold, lineWidth: 1.2))
                            .shadow(color: Theme.ink.opacity(0.25), radius: 4, x: 0, y: 2)
                    )
                    .fixedSize()
                    .offset(y: 34)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.22), value: store.isTargeting)
    }

    // MARK: - Effects

    private var effectLayer: some View {
        ZStack {
            ForEach(puffs) { puff in
                DustPuffView(strong: puff.strong)
                    .position(BoardMetrics.cellCenter(puff.coord, boardWidth: side))
            }
            ForEach(particles) { particle in
                let labelSize = min(max(cellSide * 0.34, 15), 24)
                let center = BoardMetrics.cellCenter(particle.coord, boardWidth: side)
                // Clamp the rise so a top-row "+N" tops out inside the panel's
                // gold border instead of colliding with the power-up cards.
                let ceilingY = labelSize * 0.75 + 6
                FloatingScoreLabel(amount: particle.amount,
                                   size: labelSize,
                                   travel: max(min(labelSize * 2.4, center.y - ceilingY), 0))
                    .position(center)
            }
        }
        .allowsHitTesting(false)
    }

    /// Hidden element UI tests read to assert the committed board state.
    private var boardStateProbe: some View {
        Text(store.boardStateString)
            .font(.system(size: 1))
            .foregroundStyle(Theme.boardPanel.opacity(0.02))
            .lineLimit(1)
            .fixedSize()
            .accessibilityIdentifier("board_state")
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
    }

    // MARK: - Gesture

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                // The stroke boundary comes from the gesture's own identity
                // (its start point) rather than a flag only `onEnded` clears,
                // so a cancelled stroke can never bypass the allowedRect gate.
                if gesture.strokeStart != value.startLocation {
                    gesture.strokeStart = value.startLocation
                    // 12pt slack covers the 8pt invalid-move nudge + spring
                    // overshoot: while the board is visually displaced, local
                    // coordinates are reported in layout space, so an on-board
                    // touch can land just outside the un-inset rect.
                    gesture.interpreter.began(at: value.startLocation,
                                              allowedRect: boardRect.insetBy(dx: -12, dy: -12))
                }
                if let direction = gesture.interpreter.changed(to: value.location) {
                    store.handleSwipe(direction)
                }
            }
            .onEnded { _ in endStroke() }
    }

    private func endStroke() {
        gesture.interpreter.ended()
        gesture.strokeStart = nil
        store.endedStroke()
    }

    // MARK: - Events

    private func handle(_ event: GameEvent) {
        switch event {
        case .invalidMove(let direction):
            let offset = bumpOffset(direction)
            withAnimation(.spring(response: 0.16, dampingFraction: 0.45)) { bump = offset }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.42)) { bump = .zero }
            }

        case .scoreParticle(let amount, let coord):
            let item = FloatingScoreItem(amount: amount, coord: coord)
            particles.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                particles.removeAll { $0.id == item.id }
            }

        case .tileKilled(let tile):
            addPuff(at: tile.coord, strong: false)

        case .nukeBlast(let tiles):
            for tile in tiles { addPuff(at: tile.coord, strong: true) }

        case .newGameSwept:
            sweepPhase = -1.6
            // Deferred a runloop turn so the reset value is rendered before the
            // animation starts — otherwise SwiftUI coalesces both writes and the
            // band never moves.
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: 0.6)) { sweepPhase = 1.6 }
            }

        case .chargeEarned, .newBest, .win, .merged:
            break
        }
    }

    private func addPuff(at coord: Coord, strong: Bool) {
        let item = DustPuffItem(coord: coord, strong: strong)
        puffs.append(item)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            puffs.removeAll { $0.id == item.id }
        }
    }

    private func bumpOffset(_ direction: MoveDirection) -> CGSize {
        let d: CGFloat = 8
        switch direction {
        case .up: return CGSize(width: 0, height: -d)
        case .down: return CGSize(width: 0, height: d)
        case .left: return CGSize(width: -d, height: 0)
        case .right: return CGSize(width: d, height: 0)
        }
    }
}

// MARK: - Gesture storage

/// Mutable, non-observed home for the swipe interpreter.
private final class GestureBox {
    var interpreter = GestureInterpreter()
    /// Start point of the stroke currently being interpreted, nil between strokes.
    var strokeStart: CGPoint?
}

// MARK: - Tile

struct TileView: View {
    let tile: DisplayTile
    let cellSide: CGFloat
    let targeting: Bool

    @State private var popScale: CGFloat = 1
    @State private var spawnScale: CGFloat = 1
    @State private var spawnOpacity: Double = 1

    private var radius: CGFloat { cellSide * 0.20 }
    private var pillFont: CGFloat {
        let base = min(max(cellSide * 0.28, 11), 20)
        // Text("\(value)") applies the locale grouping separator, so 1024
        // renders as five glyphs ("1,024"); back off so the capsule always
        // stays inset from the tile's edges.
        switch "\(tile.value)".count {
        case ...3: return base
        case 4: return base * 0.78
        default: return base * 0.62
        }
    }

    var body: some View {
        ZStack {
            portrait
            numberPill
        }
        .frame(width: cellSide, height: cellSide)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.gold.opacity(0.75), lineWidth: 1.5)
        )
        .shadow(color: Theme.ink.opacity(0.25), radius: 2.5, x: 0, y: 2)
        .scaleEffect(popScale * spawnScale)
        .opacity(spawnOpacity)
        .wiggling(targeting)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("tile_\(tile.coord.row)_\(tile.coord.col)_\(tile.value)")
        .accessibilityLabel(Text(verbatim: "\(tile.value)"))
        .accessibilityAddTraits(targeting ? .isButton : [])
        .onAppear(perform: handleAppear)
        // Increment-only: the store scrubs popTrigger back to 0 once the board
        // is at rest, and that reset must not read as a fresh merge.
        .onChange(of: tile.popTrigger) { old, new in if new > old { pop() } }
    }

    // MARK: Content

    @ViewBuilder
    private var portrait: some View {
        if let art = artImage(Theme.artCat(forValue: tile.value)) {
            art
                .resizable()
                .scaledToFill()
                .frame(width: cellSide, height: cellSide)
        } else {
            ZStack {
                Theme.catColor(forValue: tile.value)
                Text(verbatim: "\(tile.value)")
                    .font(Theme.numberFont(min(max(cellSide * 0.36, 13), 26)))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.3), radius: 1, x: 0, y: 1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.bottom, cellSide * 0.16)
            }
        }
    }

    private var numberPill: some View {
        Text(verbatim: "\(tile.value)")
            .font(Theme.numberFont(pillFont))
            .monospacedDigit()
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(.horizontal, cellSide * 0.12)
            .padding(.vertical, cellSide * 0.025)
            .background(
                Capsule().fill(Color.white.opacity(0.93))
            )
            .overlay(
                Capsule().strokeBorder(Theme.gold.opacity(0.6), lineWidth: 1)
            )
            .shadow(color: Theme.ink.opacity(0.2), radius: 1.5, x: 0, y: 1)
            .padding(.bottom, cellSide * 0.06)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    // MARK: Animation

    // Both animations set an off-value and then animate back to the value the
    // view already presents. The restore has to be deferred one runloop turn,
    // otherwise SwiftUI coalesces the two writes into a single update pass, the
    // animated attribute never changes, and nothing moves at all.

    private func handleAppear() {
        if tile.isNew {
            spawnScale = 0.25
            spawnOpacity = 0
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.62)) {
                    spawnScale = 1
                    spawnOpacity = 1
                }
            }
        } else if tile.popTrigger > 0 {
            // Merge-result tiles arrive already carrying their pop trigger.
            pop()
        }
    }

    private func pop() {
        popScale = 1.18
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.42)) { popScale = 1 }
        }
    }
}
