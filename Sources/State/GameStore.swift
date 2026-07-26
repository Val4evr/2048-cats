import Combine
import Foundation
import SwiftUI

/// Single source of truth for the game: owns the engine, drives the display model,
/// persists at commit time and publishes one-shot events for the UI / audio / cat overlay.
///
/// The engine is always *ahead* of the display: a swipe commits to the engine (and to
/// disk) synchronously, then a sequential animation driver walks the resulting
/// `MoveResult` through the display model. `displayTiles` is guaranteed to equal
/// `engine.tiles` once the queue drains.
@MainActor
final class GameStore: ObservableObject {

    // MARK: - Tuning

    enum Timing {
        /// Slide of every moved tile.
        static let slide: Double = 0.11
        /// Gap between consecutive merge pops in the same move.
        static let mergeStagger: Double = 0.03
        /// Delay between the merge beat and the spawned tile appearing.
        static let spawnDelay: Double = 0.08
        /// Duration of a merge pop / spawn insert (visual only).
        static let pop: Double = 0.13
        /// How long the score counter takes to catch up.
        static let scoreTick: Double = 0.25
        /// Delay between game-over detection and the overlay.
        static let gameOver: Double = 0.5
        /// Power-up tile removal, before a possible anti-softlock respawn.
        static let powerUpRemoval: Double = 0.18
        /// Undo / new-game re-sync crossfade.
        static let resync: Double = 0.2
        /// Minimum gap between two invalid-move feedback bursts (nudge + thud + haptic).
        static let invalidFeedback: Double = 0.3
        /// Grace period before a resting display model drops its entry-animation
        /// flags (long enough for TileView to have consumed them).
        static let flagScrub: Double = 0.45
    }

    /// Cap on charges of a single kind.
    static let maxCharges = 9
    /// How many moves may be committed while animations are still catching up.
    static let maxPendingAnimations = 3
    /// Merge values that award a power-up charge.
    static let chargeAwards: [Int: PowerUpKind] = [64: .undo, 128: .kill, 256: .nuke]

    // MARK: - Published surface (the UI compiles against exactly this)

    @Published private(set) var displayTiles: [DisplayTile] = []
    @Published private(set) var displayScore: Int = 0
    @Published private(set) var best: Int = 0
    @Published private(set) var charges: [PowerUpKind: Int] = [.undo: 0, .kill: 0, .nuke: 0]
    @Published private(set) var stats = Stats()
    @Published private(set) var isGameOverShown = false
    @Published private(set) var isWinBannerShown = false
    @Published private(set) var isTargeting = false
    @Published private(set) var hasMovedThisGame = false

    @Published var musicVolume: Double = Persistence.defaultMusicVolume {
        didSet {
            // Reassignment inside didSet does NOT re-trigger it, so the side
            // effects must run on the clamped value in THIS pass.
            let clamped = musicVolume.isFinite
                ? min(max(musicVolume, 0), 1) : Persistence.defaultMusicVolume
            if clamped != musicVolume { musicVolume = clamped }
            persistence.setMusicVolume(clamped)
            audioSetMusicVolume(clamped)
        }
    }

    @Published var soundVolume: Double = Persistence.defaultSoundVolume {
        didSet {
            let clamped = soundVolume.isFinite
                ? min(max(soundVolume, 0), 1) : Persistence.defaultSoundVolume
            if clamped != soundVolume { soundVolume = clamped }
            persistence.setSoundVolume(clamped)
            audioSetSoundVolume(clamped)
        }
    }

    let events = PassthroughSubject<GameEvent, Never>()

    /// Committed board as a comma-joined string (accessibility hook for UI tests).
    var boardStateString: String {
        engine.boardValues.map(String.init).joined(separator: ",")
    }

    var boardValues: [Int] { engine.boardValues }

    // MARK: - Read-only diagnostics (UI conveniences + test hooks)

    /// Committed score. `displayScore` ticks toward this.
    var score: Int { engine.score }
    /// Committed tiles; `displayTiles` matches these once animations settle.
    var engineTiles: [Tile] { engine.tiles }
    var isGameOver: Bool { engine.isGameOver }
    var maxValue: Int { engine.maxValue }
    /// Moves committed but not fully animated yet (queued + in flight).
    var pendingAnimations: Int { animationQueue.count + (isAnimatingMove ? 1 : 0) }
    /// True when nothing is animating, ticking or waiting to be shown.
    var isSettled: Bool {
        pendingAnimations == 0 && !isDraining && !gameOverPending
            && powerUpTask == nil && scoreTickTask == nil
    }
    /// True when an undo would actually do something.
    var canUndo: Bool { (snapshot?.charges[.undo] ?? 0) > 0 }

    func charge(_ kind: PowerUpKind) -> Int { charges[kind] ?? 0 }

    // MARK: - Private state

    private var engine: GameEngine
    private var rng: any RandomSource
    private let persistence: Persistence
    private let audioEnabled: Bool

    /// One-level undo snapshot, captured BEFORE the state change (charges included,
    /// so undoing a move that earned a charge takes that charge back — no farming).
    private struct Snapshot {
        let engine: GameEngine
        let charges: [PowerUpKind: Int]
    }
    private var snapshot: Snapshot?

    /// Per-game once-only flags (persisted; NOT reverted by undo).
    private var winCounted = false
    private var lossCounted = false
    private var bestBeatenThisGame = false
    /// The committed win's banner has not yet been shown by the driver.
    private var winCelebrationPending = false
    private var lastInvalidFeedback: TimeInterval = -.infinity
    private var lastInvalidDirection: MoveDirection?

    private var animationQueue: [MoveResult] = []
    private var isAnimatingMove = false
    private var isDraining = false
    private var gameOverPending = false
    private var driverGeneration = 0
    private var driverTask: Task<Void, Never>?
    private var scoreTickTask: Task<Void, Never>?
    private var powerUpTask: Task<Void, Never>?
    /// Deferred cleanup of `isNew` / `popTrigger` once the board is at rest.
    /// Deliberately NOT part of `isSettled`: it is cosmetic and must never gate a test.
    private var flagScrubTask: Task<Void, Never>?
    /// Score the display is currently ticking toward (lags `engine.score` while moves queue up).
    private var animatedScoreTarget: Int = 0

    // MARK: - Init

    init(defaults: UserDefaults = .standard, launchConfig: LaunchConfig? = nil) {
        let persistence = Persistence(defaults: defaults)
        if launchConfig?.resetDefaults == true { persistence.clearAll() }

        var localRNG: any RandomSource = SystemRNG()
        if let seed = launchConfig?.seed { localRNG = SeededRNG(seed: seed) }

        var loadedStats = persistence.stats ?? Stats()
        var loadedBest = persistence.best
        var loadedCharges = (persistence.charges ?? ChargeRecord()).clamped(to: GameStore.maxCharges)
        var loadedFlags = persistence.flags ?? GameFlags()

        let loadedEngine: GameEngine
        if let board = launchConfig?.board {
            // Injected UI-test board: a brand new per-game state, no stats bump.
            loadedEngine = GameEngine(boardValues: board,
                                      score: launchConfig?.score ?? 0,
                                      hasWon: false)
            loadedFlags = GameFlags()
            loadedCharges = ChargeRecord()   // per-game state; --uitest-charges overrides below
        } else if let saved = persistence.engine {
            if let injectedScore = launchConfig?.score {
                loadedEngine = GameEngine(boardValues: saved.boardValues,
                                          score: injectedScore,
                                          hasWon: saved.hasWon)
            } else {
                loadedEngine = saved
            }
        } else {
            // Fresh install → start a game. An injected score still applies
            // (the id reshuffle is invisible: fresh boards start ids at 0 anyway).
            let fresh = GameEngine.newGame(rng: &localRNG)
            if let injectedScore = launchConfig?.score {
                loadedEngine = GameEngine(boardValues: fresh.boardValues,
                                          score: injectedScore,
                                          hasWon: false)
            } else {
                loadedEngine = fresh
            }
            loadedFlags = GameFlags()
            loadedCharges = ChargeRecord()
            loadedStats.gamesStarted += 1
        }

        if let injected = launchConfig?.charges {
            loadedCharges = ChargeRecord(undo: injected.undo, kill: injected.kill, nuke: injected.nuke)
                .clamped(to: GameStore.maxCharges)
        }
        if let injectedBest = launchConfig?.best { loadedBest = injectedBest }

        self.persistence = persistence
        self.audioEnabled = !(launchConfig?.disableAudio ?? false)
        self.rng = localRNG
        self.engine = loadedEngine
        self.stats = loadedStats
        self.best = loadedBest
        self.charges = loadedCharges.dictionary
        self.winCounted = loadedFlags.winCounted
        self.lossCounted = loadedFlags.lossCounted
        self.hasMovedThisGame = loadedFlags.hasMoved
        self.musicVolume = persistence.musicVolume
        self.soundVolume = persistence.soundVolume

        // The one-level undo snapshot survives relaunch alongside the charges
        // it reverts — otherwise a restored game offers a live Undo that is
        // silently inert until the next move. Never restored over an injected
        // board (a different game) or a fresh install.
        if launchConfig?.board == nil, persistence.engine != nil,
           let record = persistence.undoSnapshot() {
            self.snapshot = Snapshot(engine: record.engine,
                                     charges: record.charges.dictionary)
        }

        // Display model mirrors the committed board exactly at launch.
        self.displayTiles = loadedEngine.tiles.map {
            DisplayTile(id: $0.id, value: $0.value, coord: $0.coord, isNew: false, popTrigger: 0)
        }
        self.displayScore = loadedEngine.score
        self.animatedScoreTarget = loadedEngine.score
        self.isWinBannerShown = false

        // A restored (or injected) dead board shows the overlay right away.
        if loadedEngine.isGameOver {
            self.isGameOverShown = true
            if !self.lossCounted {
                self.lossCounted = true
                self.stats.gamesLost += 1
            }
        }

        save()
        audioSetMusicVolume(musicVolume)
        audioSetSoundVolume(soundVolume)
        audioStartMusic()
    }

    // MARK: - Move pipeline

    /// Commits a swipe. Returns false only when the gesture was dropped
    /// (targeting mode, game-over overlay, or the animation queue is full).
    @discardableResult
    func handleSwipe(_ direction: MoveDirection) -> Bool {
        guard !isTargeting else { return false }
        guard !isGameOverShown else { return false }
        guard pendingAnimations < GameStore.maxPendingAnimations else { return false }

        // Snapshot BEFORE the move — charges as they are *now*, before any award.
        let pre = Snapshot(engine: engine, charges: charges)

        guard let result = engine.move(direction, rng: &rng) else {
            // A long stroke can re-commit the same rejected direction many
            // times; one burst per ~0.3s window keeps the feedback singular.
            // A CHANGED direction is new intent and always earns its own burst.
            let now = Date.timeIntervalSinceReferenceDate
            if direction != lastInvalidDirection
                || now - lastInvalidFeedback >= Timing.invalidFeedback {
                lastInvalidFeedback = now
                lastInvalidDirection = direction
                emit(.invalidMove(direction))
                playSfx(.thud)
            }
            return true
        }

        // An accepted move ends the rejected run: the next wall hit is new
        // intent and must earn its own burst, even inside the same stroke.
        lastInvalidDirection = nil
        lastInvalidFeedback = -.infinity

        snapshot = pre
        hasMovedThisGame = true

        stats.totalMoves += 1
        stats.totalMerges += result.merges.count
        stats.highestTile = max(stats.highestTile, engine.maxValue)
        if result.isFirstWin {
            // The banner is paid out by the driver; if an undo cancels the
            // driver but not the win itself, the celebration is still owed.
            winCelebrationPending = true
            if !winCounted {
                winCounted = true
                stats.gamesWon += 1
            }
        }
        if engine.isGameOver && !lossCounted {
            lossCounted = true
            stats.gamesLost += 1
        }
        awardCharges(for: result)

        // Commit-time persistence: the move is durable the moment it is legal,
        // independent of how long the animation takes.
        save()
        // `best` is only raised by the animation driver; the score is durable
        // now, so the on-disk best must never trail a committed score.
        persistence.setBest(max(best, engine.score))
        playSfx(.swipe)

        animationQueue.append(result)
        startDriverIfNeeded()
        return true
    }

    private func awardCharges(for result: MoveResult) {
        for merge in result.merges {
            guard let kind = GameStore.chargeAwards[merge.resultTile.value] else { continue }
            let current = charge(kind)
            guard current < GameStore.maxCharges else { continue }
            charges[kind] = current + 1
            emit(.chargeEarned(kind))
            playSfx(.charge)
        }
    }

    // MARK: - Animation driver

    private func startDriverIfNeeded() {
        guard !isDraining else { return }
        isDraining = true
        let generation = driverGeneration
        driverTask = Task { @MainActor [weak self] in
            await self?.drain(generation: generation)
        }
    }

    private func drain(generation: Int) async {
        while true {
            while true {
                guard generation == driverGeneration, !animationQueue.isEmpty else { break }
                let result = animationQueue.removeFirst()
                isAnimatingMove = true
                await animate(result, generation: generation)
                guard generation == driverGeneration else { return }
                isAnimatingMove = false
            }
            guard generation == driverGeneration else { return }

            // Every drain ends with the display exactly equal to the committed board.
            syncDisplayTiles()
            animatedScoreTarget = engine.score
            updateBest(with: engine.score)
            if displayScore != engine.score { tickScore(to: engine.score) }
            gameOverPending = engine.isGameOver && !isGameOverShown
            let waitedForOverlay = gameOverPending

            // `isDraining` stays true across the game-over wait: work committed during
            // it (a power-up re-opening the board, or the swipe that follows) is finished
            // by THIS driver instead of a second one running at the same generation.
            await presentGameOverIfNeeded(generation: generation)
            guard generation == driverGeneration else { return }
            gameOverPending = false
            // One more pass after a wait, so anything that happened during it is
            // animated and re-synced; that pass never waits again, so this terminates.
            if !waitedForOverlay { break }
        }
        isDraining = false
        scheduleDisplayFlagScrub()
    }

    private func animate(_ result: MoveResult, generation: Int) async {
        // (1) slide everything that moved
        withAnimation(.easeOut(duration: Timing.slide)) {
            applySlide(result.changes)
        }
        guard await pause(Timing.slide, generation) else { return }

        // (2) merges: swap consumed tiles for the result tile, staggered
        if !result.merges.isEmpty {
            playSfx(.merge)
            var isFirst = true
            for merge in result.merges {
                if !isFirst {
                    guard await pause(Timing.mergeStagger, generation) else { return }
                }
                isFirst = false
                withAnimation(.spring(response: Timing.pop, dampingFraction: 0.6)) {
                    applyMerge(merge)
                }
                emit(.scoreParticle(amount: merge.resultTile.value, at: merge.resultTile.coord))
            }
            emit(.merged)

            animatedScoreTarget += result.scoreDelta
            updateBest(with: animatedScoreTarget)
            tickScore(to: animatedScoreTarget)
        }

        // (3) the freshly spawned tile
        guard await pause(Timing.spawnDelay, generation) else { return }
        if let spawned = result.spawned {
            withAnimation(.easeOut(duration: Timing.pop)) {
                insertTile(spawned, isNew: true)
            }
            playSfx(.spawn)
        }

        // (4) first 2048 of the game
        if result.isFirstWin {
            winCelebrationPending = false
            isWinBannerShown = true
            emit(.win)
            playSfx(.win)
        }
    }

    private func presentGameOverIfNeeded(generation: Int) async {
        guard engine.isGameOver, !isGameOverShown else { return }
        guard await pause(Timing.gameOver, generation) else { return }
        guard engine.isGameOver, !isGameOverShown else { return }
        isGameOverShown = true
        isTargeting = false
        playSfx(.gameover)
    }

    /// Sleeps, then reports whether this driver generation is still the live one.
    private func pause(_ seconds: Double, _ generation: Int) async -> Bool {
        try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
        return generation == driverGeneration && !Task.isCancelled
    }

    /// Drops every queued/in-flight animation (undo, new game, clear progress).
    private func cancelAnimations() {
        // The animations we are about to drop may still owe `best` an update: the
        // engine (and disk) already hold every committed move's score, while `best`
        // is only raised from the driver. Flush it before the driver dies — and
        // before `startFreshGame` swaps the engine out.
        updateBest(with: engine.score)
        driverGeneration += 1
        driverTask?.cancel()
        driverTask = nil
        scoreTickTask?.cancel()
        scoreTickTask = nil
        powerUpTask?.cancel()
        powerUpTask = nil
        flagScrubTask?.cancel()
        flagScrubTask = nil
        animationQueue.removeAll()
        isAnimatingMove = false
        isDraining = false
        gameOverPending = false
    }

    // MARK: - Display model mutations

    private func applySlide(_ changes: [TileChange]) {
        var index: [TileID: Int] = [:]
        for (i, tile) in displayTiles.enumerated() { index[tile.id] = i }
        // No blanket `isNew = false` here: under queued moves this runs in the
        // same runloop turn as the previous move's spawn insertion and would
        // erase its scale-fade before SwiftUI renders it. TileView consumes
        // isNew only in onAppear; settleDisplayFlags scrubs it at rest.
        for change in changes {
            guard let i = index[change.id] else { continue }
            displayTiles[i].coord = change.to
        }
    }

    private func applyMerge(_ merge: MergeEvent) {
        let consumed = Set(merge.consumed)
        displayTiles.removeAll { consumed.contains($0.id) }
        let tile = merge.resultTile
        if let i = displayTiles.firstIndex(where: { $0.id == tile.id }) {
            displayTiles[i].value = tile.value
            displayTiles[i].coord = tile.coord
            displayTiles[i].isNew = false
            displayTiles[i].popTrigger += 1
        } else {
            displayTiles.append(DisplayTile(id: tile.id,
                                            value: tile.value,
                                            coord: tile.coord,
                                            isNew: false,
                                            popTrigger: 1))
        }
    }

    private func insertTile(_ tile: Tile, isNew: Bool) {
        if let i = displayTiles.firstIndex(where: { $0.id == tile.id }) {
            displayTiles[i].value = tile.value
            displayTiles[i].coord = tile.coord
        } else {
            displayTiles.append(DisplayTile(id: tile.id,
                                            value: tile.value,
                                            coord: tile.coord,
                                            isNew: isNew,
                                            popTrigger: 0))
        }
    }

    /// Makes `displayTiles` exactly mirror `engine.tiles` (same ids, values, coords).
    private func syncDisplayTiles(markNew: Bool = false) {
        let existing = Dictionary(displayTiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next: [DisplayTile] = []
        next.reserveCapacity(engine.tiles.count)
        for tile in engine.tiles {
            if var display = existing[tile.id], !markNew {
                display.value = tile.value
                display.coord = tile.coord
                next.append(display)
            } else {
                next.append(DisplayTile(id: tile.id,
                                        value: tile.value,
                                        coord: tile.coord,
                                        isNew: true,
                                        popTrigger: 0))
            }
        }
        displayTiles = next
    }

    /// The resting display model carries no entry-animation flags, so a re-created
    /// `BoardView` (returning from Stats / Settings) never replays every spawn and
    /// merge pop. Scheduled rather than immediate: `TileView` consumes `isNew` /
    /// `popTrigger` in the render pass that follows them being set.
    private func scheduleDisplayFlagScrub() {
        let generation = driverGeneration
        flagScrubTask?.cancel()
        flagScrubTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Timing.flagScrub * 1_000_000_000))
            guard let self, !Task.isCancelled, generation == self.driverGeneration else { return }
            self.flagScrubTask = nil
            // Something is animating again; whoever started it re-schedules the scrub.
            guard self.isSettled else { return }
            self.settleDisplayFlags()
        }
    }

    private func settleDisplayFlags() {
        for i in displayTiles.indices where displayTiles[i].isNew || displayTiles[i].popTrigger != 0 {
            displayTiles[i].isNew = false
            displayTiles[i].popTrigger = 0
        }
    }

    private func tickScore(to target: Int) {
        scoreTickTask?.cancel()
        scoreTickTask = nil
        let start = displayScore
        guard target > start else {
            displayScore = target
            return
        }
        let generation = driverGeneration
        scoreTickTask = Task { @MainActor [weak self] in
            let steps = 10
            let stepNanos = UInt64(Timing.scoreTick / Double(steps) * 1_000_000_000)
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: stepNanos)
                guard let self, !Task.isCancelled, generation == self.driverGeneration else { return }
                let progress = Double(step) / Double(steps)
                self.displayScore = start + Int((Double(target - start) * progress).rounded())
            }
            guard let self, !Task.isCancelled, generation == self.driverGeneration else { return }
            self.displayScore = target
            self.scoreTickTask = nil
        }
    }

    private func updateBest(with score: Int) {
        guard score > best else { return }
        best = score
        // Monotonic against the COMMITTED score: the caller passes the animated
        // target, which lags engine.score under queued moves — persisting it
        // verbatim would briefly regress the durable best already written at
        // commit time (handleSwipe's setBest(max(best, engine.score))).
        persistence.setBest(max(best, engine.score))
        if !bestBeatenThisGame {
            bestBeatenThisGame = true
            emit(.newBest)
        }
    }

    // MARK: - Undo

    func undo() {
        // Affordability reads the SNAPSHOT balance — the balance the cost is
        // paid from. Gating on the current count would let a charge earned by
        // the undone move pay for its own undo (zero-clamped: a free undo,
        // i.e. infinite spawn re-rolls on any charge-earning move).
        guard let snapshot, (snapshot.charges[.undo] ?? 0) > 0 else { return }
        cancelAnimations()

        engine = snapshot.engine
        charges = snapshot.charges
        charges[.undo] = (snapshot.charges[.undo] ?? 0) - 1
        self.snapshot = nil

        stats.undoUses += 1
        // The restored snapshot can itself be a dead board (a power-up taken inside
        // the 0.5s pre-overlay window snapshots the game-over position), so the
        // overlay is re-evaluated, never blindly cleared — same rule `init` applies.
        isGameOverShown = engine.isGameOver
        if isGameOverShown && !lossCounted {
            lossCounted = true
            stats.gamesLost += 1
        }
        // If the undo cancelled the driver before the win banner played but the
        // restored board still holds the win, the celebration is still owed.
        let owedWin = winCelebrationPending && engine.hasWon
        winCelebrationPending = false
        isWinBannerShown = owedWin
        if owedWin {
            emit(.win)
            playSfx(.win)
        }
        isTargeting = false

        animatedScoreTarget = engine.score
        displayScore = engine.score
        withAnimation(.easeInOut(duration: Timing.resync)) {
            syncDisplayTiles()
        }
        scheduleDisplayFlagScrub()
        playSfx(.powerup)
        save()
    }

    // MARK: - Kill / nuke

    func toggleTargeting() {
        if isTargeting {
            isTargeting = false
            playSfx(.button)
            return
        }
        guard charge(.kill) > 0, !isGameOverShown else { return }
        isTargeting = true
        playSfx(.powerup)
    }

    func cancelTargeting() {
        guard isTargeting else { return }
        isTargeting = false
    }

    /// Called at every touch-stroke boundary: the next stroke is new intent,
    /// so it always earns its own invalid-move feedback.
    func endedStroke() {
        lastInvalidFeedback = -.infinity
        lastInvalidDirection = nil
    }

    /// Power-ups mutate the engine directly, so the display must not be lagging
    /// behind it: a queued move's merge result / spawned tile would otherwise be
    /// re-inserted by the driver *after* the power-up destroyed it, and the blast
    /// would puff cells that are still visually empty. Snap queued moves in first.
    private func flushPendingMoves() {
        // A driver parked in the 0.5s game-over wait has an empty queue but
        // still owns the display model; a power-up re-opens the board, so that
        // wait is void either way — tear it down too, or committed swipes
        // freeze (and overflow the cap) until the sleep expires.
        guard pendingAnimations > 0 || isDraining else { return }
        cancelAnimations()                       // also flushes `best`
        animatedScoreTarget = engine.score
        if displayScore != engine.score { tickScore(to: engine.score) }
        // The driver we just killed may still owe the win banner (same rule
        // as undo): the win is booked at commit, the celebration is not.
        payOwedWinCelebration()
        withAnimation(.easeInOut(duration: Timing.resync)) { syncDisplayTiles() }
    }

    private func payOwedWinCelebration() {
        guard winCelebrationPending else { return }
        winCelebrationPending = false
        guard engine.hasWon else { return }
        isWinBannerShown = true
        emit(.win)
        playSfx(.win)
    }

    func killTile(id: TileID) {
        guard isTargeting, charge(.kill) > 0, !isGameOverShown else { return }
        // Resolve the tap against the COMMITTED board first: a stale id (a
        // merge half a queued move already consumed) must not cost us the
        // pending animations — nor the game-over overlay they still owe.
        guard engine.tiles.contains(where: { $0.id == id }) else {
            playSfx(.thud)
            return
        }
        flushPendingMoves()
        let pre = Snapshot(engine: engine, charges: charges)
        guard let result = engine.removeTile(id: id, rng: &rng) else {
            playSfx(.thud)
            return
        }

        snapshot = pre
        charges[.kill] = max(0, charge(.kill) - 1)
        stats.killUses += 1
        isTargeting = false
        for tile in result.removed { emit(.tileKilled(tile)) }
        playSfx(.kill)
        save()
        animatePowerUp(result)
    }

    func nuke() {
        // Mirrors `toggleTargeting`: once the overlay is up the only exits are
        // New Game and Undo, so a nuke here would burn a charge and mutate a board
        // the player can no longer touch (the overlay is never recomputed).
        guard charge(.nuke) > 0, !isGameOverShown else { return }
        flushPendingMoves()
        let pre = Snapshot(engine: engine, charges: charges)
        guard let result = engine.nuke(rng: &rng) else { return }

        snapshot = pre
        charges[.nuke] = max(0, charge(.nuke) - 1)
        stats.nukeUses += 1
        isTargeting = false
        emit(.nukeBlast(result.removed))
        playSfx(.nuke)
        save()
        animatePowerUp(result)
    }

    private func animatePowerUp(_ result: PowerUpResult) {
        let removed = Set(result.removed.map { $0.id })
        withAnimation(.easeOut(duration: Timing.powerUpRemoval)) {
            displayTiles.removeAll { removed.contains($0.id) }
        }
        let generation = driverGeneration
        powerUpTask?.cancel()
        powerUpTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Timing.powerUpRemoval * 1_000_000_000))
            guard let self, !Task.isCancelled, generation == self.driverGeneration else { return }
            // Cleared before the bail-out below so `isSettled` can never hang.
            self.powerUpTask = nil
            // A swipe committed during the removal now owns the display model; the
            // driver's drain ends with a sync that already covers this respawn.
            guard !self.isDraining, self.pendingAnimations == 0 else { return }
            if let spawned = result.spawned {
                withAnimation(.easeOut(duration: Timing.pop)) {
                    self.insertTile(spawned, isNew: true)
                }
                self.playSfx(.spawn)
            }
            self.syncDisplayTiles()
            self.scheduleDisplayFlagScrub()
        }
    }

    // MARK: - Game lifecycle

    /// New game with the sweep animation cue.
    func newGame() {
        startFreshGame(sweep: true)
    }

    /// Settings → "Clear Game Progress": fresh board/score/charges, best + stats untouched.
    func clearProgress() {
        startFreshGame(sweep: false)
    }

    private func startFreshGame(sweep: Bool) {
        cancelAnimations()
        // Display identities must never repeat across games: SwiftUI diffs
        // `ForEach(displayTiles)` on id, so a starter reusing an id that is still on
        // screen is *retained* — it would slide and morph out of the old tile instead
        // of the old board sweeping away and the starters popping in.
        let idBase = (displayTiles.map(\.id).max() ?? -1) + 1
        let fresh = GameEngine.newGame(rng: &rng)
        engine = GameEngine(
            tiles: fresh.tiles.map { Tile(id: $0.id + idBase, value: $0.value, coord: $0.coord) },
            score: 0,
            hasWon: false,
            nextID: 0   // the designated init lifts this above the highest tile id
        )
        charges = [.undo: 0, .kill: 0, .nuke: 0]
        snapshot = nil
        winCounted = false
        lossCounted = false
        bestBeatenThisGame = false
        hasMovedThisGame = false
        isGameOverShown = false
        isWinBannerShown = false
        isTargeting = false
        stats.gamesStarted += 1
        animatedScoreTarget = engine.score
        displayScore = engine.score
        withAnimation(.easeInOut(duration: 0.28)) {
            syncDisplayTiles(markNew: true)
        }
        scheduleDisplayFlagScrub()
        save()
        if sweep {
            emit(.newGameSwept)
            playSfx(.spawn)
        }
    }

    /// Settings → "Clear Stats": zeroes stats AND best, keeps the board/score/charges.
    func clearStats() {
        stats = Stats()
        best = 0
        bestBeatenThisGame = false
        persistence.setBest(0)
        save()
    }

    func dismissWinBanner() {
        isWinBannerShown = false
    }

    // MARK: - Persistence

    func saveNow() {
        save()
        persistence.setMusicVolume(musicVolume)
        persistence.setSoundVolume(soundVolume)
    }

    private func save() {
        persistence.setEngine(engine)
        persistence.setCharges(ChargeRecord(charges))
        persistence.setBest(best)
        persistence.setStats(stats)
        persistence.setFlags(GameFlags(hasMoved: hasMovedThisGame,
                                       winCounted: winCounted,
                                       lossCounted: lossCounted))
        persistence.setUndoSnapshot(snapshot.map {
            Persistence.UndoSnapshotRecord(engine: $0.engine, charges: ChargeRecord($0.charges))
        })
    }

    // MARK: - Events

    private func emit(_ event: GameEvent) {
        events.send(event)
    }

    // MARK: - Audio wrappers (every AudioManager touch funnels through here,
    // so tests constructed with `disableAudio` never reach the audio stack)

    func previewSound() {
        guard audioEnabled else { return }
        AudioManager.shared.playSample()
    }

    private func playSfx(_ sfx: AudioManager.Sfx) {
        guard audioEnabled else { return }
        AudioManager.shared.play(sfx)
    }

    private func audioSetMusicVolume(_ value: Double) {
        guard audioEnabled else { return }
        AudioManager.shared.musicVolume = value
    }

    private func audioSetSoundVolume(_ value: Double) {
        guard audioEnabled else { return }
        AudioManager.shared.soundVolume = value
    }

    private func audioStartMusic() {
        guard audioEnabled else { return }
        AudioManager.shared.startMusic()
    }
}
